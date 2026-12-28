import AVFoundation
import Foundation
import PointeCore

/// Bounded 16 kHz mono Float32 PCM converter for streaming audio from `AVAudioEngine` into `tinyasr`.
/// Explicitly downmixes multi-channel / discrete-layout inputs (e.g., MacBook Pro 3-mic arrays or
/// multi-channel audio interfaces where `AVAudioConverter` defaults `channelMap` to `[-1]` silence)
/// before resampling 1-ch -> 1-ch to 16 kHz, never blocks the realtime audio thread, and flushes
/// the resampling tail on finish.
final class PointeAudioStreamSink: @unchecked Sendable {
    enum Outcome: Equatable, Sendable {
        case limit
        case failure
    }

    static let targetSampleRate: Double = 16_000
    static let packetByteThreshold: Int = 6_400 // 1,600 Float32 samples = 100 ms
    static let maxTotalFrames: Int = Int(targetSampleRate) * 30 * 60 // 30 min safety cap

    let packets: AsyncStream<Data>
    private let continuation: AsyncStream<Data>.Continuation
    private let lock = NSLock()
    private let needsExplicitDownmix: Bool
    private let monoInputFormat: AVAudioFormat
    private let converter: AVAudioConverter
    private let outputFormat: AVAudioFormat
    private let onLevel: (@Sendable (Float) -> Void)?
    private var buffered = Data()
    private var totalFrames = 0
    private var maxNormalizedLevel: Float = 0
    private var ended = false
    private var failure = false

    var didFail: Bool {
        lock.withLock { failure }
    }

    var capturedFrames: Int {
        lock.withLock { totalFrames }
    }

    var peakLevel: Float {
        lock.withLock { maxNormalizedLevel }
    }

    init(inputFormat: AVAudioFormat, onLevel: (@Sendable (Float) -> Void)? = nil) throws {
        guard inputFormat.sampleRate.isFinite, inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw DictationTranscriptionError.invalidAudio
        }
        guard let outputFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Self.targetSampleRate,
            channels: 1,
            interleaved: false
        ),
        let monoInputFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: inputFormat.sampleRate,
            channels: 1,
            interleaved: false
        ) else {
            throw DictationTranscriptionError.invalidAudio
        }

        let explicitDownmix = inputFormat.channelCount > 1
            || inputFormat.commonFormat != .pcmFormatFloat32
            || inputFormat.isInterleaved
        let resamplerSourceFormat = explicitDownmix ? monoInputFormat : inputFormat
        guard let converter = AVAudioConverter(from: resamplerSourceFormat, to: outputFormat) else {
            throw DictationTranscriptionError.invalidAudio
        }
        // Guarantee channel 0 -> channel 0 mapping on the mono resampler.
        converter.channelMap = [NSNumber(value: 0)]

        self.needsExplicitDownmix = explicitDownmix
        self.monoInputFormat = monoInputFormat
        self.outputFormat = outputFormat
        self.converter = converter
        self.onLevel = onLevel
        let pair = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingOldest(128))
        self.packets = pair.stream
        self.continuation = pair.continuation
    }

    func consume(_ input: AVAudioPCMBuffer) -> Outcome? {
        lock.lock()
        defer { lock.unlock() }
        guard !ended else { return nil }
        guard input.frameLength > 0 else { return nil }

        let sourceBuffer: AVAudioPCMBuffer
        if needsExplicitDownmix {
            guard let mono = AVAudioPCMBuffer(pcmFormat: monoInputFormat, frameCapacity: input.frameLength),
                  Self.downmixToMono(from: input, into: mono) else {
                return failLocked()
            }
            sourceBuffer = mono
        } else {
            sourceBuffer = input
        }

        let ratio = Self.targetSampleRate / max(sourceBuffer.format.sampleRate, 1)
        let capacity = AVAudioFrameCount(ceil(Double(sourceBuffer.frameLength) * ratio) + 32)
        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else {
            return failLocked()
        }

        var supplied = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, outStatus in
            if supplied {
                outStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            outStatus.pointee = .haveData
            return sourceBuffer
        }
        guard status != .error, error == nil else {
            return failLocked()
        }

        let count = Int(output.frameLength)
        guard count > 0, let samples = output.floatChannelData?[0] else {
            return nil
        }

        var sumSquares: Float = 0
        for idx in 0..<count {
            let s = samples[idx]
            sumSquares += s * s
        }
        let rms = sqrt(sumSquares / Float(count))
        let normalized = min(1.0, max(0.0, rms * 6.5))
        if normalized > maxNormalizedLevel {
            maxNormalizedLevel = normalized
        }
        onLevel?(normalized)

        buffered.append(Data(bytes: samples, count: count * MemoryLayout<Float>.stride))
        totalFrames += count

        if buffered.count >= Self.packetByteThreshold {
            guard emitLocked() else { return failLocked() }
        }
        if totalFrames >= Self.maxTotalFrames {
            return .limit
        }
        return nil
    }

    func finish() {
        lock.lock()
        defer { lock.unlock() }
        guard !ended else { return }

        // Flush any residual resampler tail so final syllables are never clipped.
        for _ in 0..<8 {
            guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: 2_048) else {
                failure = true
                break
            }
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { _, outStatus in
                outStatus.pointee = .endOfStream
                return nil
            }
            if status == .error || error != nil {
                failure = true
                break
            }
            let count = Int(output.frameLength)
            if count > 0, let samples = output.floatChannelData?[0] {
                buffered.append(Data(bytes: samples, count: count * MemoryLayout<Float>.stride))
            }
            if status == .endOfStream || count == 0 {
                break
            }
        }

        if !buffered.isEmpty, !emitLocked() {
            failure = true
        }
        ended = true
        continuation.finish()
    }

    func cancel() {
        lock.lock()
        defer { lock.unlock() }
        ended = true
        buffered.removeAll()
        continuation.finish()
    }

    /// Downmixes any multi-channel, interleaved, or integer PCM buffer into a 1-channel Float32 buffer.
    /// Selects active channels within 14 dB of the loudest channel that correlate non-negatively with it,
    /// avoiding silence from `AVAudioConverter`'s `[-1]` discrete layout map, dead channels on multi-input
    /// audio interfaces, or destructive phase cancellation on multi-mic arrays.
    static func downmixToMono(from input: AVAudioPCMBuffer, into monoOutput: AVAudioPCMBuffer) -> Bool {
        let frames = Int(input.frameLength)
        let channels = Int(input.format.channelCount)
        guard frames > 0, channels > 0, Int(monoOutput.frameCapacity) >= frames,
              let dst = monoOutput.floatChannelData?[0] else {
            return false
        }

        monoOutput.frameLength = input.frameLength

        func readSample(channel ch: Int, frame i: Int) -> Float? {
            let interleaved = input.format.isInterleaved
            switch input.format.commonFormat {
            case .pcmFormatFloat32:
                if interleaved {
                    guard let base = input.floatChannelData?[0] else { return nil }
                    return base[i * channels + ch]
                } else {
                    guard let base = input.floatChannelData?[ch] else { return nil }
                    return base[i]
                }
            case .pcmFormatInt16:
                if interleaved {
                    guard let base = input.int16ChannelData?[0] else { return nil }
                    return Float(base[i * channels + ch]) / 32_768.0
                } else {
                    guard let base = input.int16ChannelData?[ch] else { return nil }
                    return Float(base[i]) / 32_768.0
                }
            case .pcmFormatInt32:
                if interleaved {
                    guard let base = input.int32ChannelData?[0] else { return nil }
                    return Float(base[i * channels + ch]) / 2_147_483_648.0
                } else {
                    guard let base = input.int32ChannelData?[ch] else { return nil }
                    return Float(base[i]) / 2_147_483_648.0
                }
            default:
                return nil
            }
        }

        // Fast path for non-interleaved Float32 (standard AVAudioEngine inputNode format).
        if input.format.commonFormat == .pcmFormatFloat32 && !input.format.isInterleaved,
           let channelData = input.floatChannelData {
            if channels == 1 {
                dst.update(from: channelData[0], count: frames)
                return true
            }
            var energies = [Float](repeating: 0, count: channels)
            var bestChannel = 0
            var maxEnergy: Float = 0
            for ch in 0..<channels {
                let ptr = channelData[ch]
                var energy: Float = 0
                for i in 0..<frames {
                    let s = ptr[i]
                    energy += s * s
                }
                energies[ch] = energy
                if energy > maxEnergy {
                    maxEnergy = energy
                    bestChannel = ch
                }
            }

            if maxEnergy <= 1e-12 {
                dst.initialize(repeating: 0, count: frames)
                return true
            }

            let bestPtr = channelData[bestChannel]
            let threshold = maxEnergy * 0.04
            var activeChannels: [Int] = []
            activeChannels.reserveCapacity(channels)
            for ch in 0..<channels {
                if ch == bestChannel {
                    activeChannels.append(ch)
                    continue
                }
                guard energies[ch] >= threshold else { continue }
                let ptr = channelData[ch]
                var dot: Float = 0
                for i in 0..<frames {
                    dot += ptr[i] * bestPtr[i]
                }
                if dot >= 0 {
                    activeChannels.append(ch)
                }
            }

            if activeChannels.count == 1 {
                dst.update(from: channelData[activeChannels[0]], count: frames)
                return true
            }

            let scale = 1.0 / Float(activeChannels.count)
            for i in 0..<frames {
                var sum: Float = 0
                for ch in activeChannels {
                    sum += channelData[ch][i]
                }
                dst[i] = max(-1.0, min(1.0, sum * scale))
            }
            return true
        }

        // General path for interleaved or Int16/Int32 formats.
        guard readSample(channel: 0, frame: 0) != nil else { return false }
        var energies = [Float](repeating: 0, count: channels)
        var bestChannel = 0
        var maxEnergy: Float = 0
        for ch in 0..<channels {
            var energy: Float = 0
            for i in 0..<frames {
                let s = readSample(channel: ch, frame: i) ?? 0
                energy += s * s
            }
            energies[ch] = energy
            if energy > maxEnergy {
                maxEnergy = energy
                bestChannel = ch
            }
        }

        if maxEnergy <= 1e-12 {
            dst.initialize(repeating: 0, count: frames)
            return true
        }

        let threshold = maxEnergy * 0.04
        var activeChannels: [Int] = []
        activeChannels.reserveCapacity(channels)
        for ch in 0..<channels {
            if ch == bestChannel {
                activeChannels.append(ch)
                continue
            }
            guard energies[ch] >= threshold else { continue }
            var dot: Float = 0
            for i in 0..<frames {
                let a = readSample(channel: ch, frame: i) ?? 0
                let b = readSample(channel: bestChannel, frame: i) ?? 0
                dot += a * b
            }
            if dot >= 0 {
                activeChannels.append(ch)
            }
        }

        let scale = 1.0 / Float(activeChannels.count)
        for i in 0..<frames {
            var sum: Float = 0
            for ch in activeChannels {
                sum += readSample(channel: ch, frame: i) ?? 0
            }
            dst[i] = max(-1.0, min(1.0, sum * scale))
        }
        return true
    }

    private func emitLocked() -> Bool {
        guard !buffered.isEmpty else { return true }
        let chunk = buffered
        buffered = Data()
        switch continuation.yield(chunk) {
        case .enqueued: return true
        case .dropped, .terminated: return false
        @unknown default: return false
        }
    }

    private func failLocked() -> Outcome {
        failure = true
        ended = true
        buffered.removeAll()
        continuation.finish()
        return .failure
    }

    /// Inert headless check using synthetic mono and 3-channel discrete / 8-channel sparse PCM
    /// (no microphone or audio engine).
    static func verifyInvariants() {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false),
              let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_800),
              let data = input.floatChannelData?[0],
              let sink = try? PointeAudioStreamSink(inputFormat: format) else {
            preconditionFailure("Failed to allocate synthetic audio sink fixture")
        }
        input.frameLength = 4_800
        for idx in 0..<4_800 {
            data[idx] = Float(sin(Double(idx) * 0.03) * 0.2)
        }
        for _ in 0..<10 {
            precondition(sink.consume(input) == nil, "Synthetic PCM conversion failed unexpectedly")
        }
        sink.finish()
        precondition(!sink.didFail, "Audio sink unexpectedly failed on synthetic input")
        precondition(sink.peakLevel > 0.3, "Mono synthetic PCM should produce non-zero level")

        // MacBook Pro 3-channel discrete layout @ 44.1 kHz (where raw AVAudioConverter sets channelMap=[-1] silence!)
        for layoutTag in [kAudioChannelLayoutTag_DiscreteInOrder | 3, kAudioChannelLayoutTag_Unknown | 3] {
            guard let layout = AVAudioChannelLayout(layoutTag: layoutTag) else {
                preconditionFailure("Failed to allocate 3-channel layout")
            }
            let threeChFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 44_100, interleaved: false, channelLayout: layout)
            guard let threeChInput = AVAudioPCMBuffer(pcmFormat: threeChFormat, frameCapacity: 4_410),
                  let threeChSink = try? PointeAudioStreamSink(inputFormat: threeChFormat) else {
                preconditionFailure("Failed to allocate 3-channel discrete audio sink fixture")
            }
            threeChInput.frameLength = 4_410
            for i in 0..<4_410 {
                let wave = Float(sin(Double(i) * 0.04) * 0.35)
                threeChInput.floatChannelData?[0][i] = wave
                threeChInput.floatChannelData?[1][i] = 0
                threeChInput.floatChannelData?[2][i] = -wave // inverted channel must not cancel ch0
            }
            for _ in 0..<5 {
                precondition(threeChSink.consume(threeChInput) == nil, "3-channel discrete conversion failed")
            }
            threeChSink.finish()
            precondition(!threeChSink.didFail, "3-channel discrete sink unexpectedly failed")
            precondition(threeChSink.peakLevel > 0.5, "3-channel discrete sink lost audio signal (got \(threeChSink.peakLevel))")
        }

        // Interleaved 2-channel stereo with signal on right channel only.
        if let stereoInterleaved = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 44_100, channels: 2, interleaved: true),
           let buf = AVAudioPCMBuffer(pcmFormat: stereoInterleaved, frameCapacity: 2_205),
           let raw = buf.floatChannelData?[0],
           let stereoSink = try? PointeAudioStreamSink(inputFormat: stereoInterleaved) {
            buf.frameLength = 2_205
            for i in 0..<2_205 {
                raw[i * 2] = 0
                raw[i * 2 + 1] = Float(sin(Double(i) * 0.05) * 0.3)
            }
            precondition(stereoSink.consume(buf) == nil, "Interleaved stereo conversion failed")
            stereoSink.finish()
            precondition(stereoSink.peakLevel > 0.4, "Interleaved stereo sink lost right-channel audio")
        }

        if let overflow = try? PointeAudioStreamSink(inputFormat: format) {
            for _ in 0..<250 { _ = overflow.consume(input) }
            precondition(overflow.didFail, "Audio sink did not enforce bounded backpressure")
            overflow.cancel()
        }
    }
}

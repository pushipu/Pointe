import AppKit
import AVFoundation
import Carbon
import Combine
import CoreAudio
import Foundation
import OSLog
import PointeCore
import SwiftUI

struct PointeAudioInputDevice: Identifiable, Equatable, Hashable, Sendable {
    let id: String // CoreAudio UID
    let name: String
}

/// Top-level coordinator for local offline dictation in Pointe.
/// Bridges shortcuts, microphone audio capture, `PointeTinyASRRuntime`, live streaming text insertion,
/// cursor-following glass HUD, and clipboard fallback.
@MainActor
final class PointeDictationController: ObservableObject {
    static let shared = PointeDictationController()
    private static let log = Logger(subsystem: PointeEnvironment.bundleIdentifier, category: "Dictation")

    @Published private(set) var isListening: Bool = false
    @Published private(set) var isFinishing: Bool = false
    @Published private(set) var isHandsFreeActive: Bool = false
    @Published private(set) var liveTranscript: String = ""
    @Published private(set) var lastTranscript: String = ""
    @Published private(set) var lastStatusMessage: String?
    @Published private(set) var inputDevices: [PointeAudioInputDevice] = []

    let runtime: PointeTinyASRRuntime
    let modelManager: PointeTinyASRModelManager
    let shortcutAccess: PointeShortcutAccess
    let shortcutRuntime: PointeShortcutRuntime

    private let preferences: PointePreferences
    private let packController: MBOsCursorPackController
    private let hud = PointeDictationHUD()
    private let liveInserter = PointeLiveTextInserter()

    private var lifecycle = DictationLifecycleState()
    private var engine: AVAudioEngine?
    private var streamSink: PointeAudioStreamSink?
    private var session: PointeTinyASRSession?
    private var pumpTask: Task<Void, Never>?
    private var activeTarget: PointeDictationTarget?
    private var activeDeliveryMode: DictationDeliveryMode = .cursorCardToClipboard
    private var streamingDelta = DictationStreamingDelta()
    private var activePackID: String = TinyASRModelCatalog.defaultPackID
    private var started = false

    var onRecordingStateChanged: ((Bool) -> Void)?

    init(
        preferences: PointePreferences = .shared,
        packController: MBOsCursorPackController? = nil,
        runtime: PointeTinyASRRuntime = .shared,
        modelManager: PointeTinyASRModelManager? = nil,
        shortcutAccess: PointeShortcutAccess? = nil
    ) {
        let resolvedPackController = packController ?? .shared
        let resolvedModelManager = modelManager ?? .shared
        let resolvedShortcutAccess = shortcutAccess ?? .shared
        self.preferences = preferences
        self.packController = resolvedPackController
        self.runtime = runtime
        self.modelManager = resolvedModelManager
        self.shortcutAccess = resolvedShortcutAccess
        self.shortcutRuntime = PointeShortcutRuntime(preferences: preferences, access: resolvedShortcutAccess)

        hud.onStopTapped = { [weak self] in
            self?.finishDictation()
        }
        hud.onCancelTapped = { [weak self] in
            self?.cancelDictation()
        }
    }

    func start() {
        guard !started, !PointeEnvironment.isIsolatedRun else { return }
        started = true
        refreshInputDevices()
        modelManager.refreshInstalledPacks()

        shortcutRuntime.onHoldBegan = { [weak self] in
            self?.handleHoldBegan()
        }
        shortcutRuntime.onHoldEnded = { [weak self] in
            self?.handleHoldEnded()
        }
        shortcutRuntime.onHandsFreeToggled = { [weak self] in
            self?.toggleHandsFreeDictation()
        }
        shortcutRuntime.onEscapePressed = { [weak self] in
            self?.cancelDictation()
        }
        shortcutRuntime.start()

        // Warm the active local model quietly if microphone is already granted and model exists.
        if preferences.dictationEnabled,
           AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
           let packID = resolvedActivePackID(),
           case .ready = runtime.availability(forPackID: packID) {
            runtime.warmInBackgroundIfNeeded(packID: packID)
        }
    }

    func stop() {
        cancelDictation()
        shortcutRuntime.stop()
        started = false
    }

    func setShortcutRecorderActive(_ active: Bool) {
        shortcutRuntime.setPausedForRecorder(active)
    }

    /// Resolves the currently configured model pack ID, falling back to an installed pack if one exists.
    func resolvedActivePackID() -> String? {
        let configured = preferences.dictationModelPackID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !configured.isEmpty, TinyASRModelCatalog.pack(id: configured) != nil {
            return configured
        }
        if let installed = modelManager.bestAvailablePackID(
            preferred: TinyASRModelCatalog.recommendedPack(for: AppLocalization.shared.resolvedLanguage).id,
            uiLanguage: AppLocalization.shared.resolvedLanguage
        ) {
            return installed
        }
        return TinyASRModelCatalog.recommendedPack(for: AppLocalization.shared.resolvedLanguage).id
    }

    func toggleHandsFreeDictation() {
        guard !PointeEnvironment.isIsolatedRun else { return }
        if lifecycle.isActive {
            finishDictation()
        } else {
            beginDictation(handsFree: true)
        }
    }

    func copyLastTranscriptToClipboard() {
        guard !lastTranscript.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(lastTranscript, forType: .string)
        lastStatusMessage = L("dictation.status.copiedToClipboard")
    }

    func refreshInputDevices() {
        guard !PointeEnvironment.isIsolatedRun else { return }
        inputDevices = Self.enumerateInputDevices()
    }

    func recheckPermissionsAndShortcuts() {
        guard !PointeEnvironment.isIsolatedRun else { return }
        shortcutAccess.refresh()
        shortcutRuntime.reconfigure(force: true)
        refreshInputDevices()
    }

    func previewHUDStyle(_ style: DictationHUDStyle, deliveryMode: DictationDeliveryMode? = nil) {
        guard !PointeEnvironment.isIsolatedRun else { return }
        let activePack = packController.activeEffectivePack
        let trailTheme = MBCursorTrailAppearance.make(for: activePack).theme
        hud.showLivePreview(
            style: style,
            deliveryMode: deliveryMode,
            pack: activePack,
            trailTheme: trailTheme,
            languageBadge: activeLanguageBadgeForPreview(),
            cursorSizeTier: preferences.cursorSize,
            allowRecording: preferences.showInScreenRecordings
        )
    }

    func updatePreviewStyleIfRunning(_ style: DictationHUDStyle) {
        guard !PointeEnvironment.isIsolatedRun else { return }
        hud.updatePreviewStyleIfRunning(style)
    }

    func activeLanguageBadgeForPreview() -> String {
        let packID = resolvedActivePackID() ?? TinyASRModelCatalog.defaultPackID
        let supported = runtime.supportedLanguageCodes(forPackID: packID)
        let uiLang = AppLocalization.shared.resolvedLanguage
        let selection = TinyASRLanguagePolicy.resolve(
            supportedCodes: supported,
            selectedCodes: preferences.dictationSelectedLanguages,
            uiLanguage: uiLang
        )
        if selection.effectiveCodes.count == 1, let only = selection.effectiveCodes.first {
            return only.uppercased()
        }
        let uiCode = uiLang.rawValue.split(separator: "-").first.map(String.init)?.lowercased() ?? "en"
        if selection.effectiveCodes.contains(uiCode) {
            return uiCode.uppercased()
        }
        return "AUTO"
    }

    // MARK: - Shortcut Handlers

    private func handleHoldBegan() {
        guard preferences.dictationEnabled else { return }
        if lifecycle.isActive { return }
        beginDictation(handsFree: false)
    }

    private func handleHoldEnded() {
        guard lifecycle.isActive, !lifecycle.isHandsFree else { return }
        finishDictation()
    }

    // MARK: - Dictation Lifecycle

    private func beginDictation(handsFree: Bool) {
        guard preferences.dictationEnabled else { return }
        guard let packID = resolvedActivePackID() else { return }

        switch runtime.availability(forPackID: packID) {
        case .ready:
            break
        case .missingModel:
            let msg = L("dictation.status.modelMissing")
            lastStatusMessage = msg
            hud.showResult(.error(msg), autoHideAfter: 2.8, allowRecording: preferences.showInScreenRecordings)
            return
        case .missingRuntime:
            let msg = L("dictation.status.runtimeMissing")
            lastStatusMessage = msg
            hud.showResult(.error(msg), autoHideAfter: 3.0, allowRecording: preferences.showInScreenRecordings)
            return
        }

        guard let generation = lifecycle.begin(handsFree: handsFree) else { return }
        activePackID = packID
        activeTarget = PointeDictationTarget.capture(autoPasteEnabled: preferences.dictationAutoPaste)
        activeDeliveryMode = (activeTarget?.isEditableTextField == true) ? .streamingIntoField : .cursorCardToClipboard
        streamingDelta = DictationStreamingDelta()
        liveTranscript = ""
        isHandsFreeActive = handsFree

        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            startAudioCapture(generation: generation, handsFree: handsFree, packID: packID)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                Task { @MainActor in
                    self?.shortcutAccess.refresh()
                    guard let self else { return }
                    if granted {
                        self.startAudioCapture(generation: generation, handsFree: handsFree, packID: packID)
                    } else {
                        self.handlePermissionDenied(generation: generation)
                    }
                }
            }
        default:
            handlePermissionDenied(generation: generation)
        }
    }

    private func handlePermissionDenied(generation: UInt64) {
        _ = lifecycle.permissionResolved(generation: generation, granted: false)
        isListening = false
        isFinishing = false
        isHandsFreeActive = false
        activeTarget = nil
        let msg = L("dictation.status.micDenied")
        lastStatusMessage = msg
        hud.showResult(.error(msg), autoHideAfter: 3.2, allowRecording: preferences.showInScreenRecordings)
    }

    private func startAudioCapture(generation: UInt64, handsFree: Bool, packID: String) {
        guard lifecycle.permissionResolved(generation: generation, granted: true) else { return }

        do {
            let engine = AVAudioEngine()
            let input = engine.inputNode

            let chosenUID = preferences.dictationMicrophoneUID.trimmingCharacters(in: .whitespacesAndNewlines)
            if !chosenUID.isEmpty, var deviceID = Self.audioDeviceID(forUID: chosenUID), let unit = input.audioUnit {
                AudioUnitSetProperty(
                    unit,
                    kAudioOutputUnitProperty_CurrentDevice,
                    kAudioUnitScope_Global,
                    0,
                    &deviceID,
                    UInt32(MemoryLayout<AudioDeviceID>.size)
                )
            }

            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate.isFinite, format.sampleRate > 0, format.channelCount > 0 else {
                throw DictationTranscriptionError.invalidAudio
            }

            let sink = try PointeAudioStreamSink(inputFormat: format) { [weak self] level in
                Task { @MainActor [weak self] in
                    guard let self, self.lifecycle.generation == generation, self.lifecycle.phase == .recording else { return }
                    self.hud.updateAudioLevel(level)
                }
            }

            let supportedCodes = runtime.supportedLanguageCodes(forPackID: packID)
            let langSelection = TinyASRLanguagePolicy.resolve(
                supportedCodes: supportedCodes,
                selectedCodes: preferences.dictationSelectedLanguages,
                uiLanguage: AppLocalization.shared.resolvedLanguage
            )

            let asrSession = runtime.makeSession(
                packID: packID,
                langs: langSelection.langs,
                startLang: langSelection.startLang
            ) { [weak self] snapshot in
                Task { @MainActor [weak self] in
                    guard let self, self.lifecycle.generation == generation else { return }
                    self.liveTranscript = snapshot.text
                    self.hud.updateTranscript(snapshot)

                    // Stream newly committed phrases directly into the focused text field without synthetic Backspace.
                    if self.activeDeliveryMode == .streamingIntoField, !snapshot.committed.isEmpty {
                        if let target = self.activeTarget, target.isStillEditableTarget() {
                            var candidateDelta = self.streamingDelta
                            let chunk = candidateDelta.consumeCommitted(snapshot.committed)
                            if !chunk.isEmpty {
                                if self.liveInserter.insertChunk(chunk, into: target) {
                                    self.streamingDelta = candidateDelta
                                } else {
                                    self.activeDeliveryMode = .cursorCardToClipboard
                                    self.hud.switchToCursorCardFallback(preservedText: snapshot.text)
                                }
                            }
                        } else {
                            self.activeDeliveryMode = .cursorCardToClipboard
                            self.hud.switchToCursorCardFallback(preservedText: snapshot.text)
                        }
                    }
                }
            }

            self.engine = engine
            self.streamSink = sink
            self.session = asrSession

            input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self, sink] buffer, _ in
                if let outcome = sink.consume(buffer) {
                    Task { @MainActor [weak self] in
                        guard let self, self.lifecycle.generation == generation, self.lifecycle.phase == .recording else { return }
                        switch outcome {
                        case .limit:
                            self.finishDictation()
                        case .failure:
                            self.cancelDictation(message: L("dictation.status.audioFailed"))
                        }
                    }
                }
            }

            engine.prepare()
            try engine.start()

            Self.log.info("Dictation started: handsFree=\(handsFree, privacy: .public), mode=\(self.activeDeliveryMode == .streamingIntoField ? "stream" : "card", privacy: .public), pack=\(packID, privacy: .public), input=\(Int(format.sampleRate))Hz/\(format.channelCount)ch, interleaved=\(format.isInterleaved, privacy: .public), langs=\(langSelection.langs ?? "auto", privacy: .public), startLang=\(langSelection.startLang ?? "nil", privacy: .public)")

            isListening = true
            isFinishing = false
            shortcutRuntime.setEscapeCancellationActive(handsFree)
            onRecordingStateChanged?(true)

            let badge = Self.languageBadgeLabel(selection: langSelection)
            let activePack = packController.activeEffectivePack
            let trailTheme = MBCursorTrailAppearance.make(for: activePack).theme
            hud.showListening(
                style: preferences.dictationHUDStyle,
                handsFree: handsFree,
                deliveryMode: activeDeliveryMode,
                languageBadge: badge,
                pack: activePack,
                trailTheme: trailTheme,
                cursorSizeTier: preferences.cursorSize,
                allowRecording: preferences.showInScreenRecordings
            )
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)

            pumpTask = Task { [weak self] in
                await self?.runStreamingSession(
                    asrSession,
                    sink: sink,
                    generation: generation
                )
            }
        } catch {
            Self.log.error("Failed to start microphone capture: \(error.localizedDescription, privacy: .public)")
            cancelDictation(message: L("dictation.status.audioFailed"))
        }
    }

    private func runStreamingSession(
        _ asrSession: PointeTinyASRSession,
        sink: PointeAudioStreamSink,
        generation: UInt64
    ) async {
        do {
            try await asrSession.start()
            for await chunk in sink.packets {
                if Task.isCancelled { break }
                try await asrSession.append(float16k: chunk)
            }
            if Task.isCancelled {
                await asrSession.cancel()
                return
            }
            let finalText = try await asrSession.finish()
            deliverCompletedTranscript(finalText, generation: generation)
        } catch is CancellationError {
            await asrSession.cancel()
        } catch DictationTranscriptionError.cancelled {
            // Cancelled cleanly.
        } catch {
            Self.log.error("Dictation streaming session failed: \(error.localizedDescription, privacy: .public)")
            await asrSession.cancel()
            guard lifecycle.generation == generation else { return }
            let partial = liveTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
            teardownCapture()
            lifecycle.cancel()
            isListening = false
            isFinishing = false
            isHandsFreeActive = false
            shortcutRuntime.setEscapeCancellationActive(false)
            onRecordingStateChanged?(false)

            if !partial.isEmpty {
                lastTranscript = partial
                copyToPasteboard(partial)
            }
            let msg = (error as? LocalizedError)?.errorDescription ?? L("dictation.error.loadFailed")
            lastStatusMessage = msg
            hud.showResult(.error(msg), autoHideAfter: 3.0, allowRecording: preferences.showInScreenRecordings)
        }
    }

    func finishDictation() {
        guard lifecycle.release() else {
            if lifecycle.phase == .idle {
                cancelDictation()
            }
            return
        }
        isListening = false
        isFinishing = true
        isHandsFreeActive = false
        shortcutRuntime.setEscapeCancellationActive(false)
        onRecordingStateChanged?(false)

        let sink = streamSink
        streamSink = nil
        stopAudioEngineOnly()
        sink?.finish()
        Self.log.info("Dictation finishing: frames16k=\(sink?.capturedFrames ?? 0), peakLevel=\(String(format: "%.2f", sink?.peakLevel ?? 0), privacy: .public), didFail=\(sink?.didFail ?? false, privacy: .public)")
        hud.showFinishing()
    }

    func cancelDictation(message: String? = nil) {
        let wasActive = lifecycle.isActive || isListening || isFinishing
        lifecycle.cancel()
        teardownCapture()
        isListening = false
        isFinishing = false
        isHandsFreeActive = false
        activeTarget = nil
        shortcutRuntime.setEscapeCancellationActive(false)
        if wasActive {
            onRecordingStateChanged?(false)
        }
        if let message {
            lastStatusMessage = message
            hud.showResult(.error(message), autoHideAfter: 2.5, allowRecording: preferences.showInScreenRecordings)
        } else {
            hud.hide()
        }
    }

    private func deliverCompletedTranscript(_ raw: String, generation: UInt64) {
        guard lifecycle.finish(generation: generation) else { return }
        let target = activeTarget
        activeTarget = nil
        session = nil
        pumpTask = nil
        isListening = false
        isFinishing = false
        isHandsFreeActive = false
        shortcutRuntime.setEscapeCancellationActive(false)
        onRecordingStateChanged?(false)

        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        Self.log.info("Dictation completed: chars=\(text.count), mode=\(self.activeDeliveryMode == .streamingIntoField ? "stream" : "card", privacy: .public)")
        guard !text.isEmpty else {
            let msg = L("dictation.status.noSpeech")
            lastStatusMessage = msg
            hud.showResult(.warning(msg), autoHideAfter: 1.6, allowRecording: preferences.showInScreenRecordings)
            return
        }

        lastTranscript = text
        liveTranscript = text

        if activeDeliveryMode == .streamingIntoField {
            var candidateDelta = streamingDelta
            let remaining = candidateDelta.consumeFinal(text)
            if remaining.isEmpty {
                let msg = L("dictation.status.inserted")
                lastStatusMessage = msg
                hud.showResult(.success(msg), autoHideAfter: 1.6, allowRecording: preferences.showInScreenRecordings)
                NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
                return
            }
            if let target, liveInserter.insertChunk(remaining, into: target) {
                streamingDelta = candidateDelta
                let msg = L("dictation.status.inserted")
                lastStatusMessage = msg
                hud.showResult(.success(msg), autoHideAfter: 1.6, allowRecording: preferences.showInScreenRecordings)
                NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
                return
            }
            // Focus moved away right before final flush: save any undelivered portion to clipboard.
            let undelivered = streamingDelta.remainingUndelivered(from: text)
            let fallbackText = undelivered.isEmpty ? text : undelivered
            copyToPasteboard(fallbackText)
            let msg = L("dictation.status.copiedWithCount", fallbackText.count)
            lastStatusMessage = msg
            hud.showResult(.warning(msg), autoHideAfter: 2.2, allowRecording: preferences.showInScreenRecordings)
            return
        }

        // Non-text-field mode (or downgraded mid-session): store text on clipboard and confirm beside cursor.
        let undelivered = streamingDelta.hasEmittedAnyText ? streamingDelta.remainingUndelivered(from: text) : text
        let clipboardText = undelivered.isEmpty ? text : undelivered
        copyToPasteboard(clipboardText)
        let msg = L("dictation.status.copiedWithCount", clipboardText.count)
        lastStatusMessage = msg
        hud.showResult(.success(msg), autoHideAfter: 2.0, allowRecording: preferences.showInScreenRecordings)
        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
    }

    @discardableResult
    private func copyToPasteboard(_ text: String) -> Bool {
        let pb = NSPasteboard.general
        pb.clearContents()
        return pb.setString(text, forType: .string)
    }

    private func stopAudioEngineOnly() {
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            self.engine = nil
        }
    }

    private func teardownCapture() {
        stopAudioEngineOnly()
        streamSink?.cancel()
        streamSink = nil
        pumpTask?.cancel()
        pumpTask = nil
        if let activeSession = session {
            session = nil
            Task { await activeSession.cancel() }
        }
    }

    private static func languageBadgeLabel(selection: TinyASRLanguageSelection) -> String {
        if selection.isAuto {
            let short = selection.effectiveCodes.prefix(3).map { $0.uppercased() }.joined(separator: "/")
            return short.isEmpty ? "AUTO" : short
        }
        return selection.effectiveCodes.prefix(3).map { $0.uppercased() }.joined(separator: "/")
    }

    // MARK: - CoreAudio Input Device Enumeration

    private static func enumerateInputDevices() -> [PointeAudioInputDevice] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize) == noErr,
              dataSize > 0 else { return [] }

        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize, &deviceIDs) == noErr else {
            return []
        }

        var devices: [PointeAudioInputDevice] = []
        for devID in deviceIDs {
            var streamAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyStreamConfiguration,
                mScope: kAudioDevicePropertyScopeInput,
                mElement: kAudioObjectPropertyElementMain
            )
            var streamSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(devID, &streamAddr, 0, nil, &streamSize) == noErr,
                  streamSize > 0 else { continue }
            let bufferListRaw = UnsafeMutableRawPointer.allocate(byteCount: Int(streamSize), alignment: MemoryLayout<AudioBufferList>.alignment)
            defer { bufferListRaw.deallocate() }
            guard AudioObjectGetPropertyData(devID, &streamAddr, 0, nil, &streamSize, bufferListRaw) == noErr else { continue }
            let bufferList = UnsafeMutableAudioBufferListPointer(bufferListRaw.assumingMemoryBound(to: AudioBufferList.self))
            let inputChannels = bufferList.reduce(0) { $0 + Int($1.mNumberChannels) }
            guard inputChannels > 0 else { continue }

            guard let uid = stringProperty(devID, selector: kAudioDevicePropertyDeviceUID),
                  let name = stringProperty(devID, selector: kAudioObjectPropertyName) else { continue }
            devices.append(PointeAudioInputDevice(id: uid, name: name))
        }
        return devices.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private static func audioDeviceID(forUID uid: String) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize) == noErr,
              dataSize > 0 else { return nil }
        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize, &deviceIDs) == noErr else {
            return nil
        }
        return deviceIDs.first { stringProperty($0, selector: kAudioDevicePropertyDeviceUID) == uid }
    }

    private static func stringProperty(_ objectID: AudioObjectID, selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &value) == noErr,
              let cf = value?.takeUnretainedValue() else { return nil }
        return cf as String
    }
}

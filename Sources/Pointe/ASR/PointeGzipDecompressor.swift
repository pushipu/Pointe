import Foundation
import zlib

/// Streaming gzip decompressor backed by macOS system `libz` (zero external dependencies).
enum PointeGzipDecompressor {
    enum DecompressionError: Error, LocalizedError, Equatable {
        case emptyInput
        case initFailed(Int32)
        case inflateFailed(Int32)
        case truncatedStream
        case writeFailed

        var errorDescription: String? {
            switch self {
            case .emptyInput: return "Compressed input is empty."
            case .initFailed(let code): return "Failed to initialize zlib decompressor (\(code))."
            case .inflateFailed(let code): return "Corrupt gzip stream (\(code))."
            case .truncatedStream: return "Truncated gzip stream."
            case .writeFailed: return "Failed to write decompressed output."
            }
        }
    }

    static func decompress(_ compressed: Data, to destinationURL: URL) throws {
        guard !compressed.isEmpty else { throw DecompressionError.emptyInput }

        let parent = destinationURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: destinationURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: destinationURL)
        defer { try? handle.close() }

        var stream = z_stream()
        let initStatus = inflateInit2_(
            &stream,
            15 + 32, // Auto-detect gzip/zlib header
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else {
            throw DecompressionError.initFailed(initStatus)
        }
        defer { inflateEnd(&stream) }

        let chunkSize = 65_536
        var outBuffer = [UInt8](repeating: 0, count: chunkSize)
        var finished = false

        try compressed.withUnsafeBytes { rawInput in
            guard let base = rawInput.bindMemory(to: Bytef.self).baseAddress else {
                throw DecompressionError.emptyInput
            }
            stream.next_in = UnsafeMutablePointer(mutating: base)
            stream.avail_in = uInt(compressed.count)

            while true {
                let status: Int32 = outBuffer.withUnsafeMutableBufferPointer { outPtr in
                    stream.next_out = outPtr.baseAddress
                    stream.avail_out = uInt(chunkSize)
                    return inflate(&stream, Z_NO_FLUSH)
                }

                let produced = chunkSize - Int(stream.avail_out)
                if produced > 0 {
                    do {
                        try handle.write(contentsOf: outBuffer.prefix(produced))
                    } catch {
                        throw DecompressionError.writeFailed
                    }
                }

                if status == Z_STREAM_END {
                    finished = true
                    break
                }
                if status != Z_OK {
                    throw DecompressionError.inflateFailed(status)
                }
                if stream.avail_in == 0 && produced == 0 {
                    break
                }
            }
        }

        guard finished else {
            throw DecompressionError.truncatedStream
        }
    }

    static func verifyInvariants() {
        let expected = Data(String(repeating: "Pointe tinyasr streaming gzip check OK\n", count: 2_600).utf8)
        var def = z_stream()
        let defInit = deflateInit2_(
            &def,
            Z_DEFAULT_COMPRESSION,
            Z_DEFLATED,
            15 + 16, // Standard gzip header + CRC32 trailer
            8,
            Z_DEFAULT_STRATEGY,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        precondition(defInit == Z_OK, "deflateInit2_ failed: \(defInit)")
        var compressed = Data()
        var chunk = [UInt8](repeating: 0, count: 16_384)
        expected.withUnsafeBytes { raw in
            def.next_in = UnsafeMutablePointer(mutating: raw.bindMemory(to: Bytef.self).baseAddress)
            def.avail_in = uInt(expected.count)
            var status: Int32 = Z_OK
            while status != Z_STREAM_END {
                status = chunk.withUnsafeMutableBufferPointer { outPtr in
                    def.next_out = outPtr.baseAddress
                    def.avail_out = uInt(outPtr.count)
                    return deflate(&def, Z_FINISH)
                }
                let produced = chunk.count - Int(def.avail_out)
                if produced > 0 { compressed.append(contentsOf: chunk.prefix(produced)) }
                precondition(status == Z_OK || status == Z_STREAM_END, "deflate failed: \(status)")
            }
        }
        deflateEnd(&def)

        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("pointe-gzip-check-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: tmp) }
        do {
            try decompress(compressed, to: tmp)
            let decoded = try Data(contentsOf: tmp)
            precondition(decoded == expected, "Decompressed payload mismatch (\(decoded.count) vs \(expected.count))")
        } catch {
            preconditionFailure("PointeGzipDecompressor invariant failed: \(error)")
        }
    }
}

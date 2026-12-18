import CoreGraphics
import Foundation
import ImageIO
@testable import PointeCore
import UniformTypeIdentifiers
import XCTest
import zlib

final class CursorPackExternalImporterTests: XCTestCase {
    func testBuildPromptIncludesThemeAnimationModeAndLocales() {
        let ruPrompt = CursorPackExternalImporter.buildPrompt(
            theme: "пушистая кроличья лапка",
            animated: true,
            language: .ru
        )
        XCTAssertTrue(ruPrompt.contains("пушистая кроличья лапка"))
        XCTAssertTrue(ruPrompt.contains("arrow.png"))
        XCTAssertTrue(ruPrompt.contains("pointingHand.png"))
        XCTAssertTrue(ruPrompt.contains("iBeam.png"))
        XCTAssertTrue(ruPrompt.contains("wait.png"))
        XCTAssertTrue(ruPrompt.contains("manifest.json"))
        XCTAssertTrue(ruPrompt.contains("softBreathe"))
        XCTAssertTrue(ruPrompt.contains("4 пальцами"))
        XCTAssertTrue(ruPrompt.contains("2×2"))
        XCTAssertTrue(ruPrompt.contains("равномерным мягким фронтальным"))
        XCTAssertTrue(ruPrompt.contains("не крутились вместе с диском"))

        let ruStaticEmpty = CursorPackExternalImporter.buildPrompt(theme: "   ", animated: false, language: .ru)
        XCTAssertTrue(ruStaticEmpty.contains("[ОПИШИТЕ ТЕМУ"))
        XCTAssertTrue(ruStaticEmpty.contains("\"animation\": \"none\""))

        let enPrompt = CursorPackExternalImporter.buildPrompt(
            theme: "fluffy rabbit paw",
            animated: true,
            language: .en
        )
        XCTAssertTrue(enPrompt.contains("fluffy rabbit paw"))
        XCTAssertTrue(enPrompt.contains("4-toe paw"))
        XCTAssertTrue(enPrompt.contains("manifest.json"))
        XCTAssertTrue(enPrompt.contains("radially symmetric lighting"))
        XCTAssertTrue(enPrompt.contains("never spins with the disc"))
        XCTAssertNotEqual(ruPrompt, enPrompt)
    }

    func testImportsDeflateZipWithManifestWrappedFolderAndHotSpotMapping() throws {
        // Place the arrow tip inside padded region (x=120, y=100 on 512x512) so crop+scale shifts it significantly.
        let arrowPNG = try makeSingleGlyphPNG(size: 512) { ctx in
            ctx.setFillColor(CGColor(srgbRed: 0.96, green: 0.92, blue: 0.88, alpha: 1))
            ctx.move(to: CGPoint(x: 120, y: 100))
            ctx.addLine(to: CGPoint(x: 340, y: 210))
            ctx.addLine(to: CGPoint(x: 245, y: 245))
            ctx.addLine(to: CGPoint(x: 210, y: 340))
            ctx.closePath()
            ctx.fillPath()
        }
        let handPNG = try makeSingleGlyphPNG(size: 256) { ctx in
            ctx.setFillColor(CGColor(srgbRed: 0.96, green: 0.82, blue: 0.86, alpha: 1))
            ctx.fill(CGRect(x: 112, y: 36, width: 32, height: 110))
            ctx.fillEllipse(in: CGRect(x: 78, y: 112, width: 100, height: 96))
        }
        let iBeamPNG = try makeSingleGlyphPNG(size: 256) { ctx in
            ctx.setFillColor(CGColor(srgbRed: 0.35, green: 0.28, blue: 0.25, alpha: 1))
            ctx.fill(CGRect(x: 123, y: 30, width: 10, height: 196))
            ctx.fill(CGRect(x: 96, y: 30, width: 64, height: 12))
            ctx.fill(CGRect(x: 96, y: 214, width: 64, height: 12))
        }
        let waitPNG = try makeSingleGlyphPNG(size: 256) { ctx in
            ctx.setStrokeColor(CGColor(srgbRed: 0.95, green: 0.65, blue: 0.72, alpha: 1))
            ctx.setLineWidth(24)
            ctx.strokeEllipse(in: CGRect(x: 68, y: 68, width: 120, height: 120))
        }

        // Include UTF-8 BOM, normalized array hotspot for arrow, pixel dict hotspot for pointingHand, partial palette.
        let manifestString = """
        {
          "name": "Кроличья лапка",
          "summary": "Мягкая пушистая лапка",
          "animation": "soft_breathe",
          "hotSpots": {
            "arrow": [\(120.0 / 512.0), \(100.0 / 512.0)],
            "pointing_hand": {"x": 128, "y": 42}
          },
          "sizes": {
            "arrow": 26
          },
          "palette": {
            "accent": "#FF88AA"
          }
        }
        """
        let manifestBOM = Data([0xEF, 0xBB, 0xBF]) + Data(manifestString.utf8)

        let zipData = makeZip(entries: [
            .init(name: "__MACOSX/._arrow.png", data: Data([0, 1, 2]), compress: false),
            .init(name: "rabbit-paw/.DS_Store", data: Data([0, 1]), compress: false),
            .init(name: "rabbit-paw/manifest.json", data: manifestBOM, compress: true),
            .init(name: "rabbit-paw/arrow.png", data: arrowPNG, compress: true),
            .init(name: "rabbit-paw/pointingHand.png", data: handPNG, compress: true),
            .init(name: "rabbit-paw/iBeam.png", data: iBeamPNG, compress: true),
            .init(name: "rabbit-paw/wait.png", data: waitPNG, compress: true),
            .init(name: "rabbit-paw/README.txt", data: Data("ignored".utf8), compress: true),
        ])

        // Verify non-zero-based Data slice also imports cleanly.
        let padded = Data([0xAA, 0xBB]) + zipData
        let pack = try CursorPackExternalImporter.importZipData(padded.dropFirst(2))

        XCTAssertTrue(pack.id.hasPrefix("custom."))
        XCTAssertEqual(pack.schemaVersion, CursorPack.rasterSchemaVersion)
        XCTAssertEqual(pack.name, "Кроличья лапка")
        XCTAssertEqual(pack.summary, "Мягкая пушистая лапка")
        XCTAssertEqual(pack.animated, true)
        XCTAssertEqual(pack.frameCount, 24)
        XCTAssertEqual(pack.fps, 24)
        XCTAssertEqual(pack.glyphs.count, CursorPackRole.allCases.count)
        XCTAssertEqual(pack.palette.accent, "#FF88AA")
        XCTAssertFalse(pack.sampledInkColors?.isEmpty ?? true)

        let arrow = try XCTUnwrap(pack.glyph(for: .arrow))
        XCTAssertEqual(arrow.width, 26, accuracy: 1e-6)
        XCTAssertEqual(arrow.raster?.animationPreset, .softBreathe)
        // After trimming to 221x241 and fitting into 208x208 centered in 256x256,
        // tip (0, 0) maps to ~(32.7, 24) / 256 * 26 ≈ (3.3, 2.4).
        XCTAssertEqual(arrow.hotSpotX, (32.7 / 256.0) * 26.0, accuracy: 0.75)
        XCTAssertEqual(arrow.hotSpotY, (24.0 / 256.0) * 26.0, accuracy: 0.75)

        let hand = try XCTUnwrap(pack.glyph(for: .pointingHand))
        XCTAssertEqual(hand.raster?.animationPreset, .softBreathe)
        XCTAssertEqual(hand.hotSpotX, 12.0, accuracy: 1.0)
        XCTAssertLessThan(hand.hotSpotY, 5.0)

        XCTAssertEqual(pack.glyph(for: .iBeam)?.raster?.animationPreset, .calmGlow)
        XCTAssertEqual(pack.glyph(for: .wait)?.raster?.animationPreset, .spinAndPulse)
    }

    func testImportsStoreZipWithAliasesAuxiliaryRoleNoManifestAndStaticDefault() throws {
        let simple = try makeBasicGlyphs()
        let openHandPNG = try makeSingleGlyphPNG(size: 128) { ctx in
            ctx.setFillColor(CGColor(srgbRed: 0.2, green: 0.6, blue: 0.9, alpha: 1))
            ctx.fillEllipse(in: CGRect(x: 24, y: 24, width: 80, height: 80))
        }

        let zipData = makeZip(entries: [
            .init(name: "cursors/cursor_demo_arrow.png", data: simple.arrow, compress: false),
            .init(name: "cursors/cursor_demo_pointing_hand.png", data: simple.hand, compress: false),
            .init(name: "cursors/cursor_demo_i_beam.png", data: simple.iBeam, compress: false),
            .init(name: "cursors/cursor_demo_wait.png", data: simple.wait, compress: false),
            .init(name: "cursors/open_hand.png", data: openHandPNG, compress: false),
        ])

        let pack = try CursorPackExternalImporter.importZipData(
            zipData,
            fallbackName: "My Custom Pack",
            defaultAnimated: false
        )
        XCTAssertEqual(pack.name, "My Custom Pack")
        XCTAssertEqual(pack.animated, false)
        XCTAssertEqual(pack.frameCount, 1)
        XCTAssertEqual(pack.glyphs.filter { $0.raster != nil }.count, 5)
        XCTAssertNotNil(pack.glyph(for: .openHand)?.raster)
        XCTAssertTrue(pack.glyphs.compactMap(\.raster).allSatisfy { $0.animationPreset == .none })
    }

    func testImports2x2SpriteSheetInsideZipDirectlyAndFromUnzippedDirectory() throws {
        let sheetPNG = try makeClean2x2SheetPNG()
        let sheetZip = makeZip(entries: [
            .init(name: "sheet.png", data: sheetPNG, compress: true),
            .init(name: "manifest.json", data: Data(#"{"name":"Sheet Pack","animation":"glassCaustic"}"#.utf8), compress: true),
        ])
        let fromZip = try CursorPackExternalImporter.importZipData(sheetZip)
        XCTAssertEqual(fromZip.name, "Sheet Pack")
        XCTAssertEqual(fromZip.glyph(for: .arrow)?.raster?.animationPreset, .glassCaustic)

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("mb-import-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let sheetURL = tempDir.appendingPathComponent("fluffy_paw.png")
        try sheetPNG.write(to: sheetURL)
        let fromPNG = try CursorPackExternalImporter.importPack(from: sheetURL)
        XCTAssertEqual(fromPNG.name, "fluffy paw")
        XCTAssertTrue(fromPNG.containsRasterGlyphs)

        let folderURL = tempDir.appendingPathComponent("safari_unzipped_pack", isDirectory: true)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        let simple = try makeBasicGlyphs()
        try simple.arrow.write(to: folderURL.appendingPathComponent("arrow.png"))
        try simple.hand.write(to: folderURL.appendingPathComponent("pointingHand.png"))
        try simple.iBeam.write(to: folderURL.appendingPathComponent("iBeam.png"))
        try simple.wait.write(to: folderURL.appendingPathComponent("wait.png"))
        let fromFolder = try CursorPackExternalImporter.importPack(from: folderURL)
        XCTAssertEqual(fromFolder.name, "safari unzipped pack")
        XCTAssertEqual(fromFolder.glyphs.filter { $0.raster != nil }.count, 4)

        let badExtURL = tempDir.appendingPathComponent("notes.txt")
        try Data("hello".utf8).write(to: badExtURL)
        XCTAssertThrowsError(try CursorPackExternalImporter.importPack(from: badExtURL)) { error in
            XCTAssertEqual(error as? CursorPackImportError, .unsupportedFormat)
        }
    }

    func testRejectsMissingRolesInvalidManifestAndUnsafeOrCorruptArchives() throws {
        let simple = try makeBasicGlyphs()

        let missingZip = makeZip(entries: [
            .init(name: "arrow.png", data: simple.arrow, compress: false),
            .init(name: "pointingHand.png", data: simple.hand, compress: false),
            .init(name: "wait.png", data: simple.wait, compress: false),
        ])
        XCTAssertThrowsError(try CursorPackExternalImporter.importZipData(missingZip)) { error in
            XCTAssertEqual(error as? CursorPackImportError, .missingRequiredRoles([.iBeam]))
        }

        let badManifestZip = makeZip(entries: [
            .init(name: "manifest.json", data: Data("{not json".utf8), compress: false),
            .init(name: "arrow.png", data: simple.arrow, compress: false),
        ])
        XCTAssertThrowsError(try CursorPackExternalImporter.importZipData(badManifestZip)) { error in
            XCTAssertEqual(error as? CursorPackImportError, .invalidManifest)
        }

        XCTAssertThrowsError(try CursorPackExternalImporter.importZipData(Data("not a zip".utf8))) { error in
            XCTAssertEqual(error as? CursorPackImportError, .invalidArchive)
        }

        let traversalZip = makeZip(entries: [
            .init(name: "../evil.png", data: simple.arrow, compress: false),
        ])
        XCTAssertThrowsError(try CursorPackExternalImporter.importZipData(traversalZip)) { error in
            XCTAssertEqual(error as? CursorPackImportError, .unsafeArchiveEntry)
        }

        let absoluteZip = makeZip(entries: [
            .init(name: "/tmp/evil.png", data: simple.arrow, compress: false),
        ])
        XCTAssertThrowsError(try CursorPackExternalImporter.importZipData(absoluteZip)) { error in
            XCTAssertEqual(error as? CursorPackImportError, .unsafeArchiveEntry)
        }

        let symlinkZip = makeZip(entries: [
            .init(name: "arrow.png", data: Data("/etc/passwd".utf8), compress: false, unixMode: 0o120777),
        ])
        XCTAssertThrowsError(try CursorPackExternalImporter.importZipData(symlinkZip)) { error in
            XCTAssertEqual(error as? CursorPackImportError, .unsafeArchiveEntry)
        }

        let encryptedZip = makeZip(entries: [
            .init(name: "arrow.png", data: simple.arrow, compress: false, flags: 0x0001),
        ])
        XCTAssertThrowsError(try CursorPackExternalImporter.importZipData(encryptedZip)) { error in
            XCTAssertEqual(error as? CursorPackImportError, .unsupportedArchiveFeature)
        }

        let badMethodZip = makeZip(entries: [
            .init(name: "arrow.png", data: simple.arrow, compress: false, overrideMethod: 99),
        ])
        XCTAssertThrowsError(try CursorPackExternalImporter.importZipData(badMethodZip)) { error in
            XCTAssertEqual(error as? CursorPackImportError, .unsupportedArchiveFeature)
        }

        let badCRCZip = makeZip(entries: [
            .init(name: "arrow.png", data: simple.arrow, compress: false, overrideCRC: 0xDEADBEEF),
        ])
        XCTAssertThrowsError(try CursorPackExternalImporter.importZipData(badCRCZip)) { error in
            XCTAssertEqual(error as? CursorPackImportError, .invalidArchive)
        }

        let zipBombHeader = makeZip(entries: [
            .init(name: "arrow.png", data: simple.arrow, compress: true, overrideUncompressedSize: UInt32(25 * 1024 * 1024)),
        ])
        XCTAssertThrowsError(try CursorPackExternalImporter.importZipData(zipBombHeader)) { error in
            XCTAssertEqual(error as? CursorPackImportError, .unsafeArchiveEntry)
        }
    }

    // MARK: - Synthetic Image & ZIP Builders

    private func makeBasicGlyphs() throws -> (arrow: Data, hand: Data, iBeam: Data, wait: Data) {
        let arrow = try makeSingleGlyphPNG(size: 128) { ctx in
            ctx.setFillColor(CGColor(srgbRed: 0.9, green: 0.5, blue: 0.6, alpha: 1))
            ctx.move(to: CGPoint(x: 18, y: 18))
            ctx.addLine(to: CGPoint(x: 102, y: 60))
            ctx.addLine(to: CGPoint(x: 60, y: 102))
            ctx.closePath()
            ctx.fillPath()
        }
        let hand = try makeSingleGlyphPNG(size: 128) { ctx in
            ctx.setFillColor(CGColor(srgbRed: 0.9, green: 0.5, blue: 0.6, alpha: 1))
            ctx.fill(CGRect(x: 54, y: 16, width: 20, height: 60))
            ctx.fillEllipse(in: CGRect(x: 36, y: 56, width: 56, height: 52))
        }
        let iBeam = try makeSingleGlyphPNG(size: 128) { ctx in
            ctx.setFillColor(CGColor(srgbRed: 0.3, green: 0.3, blue: 0.35, alpha: 1))
            ctx.fill(CGRect(x: 61, y: 16, width: 6, height: 96))
            ctx.fill(CGRect(x: 48, y: 16, width: 32, height: 6))
            ctx.fill(CGRect(x: 48, y: 106, width: 32, height: 6))
        }
        let wait = try makeSingleGlyphPNG(size: 128) { ctx in
            ctx.setStrokeColor(CGColor(srgbRed: 0.4, green: 0.7, blue: 0.95, alpha: 1))
            ctx.setLineWidth(14)
            ctx.strokeEllipse(in: CGRect(x: 30, y: 30, width: 68, height: 68))
        }
        return (arrow, hand, iBeam, wait)
    }

    private func makeSingleGlyphPNG(size: Int, drawTopLeft: (CGContext) -> Void) throws -> Data {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(
            data: nil,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: size * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            throw NSError(domain: "CursorPackExternalImporterTests", code: 1)
        }
        ctx.translateBy(x: 0, y: CGFloat(size))
        ctx.scaleBy(x: 1, y: -1)
        drawTopLeft(ctx)
        guard let image = ctx.makeImage(),
              let out = CFDataCreateMutable(nil, 0),
              let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)
        else {
            throw NSError(domain: "CursorPackExternalImporterTests", code: 2)
        }
        CGImageDestinationAddImage(dest, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return out as Data
    }

    private func makeClean2x2SheetPNG() throws -> Data {
        try makeSingleGlyphPNG(size: 1024) { ctx in
            // TL: arrow
            ctx.setFillColor(CGColor(srgbRed: 0.4, green: 0.8, blue: 0.95, alpha: 1))
            ctx.move(to: CGPoint(x: 100, y: 100))
            ctx.addLine(to: CGPoint(x: 340, y: 210))
            ctx.addLine(to: CGPoint(x: 210, y: 340))
            ctx.closePath()
            ctx.fillPath()
            // TR: pointingHand
            ctx.setFillColor(CGColor(srgbRed: 0.4, green: 0.8, blue: 0.95, alpha: 1))
            ctx.fill(CGRect(x: 740, y: 110, width: 56, height: 180))
            ctx.fillEllipse(in: CGRect(x: 680, y: 220, width: 176, height: 176))
            // BL: iBeam
            ctx.setFillColor(CGColor(srgbRed: 0.2, green: 0.5, blue: 0.8, alpha: 1))
            ctx.fill(CGRect(x: 244, y: 600, width: 24, height: 320))
            ctx.fill(CGRect(x: 196, y: 600, width: 120, height: 24))
            ctx.fill(CGRect(x: 196, y: 896, width: 120, height: 24))
            // BR: wait
            ctx.setStrokeColor(CGColor(srgbRed: 0.5, green: 0.9, blue: 0.8, alpha: 1))
            ctx.setLineWidth(38)
            ctx.strokeEllipse(in: CGRect(x: 668, y: 668, width: 200, height: 200))
        }
    }

    private struct ZipEntrySpec {
        let name: String
        let data: Data
        let compress: Bool
        var flags: UInt16 = 0x0800
        var unixMode: UInt16 = 0o100644
        var overrideMethod: UInt16? = nil
        var overrideCRC: UInt32? = nil
        var overrideUncompressedSize: UInt32? = nil
    }

    private func makeZip(entries: [ZipEntrySpec]) -> Data {
        var archive = Data()
        var central = Data()

        func appendU16(_ d: inout Data, _ v: UInt16) {
            d.append(UInt8(v & 0xFF))
            d.append(UInt8((v >> 8) & 0xFF))
        }
        func appendU32(_ d: inout Data, _ v: UInt32) {
            d.append(UInt8(v & 0xFF))
            d.append(UInt8((v >> 8) & 0xFF))
            d.append(UInt8((v >> 16) & 0xFF))
            d.append(UInt8((v >> 24) & 0xFF))
        }

        for entry in entries {
            let nameBytes = Data(entry.name.utf8)
            let crc = entry.overrideCRC ?? entry.data.withUnsafeBytes { raw -> UInt32 in
                guard let base = raw.bindMemory(to: Bytef.self).baseAddress else { return 0 }
                return UInt32(zlib.crc32(0, base, uInt(entry.data.count)))
            }
            let payload = entry.compress ? rawDeflate(entry.data) : entry.data
            let method = entry.overrideMethod ?? (entry.compress ? 8 : 0)
            let uncompressedSize = entry.overrideUncompressedSize ?? UInt32(entry.data.count)
            let localOffset = UInt32(archive.count)

            // Local file header
            appendU32(&archive, 0x04034b50)
            appendU16(&archive, 20)
            appendU16(&archive, entry.flags)
            appendU16(&archive, method)
            appendU16(&archive, 0)
            appendU16(&archive, 0)
            appendU32(&archive, crc)
            appendU32(&archive, UInt32(payload.count))
            appendU32(&archive, uncompressedSize)
            appendU16(&archive, UInt16(nameBytes.count))
            appendU16(&archive, 0)
            archive.append(nameBytes)
            archive.append(payload)

            // Central directory header
            appendU32(&central, 0x02014b50)
            appendU16(&central, (3 << 8) | 20) // Unix host OS
            appendU16(&central, 20)
            appendU16(&central, entry.flags)
            appendU16(&central, method)
            appendU16(&central, 0)
            appendU16(&central, 0)
            appendU32(&central, crc)
            appendU32(&central, UInt32(payload.count))
            appendU32(&central, uncompressedSize)
            appendU16(&central, UInt16(nameBytes.count))
            appendU16(&central, 0)
            appendU16(&central, 0)
            appendU16(&central, 0)
            appendU16(&central, 0)
            appendU32(&central, UInt32(entry.unixMode) << 16)
            appendU32(&central, localOffset)
            central.append(nameBytes)
        }

        let cdOffset = UInt32(archive.count)
        archive.append(central)

        // End of central directory
        appendU32(&archive, 0x06054b50)
        appendU16(&archive, 0)
        appendU16(&archive, 0)
        appendU16(&archive, UInt16(entries.count))
        appendU16(&archive, UInt16(entries.count))
        appendU32(&archive, UInt32(central.count))
        appendU32(&archive, cdOffset)
        appendU16(&archive, 0)
        return archive
    }

    private func rawDeflate(_ input: Data) -> Data {
        var stream = z_stream()
        let rc = deflateInit2_(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, -MAX_WBITS, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        XCTAssertEqual(rc, Z_OK)
        defer { deflateEnd(&stream) }

        let capacity = max(64, Int(deflateBound(&stream, uLong(input.count))) + 16)
        var out = Data(count: capacity)
        var status: Int32 = Z_OK
        input.withUnsafeBytes { srcRaw in
            out.withUnsafeMutableBytes { dstRaw in
                stream.next_in = UnsafeMutablePointer(mutating: srcRaw.bindMemory(to: Bytef.self).baseAddress)
                stream.avail_in = uInt(input.count)
                stream.next_out = dstRaw.bindMemory(to: Bytef.self).baseAddress
                stream.avail_out = uInt(capacity)
                status = deflate(&stream, Z_FINISH)
            }
        }
        XCTAssertEqual(status, Z_STREAM_END)
        out.count = Int(stream.total_out)
        return out
    }
}

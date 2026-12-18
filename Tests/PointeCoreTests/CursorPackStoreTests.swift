import Foundation
import PointeCore
import XCTest

final class CursorPackStoreTests: XCTestCase {
    private var tempDirectory: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CursorPackStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDirectory, FileManager.default.fileExists(atPath: tempDirectory.path) {
            try? FileManager.default.removeItem(at: tempDirectory)
        }
        tempDirectory = nil
        try super.tearDownWithError()
    }

    func testSaveLoadUpdateAndDeleteRoundTrip() throws {
        let store = CursorPackStore(directory: tempDirectory)
        XCTAssertEqual(store.loadAll(), [])

        let olderDate = Date(timeIntervalSince1970: 1_700_000_000)
        let newerDate = Date(timeIntervalSince1970: 1_700_001_000)

        let olderInput = makeCustomPack(
            id: "custom.older_pack",
            name: "Старый неон",
            createdAt: olderDate
        )
        let newerInput = makeCustomPack(
            id: "custom.newer_pack",
            name: "Новый кристалл",
            createdAt: newerDate
        )

        let savedOlder = try store.save(olderInput)
        let savedNewer = try store.save(newerInput)

        XCTAssertEqual(savedOlder.glyphs.count, CursorPackRole.allCases.count)
        XCTAssertEqual(savedNewer.glyphs.count, CursorPackRole.allCases.count)

        let loadedInitial = store.loadAll()
        XCTAssertEqual(loadedInitial.map(\.id), ["custom.newer_pack", "custom.older_pack"])
        XCTAssertEqual(store.pack(id: "custom.older_pack"), savedOlder)
        XCTAssertEqual(store.pack(id: "custom.newer_pack"), savedNewer)
        XCTAssertNil(store.pack(id: "custom.missing_pack"))

        let updatedDate = Date(timeIntervalSince1970: 1_700_002_000)
        let updatedInput = makeCustomPack(
            id: "custom.older_pack",
            name: "Обновлённый неон",
            createdAt: updatedDate
        )
        let savedUpdated = try store.save(updatedInput)
        XCTAssertEqual(savedUpdated.name, "Обновлённый неон")

        let loadedAfterUpdate = store.loadAll()
        XCTAssertEqual(loadedAfterUpdate.count, 2)
        XCTAssertEqual(loadedAfterUpdate.map(\.id), ["custom.older_pack", "custom.newer_pack"])
        XCTAssertEqual(store.pack(id: "custom.older_pack")?.name, "Обновлённый неон")

        try store.delete(id: "custom.newer_pack")
        let loadedAfterDelete = store.loadAll()
        XCTAssertEqual(loadedAfterDelete.map(\.id), ["custom.older_pack"])
        XCTAssertNil(store.pack(id: "custom.newer_pack"))

        // Deleting an absent valid ID should remain a safe no-op.
        XCTAssertNoThrow(try store.delete(id: "custom.newer_pack"))
    }

    func testCorruptJSONFilesDoNotBreakValidPackLoading() throws {
        let store = CursorPackStore(directory: tempDirectory)
        let valid = try store.save(
            makeCustomPack(
                id: "custom.valid_pack",
                name: "Исправный пак",
                createdAt: Date(timeIntervalSince1970: 1_700_000_500)
            )
        )

        let invalidUTF8URL = tempDirectory.appendingPathComponent("custom.corrupt_utf8.json")
        try Data([0xFF, 0xFE, 0x00, 0x80, 0xC3, 0x28]).write(to: invalidUTF8URL)

        let brokenJSONURL = tempDirectory.appendingPathComponent("custom.broken_json.json")
        try Data("{not valid json".utf8).write(to: brokenJSONURL)

        let invalidPackURL = tempDirectory.appendingPathComponent("custom.invalid_pack.json")
        var mismatched = valid
        mismatched.id = "builtin.amanita"
        try JSONEncoder().encode(mismatched).write(to: invalidPackURL)

        let dotBackupDir = tempDirectory.appendingPathComponent(".system-backup", isDirectory: true)
        try FileManager.default.createDirectory(at: dotBackupDir, withIntermediateDirectories: true)
        let dotBackupFile = dotBackupDir.appendingPathComponent("backup.plist")
        try Data("keep-me".utf8).write(to: dotBackupFile)

        let dotHiddenJSON = tempDirectory.appendingPathComponent(".hidden_pack.json")
        try JSONEncoder().encode(valid).write(to: dotHiddenJSON)

        let loaded = store.loadAll()
        XCTAssertEqual(loaded, [valid])
        XCTAssertNil(store.pack(id: "custom.corrupt_utf8"))
        XCTAssertNil(store.pack(id: "custom.broken_json"))
        XCTAssertNil(store.pack(id: "custom.invalid_pack"))

        XCTAssertTrue(FileManager.default.fileExists(atPath: invalidUTF8URL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: brokenJSONURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: invalidPackURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dotBackupFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dotHiddenJSON.path))
    }

    func testRejectsPathTraversalAndBuiltinIDsAndEnforces40PackCap() throws {
        let store = CursorPackStore(directory: tempDirectory)

        let rejectedIDs = [
            "builtin.amanita",
            "../escape",
            "custom.../escape",
            "custom.foo/bar",
            "custom.foo.bar",
            "custom.abc",
            "custom." + String(repeating: "a", count: 65),
        ]

        for badID in rejectedIDs {
            let candidate = makeCustomPack(
                id: badID,
                name: "Недопустимый ID",
                createdAt: Date(timeIntervalSince1970: 1_700_000_000)
            )
            XCTAssertThrowsError(try store.save(candidate), "Expected invalidPackID for \(badID)") { error in
                XCTAssertEqual(error as? CursorPackStoreError, .invalidPackID)
            }
            XCTAssertThrowsError(try store.delete(id: badID), "Expected invalidPackID on delete for \(badID)") { error in
                XCTAssertEqual(error as? CursorPackStoreError, .invalidPackID)
            }
            XCTAssertNil(store.pack(id: badID))
        }

        XCTAssertEqual(CursorPackStore.maxCustomPacks, 40)

        for index in 1...CursorPackStore.maxCustomPacks {
            let id = String(format: "custom.pack_%02d", index)
            let pack = makeCustomPack(
                id: id,
                name: "Пак \(index)",
                createdAt: Date(timeIntervalSince1970: 1_700_000_000 + Double(index))
            )
            _ = try store.save(pack)
        }

        XCTAssertEqual(store.loadAll().count, 40)

        // Updating an existing ID at the 40-pack cap must succeed without increasing the count.
        let updatedExisting = try store.save(
            makeCustomPack(
                id: "custom.pack_01",
                name: "Обновлённый пак 1",
                createdAt: Date(timeIntervalSince1970: 1_700_009_999)
            )
        )
        XCTAssertEqual(updatedExisting.name, "Обновлённый пак 1")
        XCTAssertEqual(store.loadAll().count, 40)

        let fortyFirst = makeCustomPack(
            id: "custom.pack_41",
            name: "Лишний пак",
            createdAt: Date(timeIntervalSince1970: 1_700_010_000)
        )
        XCTAssertThrowsError(try store.save(fortyFirst)) { error in
            XCTAssertEqual(error as? CursorPackStoreError, .capacityExceeded(40))
        }

        XCTAssertEqual(store.loadAll().count, 40)
        XCTAssertNil(store.pack(id: "custom.pack_41"))
    }

    func testSaveLoadAndDeleteRasterPackAtomically() throws {
        let store = CursorPackStore(directory: tempDirectory)
        let template = BuiltinCursorPacks.all[0]

        let rasterGlyphs: [CursorGlyphRecipe] = CursorPackRole.requiredRoles.enumerated().map { idx, role in
            var pngBytes: [UInt8] = [
                137, 80, 78, 71, 13, 10, 26, 10,
                0, 0, 0, 13,
                73, 72, 68, 82,
                0, 0, 1, 0, // width = 256
                0, 0, 1, 0, // height = 256
                8, 6, 0, 0, 0,
                0, 0, 0, UInt8(idx + 1),
            ]
            pngBytes.append(contentsOf: repeatElement(UInt8(idx + 0x10), count: 16))
            return CursorGlyphRecipe(
                role: role,
                width: 32,
                height: 32,
                hotSpotX: 4,
                hotSpotY: 3,
                contrastRim: false,
                layers: [],
                raster: CursorRasterGlyph(
                    pngData: Data(pngBytes),
                    animationPreset: role == .wait ? .spinAndPulse : .sheenAndSway,
                    sparkMotes: true
                )
            )
        }

        let inkColors = ["#1A2B3C", "#F0A040", "#30D5C8"]
        let rasterPack = CursorPack(
            schemaVersion: CursorPack.rasterSchemaVersion,
            id: "custom.raster_amber",
            name: "Янтарный растр",
            summary: "Тестовый растровый курсор-пак",
            source: .generated(prompt: "amber cursor", createdAt: Date(timeIntervalSince1970: 1_700_005_000)),
            palette: template.palette,
            animated: true,
            frameCount: 16,
            fps: 16,
            glyphs: rasterGlyphs,
            sampledInkColors: inkColors
        )

        let saved = try store.save(rasterPack)
        XCTAssertEqual(saved.schemaVersion, CursorPack.rasterSchemaVersion)
        XCTAssertTrue(saved.containsRasterGlyphs)
        XCTAssertEqual(saved.sampledInkColors, inkColors)

        let loadedAll = store.loadAll()
        XCTAssertEqual(loadedAll.count, 1)
        let loadedFromAll = try XCTUnwrap(loadedAll.first)
        let loadedByID = try XCTUnwrap(store.pack(id: rasterPack.id))
        XCTAssertEqual(loadedFromAll, saved)
        XCTAssertEqual(loadedByID, saved)
        XCTAssertEqual(loadedByID.sampledInkColors, inkColors)

        for role in CursorPackRole.requiredRoles {
            let expectedPNG = rasterGlyphs.first { $0.role == role }?.raster?.pngData
            XCTAssertEqual(loadedFromAll.glyph(for: role)?.raster?.pngData, expectedPNG)
            XCTAssertEqual(loadedByID.glyph(for: role)?.raster?.pngData, expectedPNG)
        }

        try store.delete(id: rasterPack.id)
        XCTAssertEqual(store.loadAll(), [])
        XCTAssertNil(store.pack(id: rasterPack.id))
        let remainingFiles = try FileManager.default.contentsOfDirectory(atPath: tempDirectory.path)
        XCTAssertTrue(remainingFiles.isEmpty, "Expected zero files left after delete, found: \(remainingFiles)")
    }

    private func makeCustomPack(id: String, name: String, createdAt: Date) -> CursorPack {
        let template = BuiltinCursorPacks.all[0]
        let requiredGlyphs = template.glyphs.filter { CursorPackRole.requiredRoles.contains($0.role) }
        return CursorPack(
            schemaVersion: CursorPack.currentSchemaVersion,
            id: id,
            name: name,
            summary: "Тестовый пользовательский курсор-пак",
            source: .generated(prompt: "тестовый промпт", createdAt: createdAt),
            palette: template.palette,
            animated: template.animated,
            frameCount: template.frameCount,
            fps: template.fps,
            glyphs: requiredGlyphs
        )
    }
}

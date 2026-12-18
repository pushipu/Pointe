import Foundation
import PointeCore
import XCTest

final class BuiltinCursorPacksTests: XCTestCase {
    private static let expectedWinterIDs = [
        "builtin.frost_crystal",
        "builtin.winter_pine",
        "builtin.peppermint_swirl",
        "builtin.midnight_sparkler",
    ]

    private static let expectedIDs = expectedWinterIDs + [
        "builtin.amanita",
        "builtin.cyberpunk_rgb",
        "builtin.liquid_glass",
        "builtin.aurora_prism",
        "builtin.pixel_blade",
        "builtin.starlight_comet",
        "builtin.cat_paw",
        "builtin.neon_origami",
        "builtin.sakura",
        "builtin.swiss_mono",
    ]

    private static let expectedNames = [
        "Frost Crystal",
        "Winter Pine",
        "Peppermint Swirl",
        "Midnight Sparkler",
        "Magic Amanita",
        "Cyberpunk RGB",
        "Liquid Glass",
        "Aurora Prism",
        "Pixel Blade",
        "Starlight Comet",
        "Cat Paw",
        "Neon Origami",
        "Sakura Petal",
        "Swiss Mono",
    ]

    func testAllFourteenBuiltinPacksExistWithUniqueIDsAndExpectedOrder() {
        let packs = BuiltinCursorPacks.all

        XCTAssertEqual(packs.count, 14)
        XCTAssertEqual(packs.map(\.id), Self.expectedIDs)
        XCTAssertEqual(Set(packs.map(\.id)).count, 14)
        XCTAssertEqual(packs.map(\.name), Self.expectedNames)
        XCTAssertEqual(BuiltinCursorPacks.winterDrop.map(\.id), Self.expectedWinterIDs)

        for pack in packs {
            XCTAssertFalse(pack.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            XCTAssertFalse(pack.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            XCTAssertNotNil(BuiltinCursorPacks.collection(for: pack.id))
            XCTAssertEqual(
                BuiltinCursorPacks.isWinterDrop(id: pack.id),
                Self.expectedWinterIDs.contains(pack.id)
            )
        }
    }

    func testEveryBuiltinPackPassesStrictValidationWithAllNineRoles() throws {
        let allRoles = Set(CursorPackRole.allCases)
        let requiredRoles = Set(CursorPackRole.requiredRoles)

        for pack in BuiltinCursorPacks.all {
            let normalized = try CursorPackValidator.validateAndNormalize(pack)
            XCTAssertEqual(normalized, pack, "Built-in pack \(pack.id) must already be normalized")
            XCTAssertEqual(pack.source, .builtin)
            XCTAssertEqual(pack.schemaVersion, CursorPack.rasterSchemaVersion)
            XCTAssertTrue(pack.containsRasterGlyphs, "Expected \(pack.id) to contain bundled raster sprites")
            XCTAssertEqual(pack.glyphs.count, CursorPackRole.allCases.count)
            XCTAssertEqual(Set(pack.glyphs.map(\.role)), allRoles)
            XCTAssertTrue((1...24).contains(pack.frameCount), "Frame count out of bounds for \(pack.id)")
            let sampledInk = try XCTUnwrap(pack.sampledInkColors, "Expected sampledInkColors on \(pack.id)")
            XCTAssertTrue((3...8).contains(sampledInk.count), "Unexpected sampledInkColors count in \(pack.id)")

            if pack.id == "builtin.swiss_mono" {
                XCTAssertFalse(pack.animated)
                XCTAssertEqual(pack.frameCount, 1)
                XCTAssertEqual(pack.frameDuration, 0)
                XCTAssertTrue(pack.glyphs.flatMap(\.layers).allSatisfy { $0.animations.isEmpty })
                XCTAssertTrue(
                    pack.glyphs.compactMap(\.raster).allSatisfy { $0.animationPreset == .none && !$0.sparkMotes },
                    "Static pack \(pack.id) must not enable raster animations or spark motes"
                )
            } else {
                XCTAssertTrue(pack.animated, "Expected \(pack.id) to be animated")
                XCTAssertEqual(pack.frameCount, 24, "Expected \(pack.id) to use the full 24-frame WindowServer loop")
                XCTAssertEqual(pack.fps, 24, "Expected \(pack.id) to run at 24 fps")
                XCTAssertGreaterThan(pack.frameDuration, 0)
                XCTAssertTrue(
                    pack.glyphs.compactMap(\.raster).contains { $0.animationPreset != .none },
                    "Animated pack \(pack.id) must contain raster living-optics animations"
                )
            }

            for role in CursorPackRole.allCases {
                let glyph = try XCTUnwrap(pack.glyph(for: role), "Missing role \(role) in \(pack.id)")
                XCTAssertTrue(glyph.contrastRim, "Expected contrastRim enabled on \(pack.id).\(role)")
                if requiredRoles.contains(role) {
                    let raster = try XCTUnwrap(glyph.raster, "Expected bundled raster PNG for core role \(pack.id).\(role)")
                    XCTAssertFalse(raster.pngData.isEmpty, "Empty raster PNG for \(pack.id).\(role)")
                } else {
                    XCTAssertFalse(glyph.layers.isEmpty, "Expected synthesized vector layers for auxiliary role \(pack.id).\(role)")
                }
            }

            let arrow = try XCTUnwrap(pack.glyph(for: .arrow))
            XCTAssertLessThanOrEqual(arrow.hotSpotX, arrow.width * 0.45, "Arrow hotSpotX too far right in \(pack.id)")
            XCTAssertLessThanOrEqual(arrow.hotSpotY, arrow.height * 0.45, "Arrow hotSpotY too far down in \(pack.id)")
            let arrowRaster = try XCTUnwrap(arrow.raster, "Expected raster arrow in \(pack.id)")
            if pack.animated {
                XCTAssertNotEqual(arrowRaster.animationPreset, .none, "Animated arrow must use a non-static preset in \(pack.id)")
            } else {
                XCTAssertEqual(arrowRaster.animationPreset, .none)
            }

            let encoded = try JSONEncoder().encode(pack)
            let decoded = try JSONDecoder().decode(CursorPack.self, from: encoded)
            XCTAssertEqual(decoded, pack)
        }

        let animatedArrowPresets = BuiltinCursorPacks.all
            .filter(\.animated)
            .compactMap { $0.glyph(for: .arrow)?.raster?.animationPreset }
        XCTAssertEqual(animatedArrowPresets.count, 13)
        XCTAssertGreaterThanOrEqual(Set(animatedArrowPresets).count, 9)
        XCTAssertFalse(animatedArrowPresets.contains(.sheenAndSway))
    }

    func testPackLookupReturnsMatchOrNil() {
        XCTAssertEqual(BuiltinCursorPacks.pack(id: "builtin.frost_crystal")?.name, "Frost Crystal")
        XCTAssertEqual(BuiltinCursorPacks.pack(id: "builtin.amanita")?.name, "Magic Amanita")
        XCTAssertNil(BuiltinCursorPacks.pack(id: "unknown"))
        XCTAssertNil(BuiltinCursorPacks.pack(id: ""))
        XCTAssertNil(BuiltinCursorPacks.collection(for: "custom.demo"))

        for expectedID in Self.expectedIDs {
            XCTAssertEqual(BuiltinCursorPacks.pack(id: expectedID)?.id, expectedID)
        }
    }

    func testWinterDropPacksIncludeDedicatedOpticalSizeVariants() throws {
        for id in Self.expectedWinterIDs {
            let pack = try XCTUnwrap(BuiltinCursorPacks.pack(id: id))
            for role in CursorPackRole.requiredRoles {
                let glyph = try XCTUnwrap(pack.glyph(for: role))
                let raster = try XCTUnwrap(glyph.raster)
                XCTAssertTrue(raster.hasOpticalVariants, "\(id).\(role) should provide optical size variants")
                XCTAssertNotNil(raster.pngData1x, "\(id).\(role) missing 1x simplified PNG")
                XCTAssertNotNil(raster.pngData4x, "\(id).\(role) missing 4x high-detail PNG")
                XCTAssertNotEqual(raster.pngData(for: .standard), raster.pngData(for: .large))
                XCTAssertNotEqual(raster.pngData(for: .giant), raster.pngData(for: .large))
            }
            let arrow = try XCTUnwrap(pack.glyph(for: .arrow))
            XCTAssertNotNil(arrow.hotSpot1x)
            XCTAssertEqual(arrow.hotSpot(for: .standard), arrow.hotSpot1x)
        }

        XCTAssertEqual(CursorSizeTier.standard.scaleMultiplier, 1.0)
        XCTAssertEqual(CursorSizeTier.large.scaleMultiplier, 2.0)
        XCTAssertEqual(CursorSizeTier.giant.scaleMultiplier, 4.0)
    }
}

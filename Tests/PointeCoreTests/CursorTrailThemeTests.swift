import Foundation
import PointeCore
import XCTest

final class CursorTrailThemeTests: XCTestCase {
    func testDefaultNeonMatchesLegacyVolumetricSpectrum() {
        let theme = CursorTrailTheme.defaultNeon

        XCTAssertEqual(theme.id, "default.neon")
        XCTAssertEqual(theme.mode, .vivid)
        XCTAssertEqual(theme.stops.count, 4)

        assertRGBA(theme.stops[0], red: 0.20, green: 0.88, blue: 1.0, alpha: 1.0)
        assertRGBA(theme.stops[1], red: 0.16, green: 0.42, blue: 1.0, alpha: 1.0)
        assertRGBA(theme.stops[2], red: 0.62, green: 0.38, blue: 1.0, alpha: 1.0)
        assertRGBA(theme.stops[3], red: 0.96, green: 0.42, blue: 0.88, alpha: 1.0)
        assertRGBA(theme.coreTint, red: 0.98, green: 0.995, blue: 1.0, alpha: 1.0)

        assertRGBA(theme.spectralColor(at: 0.0), red: 0.20, green: 0.88, blue: 1.0, alpha: 1.0)
        assertRGBA(theme.spectralColor(at: 1.0), red: 0.96, green: 0.42, blue: 0.88, alpha: 1.0)
        assertRGBA(theme.spectralColor(at: -0.5), red: 0.20, green: 0.88, blue: 1.0, alpha: 1.0)
        assertRGBA(theme.spectralColor(at: 1.5), red: 0.96, green: 0.42, blue: 0.88, alpha: 1.0)

        let mid = theme.spectralColor(at: 0.5)
        XCTAssertTrue((0.0...1.0).contains(mid.red))
        XCTAssertTrue((0.0...1.0).contains(mid.green))
        XCTAssertTrue((0.0...1.0).contains(mid.blue))
        XCTAssertGreaterThan(mid.blue, mid.green)

        let atmo = theme.atmosphereTint(for: theme.stops[0])
        XCTAssertTrue((0.0...1.0).contains(atmo.red))
        XCTAssertTrue((0.0...1.0).contains(atmo.green))
        XCTAssertTrue((0.0...1.0).contains(atmo.blue))
    }

    func testBuiltinPacksClassifyMonoAndFrostedAsAdaptiveAndColorfulAsVivid() throws {
        var themesByID: [String: CursorTrailTheme] = [:]
        for pack in BuiltinCursorPacks.all {
            let theme = CursorTrailTheme.extract(from: pack)
            themesByID[pack.id] = theme
            XCTAssertEqual(theme.id, pack.id)
            XCTAssertTrue((2...5).contains(theme.stops.count), "Expected 2...5 stops for \(pack.id)")
            assertValidThemeColors(theme, context: pack.id)
        }

        let swiss = try XCTUnwrap(themesByID["builtin.swiss_mono"])
        XCTAssertEqual(swiss.mode, .adaptiveContrast)
        XCTAssertGreaterThanOrEqual(swiss.lightOnDark.luminance, 0.85)
        XCTAssertLessThanOrEqual(swiss.darkOnLight.luminance, 0.16)
        let swissAccent = try XCTUnwrap(swiss.accentPop)
        XCTAssertGreaterThan(swissAccent.red, 0.85)
        XCTAssertLessThan(swissAccent.blue, 0.20)

        let glass = try XCTUnwrap(themesByID["builtin.liquid_glass"])
        XCTAssertEqual(glass.mode, .adaptiveContrast)
        XCTAssertGreaterThan(glass.lightOnDark.blue, glass.lightOnDark.red)
        XCTAssertGreaterThan(glass.darkOnLight.blue, glass.darkOnLight.red)
        XCTAssertGreaterThanOrEqual(glass.lightOnDark.luminance, 0.82)
        XCTAssertLessThanOrEqual(glass.darkOnLight.luminance, 0.24)

        let vividIDs = [
            "builtin.amanita",
            "builtin.cyberpunk_rgb",
            "builtin.aurora_prism",
            "builtin.pixel_blade",
            "builtin.starlight_comet",
            "builtin.cat_paw",
            "builtin.neon_origami",
            "builtin.sakura",
        ]
        for id in vividIDs {
            let theme = try XCTUnwrap(themesByID[id])
            XCTAssertEqual(theme.mode, .vivid, "Expected \(id) to classify as .vivid")
            XCTAssertTrue((2...5).contains(theme.stops.count), "Expected 2...5 stops for \(id)")
        }

        let amanita = try XCTUnwrap(themesByID["builtin.amanita"])
        XCTAssertTrue(
            amanita.stops.contains { $0.red > 0.7 && $0.red > $0.green + 0.3 && $0.red > $0.blue + 0.3 },
            "Amanita stops should include red: \(amanita.stops)"
        )
        XCTAssertTrue(
            amanita.stops.contains { ($0.red > 0.8 && $0.green > 0.65 && $0.blue < 0.5) || ($0.green > 0.65 && $0.red < 0.5) },
            "Amanita stops should include warm gold or emerald: \(amanita.stops)"
        )

        let cyberpunk = try XCTUnwrap(themesByID["builtin.cyberpunk_rgb"])
        XCTAssertTrue(
            cyberpunk.stops.contains { $0.green > 0.7 && $0.blue > 0.7 && $0.red < 0.3 },
            "Cyberpunk stops should include cyan: \(cyberpunk.stops)"
        )
        XCTAssertTrue(
            cyberpunk.stops.contains { $0.red > 0.7 && $0.blue > 0.35 && $0.green < 0.45 },
            "Cyberpunk stops should include magenta: \(cyberpunk.stops)"
        )

        let sakura = try XCTUnwrap(themesByID["builtin.sakura"])
        XCTAssertTrue(
            sakura.stops.contains { $0.red > 0.75 && $0.blue > 0.55 && $0.red > $0.green + 0.1 },
            "Sakura stops should include pink: \(sakura.stops)"
        )
    }

    func testSyntheticAICursorPacksHandleDarkMonoLightTintedAndVivid() {
        let obsidianPack = makeSyntheticPack(
            id: "ai.obsidian_cool",
            palette: CursorPackPalette(
                primary: "#10131A",
                secondary: "#1E2430",
                accent: "#2A3240",
                outline: "#0A0C10",
                glow: "#2A324066"
            ),
            layers: [
                CursorVectorLayer(
                    shape: .polygon(
                        points: [CursorPoint2D(x: 5, y: 4), CursorPoint2D(x: 5, y: 26), CursorPoint2D(x: 22, y: 18)],
                        closed: true
                    ),
                    fill: .linearGradient(
                        x1: 5, y1: 4, x2: 22, y2: 26,
                        stops: [
                            CursorColorStop(location: 0, color: "#10131A"),
                            CursorColorStop(location: 0.5, color: "#1E2430"),
                            CursorColorStop(location: 1, color: "#2A3240"),
                        ]
                    ),
                    stroke: CursorStroke(color: "#0A0C10", width: 1.5, rounded: true)
                )
            ]
        )
        let obsidianTheme = CursorTrailTheme.extract(from: obsidianPack)
        XCTAssertEqual(obsidianTheme.mode, .adaptiveContrast)
        XCTAssertGreaterThanOrEqual(obsidianTheme.lightOnDark.luminance, 0.80)
        XCTAssertLessThanOrEqual(obsidianTheme.darkOnLight.luminance, 0.18)
        XCTAssertGreaterThan(obsidianTheme.lightOnDark.blue, obsidianTheme.lightOnDark.red)
        XCTAssertGreaterThan(obsidianTheme.darkOnLight.blue, obsidianTheme.darkOnLight.red)

        let ivoryPack = makeSyntheticPack(
            id: "ai.warm_ivory",
            palette: CursorPackPalette(
                primary: "#FAF6EE",
                secondary: "#EFE6D5",
                accent: "#FFFDF8",
                outline: "#D8CCB8",
                glow: "#EFE6D566"
            ),
            layers: [
                CursorVectorLayer(
                    shape: .polygon(
                        points: [CursorPoint2D(x: 5, y: 4), CursorPoint2D(x: 5, y: 26), CursorPoint2D(x: 22, y: 18)],
                        closed: true
                    ),
                    fill: .linearGradient(
                        x1: 5, y1: 4, x2: 22, y2: 26,
                        stops: [
                            CursorColorStop(location: 0, color: "#FFFDF8"),
                            CursorColorStop(location: 0.5, color: "#FAF6EE"),
                            CursorColorStop(location: 1, color: "#EFE6D5"),
                        ]
                    ),
                    stroke: CursorStroke(color: "#D8CCB8", width: 1.4, rounded: true)
                )
            ]
        )
        let ivoryTheme = CursorTrailTheme.extract(from: ivoryPack)
        XCTAssertEqual(ivoryTheme.mode, .adaptiveContrast)
        XCTAssertGreaterThanOrEqual(ivoryTheme.lightOnDark.luminance, 0.80)
        XCTAssertLessThanOrEqual(ivoryTheme.darkOnLight.luminance, 0.22)
        XCTAssertGreaterThan(ivoryTheme.lightOnDark.red, ivoryTheme.lightOnDark.blue)
        XCTAssertGreaterThan(ivoryTheme.darkOnLight.red, ivoryTheme.darkOnLight.blue)

        let dragonPack = makeSyntheticPack(
            id: "ai.emerald_dragon",
            palette: CursorPackPalette(
                primary: "#10B981",
                secondary: "#34D399",
                accent: "#F59E0B",
                outline: "#064E3B",
                glow: "#34D399AA"
            ),
            layers: [
                CursorVectorLayer(
                    shape: .polygon(
                        points: [CursorPoint2D(x: 5, y: 4), CursorPoint2D(x: 5, y: 26), CursorPoint2D(x: 22, y: 18)],
                        closed: true
                    ),
                    fill: .linearGradient(
                        x1: 5, y1: 4, x2: 22, y2: 26,
                        stops: [
                            CursorColorStop(location: 0, color: "#34D399"),
                            CursorColorStop(location: 0.65, color: "#10B981"),
                            CursorColorStop(location: 1, color: "#F59E0B"),
                        ]
                    ),
                    stroke: CursorStroke(color: "#064E3B", width: 1.6, rounded: true),
                    glow: CursorGlow(color: "#34D39988", blur: 2.5)
                )
            ]
        )
        let dragonTheme = CursorTrailTheme.extract(from: dragonPack)
        XCTAssertEqual(dragonTheme.mode, .vivid)
        XCTAssertTrue((2...5).contains(dragonTheme.stops.count))
        XCTAssertTrue(dragonTheme.stops.contains { $0.green > 0.6 && $0.green > $0.red + 0.2 })
        XCTAssertTrue(dragonTheme.stops.contains { $0.red > 0.8 && $0.green > 0.5 && $0.blue < 0.25 })
    }

    func testAdaptiveLuminanceCurveMaintainsContrastAcrossBlackMidGrayAndWhite() throws {
        XCTAssertEqual(CursorTrailTheme.contrastThreshold, 0.56, accuracy: 1e-9)
        XCTAssertEqual(CursorTrailTheme.contrastSlope, 5.0, accuracy: 1e-9)

        XCTAssertEqual(CursorTrailTheme.adaptiveLightFactor(forBackgroundLuminance: 0.05), 1.0, accuracy: 1e-6)
        XCTAssertEqual(CursorTrailTheme.adaptiveLightFactor(forBackgroundLuminance: 0.50), 0.896, accuracy: 1e-6)
        XCTAssertEqual(CursorTrailTheme.adaptiveLightFactor(forBackgroundLuminance: 0.95), 0.0, accuracy: 1e-6)

        let samples = [0.0, 0.05, 0.25, 0.50, 0.56, 0.65, 0.80, 0.95, 1.0]
        let factors = samples.map(CursorTrailTheme.adaptiveLightFactor(forBackgroundLuminance:))
        for pair in zip(factors, factors.dropFirst()) {
            XCTAssertGreaterThanOrEqual(pair.0, pair.1, "Adaptive factor must decrease monotonically")
        }

        let swissPack = try XCTUnwrap(BuiltinCursorPacks.pack(id: "builtin.swiss_mono"))
        let glassPack = try XCTUnwrap(BuiltinCursorPacks.pack(id: "builtin.liquid_glass"))
        let swiss = CursorTrailTheme.extract(from: swissPack)
        let glass = CursorTrailTheme.extract(from: glassPack)

        for theme in [swiss, glass] {
            for bg in [0.05, 0.50, 0.95] {
                let color = theme.adaptiveColor(forBackgroundLuminance: bg)
                XCTAssertGreaterThanOrEqual(
                    abs(color.luminance - bg),
                    0.28,
                    "Theme \(theme.id) lost contrast at background luminance \(bg): result \(color.luminance)"
                )
            }
        }
    }

    func testExtractionDeduplicatesAndHandlesOpaqueZeroAlphaAndUnusualLayers() {
        let zeroAlphaAndDupPack = makeSyntheticPack(
            id: "ai.unusual_layers",
            palette: CursorPackPalette(
                primary: "#22D3EE",
                secondary: "#22D3EE",
                accent: "#22D3EE",
                outline: "#081018",
                glow: "#00FF0000"
            ),
            layers: [
                CursorVectorLayer(
                    shape: .ellipse(cx: 12, cy: 12, rx: 6, ry: 6),
                    fill: .solid("#FF000000"),
                    stroke: CursorStroke(color: "#00FF00FF", width: 1.5),
                    glow: CursorGlow(color: "#0000FF00", blur: 2.0),
                    opacity: 0.0
                ),
                CursorVectorLayer(
                    shape: .polygon(
                        points: [CursorPoint2D(x: 5, y: 4), CursorPoint2D(x: 5, y: 26), CursorPoint2D(x: 22, y: 18)],
                        closed: true
                    ),
                    fill: .solid("#22D3EE"),
                    stroke: CursorStroke(color: "#22D3EE", width: 1.2)
                ),
                CursorVectorLayer(
                    shape: .ellipse(cx: 10, cy: 10, rx: 3, ry: 3),
                    fill: .solid("#22D3EE"),
                    opacity: 1.0
                ),
            ]
        )

        let dupTheme = CursorTrailTheme.extract(from: zeroAlphaAndDupPack)
        XCTAssertTrue((2...5).contains(dupTheme.stops.count))
        assertValidThemeColors(dupTheme, context: zeroAlphaAndDupPack.id)

        let strokeOnlyPack = makeSyntheticPack(
            id: "ai.stroke_only",
            palette: CursorPackPalette(
                primary: "#00000000",
                secondary: "#00000000",
                accent: "#00000000",
                outline: "#111317",
                glow: "#00000000"
            ),
            layers: [
                CursorVectorLayer(
                    shape: .polygon(
                        points: [CursorPoint2D(x: 5, y: 4), CursorPoint2D(x: 5, y: 26), CursorPoint2D(x: 22, y: 18)],
                        closed: true
                    ),
                    fill: nil,
                    stroke: CursorStroke(color: "#111317", width: 1.5),
                    glow: nil,
                    opacity: 1.0
                )
            ]
        )

        let strokeTheme = CursorTrailTheme.extract(from: strokeOnlyPack)
        XCTAssertEqual(strokeTheme.mode, .adaptiveContrast)
        XCTAssertTrue((2...5).contains(strokeTheme.stops.count))
        assertValidThemeColors(strokeTheme, context: strokeOnlyPack.id)

        assertValidRGBA(dupTheme.spectralColor(at: .nan), context: "spectral NaN")
        XCTAssertEqual(CursorTrailTheme.adaptiveLightFactor(forBackgroundLuminance: .nan), 1.0, accuracy: 1e-6)
    }

    func testRasterPackSampledInkColorsDriveVividAndAdaptiveContrastThemes() {
        let minimalPNG = Data([
            137, 80, 78, 71, 13, 10, 26, 10,
            0, 0, 0, 13,
            73, 72, 68, 82,
            0, 0, 1, 0,
            0, 0, 1, 0,
            8, 6, 0, 0, 0,
            0, 0, 0, 0,
        ])
        let rasterArrow = CursorGlyphRecipe(
            role: .arrow,
            width: 32,
            height: 32,
            hotSpotX: 4,
            hotSpotY: 3,
            contrastRim: false,
            layers: [],
            raster: CursorRasterGlyph(
                pngData: minimalPNG,
                animationPreset: .sheenAndSway,
                sparkMotes: true
            )
        )

        let frostedPack = CursorPack(
            schemaVersion: CursorPack.rasterSchemaVersion,
            id: "custom.raster_frosted",
            name: "Frosted Raster",
            summary: "Monochrome frosted raster pack",
            source: .generated(prompt: "frosted glass", createdAt: Date(timeIntervalSince1970: 0)),
            palette: CursorPackPalette(
                primary: "#D8DCE3",
                secondary: "#BAC0CA",
                accent: "#8C939E",
                outline: "#20242C",
                glow: "#FFFFFF80"
            ),
            animated: true,
            frameCount: 16,
            fps: 16,
            glyphs: [rasterArrow],
            sampledInkColors: ["#E8ECF2", "#C7CFD9", "#20242C"]
        )
        let frostedTheme = CursorTrailTheme.extract(from: frostedPack)
        XCTAssertEqual(frostedTheme.mode, .adaptiveContrast)
        XCTAssertGreaterThanOrEqual(frostedTheme.lightOnDark.luminance, 0.85)
        XCTAssertLessThanOrEqual(frostedTheme.darkOnLight.luminance, 0.16)
        assertValidThemeColors(frostedTheme, context: frostedPack.id)

        let colorfulPack = CursorPack(
            schemaVersion: CursorPack.rasterSchemaVersion,
            id: "custom.raster_vivid",
            name: "Vivid Raster",
            summary: "Colorful raster pack with muted fallback palette",
            source: .generated(prompt: "vivid macaw", createdAt: Date(timeIntervalSince1970: 0)),
            palette: CursorPackPalette(
                primary: "#787C84",
                secondary: "#666A72",
                accent: "#8A8E96",
                outline: "#222428",
                glow: "#80808040"
            ),
            animated: true,
            frameCount: 16,
            fps: 16,
            glyphs: [rasterArrow],
            sampledInkColors: ["#E53935", "#FFB300", "#1E88E5"]
        )
        let vividTheme = CursorTrailTheme.extract(from: colorfulPack)
        XCTAssertEqual(vividTheme.mode, .vivid)
        assertValidThemeColors(vividTheme, context: colorfulPack.id)
        XCTAssertTrue(
            vividTheme.stops.contains { $0.red > 0.75 && $0.green < 0.35 && $0.blue < 0.35 },
            "Expected vivid stops to include sampled red #E53935: \(vividTheme.stops)"
        )
        XCTAssertTrue(
            vividTheme.stops.contains { $0.red > 0.85 && $0.green > 0.55 && $0.blue < 0.20 },
            "Expected vivid stops to include sampled amber #FFB300: \(vividTheme.stops)"
        )
        XCTAssertTrue(
            vividTheme.stops.contains { $0.blue > 0.75 && $0.green > 0.40 && $0.red < 0.30 },
            "Expected vivid stops to include sampled blue #1E88E5: \(vividTheme.stops)"
        )
    }

    // MARK: - Helpers

    private func makeSyntheticPack(
        id: String,
        palette: CursorPackPalette,
        layers: [CursorVectorLayer]
    ) -> CursorPack {
        let arrow = CursorGlyphRecipe(
            role: .arrow,
            width: 32,
            height: 36,
            hotSpotX: 5,
            hotSpotY: 4,
            contrastRim: true,
            layers: layers
        )
        return CursorPack(
            id: id,
            name: id,
            summary: "Synthetic test pack",
            source: .generated(prompt: id, createdAt: Date(timeIntervalSince1970: 0)),
            palette: palette,
            animated: false,
            frameCount: 1,
            fps: 16,
            glyphs: [arrow]
        )
    }

    private func assertRGBA(
        _ color: CursorRGBA,
        red: Double,
        green: Double,
        blue: Double,
        alpha: Double,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(color.red, red, accuracy: 1e-4, file: file, line: line)
        XCTAssertEqual(color.green, green, accuracy: 1e-4, file: file, line: line)
        XCTAssertEqual(color.blue, blue, accuracy: 1e-4, file: file, line: line)
        XCTAssertEqual(color.alpha, alpha, accuracy: 1e-4, file: file, line: line)
    }

    private func assertValidThemeColors(
        _ theme: CursorTrailTheme,
        context: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        for (index, stop) in theme.stops.enumerated() {
            assertValidRGBA(stop, context: "\(context).stops[\(index)]", file: file, line: line)
        }
        assertValidRGBA(theme.atmosphere, context: "\(context).atmosphere", file: file, line: line)
        assertValidRGBA(theme.coreTint, context: "\(context).coreTint", file: file, line: line)
        assertValidRGBA(theme.lightOnDark, context: "\(context).lightOnDark", file: file, line: line)
        assertValidRGBA(theme.darkOnLight, context: "\(context).darkOnLight", file: file, line: line)
        if let accentPop = theme.accentPop {
            assertValidRGBA(accentPop, context: "\(context).accentPop", file: file, line: line)
        }
    }

    private func assertValidRGBA(
        _ color: CursorRGBA,
        context: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        for (name, channel) in [("red", color.red), ("green", color.green), ("blue", color.blue), ("alpha", color.alpha)] {
            XCTAssertTrue(channel.isFinite, "\(context).\(name) must be finite", file: file, line: line)
            XCTAssertTrue((0.0...1.0).contains(channel), "\(context).\(name) = \(channel) out of 0...1", file: file, line: line)
        }
    }
}

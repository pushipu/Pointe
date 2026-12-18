import CoreGraphics
import Foundation
import PointeCore
import XCTest

final class CursorPackTests: XCTestCase {
    private func makePalette() -> CursorPackPalette {
        CursorPackPalette(
            primary: "#FF4D6D",
            secondary: "#2B2D42",
            accent: "#FFD166",
            outline: "#FFFFFF",
            glow: "#FF4D6D80"
        )
    }

    private func makeValidLayer(
        shape: CursorShape = .roundedRect(x: 4, y: 4, width: 16, height: 16, radius: 4),
        animations: [CursorLayerAnimation] = [.pulseOpacity(minAlpha: 0.7, maxAlpha: 1.0, phaseOffset: 0, cycles: 1)]
    ) -> CursorVectorLayer {
        CursorVectorLayer(
            shape: shape,
            fill: .solid("#FF4D6D"),
            stroke: CursorStroke(color: "#FFFFFF", width: 1.5, rounded: true),
            glow: CursorGlow(color: "#FF4D6D80", blur: 2.0, offsetX: 0, offsetY: 0),
            opacity: 0.95,
            animations: animations
        )
    }

    private func makeRequiredGlyphs(animated: Bool = true) -> [CursorGlyphRecipe] {
        let arrowAnim: [CursorLayerAnimation] = animated
            ? [.sway(pivotX: 4, pivotY: 3, angleDeg: 4, phaseOffset: 0, cycles: 1)]
            : []
        let handAnim: [CursorLayerAnimation] = animated
            ? [.bob(dx: 0, dy: 1.0, phaseOffset: 0.25, cycles: 1)]
            : []
        let ibeamAnim: [CursorLayerAnimation] = animated
            ? [.hueShift(cycles: 1, offset: 0.2)]
            : []
        let waitAnim: [CursorLayerAnimation] = animated
            ? [.spin(pivotX: 14, pivotY: 14, turns: 1),
               .orbit(centerX: 14, centerY: 14, rx: 6, ry: 6, phaseOffset: 0, turns: -1)]
            : []

        return [
            CursorGlyphRecipe(
                role: .arrow,
                width: 32,
                height: 36,
                hotSpotX: 4,
                hotSpotY: 3,
                contrastRim: true,
                layers: [
                    CursorVectorLayer(
                        shape: .polygon(
                            points: [
                                CursorPoint2D(x: 4, y: 3),
                                CursorPoint2D(x: 4, y: 27),
                                CursorPoint2D(x: 11, y: 21),
                                CursorPoint2D(x: 18, y: 29),
                                CursorPoint2D(x: 22, y: 27),
                                CursorPoint2D(x: 15, y: 19),
                                CursorPoint2D(x: 23, y: 18),
                            ],
                            closed: true
                        ),
                        fill: .linearGradient(
                            x1: 4, y1: 3, x2: 23, y2: 29,
                            stops: [
                                CursorColorStop(location: 0, color: "#FF4D6D"),
                                CursorColorStop(location: 1, color: "#2B2D42"),
                            ]
                        ),
                        stroke: CursorStroke(color: "#FFFFFF", width: 1.5, rounded: true),
                        glow: CursorGlow(color: "#FF4D6D80", blur: 3, offsetX: 0, offsetY: 0),
                        opacity: 1.0,
                        animations: arrowAnim
                    ),
                ]
            ),
            CursorGlyphRecipe(
                role: .pointingHand,
                width: 32,
                height: 32,
                hotSpotX: 12,
                hotSpotY: 4,
                contrastRim: true,
                layers: [
                    CursorVectorLayer(
                        shape: .bezierPath(commands: [
                            .moveTo(10, 4),
                            .lineTo(14, 4),
                            .quadTo(cx: 20, cy: 12, x: 22, y: 22),
                            .curveTo(c1x: 18, c1y: 28, c2x: 10, c2y: 28, x: 8, y: 20),
                            .close,
                        ]),
                        fill: .radialGradient(
                            cx: 14, cy: 16, radius: 12,
                            stops: [
                                CursorColorStop(location: 0, color: "#FFD166"),
                                CursorColorStop(location: 1, color: "#FF4D6D"),
                            ]
                        ),
                        stroke: CursorStroke(color: "#FFFFFF", width: 1.4, rounded: true),
                        glow: nil,
                        opacity: 1.0,
                        animations: handAnim
                    ),
                ]
            ),
            CursorGlyphRecipe(
                role: .iBeam,
                width: 24,
                height: 28,
                hotSpotX: 12,
                hotSpotY: 14,
                contrastRim: true,
                layers: [
                    CursorVectorLayer(
                        shape: .capsule(x1: 12, y1: 4, x2: 12, y2: 24, thickness: 2.5),
                        fill: .solid("#FF4D6D"),
                        stroke: CursorStroke(color: "#FFFFFF", width: 1.0, rounded: true),
                        glow: nil,
                        opacity: 1.0,
                        animations: ibeamAnim
                    ),
                ]
            ),
            CursorGlyphRecipe(
                role: .wait,
                width: 28,
                height: 28,
                hotSpotX: 14,
                hotSpotY: 14,
                contrastRim: true,
                layers: [
                    CursorVectorLayer(
                        shape: .star(cx: 14, cy: 14, outerRadius: 10, innerRadius: 5, points: 6),
                        fill: .solid("#FFD166"),
                        stroke: CursorStroke(color: "#FFFFFF", width: 1.2, rounded: true),
                        glow: CursorGlow(color: "#FF4D6D80", blur: 2, offsetX: 0, offsetY: 0),
                        opacity: 1.0,
                        animations: waitAnim
                    ),
                    CursorVectorLayer(
                        shape: .ellipse(cx: 14, cy: 14, rx: 3, ry: 3),
                        fill: .solid("#2B2D42"),
                        stroke: nil,
                        glow: nil,
                        opacity: 0.9,
                        animations: animated
                            ? [.pulseScale(pivotX: 14, pivotY: 14, minScale: 0.8, maxScale: 1.2, phaseOffset: 0, cycles: 2)]
                            : []
                    ),
                ]
            ),
        ]
    }

    private func makePack(
        id: String = "custom.nebula_01",
        name: String = "Nebula Pulse",
        summary: String = "Vibrant test pack",
        source: CursorPack.Source = .generated(prompt: "nebula", createdAt: Date(timeIntervalSince1970: 1_700_000_000)),
        palette: CursorPackPalette? = nil,
        animated: Bool = true,
        frameCount: Int = 16,
        fps: Double = 16,
        glyphs: [CursorGlyphRecipe]? = nil
    ) -> CursorPack {
        CursorPack(
            schemaVersion: 1,
            id: id,
            name: name,
            summary: summary,
            source: source,
            palette: palette ?? makePalette(),
            animated: animated,
            frameCount: frameCount,
            fps: fps,
            glyphs: glyphs ?? makeRequiredGlyphs(animated: animated)
        )
    }

    func testRoundTripCodableAndSynthesizesMissingAuxiliaryRoles() throws {
        let pack = makePack()
        let encoded = try JSONEncoder().encode(pack)
        let decoded = try JSONDecoder().decode(CursorPack.self, from: encoded)
        XCTAssertEqual(decoded, pack)

        let rgba = try XCTUnwrap(CursorRGBA.parseHex("#FF8000"))
        XCTAssertEqual(rgba.red, 1.0, accuracy: 0.001)
        XCTAssertEqual(rgba.green, 128.0 / 255.0, accuracy: 0.001)
        XCTAssertEqual(rgba.blue, 0.0, accuracy: 0.001)
        XCTAssertEqual(rgba.alpha, 1.0, accuracy: 0.001)
        XCTAssertGreaterThan(rgba.luminance, 0.4)
        XCTAssertEqual(rgba.cgColor.numberOfComponents, 4)

        let rgbaAlpha = try XCTUnwrap(CursorRGBA.parseHex("#11223380"))
        XCTAssertEqual(rgbaAlpha.alpha, 128.0 / 255.0, accuracy: 0.001)
        XCTAssertNil(CursorRGBA.parseHex("#ZZZZZZ"))
        XCTAssertNil(CursorRGBA.parseHex("FF8800"))

        let normalized = try CursorPackValidator.validateAndNormalize(pack)
        XCTAssertEqual(try CursorPackValidator.validateAndNormalize(normalized), normalized)
        XCTAssertEqual(normalized.glyphs.count, CursorPackRole.allCases.count)
        XCTAssertEqual(Set(normalized.glyphs.map(\.role)), Set(CursorPackRole.allCases))

        for role in CursorPackRole.requiredRoles {
            XCTAssertEqual(normalized.glyph(for: role), pack.glyph(for: role))
        }

        let auxiliaryRoles: [CursorPackRole] = [.openHand, .closedHand, .resizeH, .resizeV, .crosshair]
        for role in auxiliaryRoles {
            let synth = try XCTUnwrap(normalized.glyph(for: role))
            XCTAssertTrue(synth.contrastRim)
            XCTAssertFalse(synth.layers.isEmpty)
            XCTAssertLessThanOrEqual(synth.layers.count, 24)
            XCTAssertEqual(synth.hotSpotX, synth.width / 2, accuracy: 0.001)
            XCTAssertEqual(synth.hotSpotY, synth.height / 2, accuracy: 0.001)
        }

        let staticArrowSynth = CursorPackValidator.synthesizeAuxiliaryGlyph(
            role: .arrow,
            palette: makePalette(),
            animated: false
        )
        XCTAssertEqual(staticArrowSynth.role, .arrow)
        XCTAssertTrue(staticArrowSynth.layers.allSatisfy { $0.animations.isEmpty })
    }

    func testRejectsMissingRequiredRoleAndDuplicateRoles() {
        let withoutWait = makePack(glyphs: makeRequiredGlyphs().filter { $0.role != .wait })
        XCTAssertThrowsError(try CursorPackValidator.validateAndNormalize(withoutWait)) { error in
            XCTAssertEqual(error as? CursorPackValidationError, .missingRequiredRole(.wait))
        }

        var duplicated = makeRequiredGlyphs()
        duplicated.append(duplicated[0])
        let withDuplicateArrow = makePack(glyphs: duplicated)
        XCTAssertThrowsError(try CursorPackValidator.validateAndNormalize(withDuplicateArrow)) { error in
            XCTAssertEqual(error as? CursorPackValidationError, .duplicateRole(.arrow))
        }
    }

    func testRejectsInvalidNumbersColorsAndAnimationCycles() {
        var glyphsNaN = makeRequiredGlyphs()
        glyphsNaN[0].width = .nan
        XCTAssertThrowsError(try CursorPackValidator.validateAndNormalize(makePack(glyphs: glyphsNaN))) { error in
            XCTAssertTrue(error is CursorPackValidationError)
        }

        var badPalette = makePalette()
        badPalette.accent = "#ZZZZZZ"
        XCTAssertThrowsError(try CursorPackValidator.validateAndNormalize(makePack(palette: badPalette))) { error in
            XCTAssertTrue(error is CursorPackValidationError)
        }

        var glyphsZeroCycles = makeRequiredGlyphs()
        glyphsZeroCycles[0].layers = [makeValidLayer(animations: [.bob(dx: 1, dy: 1, phaseOffset: 0, cycles: 0)])]
        XCTAssertThrowsError(try CursorPackValidator.validateAndNormalize(makePack(glyphs: glyphsZeroCycles))) { error in
            XCTAssertTrue(error is CursorPackValidationError)
        }

        var glyphsZeroTurns = makeRequiredGlyphs()
        glyphsZeroTurns[3].layers = [makeValidLayer(animations: [.spin(pivotX: 14, pivotY: 14, turns: 0)])]
        XCTAssertThrowsError(try CursorPackValidator.validateAndNormalize(makePack(glyphs: glyphsZeroTurns))) { error in
            XCTAssertTrue(error is CursorPackValidationError)
        }

        var glyphsTooManyLayers = makeRequiredGlyphs()
        glyphsTooManyLayers[0].layers = Array(repeating: makeValidLayer(animations: []), count: 25)
        XCTAssertThrowsError(try CursorPackValidator.validateAndNormalize(makePack(glyphs: glyphsTooManyLayers))) { error in
            XCTAssertTrue(error is CursorPackValidationError)
            XCTAssertFalse((error as? LocalizedError)?.errorDescription?.isEmpty ?? true)
        }

        var glyphsTooManyPoints = makeRequiredGlyphs()
        glyphsTooManyPoints[0].layers = [
            makeValidLayer(
                shape: .polygon(
                    points: (0..<33).map { CursorPoint2D(x: Double($0), y: Double($0)) },
                    closed: true
                ),
                animations: []
            ),
        ]
        XCTAssertThrowsError(try CursorPackValidator.validateAndNormalize(makePack(glyphs: glyphsTooManyPoints))) { error in
            XCTAssertEqual(error as? CursorPackValidationError, .invalidShape(.arrow))
        }

        var glyphsTooManyAnimations = makeRequiredGlyphs()
        glyphsTooManyAnimations[0].layers = [
            makeValidLayer(animations: Array(repeating: .bob(dx: 1, dy: 0, phaseOffset: 0, cycles: 1), count: 5)),
        ]
        XCTAssertThrowsError(try CursorPackValidator.validateAndNormalize(makePack(glyphs: glyphsTooManyAnimations))) { error in
            XCTAssertEqual(error as? CursorPackValidationError, .invalidAnimation(.arrow))
        }

        XCTAssertThrowsError(try CursorPackValidator.validateAndNormalize(makePack(id: "../escape"))) { error in
            XCTAssertEqual(error as? CursorPackValidationError, .invalidPackID("../escape"))
        }
        XCTAssertThrowsError(try CursorPackValidator.validateAndNormalize(makePack(id: "other.pack"))) { error in
            XCTAssertEqual(error as? CursorPackValidationError, .invalidPackID("other.pack"))
        }
        XCTAssertThrowsError(try CursorPackValidator.validateAndNormalize(makePack(name: "   \n  "))) { error in
            XCTAssertEqual(error as? CursorPackValidationError, .emptyName)
        }
    }

    func testClampsFrameCountFpsCanvasAndHotSpotAndForcesStaticWhenNotAnimated() throws {
        let staticPack = makePack(
            id: "builtin.swiss_mono",
            name: "  " + String(repeating: "A", count: 60) + "  ",
            summary: "  " + String(repeating: "B", count: 140) + "  ",
            source: .builtin,
            animated: false,
            frameCount: 16,
            fps: 18,
            glyphs: makeRequiredGlyphs(animated: true)
        )
        let normalizedStatic = try CursorPackValidator.validateAndNormalize(staticPack)
        XCTAssertFalse(normalizedStatic.animated)
        XCTAssertEqual(normalizedStatic.frameCount, 1)
        XCTAssertEqual(normalizedStatic.frameDuration, 0)
        XCTAssertEqual(normalizedStatic.name.count, 48)
        XCTAssertEqual(normalizedStatic.summary.count, 120)
        XCTAssertTrue(normalizedStatic.glyphs.flatMap(\.layers).allSatisfy { $0.animations.isEmpty })

        var lowClampedGlyphs = makeRequiredGlyphs()
        lowClampedGlyphs[0].width = 10
        lowClampedGlyphs[0].height = 80
        lowClampedGlyphs[0].hotSpotX = 4
        lowClampedGlyphs[0].hotSpotY = 3
        let lowClamped = try CursorPackValidator.validateAndNormalize(
            makePack(animated: true, frameCount: 3, fps: 6, glyphs: lowClampedGlyphs)
        )
        XCTAssertEqual(lowClamped.frameCount, 8)
        XCTAssertEqual(lowClamped.fps, 12)
        XCTAssertEqual(lowClamped.frameDuration, 1.0 / 12.0, accuracy: 1e-9)
        let clampedArrow = try XCTUnwrap(lowClamped.glyph(for: .arrow))
        XCTAssertEqual(clampedArrow.width, 18)
        XCTAssertEqual(clampedArrow.height, 48)

        let highClamped = try CursorPackValidator.validateAndNormalize(
            makePack(animated: true, frameCount: 40, fps: 60)
        )
        XCTAssertEqual(highClamped.frameCount, 24)
        XCTAssertEqual(highClamped.fps, 24)
        XCTAssertEqual(highClamped.frameDuration, 1.0 / 24.0, accuracy: 1e-9)

        var negativeHotSpot = makeRequiredGlyphs()
        negativeHotSpot[0].hotSpotX = -1
        XCTAssertThrowsError(try CursorPackValidator.validateAndNormalize(makePack(glyphs: negativeHotSpot))) { error in
            XCTAssertEqual(error as? CursorPackValidationError, .invalidHotSpot)
        }

        var overflowHotSpot = makeRequiredGlyphs()
        overflowHotSpot[1].hotSpotY = overflowHotSpot[1].height + 0.5
        XCTAssertThrowsError(try CursorPackValidator.validateAndNormalize(makePack(glyphs: overflowHotSpot))) { error in
            XCTAssertEqual(error as? CursorPackValidationError, .invalidHotSpot)
        }
    }

    func testSystemCursorKeysNeverIncludeScreenshotCrosshairCursor9() {
        let allKeys = CursorPackRole.allCases.flatMap(\.systemCursorKeys)
        XCTAssertFalse(allKeys.contains("com.apple.cursor.9"))
        XCTAssertFalse(allKeys.contains("com.apple.cursor.26"))
        XCTAssertFalse(allKeys.contains("com.apple.cursor.34"))
        XCTAssertFalse(allKeys.contains("com.apple.cursor.42"))
        XCTAssertFalse(allKeys.contains("com.apple.cursor.43"))
        XCTAssertEqual(Set(allKeys).count, allKeys.count, "Every cursor role must map to disjoint system cursor keys")

        XCTAssertEqual(
            CursorPackRole.arrow.systemCursorKeys,
            ["com.apple.coregraphics.ArrowS", "com.apple.coregraphics.Arrow", "com.apple.coregraphics.ArrowCtx"]
        )
        XCTAssertEqual(
            CursorPackRole.iBeam.systemCursorKeys,
            ["com.apple.coregraphics.IBeamS", "com.apple.coregraphics.IBeam", "com.apple.coregraphics.IBeamXOR"]
        )
        XCTAssertEqual(CursorPackRole.pointingHand.systemCursorKeys, ["com.apple.cursor.13"])
        XCTAssertEqual(CursorPackRole.wait.systemCursorKeys, ["com.apple.coregraphics.Wait", "com.apple.cursor.4"])
        XCTAssertEqual(CursorPackRole.openHand.systemCursorKeys, ["com.apple.cursor.12"])
        XCTAssertEqual(CursorPackRole.closedHand.systemCursorKeys, ["com.apple.cursor.11"])
        XCTAssertEqual(CursorPackRole.resizeH.systemCursorKeys, ["com.apple.cursor.19", "com.apple.cursor.28"])
        XCTAssertEqual(CursorPackRole.resizeV.systemCursorKeys, ["com.apple.cursor.23", "com.apple.cursor.32"])
        XCTAssertEqual(CursorPackRole.crosshair.systemCursorKeys, ["com.apple.cursor.7", "com.apple.cursor.8", "com.apple.cursor.20"])

        XCTAssertEqual(CursorPackRole.arrow.requiresTahoeAliasKeys, ["com.apple.coregraphics.ArrowS"])
        XCTAssertEqual(CursorPackRole.iBeam.requiresTahoeAliasKeys, ["com.apple.coregraphics.IBeamS"])
        XCTAssertEqual(CursorPackRole.requiredRoles, [.arrow, .pointingHand, .iBeam, .wait])
    }

    func testV1VectorPackStillDecodesWithNilRasterAndSchemaVersion1() throws {
        let v1JSON = """
        {
          "schemaVersion": 1,
          "id": "custom.legacy_v1",
          "name": "Legacy Vector",
          "summary": "Saved before raster schema v2",
          "source": { "builtin": {} },
          "palette": {
            "primary": "#FF4D6D",
            "secondary": "#2B2D42",
            "accent": "#FFD166",
            "outline": "#FFFFFF",
            "glow": "#FF4D6D80"
          },
          "animated": false,
          "frameCount": 1,
          "fps": 16,
          "glyphs": [
            {
              "role": "arrow",
              "width": 32,
              "height": 36,
              "hotSpotX": 4,
              "hotSpotY": 3,
              "contrastRim": true,
              "layers": [
                {
                  "shape": { "ellipse": { "cx": 16, "cy": 18, "rx": 8, "ry": 8 } },
                  "fill": { "solid": { "_0": "#FF4D6D" } },
                  "opacity": 1.0,
                  "animations": []
                }
              ]
            },
            {
              "role": "pointingHand",
              "width": 32,
              "height": 32,
              "hotSpotX": 12,
              "hotSpotY": 4,
              "contrastRim": true,
              "layers": [
                {
                  "shape": { "ellipse": { "cx": 16, "cy": 16, "rx": 8, "ry": 8 } },
                  "fill": { "solid": { "_0": "#FF4D6D" } },
                  "opacity": 1.0,
                  "animations": []
                }
              ]
            },
            {
              "role": "iBeam",
              "width": 24,
              "height": 28,
              "hotSpotX": 12,
              "hotSpotY": 14,
              "contrastRim": true,
              "layers": [
                {
                  "shape": { "capsule": { "x1": 12, "y1": 4, "x2": 12, "y2": 24, "thickness": 2.5 } },
                  "fill": { "solid": { "_0": "#FF4D6D" } },
                  "opacity": 1.0,
                  "animations": []
                }
              ]
            },
            {
              "role": "wait",
              "width": 28,
              "height": 28,
              "hotSpotX": 14,
              "hotSpotY": 14,
              "contrastRim": true,
              "layers": [
                {
                  "shape": { "star": { "cx": 14, "cy": 14, "outerRadius": 10, "innerRadius": 5, "points": 6 } },
                  "fill": { "solid": { "_0": "#FFD166" } },
                  "opacity": 1.0,
                  "animations": []
                }
              ]
            }
          ]
        }
        """

        let decoded = try JSONDecoder().decode(CursorPack.self, from: Data(v1JSON.utf8))
        XCTAssertEqual(CursorPack.currentSchemaVersion, 1)
        XCTAssertEqual(CursorPack.rasterSchemaVersion, 2)
        XCTAssertEqual(CursorPack.supportedSchemaVersions, 1...2)
        XCTAssertEqual(decoded.schemaVersion, 1)
        XCTAssertFalse(decoded.containsRasterGlyphs)
        XCTAssertNil(decoded.sampledInkColors)
        for glyph in decoded.glyphs {
            XCTAssertNil(glyph.raster)
        }

        let validated = try CursorPackValidator.validateAndNormalize(decoded)
        XCTAssertEqual(validated.schemaVersion, 1)
        XCTAssertFalse(validated.containsRasterGlyphs)
        XCTAssertNil(validated.sampledInkColors)
    }

    func testV2RasterPackValidatesNormalizesAndRejectsMalformedPNGs() throws {
        let validPNG = makePNGHeaderData(width: 256, height: 256)
        let rasterGlyphs = CursorPackRole.requiredRoles.map { role in
            CursorGlyphRecipe(
                role: role,
                width: 32,
                height: 32,
                hotSpotX: 4,
                hotSpotY: 3,
                contrastRim: false,
                layers: [],
                raster: CursorRasterGlyph(
                    pngData: validPNG,
                    animationPreset: role == .wait ? .spinAndPulse : .sheenAndSway,
                    sparkMotes: true
                )
            )
        }

        let rasterPack = CursorPack(
            schemaVersion: CursorPack.rasterSchemaVersion,
            id: "custom.raster_crystal",
            name: "Crystal Raster",
            summary: "Generated raster pack",
            source: .generated(prompt: "crystal cursor", createdAt: Date(timeIntervalSince1970: 1_700_000_000)),
            palette: makePalette(),
            animated: true,
            frameCount: 16,
            fps: 16,
            glyphs: rasterGlyphs,
            sampledInkColors: ["#1A2B3C", "#F0A040"]
        )

        let normalized = try CursorPackValidator.validateAndNormalize(rasterPack)
        XCTAssertEqual(normalized.schemaVersion, 2)
        XCTAssertTrue(normalized.containsRasterGlyphs)
        XCTAssertEqual(normalized.glyphs.count, CursorPackRole.allCases.count)
        XCTAssertEqual(Set(normalized.glyphs.map(\.role)), Set(CursorPackRole.allCases))
        XCTAssertEqual(normalized.sampledInkColors, ["#1A2B3C", "#F0A040"])

        for role in CursorPackRole.requiredRoles {
            let glyph = try XCTUnwrap(normalized.glyph(for: role))
            XCTAssertTrue(glyph.layers.isEmpty)
            XCTAssertEqual(glyph.raster?.pngData, validPNG)
            XCTAssertTrue(glyph.raster?.sparkMotes ?? false)
        }
        for role in [CursorPackRole.openHand, .closedHand, .resizeH, .resizeV, .crosshair] {
            let synth = try XCTUnwrap(normalized.glyph(for: role))
            XCTAssertNil(synth.raster)
            XCTAssertFalse(synth.layers.isEmpty)
        }

        let encoded = try JSONEncoder().encode(normalized)
        let decoded = try JSONDecoder().decode(CursorPack.self, from: encoded)
        XCTAssertEqual(decoded, normalized)

        // When animated == false, normalize raster.animationPreset = .none and sparkMotes = false.
        var staticRasterPack = rasterPack
        staticRasterPack.animated = false
        let normalizedStatic = try CursorPackValidator.validateAndNormalize(staticRasterPack)
        XCTAssertEqual(normalizedStatic.frameCount, 1)
        for role in CursorPackRole.requiredRoles {
            let glyph = try XCTUnwrap(normalizedStatic.glyph(for: role))
            XCTAssertEqual(glyph.raster?.animationPreset, CursorRasterAnimationPreset.none)
            XCTAssertEqual(glyph.raster?.sparkMotes, false)
        }

        // Boundary dimensions 32x32 and 512x512 should succeed, and sampledInkColors is capped at 8.
        var boundaryPack = rasterPack
        boundaryPack.glyphs[0].raster?.pngData = makePNGHeaderData(width: 32, height: 512)
        boundaryPack.sampledInkColors = (0..<10).map { String(format: "#%02X1122", $0 * 20) }
        let normalizedBoundary = try CursorPackValidator.validateAndNormalize(boundaryPack)
        XCTAssertEqual(normalizedBoundary.sampledInkColors?.count, CursorPackValidator.maxSampledInkColors)

        // Rejects non-PNG header.
        var badHeaderPack = rasterPack
        badHeaderPack.glyphs[0].raster?.pngData = Data("NOT_A_PNG_FILE_HEADER_123456".utf8)
        XCTAssertThrowsError(try CursorPackValidator.validateAndNormalize(badHeaderPack)) { error in
            XCTAssertEqual(error as? CursorPackValidationError, .invalidRasterGlyph(.arrow))
        }

        // Rejects truncated PNG (< 24 bytes).
        var shortPNGPack = rasterPack
        shortPNGPack.glyphs[0].raster?.pngData = Data([137, 80, 78, 71, 13, 10, 26, 10])
        XCTAssertThrowsError(try CursorPackValidator.validateAndNormalize(shortPNGPack)) { error in
            XCTAssertEqual(error as? CursorPackValidationError, .invalidRasterGlyph(.arrow))
        }

        // Rejects IHDR width < 32 and height > 512.
        for (w, h) in [(31, 256), (256, 31), (513, 256), (256, 513)] {
            var badDimPack = rasterPack
            badDimPack.glyphs[0].raster?.pngData = makePNGHeaderData(width: UInt32(w), height: UInt32(h))
            XCTAssertThrowsError(try CursorPackValidator.validateAndNormalize(badDimPack)) { error in
                XCTAssertEqual(error as? CursorPackValidationError, .invalidRasterGlyph(.arrow))
            }
        }

        // Rejects pngData exceeding maxRasterPNGBytes (512 * 1024).
        XCTAssertEqual(CursorPackValidator.maxRasterPNGBytes, 512 * 1024)
        var oversizedPack = rasterPack
        oversizedPack.glyphs[0].raster?.pngData = makePNGHeaderData(
            width: 256,
            height: 256,
            totalBytes: CursorPackValidator.maxRasterPNGBytes + 1
        )
        XCTAssertThrowsError(try CursorPackValidator.validateAndNormalize(oversizedPack)) { error in
            XCTAssertEqual(error as? CursorPackValidationError, .invalidRasterGlyph(.arrow))
        }

        // Rejects glyph with both raster == nil and layers.isEmpty.
        var emptyGlyphPack = rasterPack
        emptyGlyphPack.glyphs[0].raster = nil
        emptyGlyphPack.glyphs[0].layers = []
        XCTAssertThrowsError(try CursorPackValidator.validateAndNormalize(emptyGlyphPack)) { error in
            XCTAssertEqual(error as? CursorPackValidationError, .invalidLayerCount(.arrow, 0))
        }

        // Rejects unsupported schemaVersion == 3.
        var futureSchemaPack = rasterPack
        futureSchemaPack.schemaVersion = 3
        XCTAssertThrowsError(try CursorPackValidator.validateAndNormalize(futureSchemaPack)) { error in
            XCTAssertEqual(error as? CursorPackValidationError, .unsupportedSchemaVersion(3))
        }

        // Rejects invalid hex in sampledInkColors.
        var badInkPack = rasterPack
        badInkPack.sampledInkColors = ["#1A2B3C", "not-a-hex"]
        XCTAssertThrowsError(try CursorPackValidator.validateAndNormalize(badInkPack)) { error in
            XCTAssertEqual(error as? CursorPackValidationError, .invalidColor("not-a-hex"))
        }
    }

    private func makePNGHeaderData(width: UInt32, height: UInt32, totalBytes: Int = 33) -> Data {
        var bytes: [UInt8] = [
            137, 80, 78, 71, 13, 10, 26, 10, // PNG signature
            0, 0, 0, 13,                      // IHDR length
            73, 72, 68, 82,                   // "IHDR"
            UInt8((width >> 24) & 0xFF),
            UInt8((width >> 16) & 0xFF),
            UInt8((width >> 8) & 0xFF),
            UInt8(width & 0xFF),
            UInt8((height >> 24) & 0xFF),
            UInt8((height >> 16) & 0xFF),
            UInt8((height >> 8) & 0xFF),
            UInt8(height & 0xFF),
            8, 6, 0, 0, 0,                    // bitDepth, colorType, compression, filter, interlace
            0, 0, 0, 0,                       // CRC placeholder
        ]
        if totalBytes > bytes.count {
            bytes.append(contentsOf: repeatElement(0, count: totalBytes - bytes.count))
        }
        return Data(bytes)
    }
}

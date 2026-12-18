import CoreGraphics
import Foundation
import ImageIO
import PointeCore
import UniformTypeIdentifiers
import XCTest

final class CursorSpriteSheetProcessorTests: XCTestCase {
    func testSlicesClean2x2TransparentSheetNormalizesTo256AndFindsAccurateHotSpots() throws {
        let sheet = try makeSyntheticSheetPNG { ctx in
            // TL: up-left arrow with tip at (72, 64)
            drawArrow(in: ctx, tip: CGPoint(x: 72, y: 64), scale: 1.0, fill: (0.20, 0.72, 0.96), stroke: (0.05, 0.12, 0.24), highlight: nil)

            // TR: upright pointing hand with top of index finger centered around x=756, y=82
            drawPointingHand(in: ctx, origin: CGPoint(x: 686, y: 82), fill: (0.96, 0.82, 0.68), stroke: (0.15, 0.12, 0.14))

            // BL: vertical I-beam centered at x=256, y=768 (width 132 >= 40, height 280 >= 40)
            drawIBeam(in: ctx, center: CGPoint(x: 256, y: 768), fill: (0.85, 0.90, 0.98), stroke: (0.08, 0.10, 0.16))

            // BR: deliberately off-center circular ring at (824, 816) instead of (768, 768)
            drawWaitRing(in: ctx, center: CGPoint(x: 824, y: 816), outerRadius: 112, innerRadius: 68, fill: (0.25, 0.85, 0.72), stroke: (0.06, 0.18, 0.22))
        }

        let provisional = CursorPackPalette(
            primary: "#38B6F5",
            secondary: "#1B3A5C",
            accent: "#40D9B8",
            outline: "#0D1524",
            glow: "#38B6F580"
        )

        let processed = try CursorSpriteSheetProcessor.process(
            sheetPNG: sheet,
            provisionalPalette: provisional,
            animated: true,
            sparkMotes: true
        )

        XCTAssertEqual(processed.glyphs.map(\.role), [.arrow, .pointingHand, .iBeam, .wait])
        XCTAssertFalse(processed.sampledInkColors.isEmpty)
        XCTAssertLessThanOrEqual(processed.sampledInkColors.count, 6)

        // Contact sheet must be 512x512 PNG
        let contactBuffer = try decodeRGBA8(processed.verificationContactSheetPNG)
        XCTAssertEqual(contactBuffer.width, 512)
        XCTAssertEqual(contactBuffer.height, 512)

        // Logical sizes and animation presets
        let arrow = try XCTUnwrap(processed.glyphs.first { $0.role == .arrow })
        XCTAssertEqual(arrow.width, 24)
        XCTAssertEqual(arrow.height, 24)
        XCTAssertTrue(arrow.layers.isEmpty)
        XCTAssertEqual(arrow.raster?.animationPreset, .sheenAndSway)
        XCTAssertEqual(arrow.raster?.sparkMotes, true)
        XCTAssertLessThan(arrow.hotSpotX, 12)
        XCTAssertLessThan(arrow.hotSpotY, 12)

        let arrowPNG = try XCTUnwrap(arrow.raster?.pngData)
        let arrowBuffer = try decodeRGBA8(arrowPNG)
        XCTAssertEqual(arrowBuffer.width, 256)
        XCTAssertEqual(arrowBuffer.height, 256)
        let arrowTipPxX = Int((arrow.hotSpotX / 24.0 * 256.0).rounded())
        let arrowTipPxY = Int((arrow.hotSpotY / 24.0 * 256.0).rounded())
        XCTAssertGreaterThanOrEqual(arrowBuffer.alphaAt(x: arrowTipPxX, y: arrowTipPxY), 64)
        XCTAssertLessThan(arrowTipPxX, 60)
        XCTAssertLessThan(arrowTipPxY, 60)

        let hand = try XCTUnwrap(processed.glyphs.first { $0.role == .pointingHand })
        XCTAssertEqual(hand.width, 24)
        XCTAssertEqual(hand.height, 24)
        XCTAssertTrue(hand.layers.isEmpty)
        XCTAssertEqual(hand.raster?.animationPreset, .sheenAndSway)
        XCTAssertEqual(hand.raster?.sparkMotes, false)
        XCTAssertLessThan(hand.hotSpotY, 9)
        XCTAssertLessThan(abs(hand.hotSpotX - 12), 6)
        let handBuffer = try decodeRGBA8(try XCTUnwrap(hand.raster?.pngData))
        XCTAssertEqual(handBuffer.width, 256)
        XCTAssertEqual(handBuffer.height, 256)

        // Verify contact sheet green baseline crosshairs at top-left coordinates for arrow and pointingHand
        let contactArrowX = Int((arrow.hotSpotX / 24.0 * 256.0).rounded())
        let contactArrowY = Int((arrow.hotSpotY / 24.0 * 256.0).rounded())
        XCTAssertTrue(
            hasGreenCrosshairPixel(nearX: contactArrowX, y: contactArrowY, in: contactBuffer),
            "Expected green crosshair near arrow hotspot (\(contactArrowX), \(contactArrowY)) in top-left quadrant"
        )
        let contactHandX = 256 + Int((hand.hotSpotX / 24.0 * 256.0).rounded())
        let contactHandY = Int((hand.hotSpotY / 24.0 * 256.0).rounded())
        XCTAssertTrue(
            hasGreenCrosshairPixel(nearX: contactHandX, y: contactHandY, in: contactBuffer),
            "Expected green crosshair near pointingHand hotspot (\(contactHandX), \(contactHandY)) in top-right quadrant"
        )

        let iBeam = try XCTUnwrap(processed.glyphs.first { $0.role == .iBeam })
        XCTAssertEqual(iBeam.width, 22)
        XCTAssertEqual(iBeam.height, 22)
        XCTAssertTrue(iBeam.layers.isEmpty)
        XCTAssertEqual(iBeam.raster?.animationPreset, .pulseAndSheen)
        XCTAssertEqual(iBeam.raster?.sparkMotes, false)
        XCTAssertEqual(iBeam.hotSpotX, 11.0, accuracy: 1.5)
        XCTAssertEqual(iBeam.hotSpotY, 11.0, accuracy: 0.5)
        let iBeamBuffer = try decodeRGBA8(try XCTUnwrap(iBeam.raster?.pngData))
        XCTAssertEqual(iBeamBuffer.width, 256)
        XCTAssertEqual(iBeamBuffer.height, 256)

        let wait = try XCTUnwrap(processed.glyphs.first { $0.role == .wait })
        XCTAssertEqual(wait.width, 22)
        XCTAssertEqual(wait.height, 22)
        XCTAssertTrue(wait.layers.isEmpty)
        XCTAssertEqual(wait.raster?.animationPreset, .spinAndPulse)
        XCTAssertEqual(wait.raster?.sparkMotes, false)
        XCTAssertEqual(wait.hotSpotX, 11.0, accuracy: 0.01)
        XCTAssertEqual(wait.hotSpotY, 11.0, accuracy: 0.01)

        // Verify wait center-of-mass is centered within ±3 px of (128, 128) with >= 28 px radial margin
        let waitBuffer = try decodeRGBA8(try XCTUnwrap(wait.raster?.pngData))
        XCTAssertEqual(waitBuffer.width, 256)
        XCTAssertEqual(waitBuffer.height, 256)
        var sumA = 0.0
        var sumX = 0.0
        var sumY = 0.0
        var maxRadiusFromCenter = 0.0
        for y in 0..<256 {
            for x in 0..<256 {
                let a = Double(waitBuffer.alphaAt(x: x, y: y))
                if a > 0 {
                    sumA += a
                    sumX += (Double(x) + 0.5) * a
                    sumY += (Double(y) + 0.5) * a
                    if a >= 10 {
                        let r = hypot(Double(x) + 0.5 - 128.0, Double(y) + 0.5 - 128.0)
                        maxRadiusFromCenter = max(maxRadiusFromCenter, r)
                    }
                }
            }
        }
        XCTAssertGreaterThan(sumA, 0)
        let comX = sumX / sumA
        let comY = sumY / sumA
        XCTAssertEqual(comX, 128.0, accuracy: 3.0)
        XCTAssertEqual(comY, 128.0, accuracy: 3.0)
        XCTAssertLessThanOrEqual(maxRadiusFromCenter, 128.0 - 28.0)

        // Verify static mode forces .none and sparkMotes = false
        let staticProcessed = try CursorSpriteSheetProcessor.process(
            sheetPNG: sheet,
            provisionalPalette: provisional,
            animated: false,
            sparkMotes: true
        )
        for glyph in staticProcessed.glyphs {
            XCTAssertEqual(glyph.raster?.animationPreset, CursorRasterAnimationPreset.none)
            XCTAssertEqual(glyph.raster?.sparkMotes, false)
        }

        // Verify processed output validates cleanly as a v2 CursorPack
        let pack = CursorPack(
            schemaVersion: CursorPack.rasterSchemaVersion,
            id: "custom.processor_test",
            name: "Processor Test",
            summary: "Validates processed raster pack",
            source: .generated(prompt: "test", createdAt: Date(timeIntervalSince1970: 0)),
            palette: processed.refinedPalette,
            animated: true,
            frameCount: 16,
            fps: 16,
            glyphs: processed.glyphs,
            sampledInkColors: processed.sampledInkColors
        )
        let validated = try CursorPackValidator.validateAndNormalize(pack)
        XCTAssertEqual(validated.schemaVersion, 2)
        XCTAssertEqual(validated.glyphs.count, CursorPackRole.allCases.count)
    }

    func testAdaptiveSeamSearchHandlesOffCenterIconsAndDropsNeighborSpeckles() throws {
        let sheet = try makeSyntheticSheetPNG { ctx in
            // TL arrow shifted rightward so its right wing crosses x = 528 (extends to x = 536)
            // Leave clear vertical gap around x = 548 (540...560), TR hand starts at x = 620
            drawArrow(in: ctx, tip: CGPoint(x: 296, y: 120), scale: 1.0, fill: (0.18, 0.75, 0.90), stroke: (0.05, 0.12, 0.22), highlight: nil)

            // Add 3x3 dust speckles near TL corners and inside the empty lower-left corner of the arrow's bbox
            ctx.setFillColor(CGColor(srgbRed: 1, green: 0.2, blue: 0.2, alpha: 1))
            ctx.fill(CGRect(x: 16, y: 16, width: 3, height: 3))
            ctx.fill(CGRect(x: 18, y: 470, width: 3, height: 3))
            ctx.fill(CGRect(x: 500, y: 18, width: 3, height: 3))
            ctx.fill(CGRect(x: 296, y: 420, width: 3, height: 3))

            // TR pointing hand strictly past x = 564 and extending past y = 512 (down to y = 535, clear gap around y = 548)
            drawPointingHand(in: ctx, origin: CGPoint(x: 690, y: 212), fill: (0.94, 0.78, 0.62), stroke: (0.12, 0.10, 0.12))
            ctx.setFillColor(CGColor(srgbRed: 1, green: 0.2, blue: 0.2, alpha: 1))
            ctx.fill(CGRect(x: 990, y: 14, width: 3, height: 3))

            // BL I-beam strictly left of x = 540
            drawIBeam(in: ctx, center: CGPoint(x: 250, y: 768), fill: (0.88, 0.92, 0.96), stroke: (0.08, 0.10, 0.16))

            // BR wait ring strictly right of x = 564
            drawWaitRing(in: ctx, center: CGPoint(x: 780, y: 768), outerRadius: 105, innerRadius: 65, fill: (0.30, 0.80, 0.90), stroke: (0.08, 0.15, 0.20))
        }

        let provisional = CursorPackPalette(
            primary: "#2EC0E6",
            secondary: "#15324D",
            accent: "#55E6C1",
            outline: "#0C1826",
            glow: "#2EC0E680"
        )

        let processed = try CursorSpriteSheetProcessor.process(
            sheetPNG: sheet,
            provisionalPalette: provisional,
            animated: true,
            sparkMotes: false
        )

        let arrow = try XCTUnwrap(processed.glyphs.first { $0.role == .arrow })
        let arrowBuffer = try decodeRGBA8(try XCTUnwrap(arrow.raster?.pngData))

        // Find bounding box of opaque pixels in the 256x256 normalized arrow
        var minX = 256
        var maxX = -1
        var minY = 256
        var maxY = -1
        for y in 0..<256 {
            for x in 0..<256 where arrowBuffer.alphaAt(x: x, y: y) >= 24 {
                minX = min(minX, x)
                maxX = max(maxX, x)
                minY = min(minY, y)
                maxY = max(maxY, y)
            }
        }

        // If corner dust at (16, 16) / (18, 470) were kept, the 208x208 fit would show red/opaque pixels
        // near the outer margins and the arrow body would occupy only ~45% of width instead of ~208 px.
        // Because dust was dropped and seam moved past x=528 without cropping, trimmed bounds fill ~208 px.
        XCTAssertGreaterThanOrEqual(minX, 20)
        XCTAssertGreaterThanOrEqual(minY, 20)
        XCTAssertLessThanOrEqual(maxX, 236)
        XCTAssertLessThanOrEqual(maxY, 236)
        let normWidth = maxX - minX + 1
        let normHeight = maxY - minY + 1
        // Full uncropped arrow drawn by drawArrow has aspect ~240x320 (width/height ~0.75);
        // if cropped at x=512, right wing past 512 would be cut off.
        XCTAssertGreaterThan(normWidth, 140)
        XCTAssertGreaterThan(normHeight, 190)

        // Verify none of the stray red dust pixels survived in the 256x256 arrow output
        for y in 0..<256 {
            for x in 0..<256 where arrowBuffer.alphaAt(x: x, y: y) >= 24 {
                let r = arrowBuffer.redAt(x: x, y: y)
                let b = arrowBuffer.blueAt(x: x, y: y)
                XCTAssertFalse(r > 200 && b < 80, "Stray red corner speckle leaked into normalized glyph at (\(x), \(y))")
            }
        }
    }

    func testRecoversFlatMatteBackgroundWithoutEatingWhiteInteriorAndRejectsSolidPhoto() throws {
        // 1. Flat matte #EAEAEA background + pure #FFFFFF highlight inside the arrow
        let matteSheet = try makeSyntheticSheetPNG(opaqueBackground: (234.0 / 255.0, 234.0 / 255.0, 234.0 / 255.0)) { ctx in
            // Dark outline around arrow with a bright #FFFFFF interior patch
            drawArrow(
                in: ctx,
                tip: CGPoint(x: 72, y: 64),
                scale: 1.05,
                fill: (0.28, 0.34, 0.44),
                stroke: (0.06, 0.08, 0.12),
                highlight: (1.0, 1.0, 1.0)
            )
            drawPointingHand(in: ctx, origin: CGPoint(x: 686, y: 82), fill: (0.35, 0.42, 0.55), stroke: (0.06, 0.08, 0.12))
            drawIBeam(in: ctx, center: CGPoint(x: 256, y: 768), fill: (0.30, 0.36, 0.48), stroke: (0.06, 0.08, 0.12))
            drawWaitRing(in: ctx, center: CGPoint(x: 768, y: 768), outerRadius: 118, innerRadius: 68, fill: (0.28, 0.36, 0.46), stroke: (0.06, 0.08, 0.12))
        }

        let provisional = CursorPackPalette(
            primary: "#475770",
            secondary: "#1E2430",
            accent: "#FFFFFF",
            outline: "#0F141E",
            glow: "#8AA0C066"
        )

        let recovered = try CursorSpriteSheetProcessor.process(
            sheetPNG: matteSheet,
            provisionalPalette: provisional,
            animated: true,
            sparkMotes: false
        )
        XCTAssertEqual(recovered.glyphs.map(\.role), [.arrow, .pointingHand, .iBeam, .wait])

        let arrowBuffer = try decodeRGBA8(try XCTUnwrap(recovered.glyphs.first { $0.role == .arrow }?.raster?.pngData))
        // Corners must be completely transparent
        XCTAssertEqual(arrowBuffer.alphaAt(x: 0, y: 0), 0)
        XCTAssertEqual(arrowBuffer.alphaAt(x: 255, y: 0), 0)
        XCTAssertEqual(arrowBuffer.alphaAt(x: 0, y: 255), 0)
        XCTAssertEqual(arrowBuffer.alphaAt(x: 255, y: 255), 0)

        // Interior bright white #FFFFFF highlight pixels must still be opaque white!
        var preservedWhitePixels = 0
        for y in 0..<256 {
            for x in 0..<256 {
                let a = arrowBuffer.alphaAt(x: x, y: y)
                let r = arrowBuffer.redAt(x: x, y: y)
                let g = arrowBuffer.greenAt(x: x, y: y)
                let b = arrowBuffer.blueAt(x: x, y: y)
                if a >= 220 && r >= 245 && g >= 245 && b >= 245 {
                    preservedWhitePixels += 1
                }
            }
        }
        XCTAssertGreaterThan(preservedWhitePixels, 80, "Interior white highlight should not be eroded by flat-matte BFS")

        // 2. Multi-colored noisy opaque gradient (unrecoverable solid photo) throws .opaqueBackground
        let photoSheet = try makeSyntheticSheetPNG(opaqueBackground: (0.2, 0.2, 0.2)) { ctx in
            let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
            let colors = [
                CGColor(srgbRed: 0.95, green: 0.20, blue: 0.15, alpha: 1.0),
                CGColor(srgbRed: 0.15, green: 0.85, blue: 0.35, alpha: 1.0),
                CGColor(srgbRed: 0.15, green: 0.30, blue: 0.95, alpha: 1.0),
                CGColor(srgbRed: 0.95, green: 0.85, blue: 0.15, alpha: 1.0),
            ] as CFArray
            if let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0, 0.33, 0.66, 1]) {
                ctx.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 1024, y: 1024), options: [])
            }
        }
        XCTAssertThrowsError(
            try CursorSpriteSheetProcessor.process(
                sheetPNG: photoSheet,
                provisionalPalette: provisional,
                animated: false,
                sparkMotes: false
            )
        ) { error in
            XCTAssertEqual(error as? CursorSpriteSheetError, .opaqueBackground)
        }

        // 3. Empty/tiny BL quadrant (20x20 dot) throws .invalidQuadrant(.iBeam)
        let tinyBLSheet = try makeSyntheticSheetPNG { ctx in
            drawArrow(in: ctx, tip: CGPoint(x: 72, y: 64), scale: 1.0, fill: (0.3, 0.6, 0.9), stroke: (0.05, 0.1, 0.2), highlight: nil)
            drawPointingHand(in: ctx, origin: CGPoint(x: 686, y: 82), fill: (0.9, 0.75, 0.6), stroke: (0.1, 0.1, 0.1))
            ctx.setFillColor(CGColor(srgbRed: 0.9, green: 0.9, blue: 0.9, alpha: 1))
            ctx.fill(CGRect(x: 246, y: 758, width: 20, height: 20))
            drawWaitRing(in: ctx, center: CGPoint(x: 768, y: 768), outerRadius: 110, innerRadius: 68, fill: (0.3, 0.8, 0.7), stroke: (0.06, 0.15, 0.2))
        }
        XCTAssertThrowsError(
            try CursorSpriteSheetProcessor.process(
                sheetPNG: tinyBLSheet,
                provisionalPalette: provisional,
                animated: true,
                sparkMotes: false
            )
        ) { error in
            XCTAssertEqual(error as? CursorSpriteSheetError, .invalidQuadrant(.iBeam))
        }

        // 4. Invalid image data throws .invalidImageData
        XCTAssertThrowsError(
            try CursorSpriteSheetProcessor.process(
                sheetPNG: Data("not-a-png".utf8),
                provisionalPalette: provisional,
                animated: false,
                sparkMotes: false
            )
        ) { error in
            XCTAssertEqual(error as? CursorSpriteSheetError, .invalidImageData)
        }
    }

    func testSnapHotSpotSnapsNearbyTransparentTipAndFallsBackForFarOrNonFiniteTips() throws {
        let glyphPNG = try makeSingleGlyphPNG(size: 256) { ctx in
            // Arrow polygon with sharp top-left tip at (48, 48)
            ctx.setFillColor(CGColor(srgbRed: 0.95, green: 0.30, blue: 0.35, alpha: 1.0))
            ctx.beginPath()
            ctx.move(to: CGPoint(x: 48, y: 48))
            ctx.addLine(to: CGPoint(x: 48, y: 196))
            ctx.addLine(to: CGPoint(x: 96, y: 152))
            ctx.addLine(to: CGPoint(x: 156, y: 148))
            ctx.closePath()
            ctx.fillPath()
        }

        let glyphBuffer = try decodeRGBA8(glyphPNG)
        let fallback = CursorPoint2D(x: 6.75, y: 6.75)
        let logicalSize = 36.0

        // ~4% outside top-left tip (dx = -7 px, dy = -7 px -> ~9.9 px = 3.87% of 256)
        let snapped = CursorSpriteSheetProcessor.snapHotSpot(
            normalizedX: (48.0 - 7.0) / 256.0,
            normalizedY: (48.0 - 7.0) / 256.0,
            inGlyphPNG: glyphPNG,
            logicalSize: logicalSize,
            fallback: fallback
        )
        XCTAssertNotEqual(snapped, fallback)
        let snappedPxX = Int((snapped.x / logicalSize) * 256.0)
        let snappedPxY = Int((snapped.y / logicalSize) * 256.0)
        XCTAssertGreaterThanOrEqual(glyphBuffer.alphaAt(x: snappedPxX, y: snappedPxY), 128)
        XCTAssertEqual(snapped.x, (48.5 / 256.0) * logicalSize, accuracy: 1.0)
        XCTAssertEqual(snapped.y, (48.5 / 256.0) * logicalSize, accuracy: 1.0)

        // Direct opaque pixel hit accepts normalized coordinate directly
        let direct = CursorSpriteSheetProcessor.snapHotSpot(
            normalizedX: 60.0 / 256.0,
            normalizedY: 80.0 / 256.0,
            inGlyphPNG: glyphPNG,
            logicalSize: logicalSize,
            fallback: fallback
        )
        XCTAssertEqual(direct.x, (60.0 / 256.0) * logicalSize, accuracy: 1e-6)
        XCTAssertEqual(direct.y, (80.0 / 256.0) * logicalSize, accuracy: 1e-6)

        // 8.5% away (~22 px, just beyond 8% = 20.48 px) -> fallback
        let justOutsideRadius = CursorSpriteSheetProcessor.snapHotSpot(
            normalizedX: (48.0 - 16.0) / 256.0,
            normalizedY: (48.0 - 16.0) / 256.0,
            inGlyphPNG: glyphPNG,
            logicalSize: logicalSize,
            fallback: fallback
        )
        XCTAssertEqual(justOutsideRadius, fallback)

        // 35% away from any opaque pixel -> fallback
        let far = CursorSpriteSheetProcessor.snapHotSpot(
            normalizedX: 0.90,
            normalizedY: 0.90,
            inGlyphPNG: glyphPNG,
            logicalSize: logicalSize,
            fallback: fallback
        )
        XCTAssertEqual(far, fallback)

        // Non-finite or out-of-range coordinates -> fallback
        let invalidCoords: [(Double, Double)] = [
            (.nan, 0.2),
            (0.2, .infinity),
            (-.infinity, 0.2),
            (-0.5, 0.2),
            (0.2, 1.2),
        ]
        for (nx, ny) in invalidCoords {
            let result = CursorSpriteSheetProcessor.snapHotSpot(
                normalizedX: nx,
                normalizedY: ny,
                inGlyphPNG: glyphPNG,
                logicalSize: logicalSize,
                fallback: fallback
            )
            XCTAssertEqual(result, fallback, "Expected fallback for (\(nx), \(ny))")
        }
    }

    func testExtractsPixelPaletteAndDrivesCursorTrailThemeClassification() throws {
        // 1. Vivid red/gold sheet with muted provisional fallback palette
        let vividSheet = try makeSyntheticSheetPNG { ctx in
            drawArrow(in: ctx, tip: CGPoint(x: 72, y: 64), scale: 1.0, fill: (0.90, 0.22, 0.21), stroke: (1.0, 0.70, 0.0), highlight: nil)
            drawPointingHand(in: ctx, origin: CGPoint(x: 686, y: 82), fill: (0.90, 0.22, 0.21), stroke: (1.0, 0.70, 0.0))
            drawIBeam(in: ctx, center: CGPoint(x: 256, y: 768), fill: (1.0, 0.70, 0.0), stroke: (0.85, 0.18, 0.18))
            drawWaitRing(in: ctx, center: CGPoint(x: 768, y: 768), outerRadius: 112, innerRadius: 68, fill: (0.90, 0.22, 0.21), stroke: (1.0, 0.70, 0.0))
        }
        let mutedProvisional = CursorPackPalette(
            primary: "#787C84",
            secondary: "#646870",
            accent: "#888C94",
            outline: "#1E2024",
            glow: "#80808040"
        )
        let vividProcessed = try CursorSpriteSheetProcessor.process(
            sheetPNG: vividSheet,
            provisionalPalette: mutedProvisional,
            animated: true,
            sparkMotes: true
        )
        XCTAssertTrue((1...6).contains(vividProcessed.sampledInkColors.count))

        let parsedVivid = vividProcessed.sampledInkColors.compactMap(CursorRGBA.parseHex)
        XCTAssertTrue(
            parsedVivid.contains { $0.red > 0.72 && $0.green < 0.38 && $0.blue < 0.35 },
            "Expected sampledInkColors to contain warm red: \(vividProcessed.sampledInkColors)"
        )
        XCTAssertTrue(
            parsedVivid.contains { $0.red > 0.80 && $0.green > 0.52 && $0.blue < 0.25 },
            "Expected sampledInkColors to contain warm gold: \(vividProcessed.sampledInkColors)"
        )

        let vividPack = CursorPack(
            schemaVersion: CursorPack.rasterSchemaVersion,
            id: "custom.vivid_sheet",
            name: "Vivid Sheet",
            summary: "Vivid red and gold",
            source: .generated(prompt: "crimson gold", createdAt: Date(timeIntervalSince1970: 0)),
            palette: vividProcessed.refinedPalette,
            animated: true,
            frameCount: 16,
            fps: 16,
            glyphs: vividProcessed.glyphs,
            sampledInkColors: vividProcessed.sampledInkColors
        )
        let vividTheme = CursorTrailTheme.extract(from: vividPack)
        XCTAssertEqual(vividTheme.mode, .vivid)

        // 2. Silver/obsidian monochrome sheet -> adaptiveContrast
        let monoSheet = try makeSyntheticSheetPNG { ctx in
            drawArrow(in: ctx, tip: CGPoint(x: 72, y: 64), scale: 1.0, fill: (0.86, 0.88, 0.90), stroke: (0.10, 0.11, 0.13), highlight: (0.97, 0.98, 0.99))
            drawPointingHand(in: ctx, origin: CGPoint(x: 686, y: 82), fill: (0.78, 0.80, 0.83), stroke: (0.10, 0.11, 0.13))
            drawIBeam(in: ctx, center: CGPoint(x: 256, y: 768), fill: (0.72, 0.74, 0.77), stroke: (0.12, 0.13, 0.15))
            drawWaitRing(in: ctx, center: CGPoint(x: 768, y: 768), outerRadius: 112, innerRadius: 68, fill: (0.84, 0.86, 0.88), stroke: (0.10, 0.11, 0.13))
        }
        let monoProvisional = CursorPackPalette(
            primary: "#D8DCE2",
            secondary: "#70757D",
            accent: "#F2F4F7",
            outline: "#16181D",
            glow: "#D8DCE266"
        )
        let monoProcessed = try CursorSpriteSheetProcessor.process(
            sheetPNG: monoSheet,
            provisionalPalette: monoProvisional,
            animated: true,
            sparkMotes: false
        )
        XCTAssertTrue((1...6).contains(monoProcessed.sampledInkColors.count))

        let parsedMono = monoProcessed.sampledInkColors.compactMap(CursorRGBA.parseHex)
        XCTAssertFalse(parsedMono.isEmpty)
        for rgba in parsedMono {
            let maxC = max(rgba.red, max(rgba.green, rgba.blue))
            let minC = min(rgba.red, min(rgba.green, rgba.blue))
            XCTAssertLessThan(maxC - minC, 0.12, "Monochrome sampledInkColors must remain neutral: \(monoProcessed.sampledInkColors)")
        }

        let monoPack = CursorPack(
            schemaVersion: CursorPack.rasterSchemaVersion,
            id: "custom.mono_sheet",
            name: "Silver Obsidian",
            summary: "Monochrome metal",
            source: .generated(prompt: "silver obsidian", createdAt: Date(timeIntervalSince1970: 0)),
            palette: monoProcessed.refinedPalette,
            animated: true,
            frameCount: 16,
            fps: 16,
            glyphs: monoProcessed.glyphs,
            sampledInkColors: monoProcessed.sampledInkColors
        )
        let monoTheme = CursorTrailTheme.extract(from: monoPack)
        XCTAssertEqual(monoTheme.mode, .adaptiveContrast)
    }

    func testRetainsAllSixSectorsOfDisconnectedWaitRingWhileDroppingCornerDust() throws {
        // Reproduces the 6-sector cyberpunk aperture ring where the 12 o'clock sector sits
        // farther than 0.16 * cellDiagonal from the 6 o'clock (largest) sector, yet chains
        // smoothly through adjacent 2/4 and 8/10 o'clock sectors.
        let sheet = try makeSyntheticSheetPNG { ctx in
            drawArrow(in: ctx, tip: CGPoint(x: 110, y: 110), scale: 1.0, fill: (0.13, 0.90, 1.0), stroke: (0.08, 0.10, 0.16), highlight: nil)
            drawPointingHand(in: ctx, origin: CGPoint(x: 690, y: 180), fill: (0.20, 0.25, 0.35), stroke: (0.13, 0.90, 1.0))
            drawIBeam(in: ctx, center: CGPoint(x: 256, y: 768), fill: (0.13, 0.90, 1.0), stroke: (0.08, 0.10, 0.16))

            let center = CGPoint(x: 768, y: 768)
            let outerR: CGFloat = 155
            let innerR: CGFloat = 95
            let gap: CGFloat = 0.08
            for index in 0..<6 {
                // Make the 6 o'clock sector (index == 3, angle = pi/2) slightly thicker so it wins `largest`.
                let midAngle = -CGFloat.pi / 2 + CGFloat(index) * (.pi / 3)
                let start = midAngle - (.pi / 6) + gap
                let end = midAngle + (.pi / 6) - gap
                let rOuter = index == 3 ? outerR + 6 : outerR
                let rInner = index == 3 ? innerR - 4 : innerR

                let path = CGMutablePath()
                path.addArc(center: center, radius: rOuter, startAngle: start, endAngle: end, clockwise: false)
                path.addArc(center: center, radius: rInner, startAngle: end, endAngle: start, clockwise: true)
                path.closeSubpath()
                ctx.setFillColor(CGColor(srgbRed: 0.18, green: 0.22, blue: 0.30, alpha: 1.0))
                ctx.addPath(path)
                ctx.fillPath()
            }

            // Isolated stray dust in the far bottom-right corner must still be dropped.
            ctx.setFillColor(CGColor(srgbRed: 1.0, green: 0.1, blue: 0.1, alpha: 1.0))
            ctx.fill(CGRect(x: 1004, y: 1004, width: 4, height: 4))
        }

        let provisional = CursorPackPalette(
            primary: "#22E6FF",
            secondary: "#1B2230",
            accent: "#FF3D9A",
            outline: "#22E6FF",
            glow: "#7C4DFF88"
        )
        let processed = try CursorSpriteSheetProcessor.process(
            sheetPNG: sheet,
            provisionalPalette: provisional,
            animated: true,
            sparkMotes: false
        )

        let waitGlyph = try XCTUnwrap(processed.glyphs.first { $0.role == .wait })
        let waitBuffer = try decodeRGBA8(try XCTUnwrap(waitGlyph.raster?.pngData))

        // Sample all 6 sector centers on the normalized 256x256 canvas (ring diameter ~184 px, mid-radius ~73 px).
        let midRadius = 73.0
        for index in 0..<6 {
            let angle = -Double.pi / 2 + Double(index) * (Double.pi / 3)
            let sx = Int((128.0 + cos(angle) * midRadius).rounded())
            let sy = Int((128.0 + sin(angle) * midRadius).rounded())
            var opaqueHits = 0
            for dy in -6...6 {
                for dx in -6...6 where waitBuffer.alphaAt(x: sx + dx, y: sy + dy) >= 200 {
                    opaqueHits += 1
                }
            }
            XCTAssertGreaterThan(opaqueHits, 20, "Missing wait ring sector #\(index) near (\(sx), \(sy))")
        }

        // Corner dust must not leak into normalized wait glyph.
        XCTAssertLessThan(waitBuffer.alphaAt(x: 248, y: 248), 24)
    }

    // MARK: - Synthetic CoreGraphics Helpers

    private struct RGBA8Buffer {
        let width: Int
        let height: Int
        let bytes: [UInt8]

        func alphaAt(x: Int, y: Int) -> UInt8 {
            bytes[(y * width + x) * 4 + 3]
        }

        func redAt(x: Int, y: Int) -> UInt8 {
            bytes[(y * width + x) * 4]
        }

        func greenAt(x: Int, y: Int) -> UInt8 {
            bytes[(y * width + x) * 4 + 1]
        }

        func blueAt(x: Int, y: Int) -> UInt8 {
            bytes[(y * width + x) * 4 + 2]
        }
    }

    private func hasGreenCrosshairPixel(nearX cx: Int, y cy: Int, in buffer: RGBA8Buffer) -> Bool {
        let minX = max(0, cx - 10)
        let maxX = min(buffer.width - 1, cx + 10)
        let minY = max(0, cy - 10)
        let maxY = min(buffer.height - 1, cy + 10)
        for y in minY...maxY {
            for x in minX...maxX {
                let g = Int(buffer.greenAt(x: x, y: y))
                let r = Int(buffer.redAt(x: x, y: y))
                let b = Int(buffer.blueAt(x: x, y: y))
                if g >= 200 && g - r >= 80 && g - b >= 60 {
                    return true
                }
            }
        }
        return false
    }

    private func decodeRGBA8(_ pngData: Data) throws -> RGBA8Buffer {
        guard let source = CGImageSourceCreateWithData(pngData as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else {
            throw NSError(domain: "CursorSpriteSheetProcessorTests", code: 1)
        }
        let width = cgImage.width
        let height = cgImage.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let ok = bytes.withUnsafeMutableBytes { ptr -> Bool in
            guard let ctx = CGContext(
                data: ptr.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            ) else {
                return false
            }
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        XCTAssertTrue(ok)
        return RGBA8Buffer(width: width, height: height, bytes: bytes)
    }

    private func makeSyntheticSheetPNG(
        size: Int = 1024,
        opaqueBackground: (Double, Double, Double)? = nil,
        draw: (CGContext) -> Void
    ) throws -> Data {
        try makeSingleGlyphPNG(size: size) { ctx in
            if let bg = opaqueBackground {
                ctx.setFillColor(CGColor(srgbRed: bg.0, green: bg.1, blue: bg.2, alpha: 1.0))
                ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
            }
            draw(ctx)
        }
    }

    private func makeSingleGlyphPNG(
        size: Int,
        draw: (CGContext) -> Void
    ) throws -> Data {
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
            throw NSError(domain: "CursorSpriteSheetProcessorTests", code: 2)
        }
        // Top-left coordinate system matching CursorGlyphRecipe & pixel rows
        ctx.translateBy(x: 0, y: CGFloat(size))
        ctx.scaleBy(x: 1, y: -1)
        draw(ctx)

        guard let cgImage = ctx.makeImage(),
              let data = CFDataCreateMutable(nil, 0),
              let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else {
            throw NSError(domain: "CursorSpriteSheetProcessorTests", code: 3)
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw NSError(domain: "CursorSpriteSheetProcessorTests", code: 4)
        }
        return data as Data
    }

    private func drawArrow(
        in ctx: CGContext,
        tip: CGPoint,
        scale: CGFloat,
        fill: (Double, Double, Double),
        stroke: (Double, Double, Double),
        highlight: (Double, Double, Double)?
    ) {
        let points: [CGPoint] = [
            CGPoint(x: 0, y: 0),
            CGPoint(x: 0, y: 260),
            CGPoint(x: 78, y: 196),
            CGPoint(x: 146, y: 318),
            CGPoint(x: 196, y: 292),
            CGPoint(x: 132, y: 174),
            CGPoint(x: 240, y: 168),
        ].map { CGPoint(x: tip.x + $0.x * scale, y: tip.y + $0.y * scale) }

        ctx.saveGState()
        ctx.beginPath()
        ctx.move(to: points[0])
        for p in points.dropFirst() {
            ctx.addLine(to: p)
        }
        ctx.closePath()
        ctx.setFillColor(CGColor(srgbRed: fill.0, green: fill.1, blue: fill.2, alpha: 1.0))
        ctx.setStrokeColor(CGColor(srgbRed: stroke.0, green: stroke.1, blue: stroke.2, alpha: 1.0))
        ctx.setLineWidth(18 * scale)
        ctx.setLineJoin(.round)
        ctx.drawPath(using: .fillStroke)

        if let highlight {
            ctx.beginPath()
            ctx.move(to: CGPoint(x: tip.x + 28 * scale, y: tip.y + 46 * scale))
            ctx.addLine(to: CGPoint(x: tip.x + 28 * scale, y: tip.y + 188 * scale))
            ctx.addLine(to: CGPoint(x: tip.x + 140 * scale, y: tip.y + 144 * scale))
            ctx.closePath()
            ctx.setFillColor(CGColor(srgbRed: highlight.0, green: highlight.1, blue: highlight.2, alpha: 1.0))
            ctx.fillPath()
        }
        ctx.restoreGState()
    }

    private func drawPointingHand(
        in ctx: CGContext,
        origin: CGPoint,
        fill: (Double, Double, Double),
        stroke: (Double, Double, Double)
    ) {
        ctx.saveGState()
        ctx.setFillColor(CGColor(srgbRed: fill.0, green: fill.1, blue: fill.2, alpha: 1.0))
        ctx.setStrokeColor(CGColor(srgbRed: stroke.0, green: stroke.1, blue: stroke.2, alpha: 1.0))
        ctx.setLineWidth(16)
        ctx.setLineJoin(.round)

        // Extended upright index finger + rounded palm body
        let finger = CGPath(roundedRect: CGRect(x: origin.x + 54, y: origin.y, width: 40, height: 180), cornerWidth: 20, cornerHeight: 20, transform: nil)
        let palm = CGPath(roundedRect: CGRect(x: origin.x + 12, y: origin.y + 120, width: 150, height: 195), cornerWidth: 44, cornerHeight: 44, transform: nil)

        ctx.addPath(palm)
        ctx.addPath(finger)
        ctx.drawPath(using: .fillStroke)

        // Draw finger fill cleanly over seam
        ctx.addPath(finger)
        ctx.fillPath()
        ctx.restoreGState()
    }

    private func drawIBeam(
        in ctx: CGContext,
        center: CGPoint,
        fill: (Double, Double, Double),
        stroke: (Double, Double, Double)
    ) {
        ctx.saveGState()
        ctx.setFillColor(CGColor(srgbRed: fill.0, green: fill.1, blue: fill.2, alpha: 1.0))
        ctx.setStrokeColor(CGColor(srgbRed: stroke.0, green: stroke.1, blue: stroke.2, alpha: 1.0))
        ctx.setLineWidth(14)
        ctx.setLineJoin(.round)

        let stem = CGRect(x: center.x - 16, y: center.y - 140, width: 32, height: 280)
        let topSerif = CGRect(x: center.x - 76, y: center.y - 140, width: 152, height: 32)
        let bottomSerif = CGRect(x: center.x - 76, y: center.y + 108, width: 152, height: 32)
        for rect in [stem, topSerif, bottomSerif] {
            let path = CGPath(roundedRect: rect, cornerWidth: 12, cornerHeight: 12, transform: nil)
            ctx.addPath(path)
            ctx.drawPath(using: .fillStroke)
        }
        ctx.restoreGState()
    }

    private func drawWaitRing(
        in ctx: CGContext,
        center: CGPoint,
        outerRadius: CGFloat,
        innerRadius: CGFloat,
        fill: (Double, Double, Double),
        stroke: (Double, Double, Double)
    ) {
        ctx.saveGState()
        ctx.setFillColor(CGColor(srgbRed: fill.0, green: fill.1, blue: fill.2, alpha: 1.0))
        ctx.setStrokeColor(CGColor(srgbRed: stroke.0, green: stroke.1, blue: stroke.2, alpha: 1.0))
        ctx.setLineWidth(14)

        let path = CGMutablePath()
        path.addEllipse(in: CGRect(x: center.x - outerRadius, y: center.y - outerRadius, width: outerRadius * 2, height: outerRadius * 2))
        path.addEllipse(in: CGRect(x: center.x - innerRadius, y: center.y - innerRadius, width: innerRadius * 2, height: innerRadius * 2))
        ctx.addPath(path)
        ctx.drawPath(using: .eoFillStroke)
        ctx.restoreGState()
    }
}

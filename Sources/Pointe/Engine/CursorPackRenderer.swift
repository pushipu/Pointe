import AppKit
import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import PointeCore
import UniformTypeIdentifiers

/// Multi-scale sprite-strip output for one system cursor role, ready for WindowServer registration.
struct MBRenderedCursor: Sendable {
    let role: CursorPackRole
    let logicalSize: CGSize
    let hotSpot: CGPoint
    let frameCount: Int
    let frameDuration: CGFloat
    let images: [CGImage]
}

/// Pure CoreGraphics vector and raster cursor renderer (headless-safe, zero SkyLight or NSWindow side effects).
enum MBCursorPackRenderer {
    static let defaultScales: [CGFloat] = [1, 2, 5]
    static let tahoeMinimumCanvasPoints: CGFloat = CGFloat(CursorPackBackupPolicy.tahoeMinimumCanvasPoints)
    static let tahoeMaxStripHeightPixels: Int = 8192
    static let tahoeMaxTotalPixels: Int = 48_000_000

    private static let sRGBColorSpace: CGColorSpace = {
        CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    }()

    private static let maxWindowServerFrames = 24
    private static let fpsRange: ClosedRange<Double> = 12.0...24.0
    private static let defaultFPS: Double = 16.0

    // MARK: - Public Rendering API

    /// Renders every valid non-empty glyph in `pack` into vertical multi-scale sprite strips.
    static func renderPack(
        _ pack: CursorPack,
        reducedMotion: Bool,
        sizeTier: CursorSizeTier = .standard,
        scales: [CGFloat]? = nil
    ) -> [CursorPackRole: MBRenderedCursor] {
        var result: [CursorPackRole: MBRenderedCursor] = [:]
        let effectiveReducedMotion = reducedMotion || !pack.animated
        let requestedFrames = effectiveReducedMotion ? 1 : pack.frameCount
        let requestedFPS = effectiveReducedMotion ? 0 : pack.fps
        let targetScales = scales ?? sizeTier.renderScales

        for glyph in pack.glyphs {
            guard let rendered = renderStrip(
                glyph: glyph,
                palette: pack.palette,
                frameCount: requestedFrames,
                fps: requestedFPS,
                reducedMotion: effectiveReducedMotion,
                sizeTier: sizeTier,
                scales: targetScales
            ) else {
                continue
            }
            result[glyph.role] = rendered
        }
        return result
    }

    /// Renders a single `CursorGlyphRecipe` into top-to-bottom vertical sprite strips at `scales`.
    static func renderStrip(
        glyph: CursorGlyphRecipe,
        palette: CursorPackPalette,
        frameCount: Int,
        fps: Double,
        reducedMotion: Bool,
        sizeTier: CursorSizeTier = .standard,
        scales: [CGFloat]? = nil
    ) -> MBRenderedCursor? {
        let targetScales = scales ?? sizeTier.renderScales
        guard isValidGlyphGeometry(glyph),
              !targetScales.isEmpty,
              targetScales.allSatisfy({ $0.isFinite && $0 > 0 })
        else {
            return nil
        }

        let multiplier = CGFloat(sizeTier.scaleMultiplier)
        let logicalWidth = max(1, Int((glyph.width * sizeTier.scaleMultiplier).rounded()))
        let logicalHeight = max(1, Int((glyph.height * sizeTier.scaleMultiplier).rounded()))
        let logicalSize = CGSize(width: CGFloat(logicalWidth), height: CGFloat(logicalHeight))
        let baseHotSpot = glyph.hotSpot(for: sizeTier)
        let hotSpot = CGPoint(
            x: max(0, min(logicalSize.width, CGFloat(baseHotSpot.x) * multiplier)),
            y: max(0, min(logicalSize.height, CGFloat(baseHotSpot.y) * multiplier))
        )

        let rasterStatic = glyph.raster.map { $0.animationPreset == .none } ?? false
        let isStatic = reducedMotion || frameCount <= 1 || rasterStatic
        let effectiveFrames = isStatic ? 1 : max(1, min(maxWindowServerFrames, frameCount))
        let effectiveFPS: Double
        if fps.isFinite && fps > 0 {
            effectiveFPS = min(fpsRange.upperBound, max(fpsRange.lowerBound, fps))
        } else if fps.isFinite {
            effectiveFPS = fpsRange.lowerBound
        } else {
            effectiveFPS = defaultFPS
        }
        let frameDuration: CGFloat = effectiveFrames > 1 ? CGFloat(1.0 / effectiveFPS) : 0

        let decodedRaster: DecodedRasterSource?
        if let raster = glyph.raster {
            guard let source = decodeRasterSource(raster, sizeTier: sizeTier) else {
                return nil
            }
            decodedRaster = source
        } else {
            decodedRaster = nil
        }

        var images: [CGImage] = []
        images.reserveCapacity(targetScales.count)

        for scale in targetScales {
            let pixelWidth = max(1, Int((logicalSize.width * scale).rounded()))
            let bandHeight = max(1, Int((logicalSize.height * scale).rounded()))
            let pixelHeight = bandHeight * effectiveFrames

            guard let context = makeBitmapContext(width: pixelWidth, height: pixelHeight) else {
                return nil
            }

            let actualScaleX = CGFloat(pixelWidth) / logicalSize.width
            let actualScaleY = CGFloat(bandHeight) / logicalSize.height

            let preparedRaster: PreparedRasterScaleSprite?
            if let decodedRaster {
                guard let prepared = prepareRasterScaleSprite(
                    source: decodedRaster,
                    logicalSize: logicalSize,
                    contrastRim: glyph.contrastRim,
                    rimSpreadMultiplier: sizeTier.rimSpreadMultiplier,
                    renderScale: max(actualScaleX, actualScaleY)
                ) else {
                    return nil
                }
                preparedRaster = prepared
            } else {
                preparedRaster = nil
            }

            // Flip once to top-left origin so frame 0 sits at the top of the CGImage and +y runs downward.
            context.translateBy(x: 0, y: CGFloat(pixelHeight))
            context.scaleBy(x: actualScaleX, y: -actualScaleY)

            for frameIndex in 0..<effectiveFrames {
                let phase: Double = effectiveFrames > 1
                    ? Double(frameIndex) / Double(effectiveFrames)
                    : 0.0
                let frameTopY = CGFloat(frameIndex) * logicalSize.height

                context.saveGState()
                context.translateBy(x: 0, y: frameTopY)
                context.clip(to: CGRect(origin: .zero, size: logicalSize))
                if let preparedRaster {
                    drawPreparedRasterGlyph(
                        preparedRaster,
                        logicalSize: logicalSize,
                        hotSpot: hotSpot,
                        palette: palette,
                        contrastRim: glyph.contrastRim,
                        reducedMotion: reducedMotion,
                        phase: phase,
                        in: context
                    )
                } else {
                    if multiplier != 1 {
                        context.scaleBy(x: multiplier, y: multiplier)
                    }
                    drawGlyph(
                        glyph,
                        palette: palette,
                        phase: phase,
                        scaleX: actualScaleX * multiplier,
                        scaleY: actualScaleY * multiplier,
                        in: context
                    )
                }
                context.restoreGState()
            }

            guard let image = context.makeImage(),
                  hasVisiblePixels(image, minimumCount: 1)
            else {
                return nil
            }
            images.append(image)
        }

        return MBRenderedCursor(
            role: glyph.role,
            logicalSize: logicalSize,
            hotSpot: hotSpot,
            frameCount: effectiveFrames,
            frameDuration: frameDuration,
            images: images
        )
    }

    /// Renders a single square preview image for settings gallery thumbnails and live previews.
    static func renderPreviewFrame(
        glyph: CursorGlyphRecipe,
        palette: CursorPackPalette,
        phase: CGFloat,
        pixelSize: Int,
        sizeTier: CursorSizeTier = .standard
    ) -> CGImage? {
        renderPreviewFrames(
            glyph: glyph,
            palette: palette,
            phases: [phase],
            pixelSize: pixelSize,
            sizeTier: sizeTier
        ).first?.image
    }

    /// Renders multiple square preview frames for one glyph, decoding and preparing raster
    /// artwork once before drawing every requested phase.
    static func renderPreviewFrames(
        glyph: CursorGlyphRecipe,
        palette: CursorPackPalette,
        phases: [CGFloat],
        pixelSize: Int,
        sizeTier: CursorSizeTier = .standard
    ) -> [(phase: CGFloat, image: CGImage)] {
        guard isValidGlyphGeometry(glyph),
              pixelSize > 0,
              !phases.isEmpty
        else {
            return []
        }

        let logicalSize = CGSize(width: CGFloat(glyph.width), height: CGFloat(glyph.height))
        let canvasSide = CGFloat(pixelSize)
        let fitScale = canvasSide / max(logicalSize.width, logicalSize.height)
        let offsetX = (canvasSide - logicalSize.width * fitScale) * 0.5
        let offsetY = (canvasSide - logicalSize.height * fitScale) * 0.5
        let baseHotSpot = glyph.hotSpot(for: sizeTier)
        let hotSpot = CGPoint(
            x: max(0, min(logicalSize.width, CGFloat(baseHotSpot.x))),
            y: max(0, min(logicalSize.height, CGFloat(baseHotSpot.y)))
        )

        let preparedRaster: PreparedRasterScaleSprite?
        if let raster = glyph.raster {
            guard let source = decodeRasterSource(raster, sizeTier: sizeTier),
                  let prepared = prepareRasterScaleSprite(
                      source: source,
                      logicalSize: logicalSize,
                      contrastRim: glyph.contrastRim,
                      rimSpreadMultiplier: 1.0,
                      renderScale: fitScale
                  )
            else {
                return []
            }
            preparedRaster = prepared
        } else {
            preparedRaster = nil
        }

        var rendered: [(phase: CGFloat, image: CGImage)] = []
        rendered.reserveCapacity(phases.count)
        let clipRect = CGRect(origin: .zero, size: logicalSize)

        for phase in phases {
            guard phase.isFinite,
                  let context = makeBitmapContext(width: pixelSize, height: pixelSize)
            else {
                continue
            }

            context.translateBy(x: offsetX, y: canvasSide - offsetY)
            context.scaleBy(x: fitScale, y: -fitScale)
            context.clip(to: clipRect)

            if let preparedRaster {
                drawPreparedRasterGlyph(
                    preparedRaster,
                    logicalSize: logicalSize,
                    hotSpot: hotSpot,
                    palette: palette,
                    contrastRim: glyph.contrastRim,
                    reducedMotion: false,
                    phase: Double(phase),
                    in: context
                )
            } else {
                drawGlyph(
                    glyph,
                    palette: palette,
                    phase: Double(phase),
                    scaleX: fitScale,
                    scaleY: fitScale,
                    in: context
                )
            }

            if let image = context.makeImage() {
                rendered.append((phase: phase, image: image))
            }
        }

        return rendered
    }

    /// Pads vertical multi-scale sprite strips transparently to at least `minimumCanvas × minimumCanvas`
    /// points, anchoring every frame at the top-left corner so artwork size and `hotSpot` remain unchanged.
    /// High-scale strips that would exceed `maxStripHeight` or `maxTotalPixels` are cleanly downsampled
    /// to an integer scale that fits WindowServer limits.
    static func padStripImages(
        logicalSize: CGSize,
        frameCount: Int,
        images: [CGImage],
        minimumCanvas: CGFloat = tahoeMinimumCanvasPoints,
        maxStripHeight: Int = tahoeMaxStripHeightPixels,
        maxTotalPixels: Int = tahoeMaxTotalPixels
    ) -> (size: CGSize, images: [CGImage])? {
        let effectiveFrames = max(1, frameCount)
        guard !images.isEmpty,
              logicalSize.width.isFinite, logicalSize.height.isFinite,
              logicalSize.width > 0, logicalSize.height > 0,
              minimumCanvas.isFinite, minimumCanvas > 0,
              maxStripHeight > 0, maxTotalPixels > 0
        else {
            return nil
        }

        let targetWidth = max(logicalSize.width.rounded(), minimumCanvas.rounded())
        let targetHeight = max(logicalSize.height.rounded(), minimumCanvas.rounded())
        let targetSize = CGSize(width: targetWidth, height: targetHeight)
        guard targetSize.width > 0, targetSize.height > 0 else { return nil }

        var paddedImages: [CGImage] = []
        paddedImages.reserveCapacity(images.count)
        var producedScales = Set<Int>()
        var accumulatedPixels = 0

        for srcImage in images {
            guard srcImage.width > 0,
                  srcImage.height > 0,
                  srcImage.height % effectiveFrames == 0
            else {
                return nil
            }
            let srcBandHeight = srcImage.height / effectiveFrames
            guard srcBandHeight > 0 else { return nil }

            let rawScale = max(1, Int((CGFloat(srcImage.width) / logicalSize.width).rounded()))
            let maxScaleByHeight = max(1, maxStripHeight / max(1, Int(targetHeight) * effectiveFrames))
            var effectiveScale = min(rawScale, maxScaleByHeight)
            while effectiveScale > 1 && producedScales.contains(effectiveScale) {
                effectiveScale -= 1
            }
            if producedScales.contains(effectiveScale) {
                continue
            }

            let paddedWidth = Int(targetWidth) * effectiveScale
            let paddedBandHeight = Int(targetHeight) * effectiveScale
            let paddedPixelHeight = paddedBandHeight * effectiveFrames
            let imagePixels = paddedWidth * paddedPixelHeight

            guard paddedWidth > 0,
                  paddedBandHeight > 0,
                  paddedPixelHeight <= maxStripHeight
            else {
                continue
            }
            if !paddedImages.isEmpty && accumulatedPixels + imagePixels > maxTotalPixels {
                continue
            }
            guard imagePixels <= maxTotalPixels else { return nil }

            guard let ctx = makeBitmapContext(width: paddedWidth, height: paddedPixelHeight) else {
                return nil
            }
            ctx.interpolationQuality = (effectiveScale == rawScale) ? .none : .high

            let drawWidth = (effectiveScale == rawScale)
                ? srcImage.width
                : max(1, Int((logicalSize.width * CGFloat(effectiveScale)).rounded()))
            let drawHeight = (effectiveScale == rawScale)
                ? srcBandHeight
                : max(1, Int((logicalSize.height * CGFloat(effectiveScale)).rounded()))

            for frameIndex in 0..<effectiveFrames {
                let cropRect = CGRect(
                    x: 0,
                    y: frameIndex * srcBandHeight,
                    width: srcImage.width,
                    height: srcBandHeight
                )
                guard let band = srcImage.cropping(to: cropRect) else {
                    return nil
                }
                // CGContext origin is bottom-left while sprite strip frame 0 sits at top-left.
                let destY = paddedPixelHeight - frameIndex * paddedBandHeight - drawHeight
                ctx.draw(band, in: CGRect(x: 0, y: destY, width: drawWidth, height: drawHeight))
            }

            guard let padded = ctx.makeImage(),
                  hasVisiblePixels(padded, minimumCount: 1)
            else {
                return nil
            }

            producedScales.insert(effectiveScale)
            accumulatedPixels += imagePixels
            paddedImages.append(padded)
        }

        guard !paddedImages.isEmpty else { return nil }
        return (targetSize, paddedImages)
    }

    /// Checks whether `image` contains at least `minimumCount` pixels with non-zero alpha.
    static func hasVisiblePixels(_ image: CGImage, minimumCount: Int = 25) -> Bool {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return false }
        if minimumCount <= 0 { return true }

        let alphaInfo = image.alphaInfo
        if alphaInfo == .none || alphaInfo == .noneSkipFirst || alphaInfo == .noneSkipLast {
            return width * height >= minimumCount
        }

        if image.bitsPerComponent == 8,
           image.bitsPerPixel == 32,
           let providerData = image.dataProvider?.data as Data? {
            let alphaOffset: Int?
            switch alphaInfo {
            case .premultipliedLast, .last:
                alphaOffset = 3
            case .premultipliedFirst, .first:
                alphaOffset = 0
            default:
                alphaOffset = nil
            }
            if let alphaOffset {
                let bytesPerRow = image.bytesPerRow
                if providerData.count >= (height - 1) * bytesPerRow + width * 4 {
                    return providerData.withUnsafeBytes { rawBuffer in
                        guard let base = rawBuffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                            return false
                        }
                        var visible = 0
                        for y in 0..<height {
                            let rowStart = y * bytesPerRow
                            for x in 0..<width {
                                if base[rowStart + x * 4 + alphaOffset] > 0 {
                                    visible += 1
                                    if visible >= minimumCount {
                                        return true
                                    }
                                }
                            }
                        }
                        return false
                    }
                }
            }
        }

        // Generic fallback for any non-32bpp image format.
        guard let alphaContext = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue
        ) else {
            return false
        }
        alphaContext.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = alphaContext.data else { return false }
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        var visible = 0
        for index in 0..<(width * height) {
            if bytes[index] > 0 {
                visible += 1
                if visible >= minimumCount {
                    return true
                }
            }
        }
        return false
    }

    // MARK: - Snapshot Gallery & Self-Checks

    /// Renders all 10 built-in cursor packs plus a synthetic designer raster pack side-by-side
    /// on dark (`#0D1117`) and light (`#F5F6FA`) backgrounds.
    static func makeSnapshot() -> NSView {
        let packs = BuiltinCursorPacks.all + [makeSyntheticRasterPack(monochrome: false)]
        let columns = 2
        let rows = (packs.count + columns - 1) / columns
        let cardWidth: CGFloat = 452
        let cardHeight: CGFloat = 122
        let spacing: CGFloat = 12
        let outerPadding: CGFloat = 16
        let totalWidth = outerPadding * 2 + CGFloat(columns) * cardWidth + CGFloat(columns - 1) * spacing
        let totalHeight = outerPadding * 2 + CGFloat(rows) * cardHeight + CGFloat(rows - 1) * spacing

        let canvas = NSView(frame: CGRect(x: 0, y: 0, width: totalWidth, height: totalHeight))
        canvas.wantsLayer = true
        canvas.layer?.backgroundColor = NSColor(srgbRed: 0.11, green: 0.12, blue: 0.15, alpha: 1).cgColor

        let roles: [CursorPackRole] = [.arrow, .pointingHand, .iBeam, .openHand, .wait]
        let previewPointSize: CGFloat = 38
        let previewPixelSize = 76
        let previewPhase: CGFloat = 0.15

        for (index, pack) in packs.enumerated() {
            let col = index % columns
            let rowFromTop = index / columns
            let rowFromBottom = rows - 1 - rowFromTop
            let cardX = outerPadding + CGFloat(col) * (cardWidth + spacing)
            let cardY = outerPadding + CGFloat(rowFromBottom) * (cardHeight + spacing)

            let card = NSView(frame: CGRect(x: cardX, y: cardY, width: cardWidth, height: cardHeight))
            card.wantsLayer = true
            card.layer?.backgroundColor = NSColor(srgbRed: 0.15, green: 0.17, blue: 0.21, alpha: 1).cgColor
            card.layer?.cornerRadius = 10
            card.layer?.borderWidth = 1
            card.layer?.borderColor = NSColor.white.withAlphaComponent(0.10).cgColor
            canvas.addSubview(card)

            let titleLabel = NSTextField(labelWithString: pack.name)
            titleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
            titleLabel.textColor = .white
            titleLabel.frame = CGRect(x: 12, y: cardHeight - 25, width: cardWidth - 130, height: 17)
            card.addSubview(titleLabel)

            let baseBadge = pack.animated ? "\(pack.frameCount)f · \(Int(pack.fps))fps" : "1f"
            let badgeText = pack.containsRasterGlyphs ? "v2 · \(baseBadge)" : baseBadge
            let badgeLabel = NSTextField(labelWithString: badgeText)
            badgeLabel.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
            badgeLabel.textColor = NSColor.white.withAlphaComponent(0.65)
            badgeLabel.alignment = .right
            badgeLabel.frame = CGRect(x: cardWidth - 116, y: cardHeight - 24, width: 104, height: 15)
            card.addSubview(badgeLabel)

            let swatchGap: CGFloat = 8
            let swatchWidth = (cardWidth - 24 - swatchGap) / 2
            let swatchHeight = cardHeight - 40
            let darkColor = NSColor(srgbRed: 0x0D / 255.0, green: 0x11 / 255.0, blue: 0x17 / 255.0, alpha: 1)
            let lightColor = NSColor(srgbRed: 0xF5 / 255.0, green: 0xF6 / 255.0, blue: 0xFA / 255.0, alpha: 1)

            for (swatchIndex, swatchColor) in [darkColor, lightColor].enumerated() {
                let swatchX = 12 + CGFloat(swatchIndex) * (swatchWidth + swatchGap)
                let swatch = NSView(frame: CGRect(x: swatchX, y: 10, width: swatchWidth, height: swatchHeight))
                swatch.wantsLayer = true
                swatch.layer?.backgroundColor = swatchColor.cgColor
                swatch.layer?.cornerRadius = 7
                swatch.layer?.borderWidth = 1
                swatch.layer?.borderColor = (swatchIndex == 0
                    ? NSColor.white.withAlphaComponent(0.08)
                    : NSColor.black.withAlphaComponent(0.08)).cgColor
                card.addSubview(swatch)

                let cellWidth = swatchWidth / CGFloat(roles.count)
                for (roleIndex, role) in roles.enumerated() {
                    guard let glyph = pack.glyph(for: role),
                          let image = renderPreviewFrame(
                              glyph: glyph,
                              palette: pack.palette,
                              phase: pack.animated ? previewPhase : 0,
                              pixelSize: previewPixelSize
                          )
                    else {
                        continue
                    }
                    let iconX = CGFloat(roleIndex) * cellWidth + (cellWidth - previewPointSize) * 0.5
                    let iconY = (swatchHeight - previewPointSize) * 0.5
                    let iconView = SnapshotCGImageView(
                        image: image,
                        frame: CGRect(x: iconX, y: iconY, width: previewPointSize, height: previewPointSize)
                    )
                    swatch.addSubview(iconView)
                }
            }
        }

        return canvas
    }

    /// Verifies multi-scale strip geometry, visibility thresholds, Reduced Motion flattening, and seamless endpoints.
    static func verifyInvariants() {
        let builtinPacks = BuiltinCursorPacks.all
        precondition(builtinPacks.count == 14, "Expected 14 built-in cursor packs")

        for pack in builtinPacks {
            let rendered = renderPack(pack, reducedMotion: false, scales: defaultScales)
            precondition(
                rendered.count == CursorPackRole.allCases.count,
                "Pack \(pack.id) must render all 9 cursor roles"
            )

            let expectedFrames = pack.animated ? pack.frameCount : 1
            let expectedDuration: CGFloat = pack.animated ? CGFloat(1.0 / pack.fps) : 0

            for role in CursorPackRole.allCases {
                guard let cursor = rendered[role] else {
                    preconditionFailure("Missing rendered role \(role.rawValue) in \(pack.id)")
                }
                precondition(cursor.images.count == defaultScales.count, "Expected 3 scale images for \(pack.id).\(role)")
                precondition(cursor.frameCount == expectedFrames, "Unexpected frameCount in \(pack.id).\(role)")
                precondition(abs(cursor.frameDuration - expectedDuration) < 1e-6, "Unexpected frameDuration in \(pack.id).\(role)")
                precondition(
                    cursor.hotSpot.x >= 0 && cursor.hotSpot.x <= cursor.logicalSize.width
                        && cursor.hotSpot.y >= 0 && cursor.hotSpot.y <= cursor.logicalSize.height,
                    "Out-of-bounds hotSpot in \(pack.id).\(role)"
                )

                for (scaleIndex, scale) in defaultScales.enumerated() {
                    let image = cursor.images[scaleIndex]
                    let expectedWidth = Int(cursor.logicalSize.width.rounded()) * Int(scale)
                    let expectedHeight = Int(cursor.logicalSize.height.rounded()) * Int(scale) * expectedFrames
                    precondition(
                        image.width == expectedWidth && image.height == expectedHeight,
                        "Dimension mismatch for \(pack.id).\(role) @\(Int(scale))x: got \(image.width)x\(image.height), expected \(expectedWidth)x\(expectedHeight)"
                    )
                    precondition(
                        hasVisiblePixels(image, minimumCount: 25),
                        "Cursor \(pack.id).\(role) @\(Int(scale))x has fewer than 25 visible pixels"
                    )
                }
            }
        }

        // Verify Reduced Motion forces single static frame with frameDuration == 0.
        guard let amanita = BuiltinCursorPacks.pack(id: "builtin.amanita") else {
            preconditionFailure("Missing builtin.amanita")
        }
        let reducedAmanita = renderPack(amanita, reducedMotion: true, scales: defaultScales)
        precondition(reducedAmanita.count == CursorPackRole.allCases.count)
        for (role, cursor) in reducedAmanita {
            precondition(cursor.frameCount == 1 && cursor.frameDuration == 0, "Reduced motion did not flatten \(role)")
            for (scaleIndex, scale) in defaultScales.enumerated() {
                let image = cursor.images[scaleIndex]
                precondition(
                    image.height == Int(cursor.logicalSize.height.rounded()) * Int(scale),
                    "Reduced motion strip height mismatch for \(role)"
                )
                precondition(hasVisiblePixels(image, minimumCount: 25))
            }
        }

        // Verify seamless loop endpoints (phase 0 == phase 1) on hue-shifting theme.
        guard let cyberpunk = BuiltinCursorPacks.pack(id: "builtin.cyberpunk_rgb") else {
            preconditionFailure("Missing builtin.cyberpunk_rgb")
        }
        for role in CursorPackRole.allCases {
            guard let glyph = cyberpunk.glyph(for: role),
                  let frame0 = renderPreviewFrame(glyph: glyph, palette: cyberpunk.palette, phase: 0, pixelSize: 64),
                  let frame1 = renderPreviewFrame(glyph: glyph, palette: cyberpunk.palette, phase: 1, pixelSize: 64),
                  let bytes0 = pixelBytes(of: frame0),
                  let bytes1 = pixelBytes(of: frame1)
            else {
                preconditionFailure("Failed to render cyberpunk endpoint preview for \(role)")
            }
            precondition(bytes0 == bytes1, "Animation endpoints phase=0 and phase=1 diverged for \(role)")
        }

        // Verify transparent glyphs are rejected and malformed bezier / oversized roundedRect radii render safely.
        let transparentGlyph = CursorGlyphRecipe(
            role: .arrow,
            width: 32,
            height: 36,
            hotSpotX: 4,
            hotSpotY: 3,
            contrastRim: true,
            layers: [
                CursorVectorLayer(
                    shape: .roundedRect(x: 4, y: 4, width: 12, height: 12, radius: 999),
                    fill: .solid("#FF0000"),
                    opacity: 0
                )
            ]
        )
        let dummyPalette = amanita.palette
        precondition(
            renderStrip(glyph: transparentGlyph, palette: dummyPalette, frameCount: 1, fps: 0, reducedMotion: true) == nil,
            "Transparent glyph must be rejected"
        )
        let transparentPack = CursorPack(
            id: "custom.transparent_check",
            name: "Transparent Check",
            summary: "Check",
            source: .builtin,
            palette: dummyPalette,
            animated: false,
            frameCount: 1,
            fps: 16,
            glyphs: [transparentGlyph]
        )
        precondition(renderPack(transparentPack, reducedMotion: false).isEmpty, "renderPack must reject transparent glyphs")

        let defensiveEdgeGlyph = CursorGlyphRecipe(
            role: .arrow,
            width: 32,
            height: 36,
            hotSpotX: 4,
            hotSpotY: 3,
            contrastRim: true,
            layers: [
                CursorVectorLayer(
                    shape: .bezierPath(commands: [
                        .lineTo(4, 4),
                        .lineTo(18, 12),
                        .quadTo(cx: 12, cy: 18, x: 8, y: 26),
                        .curveTo(c1x: 6, c1y: 20, c2x: 4, c2y: 12, x: 4, y: 4),
                        .close,
                    ]),
                    fill: .solid("#FFFFFF"),
                    stroke: CursorStroke(color: "#FFFFFF", width: 1.5, rounded: true)
                ),
                CursorVectorLayer(
                    shape: .roundedRect(x: 10, y: 12, width: 10, height: 8, radius: 100),
                    fill: .solid("#000000")
                ),
            ]
        )
        guard let defensiveRendered = renderStrip(
            glyph: defensiveEdgeGlyph,
            palette: CursorPackPalette(
                primary: "#FFFFFF",
                secondary: "#DDDDDD",
                accent: "#000000",
                outline: "#FFFFFF",
                glow: "#00000044"
            ),
            frameCount: 1,
            fps: 0,
            reducedMotion: true
        ) else {
            preconditionFailure("Defensive bezier/roundedRect glyph failed to render")
        }
        precondition(defensiveRendered.images.allSatisfy { hasVisiblePixels($0, minimumCount: 25) })

        // Verify top-to-bottom sprite strip frame order and top-left y-down orientation.
        let stripOrientationGlyph = CursorGlyphRecipe(
            role: .arrow,
            width: 20,
            height: 20,
            hotSpotX: 2,
            hotSpotY: 2,
            contrastRim: false,
            layers: [
                CursorVectorLayer(
                    shape: .roundedRect(x: 1, y: 1, width: 6, height: 6, radius: 0),
                    fill: .solid("#FF0000"),
                    animations: [.bob(dx: 0, dy: 10, phaseOffset: 0, cycles: 1)]
                )
            ]
        )
        guard let stripCheck = renderStrip(
            glyph: stripOrientationGlyph,
            palette: dummyPalette,
            frameCount: 4,
            fps: 16,
            reducedMotion: false,
            scales: [1]
        ),
              let stripImage = stripCheck.images.first,
              let stripBytes = pixelBytes(of: stripImage)
        else {
            preconditionFailure("Strip orientation verification failed to render")
        }
        precondition(stripImage.width == 20 && stripImage.height == 80)
        // Frame 0 (rows 0..<20, phase 0, dy = 0): square at y = 1..<7 must be opaque; y = 11..<17 transparent.
        let frame0TopAlpha = stripBytes[(4 * 20 + 4) * 4 + 3]
        let frame0BottomAlpha = stripBytes[(14 * 20 + 4) * 4 + 3]
        // Frame 1 (rows 20..<40, phase 0.25, dy = +10): square shifts downward to y = 11..<17 inside band 1 (row 34).
        let frame1TopAlpha = stripBytes[(24 * 20 + 4) * 4 + 3]
        let frame1BottomAlpha = stripBytes[(34 * 20 + 4) * 4 + 3]
        precondition(
            frame0TopAlpha > 200 && frame0BottomAlpha == 0 && frame1TopAlpha == 0 && frame1BottomAlpha > 200,
            "Sprite strip orientation or top-to-bottom frame order is inverted"
        )

        // Finding 1 check: contrastRim: true with only empty/zero-width/zero-alpha layers must NOT draw phantom rim.
        let nonRenderingLayers: [CursorVectorLayer] = [
            CursorVectorLayer(shape: .roundedRect(x: 4, y: 4, width: 16, height: 16, radius: 2)),
            CursorVectorLayer(
                shape: .roundedRect(x: 4, y: 4, width: 16, height: 16, radius: 2),
                stroke: CursorStroke(color: "#FFFFFF", width: 0)
            ),
            CursorVectorLayer(
                shape: .roundedRect(x: 4, y: 4, width: 16, height: 16, radius: 2),
                fill: .solid("#FFFFFF00"),
                stroke: CursorStroke(color: "#00000000", width: 2)
            ),
        ]
        for emptyLayer in nonRenderingLayers {
            let emptyGlyph = CursorGlyphRecipe(
                role: .arrow,
                width: 24,
                height: 24,
                hotSpotX: 4,
                hotSpotY: 4,
                contrastRim: true,
                layers: [emptyLayer]
            )
            precondition(
                renderStrip(glyph: emptyGlyph, palette: dummyPalette, frameCount: 1, fps: 16, reducedMotion: true) == nil,
                "Non-rendering layer with contrastRim: true drew a phantom rim"
            )
        }

        // Finding 2 check: .orbit uses centerX/centerY relative to shape bounding-box center (handles shapes at (0,0)).
        let originOrbitGlyph = CursorGlyphRecipe(
            role: .wait,
            width: 32,
            height: 32,
            hotSpotX: 16,
            hotSpotY: 16,
            contrastRim: false,
            layers: [
                CursorVectorLayer(
                    shape: .roundedRect(x: -2, y: -2, width: 4, height: 4, radius: 0),
                    fill: .solid("#00FF00"),
                    animations: [.orbit(centerX: 16, centerY: 16, rx: 6, ry: 6, phaseOffset: 0, turns: 1)]
                )
            ]
        )
        guard let orbit0 = renderPreviewFrame(glyph: originOrbitGlyph, palette: dummyPalette, phase: 0, pixelSize: 32),
              let orbit0Bytes = pixelBytes(of: orbit0),
              let orbitQ = renderPreviewFrame(glyph: originOrbitGlyph, palette: dummyPalette, phase: 0.25, pixelSize: 32),
              let orbitQBytes = pixelBytes(of: orbitQ)
        else {
            preconditionFailure("Origin-authored orbit glyph failed to render")
        }
        // At phase 0: center lands at (16 + 6, 16) = (22, 16). At phase 0.25: center lands at (16, 22).
        precondition(orbit0Bytes[(16 * 32 + 22) * 4 + 3] > 200, "Orbit shape did not translate to centerX + rx")
        precondition(orbit0Bytes[(0 * 32 + 0) * 4 + 3] == 0 && orbit0Bytes[(0 * 32 + 6) * 4 + 3] == 0,
                     "Orbit shape remained near origin instead of orbiting around centerX/centerY")
        precondition(orbitQBytes[(22 * 32 + 16) * 4 + 3] > 200 && orbitQBytes[(16 * 32 + 22) * 4 + 3] == 0,
                     "Orbit shape did not advance cleanly around centerX/centerY")

        // Built-in amanita wait spores remain symmetrically centered around (14, 14) at phase 0.
        if let amanitaWait = amanita.glyph(for: .wait),
           let waitFrame = renderPreviewFrame(glyph: amanitaWait, palette: amanita.palette, phase: 0, pixelSize: 28),
           let waitBytes = pixelBytes(of: waitFrame) {
            // Spore at phaseOffset 0 lands at (14 + 8.5, 14) = (22.5, 14); check (22, 14) is visible.
            precondition(waitBytes[(14 * 28 + 22) * 4 + 3] > 180, "Built-in amanita wait spore drifted from orbit")
        }

        // Finding 3 check: NaN / .infinity values never promote to 1.0 or leak into CGContext.
        let rectShape = CursorShape.roundedRect(x: 4, y: 4, width: 14, height: 14, radius: 2)
        let nonFiniteLayers: [CursorVectorLayer] = [
            CursorVectorLayer(shape: rectShape, fill: .solid("#FF0000"), opacity: .nan),
            CursorVectorLayer(shape: rectShape, fill: .solid("#FF0000"), opacity: .infinity),
            CursorVectorLayer(
                shape: rectShape,
                fill: .solid("#FF0000"),
                animations: [.pulseOpacity(minAlpha: .nan, maxAlpha: 1, phaseOffset: 0, cycles: 1)]
            ),
            CursorVectorLayer(
                shape: rectShape,
                fill: .solid("#FF0000"),
                animations: [.pulseOpacity(minAlpha: 0.4, maxAlpha: 1, phaseOffset: .infinity, cycles: 1)]
            ),
            CursorVectorLayer(
                shape: rectShape,
                fill: .solid("#FF0000"),
                animations: [.pulseScale(pivotX: 10, pivotY: 10, minScale: .nan, maxScale: 1.2, phaseOffset: 0, cycles: 1)]
            ),
            CursorVectorLayer(
                shape: rectShape,
                stroke: CursorStroke(color: "#FF0000", width: .infinity)
            ),
            CursorVectorLayer(
                shape: rectShape,
                fill: .linearGradient(x1: .nan, y1: 0, x2: 14, y2: 14, stops: [
                    CursorColorStop(location: 0, color: "#FF0000"),
                    CursorColorStop(location: 1, color: "#00FF00"),
                ])
            ),
            CursorVectorLayer(
                shape: rectShape,
                fill: .radialGradient(cx: 10, cy: 10, radius: .infinity, stops: [
                    CursorColorStop(location: 0, color: "#FF0000"),
                    CursorColorStop(location: 1, color: "#00FF00"),
                ])
            ),
        ]
        for badLayer in nonFiniteLayers {
            let badGlyph = CursorGlyphRecipe(
                role: .arrow,
                width: 24,
                height: 24,
                hotSpotX: 4,
                hotSpotY: 4,
                contrastRim: true,
                layers: [badLayer]
            )
            precondition(
                renderStrip(glyph: badGlyph, palette: dummyPalette, frameCount: 1, fps: 16, reducedMotion: true) == nil,
                "Non-finite layer attribute was promoted instead of rejected"
            )
        }
        let cleanNoGlow = CursorGlyphRecipe(
            role: .arrow,
            width: 24,
            height: 24,
            hotSpotX: 4,
            hotSpotY: 4,
            contrastRim: false,
            layers: [CursorVectorLayer(shape: rectShape, fill: .solid("#FF0000"))]
        )
        let badGlow = CursorGlyphRecipe(
            role: .arrow,
            width: 24,
            height: 24,
            hotSpotX: 4,
            hotSpotY: 4,
            contrastRim: false,
            layers: [
                CursorVectorLayer(
                    shape: rectShape,
                    fill: .solid("#FF0000"),
                    glow: CursorGlow(color: "#00FF00", blur: .nan, offsetX: .nan, offsetY: .infinity)
                )
            ]
        )
        if let imgClean = renderPreviewFrame(glyph: cleanNoGlow, palette: dummyPalette, phase: 0, pixelSize: 24),
           let imgBadGlow = renderPreviewFrame(glyph: badGlow, palette: dummyPalette, phase: 0, pixelSize: 24),
           let b1 = pixelBytes(of: imgClean),
           let b2 = pixelBytes(of: imgBadGlow) {
            precondition(b1 == b2, "Non-finite glow attributes leaked into rendering")
        } else {
            preconditionFailure("Failed to verify non-finite glow guard")
        }

        // Finding 4 check: fps is clamped to WindowServer 12...24 bounds for animated strips.
        guard let lowFPS = renderStrip(glyph: stripOrientationGlyph, palette: dummyPalette, frameCount: 8, fps: 1, reducedMotion: false, scales: [1]),
              let highFPS = renderStrip(glyph: stripOrientationGlyph, palette: dummyPalette, frameCount: 8, fps: 120, reducedMotion: false, scales: [1]),
              let nanFPS = renderStrip(glyph: stripOrientationGlyph, palette: dummyPalette, frameCount: 8, fps: .nan, reducedMotion: false, scales: [1])
        else {
            preconditionFailure("FPS clamping checks failed to render")
        }
        precondition(abs(lowFPS.frameDuration - CGFloat(1.0 / 12.0)) < 1e-6, "fps=1 must clamp to 12")
        precondition(abs(highFPS.frameDuration - CGFloat(1.0 / 24.0)) < 1e-6, "fps=120 must clamp to 24")
        precondition(
            nanFPS.frameDuration >= CGFloat(1.0 / 24.0) - 1e-6 && nanFPS.frameDuration <= CGFloat(1.0 / 12.0) + 1e-6,
            "Non-finite fps must default within 12...24"
        )

        // Verify Tahoe 96x96 top-left canvas padding preserves multi-frame orientation, hotSpot alignment, and WindowServer limits.
        guard let paddedStripCheck = padStripImages(
            logicalSize: stripCheck.logicalSize,
            frameCount: stripCheck.frameCount,
            images: stripCheck.images,
            minimumCanvas: tahoeMinimumCanvasPoints
        ),
              let padded1x = paddedStripCheck.images.first,
              let paddedBytes = pixelBytes(of: padded1x)
        else {
            preconditionFailure("Tahoe padding verification failed to render")
        }
        precondition(paddedStripCheck.size == CGSize(width: 96, height: 96))
        precondition(padded1x.width == 96 && padded1x.height == 96 * 4)
        // Frame 0: top-left square at (4, 4) opaque; (4, 14) transparent; padded area (50, 50) transparent.
        precondition(paddedBytes[(4 * 96 + 4) * 4 + 3] > 200, "Padded frame 0 artwork drifted from top-left")
        precondition(paddedBytes[(14 * 96 + 4) * 4 + 3] == 0, "Padded frame 0 bottom region unexpectedly opaque")
        precondition(paddedBytes[(50 * 96 + 50) * 4 + 3] == 0, "Padded frame 0 padding area must stay transparent")
        // Frame 1 (rows 96..<192): square shifted down by +10 sits at row 96 + 14 = 110, x = 4; row 96 + 4 = 100 transparent.
        precondition(paddedBytes[(100 * 96 + 4) * 4 + 3] == 0, "Padded frame 1 top region unexpectedly opaque")
        precondition(paddedBytes[(110 * 96 + 4) * 4 + 3] > 200, "Padded frame 1 artwork drifted from top-left band")
        precondition(paddedBytes[(150 * 96 + 50) * 4 + 3] == 0, "Padded frame 1 padding area must stay transparent")

        // Verify 18-frame (Cyberpunk RGB) and 24-frame (max) padded multi-scale strips stay within WindowServer strip limits.
        if let cyberArrow = renderPack(cyberpunk, reducedMotion: false, scales: defaultScales)[.arrow],
           let cyberPadded = padStripImages(
               logicalSize: cyberArrow.logicalSize,
               frameCount: cyberArrow.frameCount,
               images: cyberArrow.images
           ) {
            precondition(cyberPadded.size == CGSize(width: 96, height: 96))
            precondition(cyberPadded.images.count == defaultScales.count)
            precondition(cyberPadded.images.allSatisfy { $0.height <= tahoeMaxStripHeightPixels })
            let totalCyberPixels = cyberPadded.images.reduce(0) { $0 + $1.width * $1.height }
            precondition(totalCyberPixels <= tahoeMaxTotalPixels)
        } else {
            preconditionFailure("Cyberpunk 18-frame Tahoe padding failed")
        }

        guard let maxFrameStrip = renderStrip(
            glyph: stripOrientationGlyph,
            palette: dummyPalette,
            frameCount: 24,
            fps: 24,
            reducedMotion: false,
            scales: defaultScales
        ),
              let maxPadded = padStripImages(
                  logicalSize: maxFrameStrip.logicalSize,
                  frameCount: maxFrameStrip.frameCount,
                  images: maxFrameStrip.images
              )
        else {
            preconditionFailure("24-frame Tahoe padding failed")
        }
        precondition(maxPadded.size == CGSize(width: 96, height: 96))
        precondition(maxPadded.images.count == defaultScales.count)
        precondition(maxPadded.images.allSatisfy { $0.height <= tahoeMaxStripHeightPixels })
        precondition(maxPadded.images.reduce(0) { $0 + $1.width * $1.height } <= tahoeMaxTotalPixels)

        verifyRasterInvariants()
    }

    /// Builds a normalized v2 synthetic designer raster pack with `256×256` PNGs for the 4 core roles.
    static func makeSyntheticRasterPack(monochrome: Bool = false) -> CursorPack {
        let palette = monochrome
            ? CursorPackPalette(
                primary: "#F2F4F7",
                secondary: "#C4CBD4",
                accent: "#FFFFFF",
                outline: "#1B1F26",
                glow: "#D8DEE966"
            )
            : CursorPackPalette(
                primary: "#DCE7FA",
                secondary: "#2E6BFF",
                accent: "#F2A93B",
                outline: "#161B26",
                glow: "#4F86FF88"
            )
        let sampledInkColors = monochrome
            ? ["#F2F4F7", "#CFD5DE", "#9AA2AE", "#FFFFFF"]
            : ["#3E7BFF", "#F2A93B", "#5E92FF", "#2E6BFF"]

        let arrowPNG = makeSyntheticRasterArrowPNG(monochrome: monochrome)
        let handPNG = makeSyntheticRasterHandPNG(monochrome: monochrome)
        let iBeamPNG = makeSyntheticRasterIBeamPNG(monochrome: monochrome)
        let waitPNG = makeSyntheticRasterWaitPNG(monochrome: monochrome)

        let raw = CursorPack(
            schemaVersion: CursorPack.rasterSchemaVersion,
            id: monochrome ? "custom.synthetic_mono_raster" : "custom.synthetic_designer_raster",
            name: monochrome ? "Silver Ceramic" : "Porcelain Gold",
            summary: monochrome ? "Monochrome raster fixture" : "Synthetic designer raster pack",
            source: .generated(
                prompt: monochrome ? "Silver ceramic cursors" : "Porcelain and brushed gold cursors",
                createdAt: Date(timeIntervalSince1970: 1_760_000_000)
            ),
            palette: palette,
            animated: true,
            frameCount: 16,
            fps: 16,
            glyphs: [
                CursorGlyphRecipe(
                    role: .arrow,
                    width: 24,
                    height: 24,
                    hotSpotX: 5.0,
                    hotSpotY: 4.0,
                    contrastRim: true,
                    layers: [],
                    raster: CursorRasterGlyph(
                        pngData: arrowPNG,
                        animationPreset: .sheenAndSway,
                        sparkMotes: true
                    )
                ),
                CursorGlyphRecipe(
                    role: .pointingHand,
                    width: 24,
                    height: 24,
                    hotSpotX: 10.9,
                    hotSpotY: 3.9,
                    contrastRim: true,
                    layers: [],
                    raster: CursorRasterGlyph(
                        pngData: handPNG,
                        animationPreset: .sheenAndSway,
                        sparkMotes: false
                    )
                ),
                CursorGlyphRecipe(
                    role: .iBeam,
                    width: 22,
                    height: 22,
                    hotSpotX: 11.0,
                    hotSpotY: 11.0,
                    contrastRim: true,
                    layers: [],
                    raster: CursorRasterGlyph(
                        pngData: iBeamPNG,
                        animationPreset: .pulseAndSheen,
                        sparkMotes: false
                    )
                ),
                CursorGlyphRecipe(
                    role: .wait,
                    width: 22,
                    height: 22,
                    hotSpotX: 11.0,
                    hotSpotY: 11.0,
                    contrastRim: true,
                    layers: [],
                    raster: CursorRasterGlyph(
                        pngData: waitPNG,
                        animationPreset: .spinAndPulse,
                        sparkMotes: false
                    )
                ),
            ],
            sampledInkColors: sampledInkColors
        )

        do {
            return try CursorPackValidator.validateAndNormalize(raw)
        } catch {
            preconditionFailure("Synthetic raster pack failed validation: \(error)")
        }
    }

    private static func verifyRasterInvariants() {
        let rasterPack = makeSyntheticRasterPack(monochrome: false)
        precondition(rasterPack.schemaVersion == CursorPack.rasterSchemaVersion, "Expected raster schemaVersion 2")
        precondition(rasterPack.glyphs.count == CursorPackRole.allCases.count, "Expected all 9 normalized roles")

        let rendered = renderPack(rasterPack, reducedMotion: false, scales: defaultScales)
        precondition(
            rendered.count == CursorPackRole.allCases.count,
            "Raster pack must render all 9 cursor roles, got \(rendered.count)"
        )

        let expectedDuration = CGFloat(1.0 / 16.0)
        for role in CursorPackRole.allCases {
            guard let cursor = rendered[role] else {
                preconditionFailure("Missing rendered raster role \(role.rawValue)")
            }
            precondition(cursor.frameCount == 16, "Expected 16 frames for raster pack role \(role.rawValue)")
            precondition(
                abs(cursor.frameDuration - expectedDuration) < 1e-6,
                "Expected 1/16 frameDuration for raster pack role \(role.rawValue)"
            )
            precondition(cursor.images.count == defaultScales.count)
            for (scaleIndex, scale) in defaultScales.enumerated() {
                let image = cursor.images[scaleIndex]
                let expectedW = Int(cursor.logicalSize.width.rounded()) * Int(scale)
                let expectedH = Int(cursor.logicalSize.height.rounded()) * Int(scale) * 16
                precondition(
                    image.width == expectedW && image.height == expectedH,
                    "Raster strip dimension mismatch for \(role.rawValue) @\(Int(scale))x"
                )
                precondition(
                    hasVisiblePixels(image, minimumCount: 25),
                    "Raster strip \(role.rawValue) @\(Int(scale))x has fewer than 25 visible pixels"
                )
            }

            guard let padded = padStripImages(
                logicalSize: cursor.logicalSize,
                frameCount: cursor.frameCount,
                images: cursor.images,
                minimumCanvas: tahoeMinimumCanvasPoints
            ) else {
                preconditionFailure("Tahoe 96x96 padding failed for raster role \(role.rawValue)")
            }
            precondition(padded.size == CGSize(width: 96, height: 96))
            precondition(padded.images.count == defaultScales.count)
            precondition(padded.images.allSatisfy { $0.height <= tahoeMaxStripHeightPixels })
            precondition(padded.images.allSatisfy { hasVisiblePixels($0, minimumCount: 25) })
        }

        // Verify Reduced Motion collapses every role to 1 frame with frameDuration == 0.
        let reducedRaster = renderPack(rasterPack, reducedMotion: true, scales: defaultScales)
        precondition(reducedRaster.count == CursorPackRole.allCases.count)
        for (role, cursor) in reducedRaster {
            precondition(cursor.frameCount == 1 && cursor.frameDuration == 0, "Reduced motion did not collapse \(role)")
            precondition(cursor.images.allSatisfy { hasVisiblePixels($0, minimumCount: 25) })
        }

        // Verify exact byte equality (phase 0 == phase 1) and active mid-loop motion for all 4 raster roles.
        let coreRasterRoles: [(CursorPackRole, CGFloat)] = [
            (.arrow, 0.25),
            (.pointingHand, 0.25),
            (.iBeam, 0.35),
            (.wait, 0.25),
        ]
        for (role, activePhase) in coreRasterRoles {
            guard let glyph = rasterPack.glyph(for: role),
                  let frame0 = renderPreviewFrame(glyph: glyph, palette: rasterPack.palette, phase: 0, pixelSize: 64),
                  let frame1 = renderPreviewFrame(glyph: glyph, palette: rasterPack.palette, phase: 1, pixelSize: 64),
                  let frameMid = renderPreviewFrame(glyph: glyph, palette: rasterPack.palette, phase: activePhase, pixelSize: 64),
                  let bytes0 = pixelBytes(of: frame0),
                  let bytes1 = pixelBytes(of: frame1),
                  let bytesMid = pixelBytes(of: frameMid)
            else {
                preconditionFailure("Failed to render raster preview endpoints for \(role.rawValue)")
            }
            precondition(bytes0 == bytes1, "Raster phase=0 and phase=1 endpoints diverged for \(role.rawValue)")
            precondition(bytes0 != bytesMid, "Raster animation did not change pixels at phase=\(activePhase) for \(role.rawValue)")
        }

        // Verify stationary hotspot invariant across all 16 frames of .arrow .sheenAndSway at 2x.
        guard let arrowGlyph = rasterPack.glyph(for: .arrow),
              let arrowStrip2x = renderStrip(
                  glyph: arrowGlyph,
                  palette: rasterPack.palette,
                  frameCount: 16,
                  fps: 16,
                  reducedMotion: false,
                  scales: [2]
              ),
              let stripImg2x = arrowStrip2x.images.first,
              let stripBytes2x = pixelBytes(of: stripImg2x)
        else {
            preconditionFailure("Failed to render 2x arrow strip for stationary hotspot verification")
        }
        let stripW = stripImg2x.width
        let bandH = stripImg2x.height / 16
        let hotX = Int((arrowGlyph.hotSpotX * 2).rounded())
        let hotY = Int((arrowGlyph.hotSpotY * 2).rounded())
        for frameIndex in 0..<16 {
            let row = frameIndex * bandH + hotY
            let alpha = stripBytes2x[(row * stripW + hotX) * 4 + 3]
            precondition(
                alpha >= 180,
                "Stationary hotspot invariant failed at frame \(frameIndex) (\(hotX),\(hotY)): alpha=\(alpha)"
            )
        }

        // Verify exact byte equality (phase 0 == phase 1) and active motion for every non-static raster preset.
        if let templateArrow = rasterPack.glyph(for: .arrow), let templateRaster = templateArrow.raster {
            for preset in CursorRasterAnimationPreset.allCases where preset != .none {
                var probeGlyph = templateArrow
                probeGlyph.raster = CursorRasterGlyph(
                    pngData: templateRaster.pngData,
                    animationPreset: preset,
                    sparkMotes: false
                )
                let probePhase: CGFloat = (preset == .bladeGlint) ? 0.30 : (preset == .pulseAndSheen ? 0.35 : 0.25)
                guard let frame0 = renderPreviewFrame(glyph: probeGlyph, palette: rasterPack.palette, phase: 0, pixelSize: 64),
                      let frame1 = renderPreviewFrame(glyph: probeGlyph, palette: rasterPack.palette, phase: 1, pixelSize: 64),
                      let frameMid = renderPreviewFrame(glyph: probeGlyph, palette: rasterPack.palette, phase: probePhase, pixelSize: 64),
                      let bytes0 = pixelBytes(of: frame0),
                      let bytes1 = pixelBytes(of: frame1),
                      let bytesMid = pixelBytes(of: frameMid)
                else {
                    preconditionFailure("Failed to render raster preset \(preset.rawValue)")
                }
                precondition(bytes0 == bytes1, "Raster preset \(preset.rawValue) phase=0 and phase=1 endpoints diverged")
                precondition(bytes0 != bytesMid, "Raster preset \(preset.rawValue) did not change pixels at phase=\(probePhase)")
            }
        }

        // Verify non-square raster PNG fixture renders aspect-fitted without crashing or distortion.
        let widePNG = makeNonSquareTestPNG(width: 128, height: 64)
        let nonSquareGlyph = CursorGlyphRecipe(
            role: .arrow,
            width: 36,
            height: 36,
            hotSpotX: 18,
            hotSpotY: 18,
            contrastRim: false,
            layers: [],
            raster: CursorRasterGlyph(pngData: widePNG, animationPreset: .none, sparkMotes: false)
        )
        guard let wideStrip = renderStrip(
            glyph: nonSquareGlyph,
            palette: rasterPack.palette,
            frameCount: 16,
            fps: 16,
            reducedMotion: false,
            scales: [1]
        ),
              let wideImage = wideStrip.images.first,
              let wideBytes = pixelBytes(of: wideImage),
              let widePreview = renderPreviewFrame(glyph: nonSquareGlyph, palette: rasterPack.palette, phase: 0, pixelSize: 64)
        else {
            preconditionFailure("Non-square raster fixture failed to render")
        }
        precondition(wideStrip.frameCount == 1 && wideStrip.frameDuration == 0)
        precondition(hasVisiblePixels(wideImage, minimumCount: 25))
        precondition(hasVisiblePixels(widePreview, minimumCount: 25))
        // 128x64 aspect-fits inside 36x36 as 36x18 centered at y in [9, 27): top/bottom margins stay transparent.
        let centerAlpha = wideBytes[(18 * 36 + 18) * 4 + 3]
        let topMarginAlpha = wideBytes[(2 * 36 + 18) * 4 + 3]
        let bottomMarginAlpha = wideBytes[(33 * 36 + 18) * 4 + 3]
        precondition(
            centerAlpha >= 200 && topMarginAlpha == 0 && bottomMarginAlpha == 0,
            "Non-square raster glyph stretched instead of aspect-fitting: center=\(centerAlpha), top=\(topMarginAlpha), bottom=\(bottomMarginAlpha)"
        )

        // Verify adaptive contrast rim adapts to light, dark, and mid-tone perimeters.
        let lightSquarePNG = drawTopLeftPNG(width: 64, height: 64) { ctx in
            ctx.setFillColor(CGColor(srgbRed: 0.98, green: 0.98, blue: 0.99, alpha: 1.0))
            ctx.fill(CGRect(x: 16, y: 16, width: 32, height: 32))
        }
        let darkSquarePNG = drawTopLeftPNG(width: 64, height: 64) { ctx in
            ctx.setFillColor(CGColor(srgbRed: 0.05, green: 0.06, blue: 0.09, alpha: 1.0))
            ctx.fill(CGRect(x: 16, y: 16, width: 32, height: 32))
        }
        let midSquarePNG = drawTopLeftPNG(width: 64, height: 64) { ctx in
            ctx.setFillColor(CGColor(srgbRed: 0.50, green: 0.55, blue: 0.60, alpha: 1.0))
            ctx.fill(CGRect(x: 16, y: 16, width: 32, height: 32))
        }
        let lightSquareGlyph = CursorGlyphRecipe(
            role: .arrow, width: 32, height: 32, hotSpotX: 16, hotSpotY: 16, contrastRim: true, layers: [],
            raster: CursorRasterGlyph(pngData: lightSquarePNG, animationPreset: .none, sparkMotes: false)
        )
        let darkSquareGlyph = CursorGlyphRecipe(
            role: .arrow, width: 32, height: 32, hotSpotX: 16, hotSpotY: 16, contrastRim: true, layers: [],
            raster: CursorRasterGlyph(pngData: darkSquarePNG, animationPreset: .none, sparkMotes: false)
        )
        let midSquareGlyph = CursorGlyphRecipe(
            role: .arrow, width: 32, height: 32, hotSpotX: 16, hotSpotY: 16, contrastRim: true, layers: [],
            raster: CursorRasterGlyph(pngData: midSquarePNG, animationPreset: .none, sparkMotes: false)
        )
        guard let lightRendered = renderStrip(glyph: lightSquareGlyph, palette: rasterPack.palette, frameCount: 1, fps: 16, reducedMotion: true, scales: [2])?.images.first,
              let lightBytes = pixelBytes(of: lightRendered),
              let darkRendered = renderStrip(glyph: darkSquareGlyph, palette: rasterPack.palette, frameCount: 1, fps: 16, reducedMotion: true, scales: [2])?.images.first,
              let darkBytes = pixelBytes(of: darkRendered),
              let midRendered = renderStrip(glyph: midSquareGlyph, palette: rasterPack.palette, frameCount: 1, fps: 16, reducedMotion: true, scales: [2])?.images.first
        else {
            preconditionFailure("Adaptive contrast rim check failed to render")
        }
        // Sample 1px (0.5 pt @2x) outside top edge (x = 32, y = 15 on 64x64 @2x where square occupies [16..48)).
        let sampleIdx = (15 * 64 + 32) * 4
        let lightHaloR = lightBytes[sampleIdx + 0]
        let lightHaloA = lightBytes[sampleIdx + 3]
        let darkHaloR = darkBytes[sampleIdx + 0]
        let darkHaloA = darkBytes[sampleIdx + 3]
        precondition(
            lightHaloA > 20 && lightHaloR < 40,
            "Light sprite must emit dark contrast hairline (r=\(lightHaloR), a=\(lightHaloA))"
        )
        precondition(
            darkHaloA > 20 && Double(darkHaloR) >= Double(darkHaloA) * 0.85,
            "Dark sprite must emit frosted white contrast hairline (r=\(darkHaloR), a=\(darkHaloA))"
        )
        precondition(hasVisiblePixels(midRendered, minimumCount: 25))

        // Verify corrupt/blank raster PNG data fails safely without crashing.
        let corruptGlyph = CursorGlyphRecipe(
            role: .arrow,
            width: 36,
            height: 36,
            hotSpotX: 6,
            hotSpotY: 6,
            contrastRim: true,
            layers: [],
            raster: CursorRasterGlyph(pngData: Data([1, 2, 3, 4]), animationPreset: .sheenAndSway, sparkMotes: true)
        )
        precondition(
            renderStrip(glyph: corruptGlyph, palette: rasterPack.palette, frameCount: 16, fps: 16, reducedMotion: false) == nil,
            "Corrupt raster PNG data must return nil"
        )
        precondition(
            renderPreviewFrame(glyph: corruptGlyph, palette: rasterPack.palette, phase: 0, pixelSize: 64) == nil,
            "Corrupt raster PNG preview must return nil"
        )
    }

    // MARK: - Synthetic Designer Raster Fixtures

    private static func encodePNG(_ image: CGImage) -> Data {
        guard let data = CFDataCreateMutable(nil, 0),
              let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else {
            preconditionFailure("Unable to allocate PNG encoder")
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            preconditionFailure("Unable to finalize synthetic raster PNG")
        }
        return data as Data
    }

    private static func drawTopLeftPNG(width: Int = 256, height: Int = 256, draw: (CGContext) -> Void) -> Data {
        guard let ctx = makeBitmapContext(width: width, height: height) else {
            preconditionFailure("Unable to allocate synthetic raster bitmap context")
        }
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)
        draw(ctx)
        guard let image = ctx.makeImage() else {
            preconditionFailure("Unable to finalize synthetic raster CGImage")
        }
        return encodePNG(image)
    }

    private static func makeSyntheticRasterArrowPNG(monochrome: Bool) -> Data {
        drawTopLeftPNG { ctx in
            let body = CGMutablePath()
            body.move(to: CGPoint(x: 42, y: 24))
            body.addLine(to: CGPoint(x: 42, y: 188))
            body.addLine(to: CGPoint(x: 88, y: 150))
            body.addLine(to: CGPoint(x: 126, y: 222))
            body.addLine(to: CGPoint(x: 152, y: 210))
            body.addLine(to: CGPoint(x: 114, y: 136))
            body.addLine(to: CGPoint(x: 172, y: 128))
            body.closeSubpath()

            ctx.saveGState()
            ctx.addPath(body)
            ctx.clip()
            let topColor = CGColor(srgbRed: 0.99, green: 0.99, blue: 1.0, alpha: 1.0)
            let bottomColor = monochrome
                ? CGColor(srgbRed: 0.80, green: 0.83, blue: 0.88, alpha: 1.0)
                : CGColor(srgbRed: 0.85, green: 0.90, blue: 0.98, alpha: 1.0)
            if let grad = CGGradient(colorsSpace: sRGBColorSpace, colors: [topColor, bottomColor] as CFArray, locations: [0, 1]) {
                ctx.drawLinearGradient(grad, start: CGPoint(x: 42, y: 24), end: CGPoint(x: 160, y: 220), options: [])
            }
            ctx.restoreGState()

            // Subtle glazed ceramic inner rim highlight (keeps perimeter luminance > 0.62 so adaptive dark rim showcases on #F5F6FA).
            ctx.addPath(body)
            ctx.setStrokeColor(CGColor(srgbRed: 0.86, green: 0.90, blue: 0.96, alpha: 0.92))
            ctx.setLineWidth(3.5)
            ctx.setLineJoin(.round)
            ctx.strokePath()

            // Center inlay facet
            let inlay = CGMutablePath()
            inlay.move(to: CGPoint(x: 60, y: 58))
            inlay.addLine(to: CGPoint(x: 60, y: 146))
            inlay.addLine(to: CGPoint(x: 92, y: 122))
            inlay.addLine(to: CGPoint(x: 134, y: 116))
            inlay.closeSubpath()
            ctx.addPath(inlay)
            ctx.setFillColor(
                monochrome
                    ? CGColor(srgbRed: 0.62, green: 0.66, blue: 0.72, alpha: 0.85)
                    : CGColor(srgbRed: 0.18, green: 0.42, blue: 1.0, alpha: 0.90)
            )
            ctx.fillPath()

            // Accent facet diamond near waist
            let gem = CGMutablePath()
            gem.move(to: CGPoint(x: 98, y: 128))
            gem.addLine(to: CGPoint(x: 108, y: 142))
            gem.addLine(to: CGPoint(x: 98, y: 156))
            gem.addLine(to: CGPoint(x: 88, y: 142))
            gem.closeSubpath()
            ctx.addPath(gem)
            ctx.setFillColor(
                monochrome
                    ? CGColor(srgbRed: 0.95, green: 0.96, blue: 0.98, alpha: 1.0)
                    : CGColor(srgbRed: 0.95, green: 0.66, blue: 0.23, alpha: 1.0)
            )
            ctx.fillPath()
        }
    }

    private static func makeSyntheticRasterHandPNG(monochrome: Bool) -> Data {
        drawTopLeftPNG { ctx in
            let parts: [CGRect] = [
                CGRect(x: 102, y: 26, width: 30, height: 112),
                CGRect(x: 132, y: 82, width: 26, height: 64),
                CGRect(x: 158, y: 94, width: 24, height: 60),
                CGRect(x: 182, y: 110, width: 22, height: 54),
            ]
            ctx.setStrokeColor(CGColor(srgbRed: 0.84, green: 0.88, blue: 0.95, alpha: 0.92))
            ctx.setLineWidth(6.0)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)

            for rect in parts {
                let r = min(rect.width, rect.height) * 0.5
                ctx.addPath(CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil))
                ctx.strokePath()
            }
            let palmRect = CGRect(x: 84, y: 114, width: 120, height: 106)
            ctx.addPath(CGPath(roundedRect: palmRect, cornerWidth: 42, cornerHeight: 42, transform: nil))
            ctx.strokePath()

            // Thumb stroke + fill
            ctx.setLineWidth(30.0)
            ctx.setStrokeColor(CGColor(srgbRed: 0.84, green: 0.88, blue: 0.95, alpha: 0.92))
            ctx.move(to: CGPoint(x: 68, y: 142))
            ctx.addLine(to: CGPoint(x: 98, y: 174))
            ctx.strokePath()
            ctx.setLineWidth(24.0)
            ctx.setStrokeColor(CGColor(srgbRed: 0.97, green: 0.98, blue: 1.0, alpha: 1.0))
            ctx.move(to: CGPoint(x: 68, y: 142))
            ctx.addLine(to: CGPoint(x: 98, y: 174))
            ctx.strokePath()

            ctx.setFillColor(CGColor(srgbRed: 0.97, green: 0.98, blue: 1.0, alpha: 1.0))
            for rect in parts {
                let r = min(rect.width, rect.height) * 0.5
                ctx.addPath(CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil))
                ctx.fillPath()
            }
            ctx.addPath(CGPath(roundedRect: palmRect, cornerWidth: 42, cornerHeight: 42, transform: nil))
            ctx.fillPath()

            let cuffColor = monochrome
                ? CGColor(srgbRed: 0.56, green: 0.60, blue: 0.67, alpha: 1.0)
                : CGColor(srgbRed: 0.18, green: 0.42, blue: 1.0, alpha: 1.0)
            ctx.setFillColor(cuffColor)
            ctx.addPath(CGPath(roundedRect: CGRect(x: 104, y: 190, width: 80, height: 14), cornerWidth: 7, cornerHeight: 7, transform: nil))
            ctx.fillPath()
        }
    }

    private static func makeSyntheticRasterIBeamPNG(monochrome: Bool) -> Data {
        drawTopLeftPNG { ctx in
            let fill = CGColor(srgbRed: 0.97, green: 0.98, blue: 1.0, alpha: 1.0)
            let accent = monochrome
                ? CGColor(srgbRed: 0.58, green: 0.62, blue: 0.69, alpha: 1.0)
                : CGColor(srgbRed: 0.18, green: 0.42, blue: 1.0, alpha: 1.0)
            let edge = CGColor(srgbRed: 0.84, green: 0.88, blue: 0.95, alpha: 0.92)

            let shapes: [CGRect] = [
                CGRect(x: 118, y: 34, width: 20, height: 188),
                CGRect(x: 84, y: 30, width: 88, height: 16),
                CGRect(x: 84, y: 210, width: 88, height: 16),
            ]
            ctx.setStrokeColor(edge)
            ctx.setLineWidth(5.0)
            for rect in shapes {
                let r = min(rect.width, rect.height) * 0.5
                ctx.addPath(CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil))
                ctx.strokePath()
            }
            ctx.setFillColor(fill)
            for rect in shapes {
                let r = min(rect.width, rect.height) * 0.5
                ctx.addPath(CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil))
                ctx.fillPath()
            }
            ctx.setFillColor(accent)
            ctx.addPath(CGPath(roundedRect: CGRect(x: 122, y: 84, width: 12, height: 88), cornerWidth: 6, cornerHeight: 6, transform: nil))
            ctx.fillPath()
        }
    }

    private static func makeSyntheticRasterWaitPNG(monochrome: Bool) -> Data {
        drawTopLeftPNG { ctx in
            let center = CGPoint(x: 128, y: 128)
            let ringRect = CGRect(x: 54, y: 54, width: 148, height: 148)
            ctx.setStrokeColor(CGColor(srgbRed: 0.84, green: 0.88, blue: 0.95, alpha: 0.92))
            ctx.setLineWidth(22)
            ctx.strokeEllipse(in: ringRect)

            ctx.setStrokeColor(CGColor(srgbRed: 0.97, green: 0.98, blue: 1.0, alpha: 1.0))
            ctx.setLineWidth(16)
            ctx.strokeEllipse(in: ringRect)

            let arcColor = monochrome
                ? CGColor(srgbRed: 0.58, green: 0.62, blue: 0.69, alpha: 1.0)
                : CGColor(srgbRed: 0.18, green: 0.42, blue: 1.0, alpha: 1.0)
            ctx.setStrokeColor(arcColor)
            ctx.setLineWidth(12)
            ctx.setLineCap(.round)
            ctx.addArc(center: center, radius: 74, startAngle: -.pi * 0.45, endAngle: .pi * 0.35, clockwise: false)
            ctx.strokePath()

            // Asymmetric 3-point star core so 90-degree rotation is visually distinct.
            let star = CGMutablePath()
            for index in 0..<6 {
                let angle = -Double.pi / 2 + Double(index) * (Double.pi / 3.0)
                let r: Double = (index % 2 == 0) ? 44 : 18
                let pt = CGPoint(x: center.x + cos(angle) * r, y: center.y + sin(angle) * r)
                if index == 0 { star.move(to: pt) } else { star.addLine(to: pt) }
            }
            star.closeSubpath()
            ctx.addPath(star)
            ctx.setFillColor(
                monochrome
                    ? CGColor(srgbRed: 0.82, green: 0.85, blue: 0.90, alpha: 1.0)
                    : CGColor(srgbRed: 0.95, green: 0.66, blue: 0.23, alpha: 1.0)
            )
            ctx.fillPath()
        }
    }

    private static func makeNonSquareTestPNG(width: Int, height: Int) -> Data {
        drawTopLeftPNG(width: width, height: height) { ctx in
            ctx.setFillColor(CGColor(srgbRed: 0.22, green: 0.55, blue: 0.96, alpha: 1.0))
            ctx.fill(CGRect(x: 8, y: 8, width: width - 16, height: height - 16))
        }
    }

    // MARK: - Internal Drawing Helpers

    private static func isValidGlyphGeometry(_ glyph: CursorGlyphRecipe) -> Bool {
        glyph.width.isFinite && glyph.height.isFinite
            && glyph.width > 0 && glyph.height > 0
            && glyph.hotSpotX.isFinite && glyph.hotSpotY.isFinite
            && (glyph.raster != nil || !glyph.layers.isEmpty)
    }

    // MARK: - Raster Rendering & Level 1 "Living Optics"

    private final class DecodedRasterBitmap: @unchecked Sendable {
        let contentDigest: String
        let cgImage: CGImage
        let perimeterLuminance: Double
        let bodyLuminance: Double
        let centroidNormalized: CGPoint

        init(
            contentDigest: String,
            cgImage: CGImage,
            perimeterLuminance: Double,
            bodyLuminance: Double,
            centroidNormalized: CGPoint
        ) {
            self.contentDigest = contentDigest
            self.cgImage = cgImage
            self.perimeterLuminance = perimeterLuminance
            self.bodyLuminance = bodyLuminance
            self.centroidNormalized = centroidNormalized
        }
    }

    private struct SpinDropShadowSpec {
        let blurPx: CGFloat
        let alpha: CGFloat
    }

    /// Cached de-lit albedo and stationary world-space lighting maps for `.spinAndPulse` sprites,
    /// computed once per `(contentDigest, size, rim)` so the light source and drop shadow stay
    /// anchored in screen space instead of spinning with the disc.
    private struct SpinLightingCache {
        let albedoImage: CGImage
        let relightGain: [Float]
        let specularLinearRGB: [Float]
        let hasSpecular: Bool
        let dropShadow: SpinDropShadowSpec?
    }

    private static let srgbToLinearLUT: [Float] = (0..<256).map { i in
        powf(Float(i) / 255.0, 2.2)
    }

    private static let linearToSRGBLUT: [UInt8] = (0..<4096).map { i in
        let v = powf(Float(i) / 4095.0, 1.0 / 2.2)
        return UInt8(min(255, max(0, Int(v * 255.0 + 0.5))))
    }

    private final class PreparedRasterBitmap: @unchecked Sendable {
        let workWidth: Int
        let workHeight: Int
        let workScale: CGFloat
        let auraCenter: CGPoint
        let baseSpriteImage: CGImage
        let rimLayerImage: CGImage?
        let staticRimmedImage: CGImage
        let spinLighting: SpinLightingCache?

        init(
            workWidth: Int,
            workHeight: Int,
            workScale: CGFloat,
            auraCenter: CGPoint,
            baseSpriteImage: CGImage,
            rimLayerImage: CGImage?,
            staticRimmedImage: CGImage,
            spinLighting: SpinLightingCache?
        ) {
            self.workWidth = workWidth
            self.workHeight = workHeight
            self.workScale = workScale
            self.auraCenter = auraCenter
            self.baseSpriteImage = baseSpriteImage
            self.rimLayerImage = rimLayerImage
            self.staticRimmedImage = staticRimmedImage
            self.spinLighting = spinLighting
        }
    }

    private static let decodedRasterCache: NSCache<NSString, DecodedRasterBitmap> = {
        let cache = NSCache<NSString, DecodedRasterBitmap>()
        cache.countLimit = 256
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()

    private static let preparedRasterCache: NSCache<NSString, PreparedRasterBitmap> = {
        let cache = NSCache<NSString, PreparedRasterBitmap>()
        cache.countLimit = 384
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()

    private static func contentDigest(for data: Data) -> String {
        Data(SHA256.hash(data: data)).base64EncodedString()
    }

    private struct DecodedRasterSource {
        let raster: CursorRasterGlyph
        let contentDigest: String
        let cgImage: CGImage
        let perimeterLuminance: Double
        let bodyLuminance: Double
        let centroidNormalized: CGPoint

        init(raster: CursorRasterGlyph, bitmap: DecodedRasterBitmap) {
            self.raster = raster
            self.contentDigest = bitmap.contentDigest
            self.cgImage = bitmap.cgImage
            self.perimeterLuminance = bitmap.perimeterLuminance
            self.bodyLuminance = bitmap.bodyLuminance
            self.centroidNormalized = bitmap.centroidNormalized
        }
    }

    private struct PreparedRasterScaleSprite {
        let source: DecodedRasterSource
        let workWidth: Int
        let workHeight: Int
        let workScale: CGFloat
        let auraCenter: CGPoint
        let baseSpriteImage: CGImage
        let rimLayerImage: CGImage?
        let staticRimmedImage: CGImage
        let spinLighting: SpinLightingCache?

        init(source: DecodedRasterSource, bitmap: PreparedRasterBitmap) {
            self.source = source
            self.workWidth = bitmap.workWidth
            self.workHeight = bitmap.workHeight
            self.workScale = bitmap.workScale
            self.auraCenter = bitmap.auraCenter
            self.baseSpriteImage = bitmap.baseSpriteImage
            self.rimLayerImage = bitmap.rimLayerImage
            self.staticRimmedImage = bitmap.staticRimmedImage
            self.spinLighting = bitmap.spinLighting
        }
    }

    private static func decodeRasterSource(_ raster: CursorRasterGlyph, sizeTier: CursorSizeTier = .standard) -> DecodedRasterSource? {
        let data = raster.pngData(for: sizeTier)
        guard !data.isEmpty else { return nil }

        let digest = contentDigest(for: data)
        let cacheKey = digest as NSString
        if let cached = decodedRasterCache.object(forKey: cacheKey) {
            return DecodedRasterSource(raster: raster, bitmap: cached)
        }

        guard let imageSource = CGImageSourceCreateWithData(data as CFData, nil),
              let decoded = CGImageSourceCreateImageAtIndex(imageSource, 0, nil),
              decoded.width > 0, decoded.height > 0,
              hasVisiblePixels(decoded, minimumCount: 1)
        else {
            return nil
        }

        let width = decoded.width
        let height = decoded.height
        guard let ctx = makeBitmapContext(width: width, height: height),
              let ptr = ctx.data
        else {
            return nil
        }
        ctx.draw(decoded, in: CGRect(x: 0, y: 0, width: width, height: height))

        let bytes = ptr.assumingMemoryBound(to: UInt8.self)
        let step = max(1, min(width, height) / 128)
        let threshold: UInt8 = 64

        var perimLumSum = 0.0
        var perimWeightSum = 0.0
        var allLumSum = 0.0
        var allWeightSum = 0.0
        var centroidXSum = 0.0
        var centroidYSum = 0.0
        var centroidWeightSum = 0.0

        for y in 0..<height {
            let rowOffset = y * width * 4
            for x in 0..<width {
                let offset = rowOffset + x * 4
                let a = bytes[offset + 3]
                guard a >= 16 else { continue }

                let weight = Double(a) / 255.0
                centroidXSum += (Double(x) + 0.5) * weight
                centroidYSum += (Double(y) + 0.5) * weight
                centroidWeightSum += weight

                guard a >= threshold else { continue }
                let da = Double(a)
                let r = min(1.0, Double(bytes[offset + 0]) / da)
                let g = min(1.0, Double(bytes[offset + 1]) / da)
                let b = min(1.0, Double(bytes[offset + 2]) / da)
                let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b

                allLumSum += lum * weight
                allWeightSum += weight

                let isEdgePixel = x < step || x >= width - step || y < step || y >= height - step
                let hasTransparentNeighbor: Bool
                if isEdgePixel {
                    hasTransparentNeighbor = true
                } else {
                    hasTransparentNeighbor =
                        bytes[((y * width + (x - step)) * 4) + 3] < threshold
                        || bytes[((y * width + (x + step)) * 4) + 3] < threshold
                        || bytes[(((y - step) * width + x) * 4) + 3] < threshold
                        || bytes[(((y + step) * width + x) * 4) + 3] < threshold
                }
                if hasTransparentNeighbor {
                    perimLumSum += lum * weight
                    perimWeightSum += weight
                }
            }
        }

        let perimeterLuminance: Double
        if perimWeightSum > 0 {
            perimeterLuminance = perimLumSum / perimWeightSum
        } else if allWeightSum > 0 {
            perimeterLuminance = allLumSum / allWeightSum
        } else {
            perimeterLuminance = 0.5
        }

        let centroidNormalized: CGPoint
        if centroidWeightSum > 0 {
            centroidNormalized = CGPoint(
                x: centroidXSum / (centroidWeightSum * Double(width)),
                y: centroidYSum / (centroidWeightSum * Double(height))
            )
        } else {
            centroidNormalized = CGPoint(x: 0.5, y: 0.5)
        }

        let bodyLuminance = allWeightSum > 0 ? (allLumSum / allWeightSum) : perimeterLuminance

        let bitmap = DecodedRasterBitmap(
            contentDigest: digest,
            cgImage: decoded,
            perimeterLuminance: perimeterLuminance,
            bodyLuminance: bodyLuminance,
            centroidNormalized: centroidNormalized
        )
        decodedRasterCache.setObject(bitmap, forKey: cacheKey, cost: width * height * 4)
        return DecodedRasterSource(raster: raster, bitmap: bitmap)
    }

    private static func prepareRasterScaleSprite(
        source: DecodedRasterSource,
        logicalSize: CGSize,
        contrastRim: Bool,
        rimSpreadMultiplier: Double = 1.0,
        renderScale: CGFloat
    ) -> PreparedRasterScaleSprite? {
        let workScale = max(2.0, min(8.0, renderScale))
        let workWidth = max(1, Int((logicalSize.width * workScale).rounded()))
        let workHeight = max(1, Int((logicalSize.height * workScale).rounded()))
        let actualWorkScale = CGFloat(workWidth) / logicalSize.width

        let isSpin = source.raster.animationPreset == .spinAndPulse
        let preparedKey = "\(source.contentDigest)|\(logicalSize.width.bitPattern)|\(logicalSize.height.bitPattern)|\(contrastRim ? 1 : 0)|\(isSpin ? 1 : 0)|\(rimSpreadMultiplier.bitPattern)|\(workWidth)x\(workHeight)" as NSString
        if let cached = preparedRasterCache.object(forKey: preparedKey) {
            return PreparedRasterScaleSprite(source: source, bitmap: cached)
        }

        let srcW = CGFloat(source.cgImage.width)
        let srcH = CGFloat(source.cgImage.height)
        let fitScale = min(logicalSize.width / srcW, logicalSize.height / srcH)
        let fittedW = srcW * fitScale
        let fittedH = srcH * fitScale
        let fittedRect = CGRect(
            x: (logicalSize.width - fittedW) * 0.5,
            y: (logicalSize.height - fittedH) * 0.5,
            width: fittedW,
            height: fittedH
        )

        let auraCenter = CGPoint(
            x: fittedRect.minX + source.centroidNormalized.x * fittedRect.width,
            y: fittedRect.minY + source.centroidNormalized.y * fittedRect.height
        )

        guard let baseCtx = makeBitmapContext(width: workWidth, height: workHeight),
              let basePtr = baseCtx.data
        else {
            return nil
        }
        baseCtx.interpolationQuality = .high
        let cgDestRect = CGRect(
            x: fittedRect.minX * actualWorkScale,
            y: (logicalSize.height - fittedRect.maxY) * actualWorkScale,
            width: fittedRect.width * actualWorkScale,
            height: fittedRect.height * actualWorkScale
        )
        baseCtx.draw(source.cgImage, in: cgDestRect)
        guard let baseSpriteImage = baseCtx.makeImage() else {
            return nil
        }

        let baseBytes: [UInt8]? = (contrastRim || isSpin)
            ? Array(UnsafeBufferPointer(start: basePtr.assumingMemoryBound(to: UInt8.self), count: workWidth * workHeight * 4))
            : nil

        let rimLayerImage: CGImage?
        if contrastRim, let baseBytes {
            rimLayerImage = buildAdaptiveContrastRim(
                baseBytes: baseBytes,
                baseSprite: baseSpriteImage,
                width: workWidth,
                height: workHeight,
                workScale: actualWorkScale,
                perimeterLuminance: source.perimeterLuminance,
                bodyLuminance: source.bodyLuminance,
                spreadMultiplier: rimSpreadMultiplier,
                includeDropShadow: !isSpin
            )
        } else {
            rimLayerImage = nil
        }

        let spinDropShadow: SpinDropShadowSpec? = (contrastRim && isSpin)
            ? adaptiveRimShadowSpec(
                perimeterLuminance: source.perimeterLuminance,
                bodyLuminance: source.bodyLuminance,
                spreadMultiplier: rimSpreadMultiplier,
                workScale: actualWorkScale
            )
            : nil

        let spinLighting: SpinLightingCache?
        if isSpin, let baseBytes {
            spinLighting = buildSpinLightingCache(
                baseBytes: baseBytes,
                baseSprite: baseSpriteImage,
                width: workWidth,
                height: workHeight,
                dropShadow: spinDropShadow
            )
        } else {
            spinLighting = nil
        }

        let staticRimmedImage: CGImage
        if let rimLayerImage, let compCtx = makeBitmapContext(width: workWidth, height: workHeight) {
            let fullRect = CGRect(x: 0, y: 0, width: workWidth, height: workHeight)
            compCtx.draw(baseSpriteImage, in: fullRect)
            compCtx.setBlendMode(.destinationOver)
            compCtx.draw(rimLayerImage, in: fullRect)
            let rimmed = compCtx.makeImage() ?? baseSpriteImage
            if let spinDropShadow, spinDropShadow.alpha > 0,
               let outCtx = makeBitmapContext(width: workWidth, height: workHeight) {
                let shadowColor = CGColor(srgbRed: 10.0 / 255.0, green: 13.0 / 255.0, blue: 20.0 / 255.0, alpha: spinDropShadow.alpha)
                outCtx.setShadow(
                    offset: CGSize(width: 0, height: -0.7 * actualWorkScale),
                    blur: spinDropShadow.blurPx,
                    color: shadowColor
                )
                outCtx.draw(rimmed, in: fullRect)
                staticRimmedImage = outCtx.makeImage() ?? rimmed
            } else {
                staticRimmedImage = rimmed
            }
        } else {
            staticRimmedImage = baseSpriteImage
        }

        let bitmap = PreparedRasterBitmap(
            workWidth: workWidth,
            workHeight: workHeight,
            workScale: actualWorkScale,
            auraCenter: auraCenter,
            baseSpriteImage: baseSpriteImage,
            rimLayerImage: rimLayerImage,
            staticRimmedImage: staticRimmedImage,
            spinLighting: spinLighting
        )
        let extraCost = isSpin ? (workWidth * workHeight * 16) : 0
        preparedRasterCache.setObject(bitmap, forKey: preparedKey, cost: workWidth * workHeight * 12 + extraCost)
        return PreparedRasterScaleSprite(source: source, bitmap: bitmap)
    }

    private static func adaptiveRimShadowSpec(
        perimeterLuminance: Double,
        bodyLuminance: Double,
        spreadMultiplier: Double,
        workScale: CGFloat
    ) -> SpinDropShadowSpec? {
        let scale = max(0.75, min(2.0, spreadMultiplier))
        let isDarkBorder = perimeterLuminance < 0.42
        let isDarkBodyWithThinRim = bodyLuminance < 0.36 && perimeterLuminance < 0.68
        let blurPt: Double
        let alpha: Double
        if isDarkBorder || isDarkBodyWithThinRim {
            blurPt = 1.2 * scale
            alpha = 0.26
        } else if perimeterLuminance > 0.60 {
            let isAlreadyHighContrast = bodyLuminance < 0.32 && perimeterLuminance > 0.80
            blurPt = 1.2 * scale
            alpha = isAlreadyHighContrast ? 0.24 : 0.30
        } else if bodyLuminance > 0.56 {
            blurPt = 1.2 * scale
            alpha = 0.28
        } else {
            blurPt = 1.1 * scale
            alpha = 0.26
        }
        guard alpha > 0 else { return nil }
        return SpinDropShadowSpec(blurPx: CGFloat(blurPt) * workScale, alpha: CGFloat(alpha))
    }

    private static func buildAdaptiveContrastRim(
        baseBytes: [UInt8],
        baseSprite: CGImage,
        width: Int,
        height: Int,
        workScale: CGFloat,
        perimeterLuminance: Double,
        bodyLuminance: Double,
        spreadMultiplier: Double = 1.0,
        includeDropShadow: Bool = true
    ) -> CGImage? {
        let haloR: Double
        let haloG: Double
        let haloB: Double
        let haloAlpha: Double
        let haloSpreadPt: Double
        let outerHalo: (r: Double, g: Double, b: Double, alpha: Double, spreadPt: Double)?
        let shadowBlurPt: Double?
        let shadowAlpha: Double

        let scale = max(0.75, min(2.0, spreadMultiplier))
        let isDarkBorder = perimeterLuminance < 0.42
        let isDarkBodyWithThinRim = bodyLuminance < 0.36 && perimeterLuminance < 0.68

        if isDarkBorder || isDarkBodyWithThinRim {
            // Dark-edged or dark-bodied sprite (e.g. Winter Pine, Midnight Sparkler, Cyberpunk RGB, Pixel Blade):
            // crisp frosted-white contour like Apple's native macOS cursor + soft outer dark grounding shadow.
            haloR = 1.0
            haloG = 1.0
            haloB = 1.0
            haloAlpha = isDarkBorder ? 0.88 : 0.78
            haloSpreadPt = (isDarkBorder ? 1.05 : 0.92) * scale
            outerHalo = (10.0 / 255.0, 13.0 / 255.0, 20.0 / 255.0, 0.24, haloSpreadPt + 0.50 * scale)
            shadowBlurPt = 1.2 * scale
            shadowAlpha = 0.26
        } else if perimeterLuminance > 0.60 {
            // Light-edged sprite (e.g. Liquid Glass, Frost Crystal, Aurora Prism, Swiss Mono white stroke):
            // crisp obsidian-dark contour + soft drop shadow so it separates cleanly from bright pages.
            let isAlreadyHighContrast = bodyLuminance < 0.32 && perimeterLuminance > 0.80
            haloR = 10.0 / 255.0
            haloG = 13.0 / 255.0
            haloB = 20.0 / 255.0
            haloAlpha = isAlreadyHighContrast ? 0.54 : 0.72
            haloSpreadPt = (isAlreadyHighContrast ? 0.75 : 0.95) * scale
            outerHalo = nil
            shadowBlurPt = 1.2 * scale
            shadowAlpha = isAlreadyHighContrast ? 0.24 : 0.30
        } else {
            // Mid-tone sprite (e.g. Amanita, Peppermint Swirl, Starlight Comet, Sakura):
            // pick inner keyline opposite to body luminance, backed by a delicate opposing outer keyline/shadow.
            if bodyLuminance > 0.56 {
                haloR = 10.0 / 255.0
                haloG = 13.0 / 255.0
                haloB = 20.0 / 255.0
                haloAlpha = 0.64
                haloSpreadPt = 0.88 * scale
                outerHalo = nil
                shadowBlurPt = 1.2 * scale
                shadowAlpha = 0.28
            } else {
                haloR = 1.0
                haloG = 1.0
                haloB = 1.0
                haloAlpha = 0.62
                haloSpreadPt = 0.86 * scale
                outerHalo = (10.0 / 255.0, 13.0 / 255.0, 20.0 / 255.0, 0.26, haloSpreadPt + 0.45 * scale)
                shadowBlurPt = 1.1 * scale
                shadowAlpha = 0.26
            }
        }

        guard let rimCtx = makeBitmapContext(width: width, height: height) else { return nil }
        let fullRect = CGRect(x: 0, y: 0, width: width, height: height)

        if includeDropShadow, let shadowBlurPt, shadowAlpha > 0, let shadowCtx = makeBitmapContext(width: width, height: height) {
            let shadowColor = CGColor(srgbRed: 10.0 / 255.0, green: 13.0 / 255.0, blue: 20.0 / 255.0, alpha: CGFloat(shadowAlpha))
            shadowCtx.saveGState()
            shadowCtx.setShadow(
                offset: CGSize(width: 0, height: -0.7 * workScale),
                blur: CGFloat(shadowBlurPt) * workScale,
                color: shadowColor
            )
            shadowCtx.draw(baseSprite, in: fullRect)
            shadowCtx.restoreGState()
            shadowCtx.setBlendMode(.destinationOut)
            shadowCtx.draw(baseSprite, in: fullRect)
            if let shadowOnly = shadowCtx.makeImage() {
                rimCtx.draw(shadowOnly, in: fullRect)
            }
        }

        if let outerHalo, let outerImage = makeDilatedHaloImage(
            baseBytes: baseBytes,
            width: width,
            height: height,
            spreadPx: outerHalo.spreadPt * Double(workScale),
            red: outerHalo.r,
            green: outerHalo.g,
            blue: outerHalo.b,
            alpha: outerHalo.alpha
        ) {
            rimCtx.draw(outerImage, in: fullRect)
        }

        if let haloImage = makeDilatedHaloImage(
            baseBytes: baseBytes,
            width: width,
            height: height,
            spreadPx: haloSpreadPt * Double(workScale),
            red: haloR,
            green: haloG,
            blue: haloB,
            alpha: haloAlpha
        ) {
            rimCtx.draw(haloImage, in: fullRect)
        }

        return rimCtx.makeImage()
    }

    private static func makeDilatedHaloImage(
        baseBytes: [UInt8],
        width: Int,
        height: Int,
        spreadPx: Double,
        red: Double,
        green: Double,
        blue: Double,
        alpha: Double
    ) -> CGImage? {
        guard width > 0, height > 0,
              baseBytes.count >= width * height * 4,
              spreadPx > 0.05, alpha > 0.001,
              let haloCtx = makeBitmapContext(width: width, height: height),
              let outPtr = haloCtx.data
        else {
            return nil
        }

        let maxRadius = spreadPx + 0.5
        let radCeil = Int(ceil(maxRadius))
        var offsets: [(dx: Int, dy: Int, weight: Double)] = []
        offsets.reserveCapacity((radCeil * 2 + 1) * (radCeil * 2 + 1))
        for dy in -radCeil...radCeil {
            for dx in -radCeil...radCeil {
                if dx == 0 && dy == 0 { continue }
                let dist = hypot(Double(dx), Double(dy))
                if dist <= maxRadius {
                    let weight = min(1.0, max(0.0, maxRadius - dist))
                    if weight > 0.01 {
                        offsets.append((dx, dy, weight))
                    }
                }
            }
        }

        let pixelCount = width * height
        var alphaPlane = [UInt8](repeating: 0, count: pixelCount)
        var bestBuf = [Double](repeating: 0, count: pixelCount)

        var minX = width
        var maxX = -1
        var minY = height
        var maxY = -1
        baseBytes.withUnsafeBufferPointer { src in
            alphaPlane.withUnsafeMutableBufferPointer { alphaDst in
                bestBuf.withUnsafeMutableBufferPointer { bestDst in
                    for y in 0..<height {
                        let rowBase = y * width
                        for x in 0..<width {
                            let i = rowBase + x
                            let a = src[i * 4 + 3]
                            if a > 0 {
                                alphaDst[i] = a
                                bestDst[i] = Double(a)
                                if x < minX { minX = x }
                                if x > maxX { maxX = x }
                                if y < minY { minY = y }
                                if y > maxY { maxY = y }
                            }
                        }
                    }
                }
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }

        // Scatter only from non-empty pixels that are not strictly 8-interior opaque (`255`).
        // An 8-interior opaque pixel is always strictly dominated in Euclidean distance by one of its 8 opaque neighbors.
        alphaPlane.withUnsafeBufferPointer { alphaSrc in
            bestBuf.withUnsafeMutableBufferPointer { bestDst in
                offsets.withUnsafeBufferPointer { offBuf in
                    for sy in minY...maxY {
                        let rowBase = sy * width
                        for sx in minX...maxX {
                            let i = rowBase + sx
                            let sA = alphaSrc[i]
                            if sA == 0 { continue }
                            if sA == 255 && sx > 0 && sx + 1 < width && sy > 0 && sy + 1 < height {
                                let up = i - width
                                let dn = i + width
                                if alphaSrc[up - 1] == 255 && alphaSrc[up] == 255 && alphaSrc[up + 1] == 255
                                    && alphaSrc[i - 1] == 255 && alphaSrc[i + 1] == 255
                                    && alphaSrc[dn - 1] == 255 && alphaSrc[dn] == 255 && alphaSrc[dn + 1] == 255 {
                                    continue
                                }
                            }
                            let dSA = Double(sA)
                            for item in offBuf {
                                let tx = sx + item.dx
                                let ty = sy + item.dy
                                if tx >= 0 && tx < width && ty >= 0 && ty < height {
                                    let ti = ty * width + tx
                                    let contrib = dSA * item.weight
                                    if contrib > bestDst[ti] {
                                        bestDst[ti] = contrib
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        let scanMinX = max(0, minX - radCeil)
        let scanMaxX = min(width - 1, maxX + radCeil)
        let scanMinY = max(0, minY - radCeil)
        let scanMaxY = min(height - 1, maxY + radCeil)

        let outBytes = outPtr.assumingMemoryBound(to: UInt8.self)
        alphaPlane.withUnsafeBufferPointer { alphaSrc in
            bestBuf.withUnsafeBufferPointer { bestSrc in
                for y in scanMinY...scanMaxY {
                    let rowBase = y * width
                    for x in scanMinX...scanMaxX {
                        let i = rowBase + x
                        if alphaSrc[i] == 255 { continue }
                        let outA = UInt8(min(255.0, max(0.0, (bestSrc[i] * alpha).rounded())))
                        if outA == 0 { continue }
                        let centerIdx = i * 4
                        let dOutA = Double(outA)
                        outBytes[centerIdx + 0] = UInt8(min(dOutA, (dOutA * red).rounded()))
                        outBytes[centerIdx + 1] = UInt8(min(dOutA, (dOutA * green).rounded()))
                        outBytes[centerIdx + 2] = UInt8(min(dOutA, (dOutA * blue).rounded()))
                        outBytes[centerIdx + 3] = outA
                    }
                }
            }
        }

        return haloCtx.makeImage()
    }

    private static func drawTopLeftImage(_ image: CGImage, in rect: CGRect, context: CGContext) {
        context.saveGState()
        context.interpolationQuality = .high
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(origin: .zero, size: rect.size))
        context.restoreGState()
    }

    private static func drawPreparedRasterGlyph(
        _ prepared: PreparedRasterScaleSprite,
        logicalSize: CGSize,
        hotSpot: CGPoint,
        palette: CursorPackPalette,
        contrastRim: Bool,
        reducedMotion: Bool,
        phase: Double,
        in context: CGContext
    ) {
        guard let wrappedPhase = normalizedUnitPhase(phase) else { return }
        let preset = prepared.source.raster.animationPreset
        let fullLogicalRect = CGRect(origin: .zero, size: logicalSize)

        if reducedMotion || preset == .none {
            drawTopLeftImage(prepared.staticRimmedImage, in: fullLogicalRect, context: context)
            return
        }

        switch preset {
        case .none:
            drawTopLeftImage(prepared.staticRimmedImage, in: fullLogicalRect, context: context)

        case .sheenAndSway:
            let breathWave = 0.5 - 0.5 * cos(2.0 * Double.pi * wrappedPhase)
            let auraAlpha = 0.16 + 0.14 * breathWave
            let auraRadius = min(logicalSize.width, logicalSize.height) * (0.38 + 0.04 * breathWave)
            drawRasterBackAura(
                at: prepared.auraCenter,
                radius: auraRadius,
                alpha: auraAlpha,
                palette: palette,
                in: context
            )

            let spriteToDraw = makeFramedSheenSprite(
                prepared: prepared,
                palette: palette,
                contrastRim: contrastRim,
                verticalOnly: false,
                wrappedPhase: wrappedPhase
            )

            let swayAngleRad = (1.8 * Double.pi / 180.0) * sin(2.0 * Double.pi * wrappedPhase)
            let breatheScale = 1.0 + 0.012 * breathWave
            context.saveGState()
            context.translateBy(x: hotSpot.x, y: hotSpot.y)
            context.rotate(by: CGFloat(swayAngleRad))
            context.scaleBy(x: CGFloat(breatheScale), y: CGFloat(breatheScale))
            context.translateBy(x: -hotSpot.x, y: -hotSpot.y)
            drawTopLeftImage(spriteToDraw, in: fullLogicalRect, context: context)
            context.restoreGState()

            if prepared.source.raster.sparkMotes {
                drawSparkMotes(
                    logicalSize: logicalSize,
                    hotSpot: hotSpot,
                    palette: palette,
                    wrappedPhase: wrappedPhase,
                    in: context
                )
            }

        case .pulseAndSheen:
            let breathWave = 0.5 - 0.5 * cos(2.0 * Double.pi * wrappedPhase)
            let auraAlpha = 0.14 + 0.14 * breathWave
            let auraRadius = min(logicalSize.width, logicalSize.height) * (0.36 + 0.05 * breathWave)
            drawRasterBackAura(
                at: prepared.auraCenter,
                radius: auraRadius,
                alpha: auraAlpha,
                palette: palette,
                in: context
            )

            let spriteToDraw = makeFramedSheenSprite(
                prepared: prepared,
                palette: palette,
                contrastRim: contrastRim,
                verticalOnly: true,
                wrappedPhase: wrappedPhase
            )
            drawTopLeftImage(spriteToDraw, in: fullLogicalRect, context: context)

        case .spinAndPulse:
            let breathWave = 0.5 - 0.5 * cos(2.0 * Double.pi * wrappedPhase)
            let auraAlpha = 0.14 + 0.12 * breathWave
            let auraRadius = min(logicalSize.width, logicalSize.height) * (0.40 + 0.04 * breathWave)
            drawRasterBackAura(
                at: hotSpot,
                radius: auraRadius,
                alpha: auraAlpha,
                palette: palette,
                in: context
            )

            let spinScale = 1.0 + 0.025 * sin(2.0 * Double.pi * wrappedPhase)
            let spriteToDraw = makeFramedSpinSprite(
                prepared: prepared,
                logicalSize: logicalSize,
                hotSpot: hotSpot,
                contrastRim: contrastRim,
                wrappedPhase: wrappedPhase
            )
            drawPivotedSprite(
                spriteToDraw,
                in: fullLogicalRect,
                pivot: hotSpot,
                angleRad: 0,
                scale: spinScale,
                context: context
            )

        case .calmGlow:
            let breathWave = 0.5 - 0.5 * cos(2.0 * Double.pi * wrappedPhase)
            drawRasterBackAura(
                at: prepared.auraCenter,
                radius: min(logicalSize.width, logicalSize.height) * (0.34 + 0.04 * breathWave),
                alpha: 0.07 + 0.11 * breathWave,
                palette: palette,
                in: context
            )
            drawTopLeftImage(prepared.staticRimmedImage, in: fullLogicalRect, context: context)

        case .softBreathe:
            let breathWave = 0.5 - 0.5 * cos(2.0 * Double.pi * wrappedPhase)
            drawRasterBackAura(
                at: prepared.auraCenter,
                radius: min(logicalSize.width, logicalSize.height) * (0.38 + 0.06 * breathWave),
                alpha: 0.12 + 0.16 * breathWave,
                palette: palette,
                in: context
            )
            let swayRad = (1.6 * Double.pi / 180.0) * sin(2.0 * Double.pi * wrappedPhase)
            let breatheScale = 1.0 + 0.032 * breathWave
            drawPivotedSprite(
                prepared.staticRimmedImage,
                in: fullLogicalRect,
                pivot: hotSpot,
                angleRad: swayRad,
                scale: breatheScale,
                context: context
            )

        case .petalDrift:
            let breathWave = 0.5 - 0.5 * cos(2.0 * Double.pi * wrappedPhase)
            drawRasterBackAura(
                at: prepared.auraCenter,
                radius: min(logicalSize.width, logicalSize.height) * (0.36 + 0.04 * breathWave),
                alpha: 0.10 + 0.12 * breathWave,
                palette: palette,
                in: context
            )
            let swayWave = 0.78 * sin(2.0 * Double.pi * wrappedPhase) + 0.22 * sin(4.0 * Double.pi * wrappedPhase)
            drawPivotedSprite(
                prepared.staticRimmedImage,
                in: fullLogicalRect,
                pivot: hotSpot,
                angleRad: (2.1 * Double.pi / 180.0) * swayWave,
                scale: 1.0 + 0.014 * breathWave,
                context: context
            )
            drawDriftingPetals(
                logicalSize: logicalSize,
                hotSpot: hotSpot,
                palette: palette,
                wrappedPhase: wrappedPhase,
                in: context
            )

        case .floatingSpores:
            let breathWave = 0.5 - 0.5 * cos(2.0 * Double.pi * wrappedPhase)
            drawRasterBackAura(
                at: prepared.auraCenter,
                radius: min(logicalSize.width, logicalSize.height) * (0.37 + 0.05 * breathWave),
                alpha: 0.12 + 0.14 * breathWave,
                palette: palette,
                in: context
            )
            drawPivotedSprite(
                prepared.staticRimmedImage,
                in: fullLogicalRect,
                pivot: hotSpot,
                angleRad: (1.0 * Double.pi / 180.0) * sin(2.0 * Double.pi * wrappedPhase),
                scale: 1.0 + 0.015 * breathWave,
                context: context
            )
            drawFloatingSpores(
                logicalSize: logicalSize,
                hotSpot: hotSpot,
                palette: palette,
                wrappedPhase: wrappedPhase,
                in: context
            )

        case .starTwinkle:
            let breathWave = 0.5 - 0.5 * cos(2.0 * Double.pi * wrappedPhase)
            drawRasterBackAura(
                at: prepared.auraCenter,
                radius: min(logicalSize.width, logicalSize.height) * (0.37 + 0.04 * breathWave),
                alpha: 0.11 + 0.13 * breathWave,
                palette: palette,
                in: context
            )
            drawPivotedSprite(
                prepared.staticRimmedImage,
                in: fullLogicalRect,
                pivot: hotSpot,
                angleRad: (0.85 * Double.pi / 180.0) * sin(2.0 * Double.pi * wrappedPhase),
                scale: 1.0 + 0.010 * breathWave,
                context: context
            )
            drawTwinklingStars(
                logicalSize: logicalSize,
                hotSpot: hotSpot,
                palette: palette,
                wrappedPhase: wrappedPhase,
                in: context
            )

        case .edgeGlow:
            let waveA = 0.5 - 0.5 * cos(2.0 * Double.pi * wrappedPhase)
            let waveB = 0.5 - 0.5 * cos(2.0 * Double.pi * (wrappedPhase + 0.5))
            let primary = CursorRGBA.parseHex(palette.primary) ?? CursorRGBA(red: 0.08, green: 0.94, blue: 0.85, alpha: 1.0)
            let secondary = CursorRGBA.parseHex(palette.secondary) ?? CursorRGBA(red: 0.48, green: 0.38, blue: 1.0, alpha: 1.0)
            let r = min(logicalSize.width, logicalSize.height) * 0.38
            drawTintedAura(
                at: CGPoint(x: logicalSize.width * 0.28, y: logicalSize.height * 0.54),
                radius: r * (0.90 + 0.14 * waveA),
                color: primary,
                alpha: 0.14 + 0.22 * waveA,
                in: context
            )
            drawTintedAura(
                at: CGPoint(x: logicalSize.width * 0.68, y: logicalSize.height * 0.58),
                radius: r * (0.90 + 0.14 * waveB),
                color: secondary,
                alpha: 0.14 + 0.22 * waveB,
                in: context
            )
            drawPivotedSprite(
                prepared.staticRimmedImage,
                in: fullLogicalRect,
                pivot: hotSpot,
                angleRad: (1.5 * Double.pi / 180.0) * sin(2.0 * Double.pi * wrappedPhase),
                scale: 1.0 + 0.012 * waveA,
                context: context
            )

        case .rgbSpectrum:
            let primary = CursorRGBA.parseHex(palette.primary) ?? CursorRGBA(red: 0.13, green: 0.90, blue: 1.0, alpha: 1.0)
            let accent = CursorRGBA.parseHex(palette.accent) ?? CursorRGBA(red: 1.0, green: 0.24, blue: 0.60, alpha: 1.0)
            let violet = CursorRGBA.parseHex(palette.glow) ?? CursorRGBA(red: 0.49, green: 0.30, blue: 1.0, alpha: 1.0)
            let auraColor = sampleCyclicRGB([primary, violet, accent], phase: wrappedPhase)
            let pulse = 0.5 - 0.5 * cos(2.0 * Double.pi * wrappedPhase)
            drawTintedAura(
                at: prepared.auraCenter,
                radius: min(logicalSize.width, logicalSize.height) * (0.40 + 0.04 * pulse),
                color: auraColor,
                alpha: 0.18 + 0.16 * pulse,
                in: context
            )
            let sprite = makeFramedRGBSpectrumSprite(
                prepared: prepared,
                colors: [primary, violet, accent],
                contrastRim: contrastRim,
                wrappedPhase: wrappedPhase
            )
            drawTopLeftImage(sprite, in: fullLogicalRect, context: context)

        case .glassCaustic:
            let pulse = 0.5 - 0.5 * cos(2.0 * Double.pi * wrappedPhase)
            drawRasterBackAura(
                at: prepared.auraCenter,
                radius: min(logicalSize.width, logicalSize.height) * (0.36 + 0.04 * pulse),
                alpha: 0.08 + 0.08 * pulse,
                palette: palette,
                in: context
            )
            let sprite = makeFramedGlassCausticSprite(
                prepared: prepared,
                contrastRim: contrastRim,
                wrappedPhase: wrappedPhase
            )
            drawTopLeftImage(sprite, in: fullLogicalRect, context: context)

        case .prismRefract:
            let primary = CursorRGBA.parseHex(palette.primary) ?? CursorRGBA(red: 0.20, green: 0.88, blue: 1.0, alpha: 1.0)
            let secondary = CursorRGBA.parseHex(palette.secondary) ?? CursorRGBA(red: 0.62, green: 0.38, blue: 1.0, alpha: 1.0)
            let accent = CursorRGBA.parseHex(palette.accent) ?? CursorRGBA(red: 0.96, green: 0.42, blue: 0.88, alpha: 1.0)
            let auraColor = sampleCyclicRGB([primary, secondary, accent], phase: wrappedPhase)
            drawTintedAura(
                at: prepared.auraCenter,
                radius: min(logicalSize.width, logicalSize.height) * 0.40,
                color: auraColor,
                alpha: 0.18,
                in: context
            )
            let sprite = makeFramedPrismRefractSprite(
                prepared: prepared,
                colors: [primary, secondary, accent],
                contrastRim: contrastRim,
                wrappedPhase: wrappedPhase
            )
            drawPivotedSprite(
                sprite,
                in: fullLogicalRect,
                pivot: hotSpot,
                angleRad: (0.75 * Double.pi / 180.0) * sin(2.0 * Double.pi * wrappedPhase),
                scale: 1.0,
                context: context
            )
            // Subtle single diamond glint on a lower-right facet mid-sweep (clear of hotSpot).
            let glintU = (wrappedPhase - 0.32) / 0.36
            if glintU > 0 && glintU < 1 {
                let gAlpha = pow(sin(Double.pi * glintU), 2.0) * 0.85
                drawFourPointStar(
                    at: CGPoint(x: logicalSize.width * 0.62, y: logicalSize.height * 0.56),
                    outerRadius: CGFloat(0.75 + 0.45 * sin(Double.pi * glintU)),
                    haloColor: auraColor,
                    alpha: gAlpha,
                    in: context
                )
            }

        case .bladeGlint:
            let sprite = makeFramedBladeGlintSprite(
                prepared: prepared,
                palette: palette,
                contrastRim: contrastRim,
                wrappedPhase: wrappedPhase
            )
            drawTopLeftImage(sprite, in: fullLogicalRect, context: context)
            // Crisp tiny tip-edge glint star right as the steel highlight reaches the upper blade.
            let starU = (wrappedPhase - 0.46) / 0.32
            if starU > 0 && starU < 1 {
                let sWave = sin(Double.pi * starU)
                let starCenter = CGPoint(
                    x: min(logicalSize.width - 2.0, hotSpot.x + 2.8),
                    y: min(logicalSize.height - 2.0, hotSpot.y + 2.2)
                )
                let gold = CursorRGBA.parseHex(palette.accent) ?? CursorRGBA(red: 0.94, green: 0.75, blue: 0.35, alpha: 1.0)
                drawFourPointStar(
                    at: starCenter,
                    outerRadius: CGFloat(0.8 + 0.55 * sWave),
                    haloColor: gold,
                    alpha: sWave * sWave * 0.92,
                    in: context
                )
            }
        }
    }

    private static func drawRasterBackAura(
        at center: CGPoint,
        radius: CGFloat,
        alpha: Double,
        palette: CursorPackPalette,
        in context: CGContext
    ) {
        guard radius > 0.5, alpha > 0.005 else { return }
        let baseRGBA = CursorRGBA.parseHex(palette.glow)
            ?? CursorRGBA.parseHex(palette.accent)
            ?? CursorRGBA.parseHex(palette.primary)
            ?? CursorRGBA(red: 0.4, green: 0.65, blue: 1.0, alpha: 0.5)
        let effectiveAlpha = alpha * max(0.35, min(1.0, baseRGBA.alpha))
        let inner = CGColor(srgbRed: CGFloat(baseRGBA.red), green: CGFloat(baseRGBA.green), blue: CGFloat(baseRGBA.blue), alpha: CGFloat(effectiveAlpha))
        let mid = CGColor(srgbRed: CGFloat(baseRGBA.red), green: CGFloat(baseRGBA.green), blue: CGFloat(baseRGBA.blue), alpha: CGFloat(effectiveAlpha * 0.35))
        let clear = CGColor(srgbRed: CGFloat(baseRGBA.red), green: CGFloat(baseRGBA.green), blue: CGFloat(baseRGBA.blue), alpha: 0)
        guard let gradient = CGGradient(
            colorsSpace: sRGBColorSpace,
            colors: [inner, mid, clear] as CFArray,
            locations: [0.0, 0.52, 1.0]
        ) else {
            return
        }
        context.saveGState()
        context.drawRadialGradient(
            gradient,
            startCenter: center,
            startRadius: 0,
            endCenter: center,
            endRadius: radius,
            options: []
        )
        context.restoreGState()
    }

    private static func solveSymmetric3x3(
        _ m00: Double, _ m01: Double, _ m02: Double,
        _ m11: Double, _ m12: Double,
        _ m22: Double,
        _ r0: Double, _ r1: Double, _ r2: Double
    ) -> (Double, Double, Double)? {
        let c00 = m11 * m22 - m12 * m12
        let c01 = -(m01 * m22 - m12 * m02)
        let c02 = m01 * m12 - m11 * m02
        let det = m00 * c00 + m01 * c01 + m02 * c02
        guard det.isFinite, abs(det) > 1e-10 else { return nil }
        let c11 = m00 * m22 - m02 * m02
        let c12 = -(m00 * m12 - m01 * m02)
        let c22 = m00 * m11 - m01 * m01
        let inv = 1.0 / det
        return (
            (c00 * r0 + c01 * r1 + c02 * r2) * inv,
            (c01 * r0 + c11 * r1 + c12 * r2) * inv,
            (c02 * r0 + c12 * r1 + c22 * r2) * inv
        )
    }

    private static func gaussianSmooth1D(_ values: [Double], sigma: Double, wrap: Bool) -> [Double] {
        let n = values.count
        guard n > 1, sigma > 0.05 else { return values }
        let radius = max(1, Int(ceil(sigma * 3.0)))
        var kernel = [Double](repeating: 0, count: radius * 2 + 1)
        var kSum = 0.0
        let inv2s2 = 1.0 / (2.0 * sigma * sigma)
        for k in -radius...radius {
            let w = exp(-Double(k * k) * inv2s2)
            kernel[k + radius] = w
            kSum += w
        }
        var out = [Double](repeating: 0, count: n)
        for i in 0..<n {
            var acc = 0.0
            for k in -radius...radius {
                let raw = i + k
                let idx = wrap ? ((raw % n) + n) % n : max(0, min(n - 1, raw))
                acc += values[idx] * kernel[k + radius]
            }
            out[i] = acc / kSum
        }
        return out
    }

    private static func percentileInPlace(_ values: inout [Double], fraction: Double) -> Double {
        guard !values.isEmpty else { return 0 }
        values.sort()
        let pos = max(0.0, min(1.0, fraction)) * Double(values.count - 1)
        let lo = Int(floor(pos))
        let hi = min(values.count - 1, lo + 1)
        let t = pos - Double(lo)
        return values[lo] + (values[hi] - values[lo]) * t
    }

    /// Separates baked directional lighting (per-ring 1st angular harmonic of log-luminance plus
    /// continuous `>= 30°` specular highlight arcs on circular rings) from a `.spinAndPulse` sprite.
    /// Automatically backs off via `guardFactor` for one-sided colored or off-center loading arcs.
    private static func buildSpinLightingCache(
        baseBytes: [UInt8],
        baseSprite: CGImage,
        width: Int,
        height: Int,
        dropShadow: SpinDropShadowSpec?
    ) -> SpinLightingCache {
        let passthrough = SpinLightingCache(
            albedoImage: baseSprite,
            relightGain: [],
            specularLinearRGB: [],
            hasSpecular: false,
            dropShadow: dropShadow
        )
        let count = width * height
        guard width >= 8, height >= 8, baseBytes.count >= count * 4 else { return passthrough }

        let cx = Double(width) * 0.5
        let cy = Double(height) * 0.5
        let alphaMin: UInt8 = 64

        var linR = [Double](repeating: 0, count: count)
        var linG = [Double](repeating: 0, count: count)
        var linB = [Double](repeating: 0, count: count)
        var logL = [Double](repeating: 0, count: count)
        var alphas = [Double](repeating: 0, count: count)
        var radii = [Double]()
        radii.reserveCapacity(count)

        var aSum = 0.0
        var mcxSum = 0.0
        var mcySum = 0.0
        var chromaSum = 0.0
        var cwSum = 0.0
        var ccxSum = 0.0
        var ccySum = 0.0
        var maskCount = 0

        for y in 0..<height {
            let dy = (Double(y) + 0.5) - cy
            let row = y * width
            for x in 0..<width {
                let i = row + x
                let off = i * 4
                let aByte = baseBytes[off + 3]
                guard aByte > 0 else { continue }
                let aF = Double(aByte) / 255.0
                alphas[i] = aF
                let invA = 255.0 / Double(aByte)
                let rU = min(255, Int(Double(baseBytes[off + 0]) * invA + 0.5))
                let gU = min(255, Int(Double(baseBytes[off + 1]) * invA + 0.5))
                let bU = min(255, Int(Double(baseBytes[off + 2]) * invA + 0.5))
                let rl = Double(srgbToLinearLUT[rU])
                let gl = Double(srgbToLinearLUT[gU])
                let bl = Double(srgbToLinearLUT[bU])
                linR[i] = rl
                linG[i] = gl
                linB[i] = bl
                let lum = 0.2126 * rl + 0.7152 * gl + 0.0722 * bl
                logL[i] = log(lum + 0.025)

                guard aByte >= alphaMin else { continue }
                let dx = (Double(x) + 0.5) - cx
                radii.append(hypot(dx, dy))
                aSum += aF
                mcxSum += (Double(x) + 0.5) * aF
                mcySum += (Double(y) + 0.5) * aF
                let cMax = max(rU, max(gU, bU))
                let cMin = min(rU, min(gU, bU))
                let chroma = Double(cMax - cMin) / 255.0
                chromaSum += chroma
                let cw = aF * chroma
                cwSum += cw
                ccxSum += dx * cw
                ccySum += dy * cw
                maskCount += 1
            }
        }

        guard maskCount >= 24, aSum > 0 else { return passthrough }
        let rmax = max(2.0, percentileInPlace(&radii, fraction: 0.99))
        let meanChroma = chromaSum / Double(maskCount)
        let chromaShift = (meanChroma > 0.04 && cwSum > 1e-6)
            ? hypot(ccxSum / cwSum, ccySum / cwSum) / rmax
            : 0.0
        let centroidShift = hypot(mcxSum / aSum - cx, mcySum / aSum - cy) / rmax
        let chromaGuard = max(0.0, min(1.0, (0.26 - chromaShift) / 0.14))
        let centroidGuard = max(0.0, min(1.0, (0.18 - centroidShift) / 0.10))
        let guardFactor = chromaGuard * centroidGuard
        guard guardFactor >= 0.01 else { return passthrough }

        // 1) Per-ring weighted 1st angular harmonic fit of log-luminance: a0 + a1*cos(θ) + b1*sin(θ).
        let nbins = max(12, min(28, Int((rmax * 0.68).rounded())))
        var ringTotal = [Int](repeating: 0, count: nbins)
        var ringMasked = [Int](repeating: 0, count: nbins)
        var s00 = [Double](repeating: 0, count: nbins)
        var s01 = [Double](repeating: 0, count: nbins)
        var s02 = [Double](repeating: 0, count: nbins)
        var s11 = [Double](repeating: 0, count: nbins)
        var s12 = [Double](repeating: 0, count: nbins)
        var s22 = [Double](repeating: 0, count: nbins)
        var t0 = [Double](repeating: 0, count: nbins)
        var t1 = [Double](repeating: 0, count: nbins)
        var t2 = [Double](repeating: 0, count: nbins)

        for y in 0..<height {
            let dy = (Double(y) + 0.5) - cy
            let row = y * width
            for x in 0..<width {
                let dx = (Double(x) + 0.5) - cx
                let r = hypot(dx, dy)
                let rn = r / rmax
                guard rn < 1.05 else { continue }
                let b = max(0, min(nbins - 1, Int(rn * Double(nbins))))
                ringTotal[b] += 1
                let i = row + x
                guard baseBytes[i * 4 + 3] >= alphaMin else { continue }
                ringMasked[b] += 1
                let w = alphas[i]
                let ct = r > 1e-6 ? dx / r : 0.0
                let st = r > 1e-6 ? dy / r : 0.0
                let v = logL[i]
                s00[b] += w
                s01[b] += w * ct
                s02[b] += w * st
                s11[b] += w * ct * ct
                s12[b] += w * ct * st
                s22[b] += w * st * st
                t0[b] += w * v
                t1[b] += w * ct * v
                t2[b] += w * st * v
            }
        }

        var a1w = [Double](repeating: 0, count: nbins)
        var b1w = [Double](repeating: 0, count: nbins)
        var wsum = [Double](repeating: 0, count: nbins)
        var ringFill = [Double](repeating: 0, count: nbins)
        for b in 0..<nbins {
            if ringTotal[b] > 0 {
                ringFill[b] = Double(ringMasked[b]) / Double(ringTotal[b])
            }
            guard ringMasked[b] >= 8,
                  let (_, a1, b1) = solveSymmetric3x3(
                      s00[b], s01[b], s02[b],
                      s11[b] + 2.0, s12[b],
                      s22[b] + 2.0,
                      t0[b], t1[b], t2[b]
                  )
            else { continue }
            wsum[b] = s00[b]
            a1w[b] = a1 * s00[b]
            b1w[b] = b1 * s00[b]
        }

        let ws = gaussianSmooth1D(wsum, sigma: 1.05, wrap: false)
        let a1sRaw = gaussianSmooth1D(a1w, sigma: 1.05, wrap: false)
        let b1sRaw = gaussianSmooth1D(b1w, sigma: 1.05, wrap: false)
        var a1s = [Double](repeating: 0, count: nbins)
        var b1s = [Double](repeating: 0, count: nbins)
        var gxNum = 0.0
        var gyNum = 0.0
        var gDen = 0.0
        for b in 0..<nbins {
            if ws[b] > 1e-6 {
                a1s[b] = a1sRaw[b] / ws[b]
                b1s[b] = b1sRaw[b] / ws[b]
            }
            gxNum += a1s[b] * wsum[b]
            gyNum += b1s[b] * wsum[b]
            gDen += wsum[b]
        }
        let gx = gDen > 1e-6 ? gxNum / gDen : 0.0
        let gy = gDen > 1e-6 ? gyNum / gDen : 0.0
        let gmag = hypot(gx, gy)
        let lx = gmag > 0.03 ? gx / gmag : -0.70710678
        let ly = gmag > 0.03 ? gy / gmag : -0.70710678

        var m1Field = [Double](repeating: 0, count: count)
        var relightGain = [Float](repeating: 1.0, count: count)
        var delitR = [Double](repeating: 0, count: count)
        var delitG = [Double](repeating: 0, count: count)
        var delitB = [Double](repeating: 0, count: count)
        var delitLum = [Double](repeating: 0, count: count)

        let addDefaultStudio = gmag < 0.10 && guardFactor > 0.35
        let defaultBlend = addDefaultStudio ? (1.0 - gmag / 0.10) : 0.0

        for y in 0..<height {
            let dy = (Double(y) + 0.5) - cy
            let row = y * width
            for x in 0..<width {
                let i = row + x
                let dx = (Double(x) + 0.5) - cx
                let r = hypot(dx, dy)
                let rn = r / rmax
                let rf = max(0.0, min(Double(nbins - 1) - 1e-6, rn * Double(nbins) - 0.5))
                let r0 = Int(floor(rf))
                let r1 = min(nbins - 1, r0 + 1)
                let fr = rf - Double(r0)
                let pxA1 = a1s[r0] + (a1s[r1] - a1s[r0]) * fr
                let pxB1 = b1s[r0] + (b1s[r1] - b1s[r0]) * fr
                let ct = r > 1e-6 ? dx / r : 0.0
                let st = r > 1e-6 ? dy / r : 0.0
                let rTaper = max(0.0, min(1.0, rn / 0.14))
                let m1 = max(-0.78, min(0.78, (pxA1 * ct + pxB1 * st) * rTaper)) * guardFactor
                m1Field[i] = m1

                var relight = m1
                if addDefaultStudio {
                    let def = max(-0.34, min(0.34, -0.20 * (dx / rmax) - 0.22 * (dy / rmax))) * rTaper * guardFactor
                    relight = relight * (1.0 - defaultBlend) + def * defaultBlend
                }
                relightGain[i] = Float(exp(relight))

                guard baseBytes[i * 4 + 3] > 0 else { continue }
                let invGain = exp(-m1)
                let dr = max(0.0, min(1.0, linR[i] * invGain))
                let dg = max(0.0, min(1.0, linG[i] * invGain))
                let db = max(0.0, min(1.0, linB[i] * invGain))
                delitR[i] = dr
                delitG[i] = dg
                delitB[i] = db
                delitLum[i] = 0.2126 * dr + 0.7152 * dg + 0.0722 * db
            }
        }

        // 2) Extract only continuous angular specular arcs (>= 30° via 1D polar morphological opening)
        //    on well-filled circular rings so sharp radial spokes/stars are never ghosted.
        var specularLinearRGB = [Float](repeating: 0, count: count * 3)
        var maxSpec: Float = 0

        if gmag > 0.05 && guardFactor > 0.40 {
            let na = rmax < 22.0 ? 24 : 36
            var shadowBins = [[Double]](repeating: [], count: nbins)
            var polarBins = [[Double]](repeating: [], count: nbins * na)
            let twoPi = 2.0 * Double.pi
            for y in 0..<height {
                let dy = (Double(y) + 0.5) - cy
                let row = y * width
                for x in 0..<width {
                    let i = row + x
                    guard baseBytes[i * 4 + 3] >= alphaMin else { continue }
                    let dx = (Double(x) + 0.5) - cx
                    let r = hypot(dx, dy)
                    let rn = r / rmax
                    guard rn < 1.0 else { continue }
                    let b = max(0, min(nbins - 1, Int(rn * Double(nbins))))
                    guard ringFill[b] >= 0.85 else { continue }
                    let ct = r > 1e-6 ? dx / r : 0.0
                    let st = r > 1e-6 ? dy / r : 0.0
                    let align = ct * lx + st * ly
                    let dl = delitLum[i]
                    if align < -0.10 {
                        shadowBins[b].append(dl)
                    }
                    let theta = atan2(dy, dx)
                    let ab = max(0, min(na - 1, Int((theta + Double.pi) / twoPi * Double(na))))
                    polarBins[b * na + ab].append(dl)
                }
            }

            var polarEx = [Double](repeating: 0, count: nbins * na)
            for b in 0..<nbins {
                guard ringFill[b] >= 0.85, shadowBins[b].count >= 10 else { continue }
                let p85 = percentileInPlace(&shadowBins[b], fraction: 0.85)
                let ceilL = p85 + 0.05
                var raw = [Double](repeating: 0, count: na)
                for ab in 0..<na {
                    let idx = b * na + ab
                    if polarBins[idx].count >= 2 {
                        let med = percentileInPlace(&polarBins[idx], fraction: 0.45)
                        raw[ab] = max(0.0, med - ceilL)
                    }
                }
                // 3-bin wrapped angular morphological opening (erode then dilate).
                var eroded = [Double](repeating: 0, count: na)
                for ab in 0..<na {
                    let prev = (ab + na - 1) % na
                    let next = (ab + 1) % na
                    eroded[ab] = min(raw[prev], min(raw[ab], raw[next]))
                }
                var opened = [Double](repeating: 0, count: na)
                for ab in 0..<na {
                    let prev = (ab + na - 1) % na
                    let next = (ab + 1) % na
                    opened[ab] = max(eroded[prev], max(eroded[ab], eroded[next]))
                }
                let smoothed = gaussianSmooth1D(opened, sigma: 0.95, wrap: true)
                for ab in 0..<na {
                    polarEx[b * na + ab] = smoothed[ab]
                }
            }

            let gStrength = min(1.0, gmag / 0.09) * guardFactor
            for y in 0..<height {
                let dy = (Double(y) + 0.5) - cy
                let row = y * width
                for x in 0..<width {
                    let i = row + x
                    guard baseBytes[i * 4 + 3] > 0 else { continue }
                    let dx = (Double(x) + 0.5) - cx
                    let r = hypot(dx, dy)
                    let rn = r / rmax
                    let rmask = max(0.0, min(1.0, (rn - 0.35) / 0.15))
                    guard rmask > 0, rn < 1.02 else { continue }
                    let ct = r > 1e-6 ? dx / r : 0.0
                    let st = r > 1e-6 ? dy / r : 0.0
                    let hemi = max(0.0, min(1.0, (ct * lx + st * ly - 0.05) / 0.35))
                    guard hemi > 0 else { continue }

                    let rf = max(0.0, min(Double(nbins - 1) - 1e-6, rn * Double(nbins) - 0.5))
                    let r0 = Int(floor(rf))
                    let r1 = min(nbins - 1, r0 + 1)
                    let fr = rf - Double(r0)
                    let theta = atan2(dy, dx)
                    var af = (theta + Double.pi) / twoPi * Double(na) - 0.5
                    if af < 0 { af += Double(na) }
                    let a0 = Int(floor(af)) % na
                    let a1 = (a0 + 1) % na
                    let fa = af - floor(af)
                    let v00 = polarEx[r0 * na + a0]
                    let v10 = polarEx[r1 * na + a0]
                    let v01 = polarEx[r0 * na + a1]
                    let v11 = polarEx[r1 * na + a1]
                    let ex = (v00 * (1 - fr) + v10 * fr) * (1 - fa) + (v01 * (1 - fr) + v11 * fr) * fa
                    let subAmt = ex * hemi * rmask * gStrength
                    guard subAmt > 0.001 else { continue }

                    let dr = delitR[i]
                    let dg = delitG[i]
                    let db = delitB[i]
                    let cmin = min(dr, min(dg, db))
                    let nSub = min(subAmt * 0.90, cmin * 0.85)
                    let remR = max(0.0, dr - nSub)
                    let remG = max(0.0, dg - nSub)
                    let remB = max(0.0, db - nSub)
                    let remL = 0.2126 * remR + 0.7152 * remG + 0.0722 * remB
                    let remSub = max(0.0, subAmt - nSub)
                    let sc = remL > 1e-4 ? max(0.45, min(1.0, 1.0 - (remSub / remL) * 0.80)) : 1.0
                    let newR = remR * sc
                    let newG = remG * sc
                    let newB = remB * sc
                    let litGain = exp(m1Field[i])
                    let sr = Float(max(0.0, dr - newR) * litGain)
                    let sg = Float(max(0.0, dg - newG) * litGain)
                    let sb = Float(max(0.0, db - newB) * litGain)
                    let sOff = i * 3
                    specularLinearRGB[sOff + 0] = sr
                    specularLinearRGB[sOff + 1] = sg
                    specularLinearRGB[sOff + 2] = sb
                    maxSpec = max(maxSpec, max(sr, max(sg, sb)))
                    delitR[i] = newR
                    delitG[i] = newG
                    delitB[i] = newB
                }
            }
        }

        let hasSpecular = maxSpec > 0.002
        if !hasSpecular {
            specularLinearRGB = []
        }

        guard let albedoCtx = makeBitmapContext(width: width, height: height),
              let albedoData = albedoCtx.data
        else { return passthrough }
        let outPtr = albedoData.assumingMemoryBound(to: UInt8.self)
        for i in 0..<count {
            let off = i * 4
            let aByte = baseBytes[off + 3]
            guard aByte > 0 else {
                outPtr[off + 0] = 0
                outPtr[off + 1] = 0
                outPtr[off + 2] = 0
                outPtr[off + 3] = 0
                continue
            }
            let rOut = linearToSRGBLUT[min(4095, max(0, Int(delitR[i] * 4095.0 + 0.5)))]
            let gOut = linearToSRGBLUT[min(4095, max(0, Int(delitG[i] * 4095.0 + 0.5)))]
            let bOut = linearToSRGBLUT[min(4095, max(0, Int(delitB[i] * 4095.0 + 0.5)))]
            let aNorm = Double(aByte) / 255.0
            outPtr[off + 0] = UInt8(min(255, Int(Double(rOut) * aNorm + 0.5)))
            outPtr[off + 1] = UInt8(min(255, Int(Double(gOut) * aNorm + 0.5)))
            outPtr[off + 2] = UInt8(min(255, Int(Double(bOut) * aNorm + 0.5)))
            outPtr[off + 3] = aByte
        }
        guard let albedoImage = albedoCtx.makeImage() else { return passthrough }
        return SpinLightingCache(
            albedoImage: albedoImage,
            relightGain: relightGain,
            specularLinearRGB: specularLinearRGB,
            hasSpecular: hasSpecular,
            dropShadow: dropShadow
        )
    }

    private static func makeFramedSpinSprite(
        prepared: PreparedRasterScaleSprite,
        logicalSize: CGSize,
        hotSpot: CGPoint,
        contrastRim: Bool,
        wrappedPhase: Double
    ) -> CGImage {
        let w = prepared.workWidth
        let h = prepared.workHeight
        guard let spin = prepared.spinLighting,
              let frameCtx = makeBitmapContext(width: w, height: h),
              let frameData = frameCtx.data
        else {
            return prepared.staticRimmedImage
        }

        let fullRect = CGRect(x: 0, y: 0, width: w, height: h)
        let pivotPx = CGPoint(
            x: (hotSpot.x / max(1e-4, logicalSize.width)) * CGFloat(w),
            y: (1.0 - hotSpot.y / max(1e-4, logicalSize.height)) * CGFloat(h)
        )
        // `frameCtx` is unflipped bottom-left, so `-angle` rotates clockwise to match the flipped top-left canvas.
        let spinAngleRad = 2.0 * Double.pi * wrappedPhase

        frameCtx.saveGState()
        frameCtx.interpolationQuality = .high
        frameCtx.translateBy(x: pivotPx.x, y: pivotPx.y)
        if abs(spinAngleRad) > 1e-6 {
            frameCtx.rotate(by: CGFloat(-spinAngleRad))
        }
        frameCtx.translateBy(x: -pivotPx.x, y: -pivotPx.y)
        frameCtx.draw(spin.albedoImage, in: fullRect)
        frameCtx.restoreGState()

        if !spin.relightGain.isEmpty {
            let ptr = frameData.assumingMemoryBound(to: UInt8.self)
            let count = w * h
            let hasSpec = spin.hasSpecular
            srgbToLinearLUT.withUnsafeBufferPointer { toLin in
                linearToSRGBLUT.withUnsafeBufferPointer { toSRGB in
                    spin.relightGain.withUnsafeBufferPointer { gains in
                        spin.specularLinearRGB.withUnsafeBufferPointer { specs in
                            for i in 0..<count {
                                let off = i * 4
                                let aByte = ptr[off + 3]
                                guard aByte > 0 else { continue }
                                let aF = Float(aByte)
                                let invA = 255.0 / aF
                                let rU = min(255, Int(Float(ptr[off + 0]) * invA + 0.5))
                                let gU = min(255, Int(Float(ptr[off + 1]) * invA + 0.5))
                                let bU = min(255, Int(Float(ptr[off + 2]) * invA + 0.5))
                                let gain = gains[i]
                                var rL = toLin[rU] * gain
                                var gL = toLin[gU] * gain
                                var bL = toLin[bU] * gain
                                if hasSpec {
                                    let sOff = i * 3
                                    rL += specs[sOff + 0]
                                    gL += specs[sOff + 1]
                                    bL += specs[sOff + 2]
                                }
                                let rOut = toSRGB[min(4095, max(0, Int(rL * 4095.0 + 0.5)))]
                                let gOut = toSRGB[min(4095, max(0, Int(gL * 4095.0 + 0.5)))]
                                let bOut = toSRGB[min(4095, max(0, Int(bL * 4095.0 + 0.5)))]
                                let aNorm = aF / 255.0
                                ptr[off + 0] = UInt8(min(255, Int(Float(rOut) * aNorm + 0.5)))
                                ptr[off + 1] = UInt8(min(255, Int(Float(gOut) * aNorm + 0.5)))
                                ptr[off + 2] = UInt8(min(255, Int(Float(bOut) * aNorm + 0.5)))
                            }
                        }
                    }
                }
            }
        }

        if contrastRim, let rim = prepared.rimLayerImage {
            frameCtx.saveGState()
            frameCtx.interpolationQuality = .high
            frameCtx.setBlendMode(.destinationOver)
            frameCtx.translateBy(x: pivotPx.x, y: pivotPx.y)
            if abs(spinAngleRad) > 1e-6 {
                frameCtx.rotate(by: CGFloat(-spinAngleRad))
            }
            frameCtx.translateBy(x: -pivotPx.x, y: -pivotPx.y)
            frameCtx.draw(rim, in: fullRect)
            frameCtx.restoreGState()
        }

        guard let composed = frameCtx.makeImage() else { return prepared.staticRimmedImage }
        if contrastRim, let shadow = spin.dropShadow, shadow.alpha > 0,
           let outCtx = makeBitmapContext(width: w, height: h) {
            let shadowColor = CGColor(srgbRed: 10.0 / 255.0, green: 13.0 / 255.0, blue: 20.0 / 255.0, alpha: shadow.alpha)
            outCtx.setShadow(
                offset: CGSize(width: 0, height: -0.7 * prepared.workScale),
                blur: shadow.blurPx,
                color: shadowColor
            )
            outCtx.draw(composed, in: fullRect)
            return outCtx.makeImage() ?? composed
        }
        return composed
    }

    private static func makeFramedSheenSprite(
        prepared: PreparedRasterScaleSprite,
        palette: CursorPackPalette,
        contrastRim: Bool,
        verticalOnly: Bool,
        wrappedPhase: Double
    ) -> CGImage {
        let sheenStart = 0.06
        let sheenEnd = 0.94
        guard wrappedPhase >= sheenStart, wrappedPhase <= sheenEnd else {
            return prepared.staticRimmedImage
        }

        let u = (wrappedPhase - sheenStart) / (sheenEnd - sheenStart)
        let envelope = 0.5 - 0.5 * cos(2.0 * Double.pi * u)
        guard envelope > 0.001,
              let ctx = makeBitmapContext(width: prepared.workWidth, height: prepared.workHeight)
        else {
            return prepared.staticRimmedImage
        }

        let fullRect = CGRect(x: 0, y: 0, width: prepared.workWidth, height: prepared.workHeight)
        ctx.draw(prepared.baseSpriteImage, in: fullRect)

        // Apply specular sheen strictly inside existing sprite alpha via .sourceAtop (zero clip(to:mask:)).
        let accent = CursorRGBA.parseHex(palette.accent) ?? CursorRGBA(red: 1.0, green: 0.92, blue: 0.72, alpha: 1.0)
        let sheenR = min(1.0, 0.72 + 0.28 * accent.red)
        let sheenG = min(1.0, 0.72 + 0.28 * accent.green)
        let sheenB = min(1.0, 0.72 + 0.28 * accent.blue)

        let clear = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0)
        let shoulder = CGColor(srgbRed: CGFloat(sheenR), green: CGFloat(sheenG), blue: CGFloat(sheenB), alpha: CGFloat(0.14 * envelope))
        let core = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: CGFloat(0.32 * envelope))
        if let gradient = CGGradient(
            colorsSpace: sRGBColorSpace,
            colors: [clear, shoulder, core, shoulder, clear] as CFArray,
            locations: [0.0, 0.28, 0.50, 0.72, 1.0]
        ) {
            let w = CGFloat(prepared.workWidth)
            let h = CGFloat(prepared.workHeight)
            let t = -0.32 + 1.64 * u
            let halfBand = 0.24
            let startPt: CGPoint
            let endPt: CGPoint
            if verticalOnly {
                let y0 = h * CGFloat(1.0 - (t - halfBand))
                let y1 = h * CGFloat(1.0 - (t + halfBand))
                startPt = CGPoint(x: w * 0.44, y: y0)
                endPt = CGPoint(x: w * 0.56, y: y1)
            } else {
                startPt = CGPoint(x: w * CGFloat(t - halfBand), y: h * CGFloat(1.0 - (t - halfBand)))
                endPt = CGPoint(x: w * CGFloat(t + halfBand), y: h * CGFloat(1.0 - (t + halfBand)))
            }
            ctx.saveGState()
            ctx.setBlendMode(.sourceAtop)
            ctx.drawLinearGradient(gradient, start: startPt, end: endPt, options: [])
            ctx.restoreGState()
        }

        if contrastRim, let rim = prepared.rimLayerImage {
            ctx.saveGState()
            ctx.setBlendMode(.destinationOver)
            ctx.draw(rim, in: fullRect)
            ctx.restoreGState()
        }

        return ctx.makeImage() ?? prepared.staticRimmedImage
    }

    private static func drawPivotedSprite(
        _ image: CGImage,
        in rect: CGRect,
        pivot: CGPoint,
        angleRad: Double,
        scale: Double,
        context: CGContext
    ) {
        context.saveGState()
        context.translateBy(x: pivot.x, y: pivot.y)
        if abs(angleRad) > 1e-6 {
            context.rotate(by: CGFloat(angleRad))
        }
        if abs(scale - 1.0) > 1e-6 {
            context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        }
        context.translateBy(x: -pivot.x, y: -pivot.y)
        drawTopLeftImage(image, in: rect, context: context)
        context.restoreGState()
    }

    private static func drawTintedAura(
        at center: CGPoint,
        radius: CGFloat,
        color: CursorRGBA,
        alpha: Double,
        in context: CGContext
    ) {
        guard radius > 0.5, alpha > 0.004 else { return }
        let inner = CGColor(srgbRed: CGFloat(color.red), green: CGFloat(color.green), blue: CGFloat(color.blue), alpha: CGFloat(alpha))
        let mid = CGColor(srgbRed: CGFloat(color.red), green: CGFloat(color.green), blue: CGFloat(color.blue), alpha: CGFloat(alpha * 0.35))
        let clear = CGColor(srgbRed: CGFloat(color.red), green: CGFloat(color.green), blue: CGFloat(color.blue), alpha: 0)
        guard let gradient = CGGradient(colorsSpace: sRGBColorSpace, colors: [inner, mid, clear] as CFArray, locations: [0.0, 0.52, 1.0]) else {
            return
        }
        context.saveGState()
        context.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
        context.restoreGState()
    }

    private static func sampleCyclicRGB(_ colors: [CursorRGBA], phase: Double) -> CursorRGBA {
        guard !colors.isEmpty else { return CursorRGBA(red: 1, green: 1, blue: 1, alpha: 1) }
        guard colors.count > 1 else { return colors[0] }
        let wrapped = phase - floor(phase)
        let scaled = wrapped * Double(colors.count)
        let idx0 = Int(floor(scaled)) % colors.count
        let idx1 = (idx0 + 1) % colors.count
        let f = scaled - floor(scaled)
        let a = colors[idx0]
        let b = colors[idx1]
        return CursorRGBA(
            red: a.red + (b.red - a.red) * f,
            green: a.green + (b.green - a.green) * f,
            blue: a.blue + (b.blue - a.blue) * f,
            alpha: 1.0
        )
    }

    private static func makeMaskedOverlaySprite(
        prepared: PreparedRasterScaleSprite,
        contrastRim: Bool,
        drawOverlay: (CGContext, CGFloat, CGFloat) -> Void
    ) -> CGImage {
        guard let ctx = makeBitmapContext(width: prepared.workWidth, height: prepared.workHeight) else {
            return prepared.staticRimmedImage
        }
        let fullRect = CGRect(x: 0, y: 0, width: prepared.workWidth, height: prepared.workHeight)
        ctx.draw(prepared.baseSpriteImage, in: fullRect)
        ctx.saveGState()
        // Always mask strictly inside existing sprite alpha via .sourceAtop (zero clip(to:mask:)).
        ctx.setBlendMode(.sourceAtop)
        drawOverlay(ctx, CGFloat(prepared.workWidth), CGFloat(prepared.workHeight))
        ctx.restoreGState()
        if contrastRim, let rim = prepared.rimLayerImage {
            ctx.saveGState()
            ctx.setBlendMode(.destinationOver)
            ctx.draw(rim, in: fullRect)
            ctx.restoreGState()
        }
        return ctx.makeImage() ?? prepared.staticRimmedImage
    }

    private static func makeFramedRGBSpectrumSprite(
        prepared: PreparedRasterScaleSprite,
        colors: [CursorRGBA],
        contrastRim: Bool,
        wrappedPhase: Double
    ) -> CGImage {
        // Continuous RGB wave gliding bottom-right (tail) -> top-left (tip) in bottom-left CGContext coordinates.
        makeMaskedOverlaySprite(prepared: prepared, contrastRim: contrastRim) { ctx, w, h in
            let c0 = sampleCyclicRGB(colors, phase: wrappedPhase)
            let c1 = sampleCyclicRGB(colors, phase: wrappedPhase + 1.0 / 3.0)
            let c2 = sampleCyclicRGB(colors, phase: wrappedPhase + 2.0 / 3.0)
            let alpha: CGFloat = 0.24
            let cgColors = [
                CGColor(srgbRed: CGFloat(c0.red), green: CGFloat(c0.green), blue: CGFloat(c0.blue), alpha: alpha),
                CGColor(srgbRed: CGFloat(c1.red), green: CGFloat(c1.green), blue: CGFloat(c1.blue), alpha: alpha * 1.15),
                CGColor(srgbRed: CGFloat(c2.red), green: CGFloat(c2.green), blue: CGFloat(c2.blue), alpha: alpha),
                CGColor(srgbRed: CGFloat(c0.red), green: CGFloat(c0.green), blue: CGFloat(c0.blue), alpha: alpha),
            ] as CFArray
            if let gradient = CGGradient(colorsSpace: sRGBColorSpace, colors: cgColors, locations: [0.0, 0.33, 0.67, 1.0]) {
                ctx.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: w, y: 0),
                    end: CGPoint(x: 0, y: h),
                    options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
                )
            }
        }
    }

    private static func makeFramedGlassCausticSprite(
        prepared: PreparedRasterScaleSprite,
        contrastRim: Bool,
        wrappedPhase: Double
    ) -> CGImage {
        // Two opposing soft elliptical specular lobes orbiting smoothly inside the frosted glass lens.
        makeMaskedOverlaySprite(prepared: prepared, contrastRim: contrastRim) { ctx, w, h in
            let theta = 2.0 * Double.pi * wrappedPhase
            let primaryCenter = CGPoint(
                x: w * CGFloat(0.50 + 0.26 * cos(theta)),
                y: h * CGFloat(0.52 + 0.22 * sin(theta))
            )
            let secondaryCenter = CGPoint(
                x: w * CGFloat(0.50 - 0.22 * cos(theta)),
                y: h * CGFloat(0.50 - 0.18 * sin(theta))
            )
            let whiteCore = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.32)
            let whiteMid = CGColor(srgbRed: 0.94, green: 0.97, blue: 1.0, alpha: 0.11)
            let whiteClear = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0)
            if let g1 = CGGradient(colorsSpace: sRGBColorSpace, colors: [whiteCore, whiteMid, whiteClear] as CFArray, locations: [0.0, 0.48, 1.0]) {
                ctx.saveGState()
                ctx.translateBy(x: primaryCenter.x, y: primaryCenter.y)
                ctx.scaleBy(x: 1.35, y: 0.72)
                ctx.drawRadialGradient(g1, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: min(w, h) * 0.36, options: [])
                ctx.restoreGState()
            }
            let softCore = CGColor(srgbRed: 0.92, green: 0.96, blue: 1.0, alpha: 0.16)
            if let g2 = CGGradient(colorsSpace: sRGBColorSpace, colors: [softCore, whiteClear] as CFArray, locations: [0.0, 1.0]) {
                ctx.drawRadialGradient(g2, startCenter: secondaryCenter, startRadius: 0, endCenter: secondaryCenter, endRadius: min(w, h) * 0.26, options: [])
            }
        }
    }

    private static func makeFramedPrismRefractSprite(
        prepared: PreparedRasterScaleSprite,
        colors: [CursorRGBA],
        contrastRim: Bool,
        wrappedPhase: Double
    ) -> CGImage {
        // Cross-facet iridescent dispersion sweeping bottom-left -> top-right (perpendicular to arrow axis).
        let envelope = 0.5 - 0.5 * cos(2.0 * Double.pi * wrappedPhase)
        guard envelope > 0.002 else { return prepared.staticRimmedImage }
        return makeMaskedOverlaySprite(prepared: prepared, contrastRim: contrastRim) { ctx, w, h in
            let cA = colors.indices.contains(0) ? colors[0] : CursorRGBA(red: 0.20, green: 0.88, blue: 1.0, alpha: 1)
            let cB = colors.indices.contains(1) ? colors[1] : CursorRGBA(red: 0.62, green: 0.38, blue: 1.0, alpha: 1)
            let cC = colors.indices.contains(2) ? colors[2] : CursorRGBA(red: 0.96, green: 0.42, blue: 0.88, alpha: 1)
            let a = CGFloat(envelope)
            let stops = [
                CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0),
                CGColor(srgbRed: CGFloat(cA.red), green: CGFloat(cA.green), blue: CGFloat(cA.blue), alpha: 0.28 * a),
                CGColor(srgbRed: 0.98, green: 0.99, blue: 1.0, alpha: 0.34 * a),
                CGColor(srgbRed: CGFloat(cB.red), green: CGFloat(cB.green), blue: CGFloat(cB.blue), alpha: 0.26 * a),
                CGColor(srgbRed: CGFloat(cC.red), green: CGFloat(cC.green), blue: CGFloat(cC.blue), alpha: 0.24 * a),
                CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0),
            ] as CFArray
            if let gradient = CGGradient(colorsSpace: sRGBColorSpace, colors: stops, locations: [0.0, 0.24, 0.44, 0.62, 0.80, 1.0]) {
                let t = -0.25 + 1.50 * wrappedPhase
                let halfBand = 0.28
                ctx.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: w * CGFloat(t - halfBand), y: h * CGFloat(t - halfBand)),
                    end: CGPoint(x: w * CGFloat(t + halfBand), y: h * CGFloat(t + halfBand)),
                    options: []
                )
            }
        }
    }

    private static func makeFramedBladeGlintSprite(
        prepared: PreparedRasterScaleSprite,
        palette: CursorPackPalette,
        contrastRim: Bool,
        wrappedPhase: Double
    ) -> CGImage {
        // Crisp metallic glint traveling UPWARD along the blade from hilt (bottom-right) to tip (top-left).
        let start = 0.06
        let end = 0.58
        guard wrappedPhase >= start, wrappedPhase <= end else {
            return prepared.staticRimmedImage
        }
        let u = (wrappedPhase - start) / (end - start)
        let envelope = sin(Double.pi * u)
        guard envelope > 0.002 else { return prepared.staticRimmedImage }
        return makeMaskedOverlaySprite(prepared: prepared, contrastRim: contrastRim) { ctx, w, h in
            let gold = CursorRGBA.parseHex(palette.accent) ?? CursorRGBA(red: 0.94, green: 0.75, blue: 0.35, alpha: 1)
            let a = CGFloat(envelope)
            let stops = [
                CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0),
                CGColor(srgbRed: CGFloat(gold.red), green: CGFloat(gold.green), blue: CGFloat(gold.blue), alpha: 0.16 * a),
                CGColor(srgbRed: 0.97, green: 0.99, blue: 1.0, alpha: 0.44 * a),
                CGColor(srgbRed: 0.85, green: 0.93, blue: 1.0, alpha: 0.16 * a),
                CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0),
            ] as CFArray
            if let gradient = CGGradient(colorsSpace: sRGBColorSpace, colors: stops, locations: [0.0, 0.30, 0.50, 0.70, 1.0]) {
                let cx = 1.15 - 1.30 * u
                let cy = -0.15 + 1.30 * u
                let halfBand = 0.17
                ctx.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: w * CGFloat(cx + halfBand), y: h * CGFloat(cy - halfBand)),
                    end: CGPoint(x: w * CGFloat(cx - halfBand), y: h * CGFloat(cy + halfBand)),
                    options: []
                )
            }
        }
    }

    private static func drawFourPointStar(
        at center: CGPoint,
        outerRadius: CGFloat,
        haloColor: CursorRGBA,
        alpha: Double,
        in context: CGContext
    ) {
        guard outerRadius > 0.2, alpha > 0.01 else { return }
        context.saveGState()
        let glowRadius = outerRadius * 2.1
        drawTintedAura(at: center, radius: glowRadius, color: haloColor, alpha: alpha * 0.55, in: context)
        let rInner = outerRadius * 0.32
        let star = CGMutablePath()
        for idx in 0..<8 {
            let angle = Double(idx) * (Double.pi / 4.0)
            let r = (idx % 2 == 0) ? outerRadius : rInner
            let pt = CGPoint(x: center.x + CGFloat(cos(angle)) * r, y: center.y + CGFloat(sin(angle)) * r)
            if idx == 0 { star.move(to: pt) } else { star.addLine(to: pt) }
        }
        star.closeSubpath()
        context.addPath(star)
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: CGFloat(alpha)))
        context.fillPath()
        context.restoreGState()
    }

    private static func drawFloatingSpores(
        logicalSize: CGSize,
        hotSpot: CGPoint,
        palette: CursorPackPalette,
        wrappedPhase: Double,
        in context: CGContext
    ) {
        let gold = CursorRGBA.parseHex(palette.accent) ?? CursorRGBA(red: 1.0, green: 0.82, blue: 0.40, alpha: 1)
        let cream = CursorRGBA.parseHex(palette.secondary) ?? CursorRGBA(red: 1.0, green: 0.95, blue: 0.86, alpha: 1)
        let specs: [(x: Double, y: Double, dy: Double, sx: Double, off: Double, r: Double, warm: Bool)] = [
            (0.76, 0.72, 0.22, 0.04, 0.00, 0.62, true),
            (0.84, 0.52, 0.20, -0.03, 0.34, 0.52, false),
            (0.62, 0.84, 0.18, 0.03, 0.67, 0.55, true),
        ]
        for s in specs {
            let u = (wrappedPhase + s.off) - floor(wrappedPhase + s.off)
            let mx = Double(logicalSize.width) * (s.x + s.sx * sin(2.0 * Double.pi * u))
            let my = Double(logicalSize.height) * (s.y - s.dy * u)
            guard mx > 1.5, mx < Double(logicalSize.width) - 1.5,
                  my > 1.5, my < Double(logicalSize.height) - 1.5,
                  hypot(mx - Double(hotSpot.x), my - Double(hotSpot.y)) >= 6.8
            else { continue }
            let alpha = pow(sin(Double.pi * u), 1.6) * 0.88
            let center = CGPoint(x: mx, y: my)
            let tint = s.warm ? gold : cream
            drawTintedAura(at: center, radius: CGFloat(s.r * 2.4), color: tint, alpha: alpha * 0.75, in: context)
            context.setFillColor(CGColor(srgbRed: 1, green: 0.98, blue: 0.90, alpha: CGFloat(alpha)))
            let r = CGFloat(s.r * (0.75 + 0.35 * sin(Double.pi * u)))
            context.fillEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
        }
    }

    private static func drawDriftingPetals(
        logicalSize: CGSize,
        hotSpot: CGPoint,
        palette: CursorPackPalette,
        wrappedPhase: Double,
        in context: CGContext
    ) {
        let rose = CursorRGBA.parseHex(palette.primary) ?? CursorRGBA(red: 1.0, green: 0.72, blue: 0.84, alpha: 1)
        let deep = CursorRGBA.parseHex(palette.secondary) ?? CursorRGBA(red: 0.96, green: 0.45, blue: 0.71, alpha: 1)
        let specs: [(x: Double, y: Double, dx: Double, dy: Double, sx: Double, off: Double, rx: Double, ry: Double)] = [
            (0.68, 0.56, 0.14, 0.24, 0.04, 0.00, 1.05, 0.55),
            (0.56, 0.68, 0.12, 0.20, -0.04, 0.42, 0.90, 0.48),
            (0.78, 0.42, 0.10, 0.22, 0.03, 0.75, 0.82, 0.44),
        ]
        for s in specs {
            let u = (wrappedPhase + s.off) - floor(wrappedPhase + s.off)
            let mx = Double(logicalSize.width) * (s.x + s.dx * u + s.sx * sin(2.0 * Double.pi * u))
            let my = Double(logicalSize.height) * (s.y + s.dy * u)
            guard mx > 1.8, mx < Double(logicalSize.width) - 1.8,
                  my > 1.8, my < Double(logicalSize.height) - 1.8,
                  hypot(mx - Double(hotSpot.x), my - Double(hotSpot.y)) >= 7.0
            else { continue }
            let alpha = pow(sin(Double.pi * u), 1.5) * 0.86
            context.saveGState()
            context.translateBy(x: CGFloat(mx), y: CGFloat(my))
            context.rotate(by: CGFloat(0.6 + 0.9 * sin(2.0 * Double.pi * u)))
            let rect = CGRect(x: -s.rx, y: -s.ry, width: s.rx * 2, height: s.ry * 2)
            context.setFillColor(CGColor(srgbRed: CGFloat(rose.red), green: CGFloat(rose.green), blue: CGFloat(rose.blue), alpha: CGFloat(alpha)))
            context.fillEllipse(in: rect)
            context.setStrokeColor(CGColor(srgbRed: CGFloat(deep.red), green: CGFloat(deep.green), blue: CGFloat(deep.blue), alpha: CGFloat(alpha * 0.55)))
            context.setLineWidth(0.3)
            context.strokeEllipse(in: rect)
            context.restoreGState()
        }
    }

    private static func drawTwinklingStars(
        logicalSize: CGSize,
        hotSpot: CGPoint,
        palette: CursorPackPalette,
        wrappedPhase: Double,
        in context: CGContext
    ) {
        let gold = CursorRGBA.parseHex(palette.primary) ?? CursorRGBA(red: 0.91, green: 0.78, blue: 0.44, alpha: 1)
        let sky = CursorRGBA.parseHex(palette.secondary) ?? CursorRGBA(red: 0.22, green: 0.74, blue: 0.97, alpha: 1)
        let specs: [(x: Double, y: Double, off: Double, r: Double, blue: Bool)] = [
            (0.76, 0.78, 0.00, 0.88, false),
            (0.84, 0.54, 0.25, 0.74, true),
            (0.56, 0.84, 0.50, 0.78, false),
            (0.68, 0.28, 0.75, 0.66, true),
        ]
        for s in specs {
            let u = (wrappedPhase + s.off) - floor(wrappedPhase + s.off)
            let mx = Double(logicalSize.width) * s.x
            let my = Double(logicalSize.height) * s.y
            guard hypot(mx - Double(hotSpot.x), my - Double(hotSpot.y)) >= 6.8 else { continue }
            let twinkle = pow(max(0.0, sin(Double.pi * u)), 2.2)
            drawFourPointStar(
                at: CGPoint(x: mx, y: my),
                outerRadius: CGFloat(s.r * (0.55 + 0.65 * twinkle)),
                haloColor: s.blue ? sky : gold,
                alpha: 0.12 + 0.86 * twinkle,
                in: context
            )
        }
    }

    private static func drawSparkMotes(
        logicalSize: CGSize,
        hotSpot: CGPoint,
        palette: CursorPackPalette,
        wrappedPhase: Double,
        in context: CGContext
    ) {
        context.saveGState()
        defer { context.restoreGState() }

        struct MoteSpec {
            let anchorX: Double
            let anchorY: Double
            let rx: Double
            let ry: Double
            let orbitOffset: Double
            let pulseOffset: Double
            let radius: Double
        }

        let motes: [MoteSpec] = [
            MoteSpec(anchorX: 0.75, anchorY: 0.74, rx: 1.0, ry: 0.85, orbitOffset: 0.00, pulseOffset: 0.10, radius: 0.68),
            MoteSpec(anchorX: 0.82, anchorY: 0.56, rx: 0.85, ry: 1.0, orbitOffset: 0.33, pulseOffset: 0.45, radius: 0.58),
            MoteSpec(anchorX: 0.58, anchorY: 0.82, rx: 0.95, ry: 0.8, orbitOffset: 0.66, pulseOffset: 0.78, radius: 0.54),
        ]

        let accentRGBA = CursorRGBA.parseHex(palette.accent) ?? CursorRGBA(red: 0.95, green: 0.75, blue: 0.35, alpha: 1.0)
        let haloRGBA = accentRGBA.luminance > 0.88
            ? (CursorRGBA.parseHex(palette.secondary) ?? CursorRGBA(red: 0.55, green: 0.66, blue: 0.82, alpha: 1.0))
            : accentRGBA

        for mote in motes {
            let orbitAngle = 2.0 * Double.pi * (wrappedPhase + mote.orbitOffset)
            let mx = Double(logicalSize.width) * mote.anchorX + mote.rx * cos(orbitAngle)
            let my = Double(logicalSize.height) * mote.anchorY + mote.ry * sin(orbitAngle)

            let outerRadius = mote.radius * 2.0
            let edgeMargin = 1.4 + outerRadius
            guard mx >= edgeMargin,
                  mx <= Double(logicalSize.width) - edgeMargin,
                  my >= edgeMargin,
                  my <= Double(logicalSize.height) - edgeMargin,
                  hypot(mx - Double(hotSpot.x), my - Double(hotSpot.y)) >= 7.0 + outerRadius
            else {
                continue
            }

            let pulseWave = 0.5 - 0.5 * cos(2.0 * Double.pi * (wrappedPhase + mote.pulseOffset))
            let alpha = 0.28 + 0.62 * pulseWave
            let center = CGPoint(x: mx, y: my)

            let auraInner = CGColor(
                srgbRed: CGFloat(haloRGBA.red),
                green: CGFloat(haloRGBA.green),
                blue: CGFloat(haloRGBA.blue),
                alpha: CGFloat(alpha * 0.60)
            )
            let auraClear = CGColor(
                srgbRed: CGFloat(haloRGBA.red),
                green: CGFloat(haloRGBA.green),
                blue: CGFloat(haloRGBA.blue),
                alpha: 0
            )
            if let gradient = CGGradient(colorsSpace: sRGBColorSpace, colors: [auraInner, auraClear] as CFArray, locations: [0, 1]) {
                context.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: CGFloat(outerRadius), options: [])
            }

            // Crisp 4-point starlight sparkle core
            let rOuter = CGFloat(mote.radius * (0.9 + 0.25 * pulseWave))
            let rInner = rOuter * 0.34
            let star = CGMutablePath()
            for idx in 0..<8 {
                let angle = Double(idx) * (Double.pi / 4.0)
                let r = (idx % 2 == 0) ? rOuter : rInner
                let pt = CGPoint(x: center.x + CGFloat(cos(angle)) * r, y: center.y + CGFloat(sin(angle)) * r)
                if idx == 0 { star.move(to: pt) } else { star.addLine(to: pt) }
            }
            star.closeSubpath()
            context.addPath(star)
            context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: CGFloat(alpha)))
            context.fillPath()
            context.addPath(star)
            context.setStrokeColor(CGColor(
                srgbRed: CGFloat(haloRGBA.red),
                green: CGFloat(haloRGBA.green),
                blue: CGFloat(haloRGBA.blue),
                alpha: CGFloat(alpha * 0.45)
            ))
            context.setLineWidth(0.35)
            context.setLineJoin(.round)
            context.strokePath()
        }
    }

    private static func makeBitmapContext(width: Int, height: Int) -> CGContext? {
        CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: sRGBColorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    }

    private static func pixelBytes(of image: CGImage) -> Data? {
        guard let ctx = makeBitmapContext(width: image.width, height: image.height) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let ptr = ctx.data else { return nil }
        return Data(bytes: ptr, count: image.width * image.height * 4)
    }

    private enum ResolvedFill {
        case solid(CGColor, luminance: Double)
        case linearGradient(
            x1: CGFloat, y1: CGFloat, x2: CGFloat, y2: CGFloat,
            gradient: CGGradient?, fallbackColor: CGColor, averageLuminance: Double
        )
        case radialGradient(
            cx: CGFloat, cy: CGFloat, radius: CGFloat,
            gradient: CGGradient?, fallbackColor: CGColor, averageLuminance: Double
        )

        var averageLuminance: Double {
            switch self {
            case .solid(_, let luminance):
                return luminance
            case .linearGradient(_, _, _, _, _, _, let average):
                return average
            case .radialGradient(_, _, _, _, _, let average):
                return average
            }
        }
    }

    private struct ResolvedStroke {
        let color: CGColor
        let width: CGFloat
        let rounded: Bool
    }

    private struct ResolvedGlow {
        let color: CGColor
        let blur: CGFloat
        let offsetX: CGFloat
        let offsetY: CGFloat
    }

    private struct EvaluatedLayerState {
        let layer: CursorVectorLayer
        let path: CGPath
        let transform: CGAffineTransform
        let opacity: Double
        let hueShift: Double
        let fill: ResolvedFill?
        let stroke: ResolvedStroke?
        let glow: ResolvedGlow?
    }

    private static func drawGlyph(
        _ glyph: CursorGlyphRecipe,
        palette: CursorPackPalette,
        phase: Double,
        scaleX: CGFloat,
        scaleY: CGFloat,
        in context: CGContext
    ) {
        guard let wrappedPhase = normalizedUnitPhase(phase) else { return }
        let evaluated: [EvaluatedLayerState] = glyph.layers.compactMap { layer in
            guard layer.opacity.isFinite, layer.opacity > 0.001 else { return nil }
            guard let path = buildPath(for: layer.shape) else { return nil }
            guard let anim = evaluateAnimations(
                layer.animations,
                phase: wrappedPhase,
                shapeBounds: path.boundingBoxOfPath
            ) else {
                return nil
            }
            let combinedOpacity = min(1.0, layer.opacity) * anim.opacityMultiplier
            guard combinedOpacity.isFinite, combinedOpacity > 0.001 else { return nil }

            let resolvedFill: ResolvedFill? = {
                guard shapeCanFillArea(layer.shape), let fill = layer.fill else { return nil }
                return resolveFill(fill, hueShift: anim.hueShift)
            }()
            let resolvedStroke = layer.stroke.flatMap { resolveStroke($0, hueShift: anim.hueShift) }
            guard resolvedFill != nil || resolvedStroke != nil else { return nil }
            let resolvedGlow = layer.glow.flatMap { resolveGlow($0, hueShift: anim.hueShift) }

            return EvaluatedLayerState(
                layer: layer,
                path: path,
                transform: anim.transform,
                opacity: combinedOpacity,
                hueShift: anim.hueShift,
                fill: resolvedFill,
                stroke: resolvedStroke,
                glow: resolvedGlow
            )
        }

        guard !evaluated.isEmpty else { return }

        if glyph.contrastRim {
            drawContrastRimPass(
                evaluatedLayers: evaluated,
                palette: palette,
                scaleX: scaleX,
                scaleY: scaleY,
                in: context
            )
        }

        for item in evaluated {
            drawLayer(item, scaleX: scaleX, scaleY: scaleY, in: context)
        }
    }

    private static func shapeCanFillArea(_ shape: CursorShape) -> Bool {
        if case .polygon(let points, _) = shape {
            return points.count >= 3
        }
        return true
    }

    private static func drawContrastRimPass(
        evaluatedLayers: [EvaluatedLayerState],
        palette: CursorPackPalette,
        scaleX: CGFloat,
        scaleY: CGFloat,
        in context: CGContext
    ) {
        let outlineLuminance = CursorRGBA.parseHex(palette.outline)?.luminance ?? 0.5
        let defaultDarkRim = outlineLuminance > 0.5
        let hasAnyStroke = evaluatedLayers.contains { $0.stroke != nil }

        var darkRimItems: [EvaluatedLayerState] = []
        var lightRimItems: [EvaluatedLayerState] = []

        for (index, item) in evaluatedLayers.enumerated() {
            let hasOrbit = item.layer.animations.contains {
                if case .orbit = $0 { return true }
                return false
            }
            let isSilhouetteLayer = !hasAnyStroke
                || index == 0
                || item.stroke != nil
                || item.glow != nil
                || hasOrbit
            guard isSilhouetteLayer else { continue }

            let useDarkRim: Bool
            if item.stroke == nil, let fill = item.fill {
                useDarkRim = fill.averageLuminance > 0.65 || defaultDarkRim
            } else {
                useDarkRim = defaultDarkRim
            }
            if useDarkRim {
                darkRimItems.append(item)
            } else {
                lightRimItems.append(item)
            }
        }

        let averageScale = (scaleX + scaleY) * 0.5
        drawContrastRimGroup(
            items: lightRimItems,
            alpha: 0.36,
            color: CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1.0),
            shadowColor: CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.72),
            averageScale: averageScale,
            in: context
        )
        drawContrastRimGroup(
            items: darkRimItems,
            alpha: 0.50,
            color: CGColor(srgbRed: 0.03, green: 0.05, blue: 0.08, alpha: 1.0),
            shadowColor: CGColor(srgbRed: 0.02, green: 0.03, blue: 0.06, alpha: 0.72),
            averageScale: averageScale,
            in: context
        )
    }

    private static func drawContrastRimGroup(
        items: [EvaluatedLayerState],
        alpha: CGFloat,
        color: CGColor,
        shadowColor: CGColor,
        averageScale: CGFloat,
        in context: CGContext
    ) {
        guard !items.isEmpty else { return }

        context.saveGState()
        context.setAlpha(alpha)
        context.setShadow(offset: .zero, blur: 0.85 * averageScale, color: shadowColor)
        context.beginTransparencyLayer(auxiliaryInfo: nil)

        for item in items {
            let baseStrokeWidth = item.stroke?.width ?? 0
            let rimLineWidth = baseStrokeWidth + 1.45
            let rounded = item.stroke?.rounded ?? true

            context.saveGState()
            context.concatenate(item.transform)
            context.setAlpha(CGFloat(item.opacity))
            context.addPath(item.path)
            context.setStrokeColor(color)
            context.setLineWidth(rimLineWidth)
            context.setLineCap(rounded ? .round : .square)
            context.setLineJoin(rounded ? .round : .miter)
            context.setMiterLimit(4)
            context.strokePath()
            context.restoreGState()
        }

        context.endTransparencyLayer()
        context.restoreGState()
    }

    private static func drawLayer(
        _ item: EvaluatedLayerState,
        scaleX: CGFloat,
        scaleY: CGFloat,
        in context: CGContext
    ) {
        let hasFill = item.fill != nil
        let hasStroke = item.stroke != nil
        guard hasFill || hasStroke else { return }

        let needsTransparencyLayer = item.opacity < 0.999 || (item.glow != nil && hasFill && hasStroke)

        context.saveGState()
        context.concatenate(item.transform)

        if item.opacity < 0.999 {
            context.setAlpha(CGFloat(item.opacity))
        }

        if let glow = item.glow {
            // Quartz shadows are evaluated in default device/user space (+y up, 1 unit = 1 px).
            let averageScale = (scaleX + scaleY) * 0.5
            context.setShadow(
                offset: CGSize(
                    width: glow.offsetX * scaleX,
                    height: -glow.offsetY * scaleY
                ),
                blur: glow.blur * averageScale,
                color: glow.color
            )
        }

        if needsTransparencyLayer {
            context.beginTransparencyLayer(auxiliaryInfo: nil)
        }

        if let fill = item.fill {
            drawResolvedFill(fill, path: item.path, in: context)
        }

        if let stroke = item.stroke {
            context.saveGState()
            context.addPath(item.path)
            context.setStrokeColor(stroke.color)
            context.setLineWidth(stroke.width)
            context.setLineCap(stroke.rounded ? .round : .butt)
            context.setLineJoin(stroke.rounded ? .round : .miter)
            context.setMiterLimit(4)
            context.strokePath()
            context.restoreGState()
        }

        if needsTransparencyLayer {
            context.endTransparencyLayer()
        }

        context.restoreGState()
    }

    private static func resolveStroke(_ stroke: CursorStroke, hueShift: Double) -> ResolvedStroke? {
        guard stroke.width.isFinite, stroke.width > 0,
              let rgba = shiftedColor(hex: stroke.color, hueShift: hueShift),
              rgba.alpha > 0.001
        else {
            return nil
        }
        return ResolvedStroke(
            color: rgba.cgColor,
            width: CGFloat(min(12.0, stroke.width)),
            rounded: stroke.rounded
        )
    }

    private static func resolveGlow(_ glow: CursorGlow, hueShift: Double) -> ResolvedGlow? {
        guard glow.blur.isFinite, glow.blur >= 0,
              glow.offsetX.isFinite, glow.offsetY.isFinite,
              glow.blur > 0 || glow.offsetX != 0 || glow.offsetY != 0,
              let rgba = shiftedColor(hex: glow.color, hueShift: hueShift),
              rgba.alpha > 0.001
        else {
            return nil
        }
        return ResolvedGlow(
            color: rgba.cgColor,
            blur: CGFloat(min(24.0, glow.blur)),
            offsetX: CGFloat(glow.offsetX),
            offsetY: CGFloat(glow.offsetY)
        )
    }

    private static func resolveFill(_ paint: CursorPaint, hueShift: Double) -> ResolvedFill? {
        switch paint {
        case .solid(let hex):
            guard let rgba = shiftedColor(hex: hex, hueShift: hueShift), rgba.alpha > 0.001 else {
                return nil
            }
            return .solid(rgba.cgColor, luminance: rgba.luminance)

        case .linearGradient(let x1, let y1, let x2, let y2, let stops):
            guard x1.isFinite, y1.isFinite, x2.isFinite, y2.isFinite,
                  let resolved = resolvedGradient(stops: stops, hueShift: hueShift)
            else {
                return nil
            }
            return .linearGradient(
                x1: CGFloat(x1),
                y1: CGFloat(y1),
                x2: CGFloat(x2),
                y2: CGFloat(y2),
                gradient: resolved.gradient,
                fallbackColor: resolved.firstColor,
                averageLuminance: resolved.averageLuminance
            )

        case .radialGradient(let cx, let cy, let radius, let stops):
            guard cx.isFinite, cy.isFinite, radius.isFinite, radius > 0,
                  let resolved = resolvedGradient(stops: stops, hueShift: hueShift)
            else {
                return nil
            }
            return .radialGradient(
                cx: CGFloat(cx),
                cy: CGFloat(cy),
                radius: CGFloat(radius),
                gradient: resolved.gradient,
                fallbackColor: resolved.firstColor,
                averageLuminance: resolved.averageLuminance
            )
        }
    }

    private static func drawResolvedFill(
        _ fill: ResolvedFill,
        path: CGPath,
        in context: CGContext
    ) {
        switch fill {
        case .solid(let color, _):
            context.saveGState()
            context.addPath(path)
            context.setFillColor(color)
            context.fillPath()
            context.restoreGState()

        case .linearGradient(let x1, let y1, let x2, let y2, let gradient, let fallbackColor, _):
            context.saveGState()
            context.addPath(path)
            context.clip()
            let distance = hypot(x2 - x1, y2 - y1)
            if let gradient, distance > 1e-6 {
                context.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: x1, y: y1),
                    end: CGPoint(x: x2, y: y2),
                    options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
                )
            } else {
                context.setFillColor(fallbackColor)
                context.fill(path.boundingBoxOfPath)
            }
            context.restoreGState()

        case .radialGradient(let cx, let cy, let radius, let gradient, let fallbackColor, _):
            context.saveGState()
            context.addPath(path)
            context.clip()
            if let gradient, radius > 1e-6 {
                let center = CGPoint(x: cx, y: cy)
                context.drawRadialGradient(
                    gradient,
                    startCenter: center,
                    startRadius: 0,
                    endCenter: center,
                    endRadius: radius,
                    options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
                )
            } else {
                context.setFillColor(fallbackColor)
                context.fill(path.boundingBoxOfPath)
            }
            context.restoreGState()
        }
    }

    private static func resolvedGradient(
        stops: [CursorColorStop],
        hueShift: Double
    ) -> (gradient: CGGradient?, firstColor: CGColor, averageLuminance: Double)? {
        guard !stops.isEmpty else { return nil }
        var parsed: [(CGFloat, CursorRGBA)] = []
        parsed.reserveCapacity(stops.count)
        for stop in stops {
            guard stop.location.isFinite,
                  let rgba = shiftedColor(hex: stop.color, hueShift: hueShift)
            else {
                return nil
            }
            parsed.append((CGFloat(max(0, min(1, stop.location))), rgba))
        }
        guard parsed.contains(where: { $0.1.alpha > 0.001 }) else {
            return nil
        }

        let sorted = parsed.sorted { $0.0 < $1.0 }
        let firstColor = sorted[0].1.cgColor
        let avgLuminance = sorted.map(\.1.luminance).reduce(0, +) / Double(sorted.count)
        guard sorted.count >= 2 else {
            return (nil, firstColor, avgLuminance)
        }

        let colors = sorted.map { $0.1.cgColor } as CFArray
        var locations = sorted.map(\.0)
        let gradient = CGGradient(colorsSpace: sRGBColorSpace, colors: colors, locations: &locations)
        return (gradient, firstColor, avgLuminance)
    }

    // MARK: - Shape Path Builder

    private static func buildPath(for shape: CursorShape) -> CGPath? {
        switch shape {
        case .polygon(let points, let closed):
            guard points.count >= 2,
                  points.allSatisfy({ $0.x.isFinite && $0.y.isFinite })
            else {
                return nil
            }
            let path = CGMutablePath()
            path.move(to: CGPoint(x: points[0].x, y: points[0].y))
            for point in points.dropFirst() {
                path.addLine(to: CGPoint(x: point.x, y: point.y))
            }
            if closed && points.count >= 3 {
                path.closeSubpath()
            }
            return path

        case .bezierPath(let commands):
            guard !commands.isEmpty else { return nil }
            let path = CGMutablePath()
            for command in commands {
                switch command {
                case .moveTo(let x, let y):
                    guard x.isFinite, y.isFinite else { return nil }
                    path.move(to: CGPoint(x: x, y: y))
                case .lineTo(let x, let y):
                    guard x.isFinite, y.isFinite else { return nil }
                    let point = CGPoint(x: x, y: y)
                    if path.isEmpty {
                        path.move(to: point)
                    } else {
                        path.addLine(to: point)
                    }
                case .quadTo(let cx, let cy, let x, let y):
                    guard cx.isFinite, cy.isFinite, x.isFinite, y.isFinite else { return nil }
                    let point = CGPoint(x: x, y: y)
                    if path.isEmpty {
                        path.move(to: point)
                    } else {
                        path.addQuadCurve(to: point, control: CGPoint(x: cx, y: cy))
                    }
                case .curveTo(let c1x, let c1y, let c2x, let c2y, let x, let y):
                    guard c1x.isFinite, c1y.isFinite, c2x.isFinite, c2y.isFinite, x.isFinite, y.isFinite else {
                        return nil
                    }
                    let point = CGPoint(x: x, y: y)
                    if path.isEmpty {
                        path.move(to: point)
                    } else {
                        path.addCurve(
                            to: point,
                            control1: CGPoint(x: c1x, y: c1y),
                            control2: CGPoint(x: c2x, y: c2y)
                        )
                    }
                case .close:
                    if !path.isEmpty {
                        path.closeSubpath()
                    }
                }
            }
            return path.isEmpty ? nil : path

        case .ellipse(let cx, let cy, let rx, let ry):
            guard cx.isFinite, cy.isFinite, rx.isFinite, ry.isFinite, rx > 0, ry > 0 else {
                return nil
            }
            let rect = CGRect(x: cx - rx, y: cy - ry, width: rx * 2, height: ry * 2)
            return CGPath(ellipseIn: rect, transform: nil)

        case .roundedRect(let x, let y, let width, let height, let radius):
            guard x.isFinite, y.isFinite, width.isFinite, height.isFinite, radius.isFinite,
                  width > 0, height > 0
            else {
                return nil
            }
            let rect = CGRect(x: x, y: y, width: width, height: height)
            let clampedRadius = max(0, min(radius, width / 2, height / 2))
            if clampedRadius <= 1e-6 {
                return CGPath(rect: rect, transform: nil)
            }
            return CGPath(
                roundedRect: rect,
                cornerWidth: clampedRadius,
                cornerHeight: clampedRadius,
                transform: nil
            )

        case .star(let cx, let cy, let outerRadius, let innerRadius, let points):
            guard cx.isFinite, cy.isFinite, outerRadius.isFinite, innerRadius.isFinite,
                  outerRadius > 0, innerRadius > 0, points >= 3
            else {
                return nil
            }
            let path = CGMutablePath()
            let vertices = points * 2
            for index in 0..<vertices {
                let angle = -Double.pi / 2 + Double(index) * (Double.pi / Double(points))
                let r = (index % 2 == 0) ? outerRadius : innerRadius
                let pt = CGPoint(x: cx + cos(angle) * r, y: cy + sin(angle) * r)
                if index == 0 {
                    path.move(to: pt)
                } else {
                    path.addLine(to: pt)
                }
            }
            path.closeSubpath()
            return path

        case .capsule(let x1, let y1, let x2, let y2, let thickness):
            guard x1.isFinite, y1.isFinite, x2.isFinite, y2.isFinite, thickness.isFinite, thickness > 0 else {
                return nil
            }
            let radius = thickness * 0.5
            let dx = x2 - x1
            let dy = y2 - y1
            let length = hypot(dx, dy)
            if length <= 1e-6 {
                return CGPath(
                    ellipseIn: CGRect(x: x1 - radius, y: y1 - radius, width: thickness, height: thickness),
                    transform: nil
                )
            }
            let angle = atan2(dy, dx)
            var transform = CGAffineTransform(translationX: CGFloat(x1), y: CGFloat(y1))
                .rotated(by: CGFloat(angle))
            let rect = CGRect(x: -radius, y: -radius, width: length + thickness, height: thickness)
            let clampedRadius = max(0, min(radius, rect.width / 2, rect.height / 2))
            return CGPath(
                roundedRect: rect,
                cornerWidth: clampedRadius,
                cornerHeight: clampedRadius,
                transform: &transform
            )
        }
    }

    // MARK: - Animation & Color Math

    private struct EvaluatedAnimations {
        var transform: CGAffineTransform = .identity
        var opacityMultiplier: Double = 1.0
        var hueShift: Double = 0.0
    }

    private static func normalizedUnitPhase(_ phase: Double) -> Double? {
        guard phase.isFinite else { return nil }
        let wrapped = phase - floor(phase)
        guard wrapped.isFinite else { return nil }
        if wrapped >= 1.0 || wrapped < 0.0 || wrapped == -0.0 {
            return 0.0
        }
        return wrapped
    }

    private static func evaluateAnimations(
        _ animations: [CursorLayerAnimation],
        phase: Double,
        shapeBounds: CGRect
    ) -> EvaluatedAnimations? {
        guard phase.isFinite else { return nil }
        var translateX: Double = 0
        var translateY: Double = 0
        var localTransform = CGAffineTransform.identity
        var opacityMultiplier = 1.0
        var hueShift = 0.0

        for animation in animations {
            switch animation {
            case .bob(let dx, let dy, let phaseOffset, let cycles):
                guard dx.isFinite, dy.isFinite, phaseOffset.isFinite else { return nil }
                let wave = sin(2.0 * Double.pi * (Double(cycles) * phase + phaseOffset))
                translateX += dx * wave
                translateY += dy * wave

            case .sway(let pivotX, let pivotY, let angleDeg, let phaseOffset, let cycles):
                guard pivotX.isFinite, pivotY.isFinite, angleDeg.isFinite, phaseOffset.isFinite else {
                    return nil
                }
                let wave = sin(2.0 * Double.pi * (Double(cycles) * phase + phaseOffset))
                let angleRad = (angleDeg * wave) * Double.pi / 180.0
                localTransform = localTransform
                    .translatedBy(x: pivotX, y: pivotY)
                    .rotated(by: angleRad)
                    .translatedBy(x: -pivotX, y: -pivotY)

            case .spin(let pivotX, let pivotY, let turns):
                guard pivotX.isFinite, pivotY.isFinite else { return nil }
                let angleRad = 2.0 * Double.pi * Double(turns) * phase
                localTransform = localTransform
                    .translatedBy(x: pivotX, y: pivotY)
                    .rotated(by: angleRad)
                    .translatedBy(x: -pivotX, y: -pivotY)

            case .pulseScale(let pivotX, let pivotY, let minScale, let maxScale, let phaseOffset, let cycles):
                guard pivotX.isFinite, pivotY.isFinite,
                      minScale.isFinite, maxScale.isFinite,
                      minScale > 0, maxScale > 0,
                      phaseOffset.isFinite
                else {
                    return nil
                }
                let wave = 0.5 + 0.5 * sin(2.0 * Double.pi * (Double(cycles) * phase + phaseOffset))
                let scale = minScale + (maxScale - minScale) * wave
                guard scale.isFinite, scale > 0 else { return nil }
                localTransform = localTransform
                    .translatedBy(x: pivotX, y: pivotY)
                    .scaledBy(x: scale, y: scale)
                    .translatedBy(x: -pivotX, y: -pivotY)

            case .pulseOpacity(let minAlpha, let maxAlpha, let phaseOffset, let cycles):
                guard minAlpha.isFinite, maxAlpha.isFinite, phaseOffset.isFinite else { return nil }
                let wave = 0.5 + 0.5 * sin(2.0 * Double.pi * (Double(cycles) * phase + phaseOffset))
                let clampedMin = max(0.0, min(1.0, minAlpha))
                let clampedMax = max(0.0, min(1.0, maxAlpha))
                let alpha = clampedMin + (clampedMax - clampedMin) * wave
                opacityMultiplier *= alpha

            case .hueShift(let cycles, let offset):
                guard offset.isFinite else { return nil }
                hueShift += Double(cycles) * phase + offset

            case .orbit(let centerX, let centerY, let rx, let ry, let phaseOffset, let turns):
                guard centerX.isFinite, centerY.isFinite,
                      rx.isFinite, ry.isFinite, rx >= 0, ry >= 0,
                      phaseOffset.isFinite
                else {
                    return nil
                }
                let angle = 2.0 * Double.pi * (Double(turns) * phase + phaseOffset)
                let offsetX: Double
                let offsetY: Double
                if !shapeBounds.isNull, !shapeBounds.isInfinite,
                   shapeBounds.midX.isFinite, shapeBounds.midY.isFinite {
                    offsetX = centerX - Double(shapeBounds.midX)
                    offsetY = centerY - Double(shapeBounds.midY)
                } else {
                    offsetX = 0
                    offsetY = 0
                }
                translateX += offsetX + rx * cos(angle)
                translateY += offsetY + ry * sin(angle)
            }
        }

        guard translateX.isFinite, translateY.isFinite, opacityMultiplier.isFinite, hueShift.isFinite else {
            return nil
        }

        let transform = localTransform.concatenating(
            CGAffineTransform(translationX: translateX, y: translateY)
        )
        return EvaluatedAnimations(
            transform: transform,
            opacityMultiplier: opacityMultiplier,
            hueShift: hueShift
        )
    }

    private static func shiftedColor(hex: String, hueShift: Double) -> CursorRGBA? {
        guard let rgba = CursorRGBA.parseHex(hex),
              let normalizedShift = normalizedUnitPhase(hueShift)
        else {
            return nil
        }
        guard normalizedShift > 1e-7 else { return rgba }
        return rotateHue(rgba, by: normalizedShift)
    }

    private static func rotateHue(_ rgba: CursorRGBA, by shift: Double) -> CursorRGBA {
        let r = rgba.red
        let g = rgba.green
        let b = rgba.blue
        let maxVal = max(r, max(g, b))
        let minVal = min(r, min(g, b))
        let delta = maxVal - minVal
        guard delta > 1e-6, maxVal > 1e-6 else {
            return rgba
        }

        var hue: Double
        if maxVal == r {
            hue = (g - b) / delta
        } else if maxVal == g {
            hue = (b - r) / delta + 2.0
        } else {
            hue = (r - g) / delta + 4.0
        }
        hue /= 6.0
        guard let shiftedHue = normalizedUnitPhase(hue + shift) else {
            return rgba
        }
        let saturation = delta / maxVal
        let brightness = maxVal

        let h6 = shiftedHue * 6.0
        let sector = Int(floor(h6)) % 6
        let f = h6 - floor(h6)
        let p = brightness * (1.0 - saturation)
        let q = brightness * (1.0 - saturation * f)
        let t = brightness * (1.0 - saturation * (1.0 - f))

        switch sector {
        case 0:
            return CursorRGBA(red: brightness, green: t, blue: p, alpha: rgba.alpha)
        case 1:
            return CursorRGBA(red: q, green: brightness, blue: p, alpha: rgba.alpha)
        case 2:
            return CursorRGBA(red: p, green: brightness, blue: t, alpha: rgba.alpha)
        case 3:
            return CursorRGBA(red: p, green: q, blue: brightness, alpha: rgba.alpha)
        case 4:
            return CursorRGBA(red: t, green: p, blue: brightness, alpha: rgba.alpha)
        default:
            return CursorRGBA(red: brightness, green: p, blue: q, alpha: rgba.alpha)
        }
    }
}

/// Renders a pre-rasterized `CGImage` directly into AppKit snapshot buffers without extra representation resampling.
private final class SnapshotCGImageView: NSView {
    private let image: CGImage

    init(image: CGImage, frame: NSRect) {
        self.image = image
        super.init(frame: frame)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.interpolationQuality = .high
        context.draw(image, in: bounds)
        context.restoreGState()
    }
}

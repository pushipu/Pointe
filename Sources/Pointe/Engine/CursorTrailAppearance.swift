import AppKit
import CoreGraphics
import Foundation
import PointeCore

/// Cached visual theme, 48×48 antialiased `.arrow` silhouette mask, and pre-tinted spectral
/// mini-cursor sprites for the active OS cursor.
struct MBCursorTrailAppearance: Sendable {
    static let maskPixelSize = 48
    static let tintedSpriteBucketCount = 12
    private static let maskMargin: CGFloat = 3.0
    private static let sourceRenderSize = 64

    private static let sRGBColorSpace: CGColorSpace = {
        CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    }()

    let packID: String
    let theme: CursorTrailTheme
    let spriteMask: CGImage?
    let tintedSprites: [CGImage]

    init(packID: String, theme: CursorTrailTheme, spriteMask: CGImage?) {
        self.packID = packID
        self.theme = theme
        self.spriteMask = spriteMask
        self.tintedSprites = Self.bakeTintedSprites(from: spriteMask, theme: theme)
    }

    /// Default neon appearance synchronized with the macOS system arrow cursor.
    static let defaultSystem = MBCursorTrailAppearance(
        packID: "",
        theme: .defaultNeon,
        spriteMask: renderArrowMask(for: nil)
    )

    /// Builds a trail appearance (theme + mini-cursor silhouette mask) from `pack`, or `.defaultSystem` when `nil`.
    static func make(for pack: CursorPack?) -> MBCursorTrailAppearance {
        guard let pack else { return defaultSystem }
        return MBCursorTrailAppearance(
            packID: pack.id,
            theme: CursorTrailTheme.extract(from: pack),
            spriteMask: renderArrowMask(for: pack)
        )
    }

    /// Converts an sRGB `CursorRGBA` into an `NSColor`.
    static func nsColor(_ rgba: CursorRGBA) -> NSColor {
        NSColor(
            srgbRed: CGFloat(rgba.red),
            green: CGFloat(rgba.green),
            blue: CGFloat(rgba.blue),
            alpha: CGFloat(rgba.alpha)
        )
    }

    /// Evaluates `theme.spectralColor(at:)` as an sRGB `NSColor`.
    func spectralNSColor(_ fraction: CGFloat) -> NSColor {
        theme.spectralNSColor(fraction)
    }

    /// Returns a pre-tinted mini-cursor `CGImage` quantized to the nearest spectral stop
    /// so 120 Hz spark rendering performs zero per-frame bitmap allocations or `clip(to:mask:)` calls.
    func tintedSprite(forSpectrum fraction: CGFloat) -> CGImage? {
        guard !tintedSprites.isEmpty else { return nil }
        let clamped = fraction.isFinite ? max(0, min(1, fraction)) : 0
        let maxIndex = tintedSprites.count - 1
        let index = min(maxIndex, max(0, Int((clamped * CGFloat(maxIndex)).rounded())))
        return tintedSprites[index]
    }

    /// Renders a normalized 48×48 sRGB premultiplied-white `(255, 255, 255, alpha)` silhouette
    /// from `pack`'s `.arrow` glyph (frame 0) or `NSCursor.arrow.image` when `pack == nil`.
    static func renderArrowMask(for pack: CursorPack?) -> CGImage? {
        if let pack,
           let glyph = pack.glyph(for: .arrow) ?? pack.glyphs.first,
           let rendered = MBCursorPackRenderer.renderPreviewFrame(
               glyph: glyph,
               palette: pack.palette,
               phase: 0,
               pixelSize: sourceRenderSize
           ),
           let normalized = normalizeToWhiteAlphaMask(from: rendered) {
            return normalized
        }

        if let systemSource = renderSystemArrowSource(),
           let normalized = normalizeToWhiteAlphaMask(from: systemSource) {
            return normalized
        }

        if let fallbackSource = renderFallbackArrowSource(),
           let normalized = normalizeToWhiteAlphaMask(from: fallbackSource) {
            return normalized
        }

        return nil
    }

    /// Verifies mask format, pre-tinted sprite cache, top-left orientation, and built-in pack invariants.
    static func verifyInvariants() {
        precondition(defaultSystem.packID.isEmpty, "defaultSystem must have empty packID")
        precondition(defaultSystem.theme.mode == .vivid, "defaultSystem must use .vivid mode")
        guard let systemMask = defaultSystem.spriteMask else {
            preconditionFailure("defaultSystem must produce a non-nil 48x48 spriteMask")
        }
        verifySpriteAppearance(defaultSystem, mask: systemMask, label: "defaultSystem", checkArrowCorners: true)

        let builtinPacks = BuiltinCursorPacks.all
        precondition(builtinPacks.count == 14, "Expected 14 built-in cursor packs")

        var masksByID: [String: CGImage] = [:]
        for pack in builtinPacks {
            let appearance = make(for: pack)
            precondition(appearance.packID == pack.id, "Appearance packID mismatch for \(pack.id)")
            let expectedMode: CursorTrailColorMode = (pack.id == "builtin.liquid_glass" || pack.id == "builtin.swiss_mono")
                ? .adaptiveContrast
                : .vivid
            precondition(
                appearance.theme.mode == expectedMode,
                "Unexpected theme mode \(appearance.theme.mode) for \(pack.id)"
            )
            guard let mask = appearance.spriteMask else {
                preconditionFailure("Missing spriteMask for \(pack.id)")
            }
            verifySpriteAppearance(
                appearance,
                mask: mask,
                label: pack.id,
                checkArrowCorners: pack.id == "builtin.swiss_mono"
            )
            masksByID[pack.id] = mask
        }

        guard let amanitaMask = masksByID["builtin.amanita"],
              let swissMask = masksByID["builtin.swiss_mono"],
              let amanitaBytes = rgbaBytes(of: amanitaMask),
              let swissBytes = rgbaBytes(of: swissMask) else {
            preconditionFailure("Missing amanita or swiss_mono spriteMask bytes")
        }
        precondition(amanitaBytes != swissBytes, "amanita and swiss_mono must produce distinct sprite masks")

        // Verify v2 vivid and monochrome raster packs extract expected trail mode, 48x48 mask, and 12 tinted sprites.
        let vividRaster = MBCursorPackRenderer.makeSyntheticRasterPack(monochrome: false)
        let vividAppearance = make(for: vividRaster)
        precondition(vividAppearance.packID == vividRaster.id, "Vivid raster appearance packID mismatch")
        precondition(vividAppearance.theme.mode == .vivid, "Vivid raster pack must resolve to .vivid trail mode")
        guard let vividMask = vividAppearance.spriteMask else {
            preconditionFailure("Missing spriteMask for vivid raster pack")
        }
        verifySpriteAppearance(
            vividAppearance,
            mask: vividMask,
            label: vividRaster.id,
            checkArrowCorners: true
        )

        let monoRaster = MBCursorPackRenderer.makeSyntheticRasterPack(monochrome: true)
        let monoAppearance = make(for: monoRaster)
        precondition(monoAppearance.packID == monoRaster.id, "Monochrome raster appearance packID mismatch")
        precondition(monoAppearance.theme.mode == .adaptiveContrast, "Monochrome raster pack must resolve to .adaptiveContrast trail mode")
        guard let monoMask = monoAppearance.spriteMask else {
            preconditionFailure("Missing spriteMask for monochrome raster pack")
        }
        verifySpriteAppearance(
            monoAppearance,
            mask: monoMask,
            label: monoRaster.id,
            checkArrowCorners: true
        )
    }

    // MARK: - Private Mask Rasterization & Normalization

    private static func bakeTintedSprites(from spriteMask: CGImage?, theme: CursorTrailTheme) -> [CGImage] {
        guard let spriteMask else { return [] }
        let count = max(1, tintedSpriteBucketCount)
        var sprites: [CGImage] = []
        sprites.reserveCapacity(count)
        for idx in 0..<count {
            let fraction = count > 1 ? CGFloat(idx) / CGFloat(count - 1) : 0
            let color = theme.spectralNSColor(fraction)
            if let sprite = MBVolumetricLight.makeTintedSprite(from: spriteMask, base: color, theme: theme) {
                sprites.append(sprite)
            }
        }
        return sprites
    }

    private static func renderSystemArrowSource() -> CGImage? {
        let cursorImage = NSCursor.arrow.image
        let imgSize = cursorImage.size
        guard imgSize.width.isFinite, imgSize.height.isFinite,
              imgSize.width > 0, imgSize.height > 0,
              let ctx = makeSRGBBitmapContext(width: sourceRenderSize, height: sourceRenderSize) else {
            return nil
        }

        let side = CGFloat(sourceRenderSize)
        let fitScale = side / max(imgSize.width, imgSize.height)
        let drawW = imgSize.width * fitScale
        let drawH = imgSize.height * fitScale
        let drawRect = CGRect(
            x: (side - drawW) * 0.5,
            y: (side - drawH) * 0.5,
            width: drawW,
            height: drawH
        )

        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        cursorImage.draw(in: drawRect, from: .zero, operation: .copy, fraction: 1.0)
        return ctx.makeImage()
    }

    private static func renderFallbackArrowSource() -> CGImage? {
        guard let ctx = makeSRGBBitmapContext(width: sourceRenderSize, height: sourceRenderSize) else {
            return nil
        }
        let side = CGFloat(sourceRenderSize)
        let scale = side / 32.0
        ctx.translateBy(x: 0, y: side)
        ctx.scaleBy(x: scale, y: -scale)

        let arrow = CGMutablePath()
        arrow.move(to: CGPoint(x: 5, y: 4))
        arrow.addLine(to: CGPoint(x: 5, y: 27.5))
        arrow.addLine(to: CGPoint(x: 11.4, y: 21.8))
        arrow.addLine(to: CGPoint(x: 15.5, y: 29.8))
        arrow.addLine(to: CGPoint(x: 19.2, y: 27.8))
        arrow.addLine(to: CGPoint(x: 15.0, y: 19.8))
        arrow.addLine(to: CGPoint(x: 21.8, y: 19.5))
        arrow.closeSubpath()

        ctx.addPath(arrow)
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        ctx.fillPath()
        return ctx.makeImage()
    }

    private static func normalizeToWhiteAlphaMask(from sourceImage: CGImage) -> CGImage? {
        let srcW = sourceImage.width
        let srcH = sourceImage.height
        guard srcW > 0, srcH > 0,
              let srcCtx = makeSRGBBitmapContext(width: srcW, height: srcH),
              let srcData = srcCtx.data else {
            return nil
        }
        srcCtx.draw(sourceImage, in: CGRect(x: 0, y: 0, width: srcW, height: srcH))
        let srcBytes = srcData.assumingMemoryBound(to: UInt8.self)

        var minX = srcW
        var maxX = -1
        var minRow = srcH
        var maxRow = -1
        for row in 0..<srcH {
            let rowOffset = row * srcW * 4
            for col in 0..<srcW {
                if srcBytes[rowOffset + col * 4 + 3] >= 8 {
                    if col < minX { minX = col }
                    if col > maxX { maxX = col }
                    if row < minRow { minRow = row }
                    if row > maxRow { maxRow = row }
                }
            }
        }
        guard maxX >= minX, maxRow >= minRow else { return nil }

        let cropRect = CGRect(
            x: minX,
            y: minRow,
            width: maxX - minX + 1,
            height: maxRow - minRow + 1
        )
        guard let cropped = sourceImage.cropping(to: cropRect),
              let destCtx = makeSRGBBitmapContext(width: maskPixelSize, height: maskPixelSize),
              let destData = destCtx.data else {
            return nil
        }

        let side = CGFloat(maskPixelSize)
        let usable = side - maskMargin * 2.0
        let fitScale = min(usable / cropRect.width, usable / cropRect.height)
        let destW = cropRect.width * fitScale
        let destH = cropRect.height * fitScale
        let destRect = CGRect(
            x: (side - destW) * 0.5,
            y: (side - destH) * 0.5,
            width: destW,
            height: destH
        )

        destCtx.interpolationQuality = .high
        destCtx.draw(cropped, in: destRect)

        let destBytes = destData.assumingMemoryBound(to: UInt8.self)
        var visiblePixels = 0
        for idx in 0..<(maskPixelSize * maskPixelSize) {
            let offset = idx * 4
            let alpha = destBytes[offset + 3]
            if alpha > 0 { visiblePixels += 1 }
            // Premultiplied pure white (255, 255, 255, alpha) -> R = G = B = alpha.
            destBytes[offset + 0] = alpha
            destBytes[offset + 1] = alpha
            destBytes[offset + 2] = alpha
        }
        guard visiblePixels >= 25 else { return nil }
        return destCtx.makeImage()
    }

    private static func makeSRGBBitmapContext(width: Int, height: Int) -> CGContext? {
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

    private static func rgbaBytes(of image: CGImage) -> Data? {
        guard let ctx = makeSRGBBitmapContext(width: image.width, height: image.height),
              let ptr = ctx.data else {
            return nil
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Data(bytes: ptr, count: image.width * image.height * 4)
    }

    private static func verifySpriteAppearance(
        _ appearance: MBCursorTrailAppearance,
        mask: CGImage,
        label: String,
        checkArrowCorners: Bool
    ) {
        precondition(
            mask.width == maskPixelSize && mask.height == maskPixelSize,
            "\(label) mask must be \(maskPixelSize)x\(maskPixelSize), got \(mask.width)x\(mask.height)"
        )
        precondition(
            mask.bitsPerComponent == 8 && mask.alphaInfo == .premultipliedLast,
            "\(label) mask must be 8-bit premultipliedLast RGBA"
        )
        precondition(
            appearance.tintedSprites.count == tintedSpriteBucketCount,
            "\(label) expected \(tintedSpriteBucketCount) pre-tinted sprites, got \(appearance.tintedSprites.count)"
        )
        for sampleFraction in [-0.5, 0.0, 0.5, 1.0, 1.5, CGFloat.nan, CGFloat.infinity] {
            precondition(
                appearance.tintedSprite(forSpectrum: sampleFraction) != nil,
                "\(label) tintedSprite(forSpectrum: \(sampleFraction)) returned nil"
            )
        }

        guard let rawMask = rgbaBytes(of: mask) else {
            preconditionFailure("Unable to inspect raw mask bytes for \(label)")
        }
        rawMask.withUnsafeBytes { buf in
            let bytes = buf.bindMemory(to: UInt8.self)
            for idx in 0..<(maskPixelSize * maskPixelSize) {
                let offset = idx * 4
                let a = bytes[offset + 3]
                precondition(
                    bytes[offset] == a && bytes[offset + 1] == a && bytes[offset + 2] == a,
                    "\(label) mask pixel \(idx) is not pure premultiplied white"
                )
            }
        }

        // Verify the production `.sourceIn` pre-tinting path preserves alpha bounds, orientation, and tint.
        let redTint = NSColor(srgbRed: 0.92, green: 0.22, blue: 0.30, alpha: 1.0)
        guard let tintedRed = MBVolumetricLight.makeTintedSprite(from: mask, base: redTint, theme: .defaultNeon),
              let tintedBytes = rgbaBytes(of: tintedRed) else {
            preconditionFailure("Unable to render tinted sprite for \(label)")
        }

        tintedBytes.withUnsafeBytes { buf in
            let pixels = buf.bindMemory(to: UInt8.self)
            func alphaAt(row: Int, col: Int) -> UInt8 {
                pixels[(row * maskPixelSize + col) * 4 + 3]
            }
            func redAt(row: Int, col: Int) -> UInt8 {
                pixels[(row * maskPixelSize + col) * 4 + 0]
            }
            func blueAt(row: Int, col: Int) -> UInt8 {
                pixels[(row * maskPixelSize + col) * 4 + 2]
            }

            // All 4 outer corners must remain strictly transparent so rotation never creates square edges.
            for (row, col) in [(0, 0), (0, 47), (47, 0), (47, 47), (1, 1), (1, 46), (46, 1), (46, 46)] {
                precondition(
                    alphaAt(row: row, col: col) == 0,
                    "\(label) tinted sprite leaked into corner (\(col), \(row)): alpha=\(alphaAt(row: row, col: col))"
                )
            }

            var totalOpaque = 0
            var upperLeftTipOpaque = 0
            var lowerLeftOpaque = 0
            var upperRightOpaque = 0

            for row in 0..<maskPixelSize {
                for col in 0..<maskPixelSize {
                    let a = alphaAt(row: row, col: col)
                    if a >= 180 {
                        precondition(
                            redAt(row: row, col: col) > blueAt(row: row, col: col),
                            "\(label) tinted sprite lost expected red tint"
                        )
                        totalOpaque += 1
                        if row >= 2 && row < 16 && col >= 2 && col < 24 {
                            upperLeftTipOpaque += 1
                        }
                        if row >= 36 && col < 10 {
                            lowerLeftOpaque += 1
                        }
                        if row < 12 && col >= 36 {
                            upperRightOpaque += 1
                        }
                    }
                }
            }

            precondition(totalOpaque >= 120, "\(label) tinted sprite painted too few opaque pixels: \(totalOpaque)")
            precondition(
                upperLeftTipOpaque >= 4,
                "\(label) cursor tip missing in upper-left region (orientation inverted?): upperLeftTipOpaque=\(upperLeftTipOpaque)"
            )
            if checkArrowCorners {
                precondition(
                    lowerLeftOpaque == 0 && upperRightOpaque == 0,
                    "\(label) arrow silhouette unexpectedly filled opposite corners: lowerLeft=\(lowerLeftOpaque) upperRight=\(upperRightOpaque)"
                )
            }
        }

        // Verify every cached spectral sprite preserves clean transparent corners and matches the mask geometry.
        for (idx, cachedSprite) in appearance.tintedSprites.enumerated() {
            precondition(
                cachedSprite.width == maskPixelSize && cachedSprite.height == maskPixelSize,
                "\(label) tintedSprites[\(idx)] wrong size \(cachedSprite.width)x\(cachedSprite.height)"
            )
            guard let bytes = rgbaBytes(of: cachedSprite) else {
                preconditionFailure("Unable to inspect tintedSprites[\(idx)] for \(label)")
            }
            bytes.withUnsafeBytes { buf in
                let px = buf.bindMemory(to: UInt8.self)
                for (row, col) in [(0, 0), (0, 47), (47, 0), (47, 47)] {
                    let a = px[(row * maskPixelSize + col) * 4 + 3]
                    precondition(a == 0, "\(label) tintedSprites[\(idx)] corner (\(col),\(row)) non-transparent: \(a)")
                }
            }
        }

        // Verify rotated direct image drawing (45 deg) leaves the bounding-box corners strictly transparent.
        let canvasSide = 64
        guard let rotCtx = makeSRGBBitmapContext(width: canvasSide, height: canvasSide),
              let rotPtr = rotCtx.data,
              let sampleSprite = appearance.tintedSprite(forSpectrum: 0.25) else {
            preconditionFailure("Unable to verify rotated spark sprite drawing for \(label)")
        }
        rotCtx.saveGState()
        rotCtx.translateBy(x: 32, y: 32)
        rotCtx.rotate(by: .pi / 4)
        rotCtx.interpolationQuality = .high
        rotCtx.draw(sampleSprite, in: CGRect(x: -16, y: -16, width: 32, height: 32))
        rotCtx.restoreGState()

        let rotPx = rotPtr.assumingMemoryBound(to: UInt8.self)
        var rotVisible = 0
        for row in 0..<canvasSide {
            for col in 0..<canvasSide {
                if rotPx[(row * canvasSide + col) * 4 + 3] >= 128 {
                    rotVisible += 1
                }
            }
        }
        precondition(rotVisible >= 40, "\(label) rotated sprite painted too few visible pixels: \(rotVisible)")
        // Corners of the axis-aligned bounding box around a 32x32 square rotated 45 deg at (32, 32)
        // (half-diagonal ≈ 22.6px -> AABB spans [9..55]) must stay strictly alpha == 0.
        for (row, col) in [(10, 10), (10, 53), (53, 10), (53, 53)] {
            let a = rotPx[(row * canvasSide + col) * 4 + 3]
            precondition(
                a == 0,
                "\(label) rotated sprite leaked into AABB corner (\(col),\(row)): alpha=\(a)"
            )
        }
    }
}

extension CursorTrailTheme {
    /// Converts `rgba` into an sRGB `NSColor`.
    func nsColor(_ rgba: CursorRGBA) -> NSColor {
        MBCursorTrailAppearance.nsColor(rgba)
    }

    /// Interpolates the trail spectrum at `fraction ∈ [0, 1]` as an sRGB `NSColor`.
    func spectralNSColor(_ fraction: CGFloat) -> NSColor {
        MBCursorTrailAppearance.nsColor(spectralColor(at: Double(fraction)))
    }
}

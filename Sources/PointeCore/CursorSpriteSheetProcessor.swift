import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Failures thrown while decoding, sanitizing, or slicing a 2x2 cursor sprite sheet.
public enum CursorSpriteSheetError: Error, Equatable, Sendable, LocalizedError {
    case invalidImageData
    case opaqueBackground
    case invalidQuadrant(CursorPackRole)

    public var errorDescription: String? {
        switch self {
        case .invalidImageData:
            return "Не удалось декодировать спрайт-лист курсоров."
        case .opaqueBackground:
            return "Фон спрайт-листа непрозрачный и не поддаётся очистке."
        case .invalidQuadrant(let role):
            return "Некорректный или пустой фрагмент спрайт-листа для роли \(role.rawValue)."
        }
    }
}

/// Output of slicing, normalizing, calibrating, and palette-sampling a 2x2 cursor sprite sheet.
public struct ProcessedSpriteSheet: Equatable, Sendable {
    public var glyphs: [CursorGlyphRecipe]
    public var sampledInkColors: [String]
    public var refinedPalette: CursorPackPalette
    public var verificationContactSheetPNG: Data

    public init(
        glyphs: [CursorGlyphRecipe],
        sampledInkColors: [String],
        refinedPalette: CursorPackPalette,
        verificationContactSheetPNG: Data
    ) {
        self.glyphs = glyphs
        self.sampledInkColors = sampledInkColors
        self.refinedPalette = refinedPalette
        self.verificationContactSheetPNG = verificationContactSheetPNG
    }
}

/// Output of normalizing individual imported cursor glyph images (one image per role).
public struct ProcessedImportedGlyphs: Equatable, Sendable {
    public var glyphs: [CursorGlyphRecipe]
    public var sampledInkColors: [String]
    public var refinedPalette: CursorPackPalette

    public init(
        glyphs: [CursorGlyphRecipe],
        sampledInkColors: [String],
        refinedPalette: CursorPackPalette
    ) {
        self.glyphs = glyphs
        self.sampledInkColors = sampledInkColors
        self.refinedPalette = refinedPalette
    }
}

/// Pure CoreGraphics/ImageIO processor for 2x2 generated cursor sprite sheets and imported glyph images.
public enum CursorSpriteSheetProcessor {
    public static let normalizedGlyphPixelSize = 256
    public static let contactSheetPixelSize = 512
    public static let minimumSheetPixelSize = 512
    public static let minimumSingleGlyphPixelSize = 32
    public static let maximumSheetPixelSize = 8192

    private static let sRGBColorSpace: CGColorSpace = {
        CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    }()

    private static let rgbaBitmapInfo: UInt32 =
        CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

    private struct RoleLayoutSpec {
        let role: CursorPackRole
        let logicalSize: Double
        let fitWidth: Double
        let fitHeight: Double
        let animationPreset: CursorRasterAnimationPreset
        let canUseSparkMotes: Bool
        let alignCenterOfMass: Bool
    }

    private static let coreRoleSpecs: [RoleLayoutSpec] = [
        RoleLayoutSpec(
            role: .arrow,
            logicalSize: 24,
            fitWidth: 208,
            fitHeight: 208,
            animationPreset: .sheenAndSway,
            canUseSparkMotes: true,
            alignCenterOfMass: false
        ),
        RoleLayoutSpec(
            role: .pointingHand,
            logicalSize: 24,
            fitWidth: 208,
            fitHeight: 208,
            animationPreset: .sheenAndSway,
            canUseSparkMotes: false,
            alignCenterOfMass: false
        ),
        RoleLayoutSpec(
            role: .iBeam,
            logicalSize: 22,
            fitWidth: 192,
            fitHeight: 216,
            animationPreset: .pulseAndSheen,
            canUseSparkMotes: false,
            alignCenterOfMass: false
        ),
        RoleLayoutSpec(
            role: .wait,
            logicalSize: 22,
            fitWidth: 184,
            fitHeight: 184,
            animationPreset: .spinAndPulse,
            canUseSparkMotes: false,
            alignCenterOfMass: true
        ),
    ]

    // MARK: - Public API

    /// Slices a 2x2 PNG sprite sheet into 4 normalized `256x256` raster cursor glyphs,
    /// calibrates baseline hotspots, extracts dominant ink colors, and renders a `512x512` contact sheet.
    public static func process(
        sheetPNG: Data,
        provisionalPalette: CursorPackPalette,
        animated: Bool,
        sparkMotes: Bool
    ) throws -> ProcessedSpriteSheet {
        guard var sheetBuffer = decodeRGBA8Buffer(from: sheetPNG),
              sheetBuffer.width == sheetBuffer.height,
              sheetBuffer.width >= minimumSheetPixelSize,
              sheetBuffer.width <= maximumSheetPixelSize
        else {
            throw CursorSpriteSheetError.invalidImageData
        }

        try sanitizeAlpha(&sheetBuffer)

        let (seamX, seamY) = findAdaptiveSeams(in: sheetBuffer)

        var glyphs: [CursorGlyphRecipe] = []
        var glyphBuffers: [(role: CursorPackRole, buffer: RGBABuffer, cgImage: CGImage, hotSpot: CursorPoint2D)] = []
        glyphs.reserveCapacity(coreRoleSpecs.count)
        glyphBuffers.reserveCapacity(coreRoleSpecs.count)

        for spec in coreRoleSpecs {
            let cellBounds = quadrantBounds(
                for: spec.role,
                width: sheetBuffer.width,
                height: sheetBuffer.height,
                seamX: seamX,
                seamY: seamY
            )
            let trimmed = try extractCleanQuadrant(
                from: sheetBuffer,
                xRange: cellBounds.xRange,
                yRange: cellBounds.yRange,
                role: spec.role
            )
            let normalized = try normalizeQuadrant(
                trimmed,
                spec: spec,
                role: spec.role
            )
            let baselineHotSpot = detectBaselineHotSpot(
                in: normalized.buffer,
                role: spec.role,
                logicalSize: spec.logicalSize
            )

            let preset: CursorRasterAnimationPreset = animated ? spec.animationPreset : .none
            let motes = animated && sparkMotes && spec.canUseSparkMotes

            glyphs.append(
                CursorGlyphRecipe(
                    role: spec.role,
                    width: spec.logicalSize,
                    height: spec.logicalSize,
                    hotSpotX: baselineHotSpot.x,
                    hotSpotY: baselineHotSpot.y,
                    contrastRim: true,
                    layers: [],
                    raster: CursorRasterGlyph(
                        pngData: normalized.pngData,
                        animationPreset: preset,
                        sparkMotes: motes
                    )
                )
            )
            glyphBuffers.append((spec.role, normalized.buffer, normalized.cgImage, baselineHotSpot))
        }

        let (sampledInkColors, refinedPalette) = extractPalette(
            from: glyphBuffers.map { ($0.role, $0.buffer) },
            provisionalPalette: provisionalPalette
        )

        guard let contactSheetPNG = renderVerificationContactSheet(glyphEntries: glyphBuffers) else {
            throw CursorSpriteSheetError.invalidImageData
        }

        return ProcessedSpriteSheet(
            glyphs: glyphs,
            sampledInkColors: sampledInkColors,
            refinedPalette: refinedPalette,
            verificationContactSheetPNG: contactSheetPNG
        )
    }

    /// Returns the pixel dimensions of an encoded image without fully rasterizing it, or `nil` if unreadable.
    public static func imageDimensions(of data: Data) -> (width: Int, height: Int)? {
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int,
              width > 0,
              height > 0
        else {
            return nil
        }
        return (width, height)
    }

    /// Normalizes individually supplied cursor images (at least the 4 required roles, plus optional
    /// auxiliary roles) into `256x256` RGBA8 glyphs, mapping any normalized `0...1` hotspot overrides
    /// through the crop-and-scale transform and extracting palette & ink colors.
    public static func processIndividualImages(
        _ imagesByRole: [CursorPackRole: Data],
        provisionalPalette: CursorPackPalette,
        hotSpotOverrides: [CursorPackRole: CursorPoint2D] = [:],
        logicalSizeOverrides: [CursorPackRole: Double] = [:],
        primaryAnimationPreset: CursorRasterAnimationPreset,
        animated: Bool,
        sparkMotes: Bool = false
    ) throws -> ProcessedImportedGlyphs {
        for required in CursorPackRole.requiredRoles where imagesByRole[required] == nil {
            throw CursorSpriteSheetError.invalidQuadrant(required)
        }

        var glyphs: [CursorGlyphRecipe] = []
        var glyphBuffers: [(role: CursorPackRole, buffer: RGBABuffer)] = []
        glyphs.reserveCapacity(imagesByRole.count)
        glyphBuffers.reserveCapacity(imagesByRole.count)

        for role in CursorPackRole.allCases {
            guard let imageData = imagesByRole[role] else { continue }
            guard var buffer = decodeRGBA8Buffer(from: imageData),
                  buffer.width >= minimumSingleGlyphPixelSize,
                  buffer.height >= minimumSingleGlyphPixelSize,
                  buffer.width <= maximumSheetPixelSize,
                  buffer.height <= maximumSheetPixelSize
            else {
                throw CursorSpriteSheetError.invalidQuadrant(role)
            }

            try sanitizeAlpha(&buffer)

            let extracted = try extractCleanGlyph(
                from: buffer,
                xRange: 0..<buffer.width,
                yRange: 0..<buffer.height,
                role: role,
                singleGlyph: true
            )
            let baseSpec = layoutSpec(for: role)
            let logicalSize: Double
            if let overrideSize = logicalSizeOverrides[role], overrideSize.isFinite {
                logicalSize = min(CursorPackValidator.canvasRange.upperBound, max(CursorPackValidator.canvasRange.lowerBound, overrideSize))
            } else {
                logicalSize = baseSpec.logicalSize
            }
            let normalized = try normalizeQuadrantWithRect(
                extracted.buffer,
                spec: baseSpec,
                role: role
            )
            let baselineHotSpot = detectBaselineHotSpot(
                in: normalized.buffer,
                role: role,
                logicalSize: logicalSize
            )

            let hotSpot: CursorPoint2D
            if let override = hotSpotOverrides[role],
               override.x.isFinite,
               override.y.isFinite,
               (0.0...1.0).contains(override.x),
               (0.0...1.0).contains(override.y),
               extracted.buffer.width > 0,
               extracted.buffer.height > 0
            {
                let origX = override.x * Double(buffer.width)
                let origY = override.y * Double(buffer.height)
                let trimmedX = origX - Double(extracted.originX)
                let trimmedY = origY - Double(extracted.originY)
                let targetSize = Double(normalizedGlyphPixelSize)
                let topLeftX = normalized.drawRect.origin.x
                let topLeftY = targetSize - normalized.drawRect.origin.y - normalized.drawRect.size.height
                let scaleX = normalized.drawRect.size.width / Double(extracted.buffer.width)
                let scaleY = normalized.drawRect.size.height / Double(extracted.buffer.height)
                let normX = min(1.0, max(0.0, (topLeftX + trimmedX * scaleX) / targetSize))
                let normY = min(1.0, max(0.0, (topLeftY + trimmedY * scaleY) / targetSize))
                hotSpot = snapHotSpot(
                    normalizedX: normX,
                    normalizedY: normY,
                    inGlyphPNG: normalized.pngData,
                    logicalSize: logicalSize,
                    fallback: baselineHotSpot
                )
            } else {
                hotSpot = baselineHotSpot
            }

            let preset: CursorRasterAnimationPreset
            if !animated || primaryAnimationPreset == .none {
                preset = .none
            } else {
                switch role {
                case .arrow, .pointingHand:
                    preset = primaryAnimationPreset
                case .iBeam:
                    preset = .calmGlow
                case .wait:
                    preset = .spinAndPulse
                case .openHand, .closedHand, .resizeH, .resizeV, .crosshair:
                    preset = .none
                }
            }
            let motes = animated && primaryAnimationPreset != .none && sparkMotes && baseSpec.canUseSparkMotes

            glyphs.append(
                CursorGlyphRecipe(
                    role: role,
                    width: logicalSize,
                    height: logicalSize,
                    hotSpotX: hotSpot.x,
                    hotSpotY: hotSpot.y,
                    contrastRim: true,
                    layers: [],
                    raster: CursorRasterGlyph(
                        pngData: normalized.pngData,
                        animationPreset: preset,
                        sparkMotes: motes
                    )
                )
            )
            glyphBuffers.append((role, normalized.buffer))
        }

        let (sampledInkColors, refinedPalette) = extractPalette(
            from: glyphBuffers,
            provisionalPalette: provisionalPalette
        )

        return ProcessedImportedGlyphs(
            glyphs: glyphs,
            sampledInkColors: sampledInkColors,
            refinedPalette: refinedPalette
        )
    }

    private static func layoutSpec(for role: CursorPackRole) -> RoleLayoutSpec {
        if let core = coreRoleSpecs.first(where: { $0.role == role }) {
            return core
        }
        return RoleLayoutSpec(
            role: role,
            logicalSize: 22,
            fitWidth: 204,
            fitHeight: 204,
            animationPreset: .none,
            canUseSparkMotes: false,
            alignCenterOfMass: false
        )
    }

    /// Snaps normalized `0...1` coordinates onto the nearest opaque glyph pixel within an `8%` radius,
    /// falling back to `fallback` if coordinates are non-finite, out of range, or too far from artwork.
    public static func snapHotSpot(
        normalizedX: Double,
        normalizedY: Double,
        inGlyphPNG: Data,
        logicalSize: Double,
        fallback: CursorPoint2D
    ) -> CursorPoint2D {
        guard normalizedX.isFinite,
              normalizedY.isFinite,
              (0.0...1.0).contains(normalizedX),
              (0.0...1.0).contains(normalizedY),
              logicalSize.isFinite,
              logicalSize > 0,
              let buffer = decodeRGBA8Buffer(from: inGlyphPNG),
              buffer.width > 0,
              buffer.height > 0
        else {
            return fallback
        }

        let w = buffer.width
        let h = buffer.height
        let targetX = normalizedX * Double(w)
        let targetY = normalizedY * Double(h)
        let ix = min(w - 1, max(0, Int(floor(targetX))))
        let iy = min(h - 1, max(0, Int(floor(targetY))))

        if buffer.alpha(at: ix, y: iy) >= 64 {
            return CursorPoint2D(
                x: normalizedX * logicalSize,
                y: normalizedY * logicalSize
            )
        }

        let maxRadius = Double(min(w, h)) * 0.08
        let maxRadiusSquared = maxRadius * maxRadius
        let searchRange = Int(ceil(maxRadius))

        let minX = max(0, ix - searchRange)
        let maxX = min(w - 1, ix + searchRange)
        let minY = max(0, iy - searchRange)
        let maxY = min(h - 1, iy + searchRange)

        var bestX = -1
        var bestY = -1
        var bestDistSquared = Double.infinity
        var bestAlpha: UInt8 = 0

        for py in minY...maxY {
            let dy = (Double(py) + 0.5) - targetY
            for px in minX...maxX {
                let alpha = buffer.alpha(at: px, y: py)
                guard alpha >= 128 else { continue }
                let dx = (Double(px) + 0.5) - targetX
                let distSq = dx * dx + dy * dy
                guard distSq <= maxRadiusSquared else { continue }

                let isBetterDistance = distSq < bestDistSquared - 1e-9
                let isTieWithHigherAlpha = abs(distSq - bestDistSquared) <= 1e-9 && alpha > bestAlpha
                if isBetterDistance || isTieWithHigherAlpha {
                    bestDistSquared = distSq
                    bestX = px
                    bestY = py
                    bestAlpha = alpha
                }
            }
        }

        guard bestX >= 0, bestY >= 0 else {
            return fallback
        }

        return CursorPoint2D(
            x: ((Double(bestX) + 0.5) / Double(w)) * logicalSize,
            y: ((Double(bestY) + 0.5) / Double(h)) * logicalSize
        )
    }

    // MARK: - RGBA Buffer & ImageIO Helpers

    private struct RGBABuffer {
        let width: Int
        let height: Int
        var bytes: [UInt8]

        init(width: Int, height: Int, bytes: [UInt8]? = nil) {
            self.width = width
            self.height = height
            self.bytes = bytes ?? [UInt8](repeating: 0, count: width * height * 4)
        }

        func alpha(at x: Int, y: Int) -> UInt8 {
            bytes[(y * width + x) * 4 + 3]
        }

        func unpremultipliedRGB255(atPixelIndex index: Int) -> (r: Double, g: Double, b: Double, a: UInt8) {
            let offset = index * 4
            let a = bytes[offset + 3]
            guard a > 0 else { return (0, 0, 0, 0) }
            if a == 255 {
                return (Double(bytes[offset]), Double(bytes[offset + 1]), Double(bytes[offset + 2]), a)
            }
            let scale = 255.0 / Double(a)
            let r = min(255.0, Double(bytes[offset]) * scale)
            let g = min(255.0, Double(bytes[offset + 1]) * scale)
            let b = min(255.0, Double(bytes[offset + 2]) * scale)
            return (r, g, b, a)
        }

        mutating func zeroPixel(atPixelIndex index: Int) {
            let offset = index * 4
            bytes[offset] = 0
            bytes[offset + 1] = 0
            bytes[offset + 2] = 0
            bytes[offset + 3] = 0
        }

        mutating func scaleAlpha(atPixelIndex index: Int, to newAlpha: UInt8) {
            let offset = index * 4
            let oldAlpha = bytes[offset + 3]
            guard newAlpha > 0, oldAlpha > 0 else {
                zeroPixel(atPixelIndex: index)
                return
            }
            let ratio = Double(newAlpha) / Double(oldAlpha)
            bytes[offset] = UInt8(min(Int(newAlpha), max(0, Int((Double(bytes[offset]) * ratio).rounded()))))
            bytes[offset + 1] = UInt8(min(Int(newAlpha), max(0, Int((Double(bytes[offset + 1]) * ratio).rounded()))))
            bytes[offset + 2] = UInt8(min(Int(newAlpha), max(0, Int((Double(bytes[offset + 2]) * ratio).rounded()))))
            bytes[offset + 3] = newAlpha
        }

        func makeCGImage() -> CGImage? {
            var copy = bytes
            return copy.withUnsafeMutableBytes { ptr -> CGImage? in
                guard let ctx = CGContext(
                    data: ptr.baseAddress,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: width * 4,
                    space: CursorSpriteSheetProcessor.sRGBColorSpace,
                    bitmapInfo: CursorSpriteSheetProcessor.rgbaBitmapInfo
                ) else {
                    return nil
                }
                return ctx.makeImage()
            }
        }
    }

    private static func decodeRGBA8Buffer(from data: Data) -> RGBABuffer? {
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else {
            return nil
        }
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0, width <= maximumSheetPixelSize, height <= maximumSheetPixelSize else {
            return nil
        }

        var buffer = RGBABuffer(width: width, height: height)
        let drawn = buffer.bytes.withUnsafeMutableBytes { ptr -> Bool in
            guard let ctx = CGContext(
                data: ptr.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: sRGBColorSpace,
                bitmapInfo: rgbaBitmapInfo
            ) else {
                return false
            }
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? buffer : nil
    }

    private static func encodePNG(_ image: CGImage) -> Data? {
        guard let mutableData = CFDataCreateMutable(nil, 0),
              let destination = CGImageDestinationCreateWithData(
                  mutableData,
                  UTType.png.identifier as CFString,
                  1,
                  nil
              )
        else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            return nil
        }
        return mutableData as Data
    }

    // MARK: - Alpha Sanitization & Flat-Matte Recovery

    private static func sanitizeAlpha(_ buffer: inout RGBABuffer) throws {
        let width = buffer.width
        let height = buffer.height
        let borderThickness = max(2, min(8, min(width, height) / 8))

        var alphaHist = [Int](repeating: 0, count: 256)
        var borderIndices: [Int] = []
        borderIndices.reserveCapacity(width * borderThickness * 4)

        for y in 0..<height {
            let isBorderRow = y < borderThickness || y >= height - borderThickness
            for x in 0..<width {
                if isBorderRow || x < borderThickness || x >= width - borderThickness {
                    let idx = y * width + x
                    borderIndices.append(idx)
                    alphaHist[Int(buffer.bytes[idx * 4 + 3])] += 1
                }
            }
        }

        let medianAlpha = histogramMedian(alphaHist, totalCount: borderIndices.count)
        if medianAlpha < 16 {
            zeroSubthresholdDust(&buffer, threshold: 10)
            return
        }

        var rHist = [Int](repeating: 0, count: 256)
        var gHist = [Int](repeating: 0, count: 256)
        var bHist = [Int](repeating: 0, count: 256)
        var borderRGBCount = 0
        var sumR = 0.0
        var sumG = 0.0
        var sumB = 0.0

        for idx in borderIndices {
            let (r, g, b, a) = buffer.unpremultipliedRGB255(atPixelIndex: idx)
            guard a >= 16 else { continue }
            borderRGBCount += 1
            sumR += r
            sumG += g
            sumB += b
            rHist[min(255, max(0, Int(r.rounded())))] += 1
            gHist[min(255, max(0, Int(g.rounded())))] += 1
            bHist[min(255, max(0, Int(b.rounded())))] += 1
        }

        guard borderRGBCount > 0 else {
            throw CursorSpriteSheetError.opaqueBackground
        }

        let meanR = sumR / Double(borderRGBCount)
        let meanG = sumG / Double(borderRGBCount)
        let meanB = sumB / Double(borderRGBCount)

        var varR = 0.0
        var varG = 0.0
        var varB = 0.0
        for idx in borderIndices {
            let (r, g, b, a) = buffer.unpremultipliedRGB255(atPixelIndex: idx)
            guard a >= 16 else { continue }
            varR += (r - meanR) * (r - meanR)
            varG += (g - meanG) * (g - meanG)
            varB += (b - meanB) * (b - meanB)
        }

        let stdR = sqrt(varR / Double(borderRGBCount))
        let stdG = sqrt(varG / Double(borderRGBCount))
        let stdB = sqrt(varB / Double(borderRGBCount))
        guard stdR < 18.0 && stdG < 18.0 && stdB < 18.0 else {
            throw CursorSpriteSheetError.opaqueBackground
        }

        let medR = Double(histogramMedian(rHist, totalCount: borderRGBCount))
        let medG = Double(histogramMedian(gHist, totalCount: borderRGBCount))
        let medB = Double(histogramMedian(bHist, totalCount: borderRGBCount))

        try floodFillMatteRemoval(&buffer, targetR: medR, targetG: medG, targetB: medB)
    }

    private static func floodFillMatteRemoval(
        _ buffer: inout RGBABuffer,
        targetR: Double,
        targetG: Double,
        targetB: Double
    ) throws {
        let width = buffer.width
        let height = buffer.height
        let pixelCount = width * height

        var visited = [Bool](repeating: false, count: pixelCount)
        var queue: [Int] = []
        queue.reserveCapacity(pixelCount / 2)

        let corners = [
            0,
            width - 1,
            (height - 1) * width,
            pixelCount - 1,
        ]

        for corner in corners {
            guard !visited[corner] else { continue }
            let (r, g, b, a) = buffer.unpremultipliedRGB255(atPixelIndex: corner)
            let dist = hypot3(r - targetR, g - targetG, b - targetB)
            if a < 16 || dist <= 28.0 {
                visited[corner] = true
                queue.append(corner)
            }
        }

        var head = 0
        while head < queue.count {
            let idx = queue[head]
            head += 1

            let (r, g, b, a) = buffer.unpremultipliedRGB255(atPixelIndex: idx)
            if a < 16 {
                buffer.zeroPixel(atPixelIndex: idx)
            } else {
                let dist = hypot3(r - targetR, g - targetG, b - targetB)
                if dist <= 28.0 {
                    buffer.zeroPixel(atPixelIndex: idx)
                } else if dist <= 44.0 {
                    let factor = min(1.0, max(0.0, (dist - 28.0) / 16.0))
                    let featheredAlpha = UInt8(min(255, max(0, Int((Double(a) * factor).rounded()))))
                    if featheredAlpha < 10 {
                        buffer.zeroPixel(atPixelIndex: idx)
                    } else {
                        buffer.scaleAlpha(atPixelIndex: idx, to: featheredAlpha)
                    }
                    continue
                } else {
                    continue
                }
            }

            let x = idx % width
            let y = idx / width
            if x > 0 {
                let left = idx - 1
                if !visited[left] {
                    visited[left] = true
                    queue.append(left)
                }
            }
            if x + 1 < width {
                let right = idx + 1
                if !visited[right] {
                    visited[right] = true
                    queue.append(right)
                }
            }
            if y > 0 {
                let up = idx - width
                if !visited[up] {
                    visited[up] = true
                    queue.append(up)
                }
            }
            if y + 1 < height {
                let down = idx + width
                if !visited[down] {
                    visited[down] = true
                    queue.append(down)
                }
            }
        }

        zeroSubthresholdDust(&buffer, threshold: 10)

        var foregroundCount = 0
        for i in 0..<pixelCount where buffer.bytes[i * 4 + 3] >= 24 {
            foregroundCount += 1
        }
        let coverage = Double(foregroundCount) / Double(pixelCount)
        guard coverage >= 0.04 && coverage <= 0.75 else {
            throw CursorSpriteSheetError.opaqueBackground
        }
    }

    private static func zeroSubthresholdDust(_ buffer: inout RGBABuffer, threshold: UInt8) {
        let pixelCount = buffer.width * buffer.height
        for i in 0..<pixelCount where buffer.bytes[i * 4 + 3] < threshold {
            buffer.zeroPixel(atPixelIndex: i)
        }
    }

    private static func histogramMedian(_ counts: [Int], totalCount: Int) -> Int {
        guard totalCount > 0 else { return 0 }
        let target = totalCount / 2
        var cumulative = 0
        for value in 0..<counts.count {
            cumulative += counts[value]
            if cumulative > target {
                return value
            }
        }
        return counts.count - 1
    }

    private static func hypot3(_ dx: Double, _ dy: Double, _ dz: Double) -> Double {
        sqrt(dx * dx + dy * dy + dz * dz)
    }

    // MARK: - Adaptive Seam Search & Quadrant Extraction

    private static func findAdaptiveSeams(in buffer: RGBABuffer) -> (seamX: Int, seamY: Int) {
        let seamX = bestSeamCoordinate(length: buffer.width, crossLength: buffer.height) { col, row in
            buffer.alpha(at: col, y: row)
        }
        let seamY = bestSeamCoordinate(length: buffer.height, crossLength: buffer.width) { row, col in
            buffer.alpha(at: col, y: row)
        }
        return (seamX, seamY)
    }

    private static func bestSeamCoordinate(
        length: Int,
        crossLength: Int,
        alphaAt: (Int, Int) -> UInt8
    ) -> Int {
        let minIndex = max(1, Int((Double(length) * 0.44).rounded(.down)))
        let maxIndex = min(length - 1, Int((Double(length) * 0.56).rounded(.up)))
        let midpoint = Double(length) * 0.5

        var bestIndex = length / 2
        var bestAlphaSum = Int.max
        var bestCenterDistance = Double.infinity

        for index in minIndex...maxIndex {
            var sum = 0
            for cross in 0..<crossLength {
                sum += Int(alphaAt(index, cross))
            }
            let centerDistance = abs(Double(index) - midpoint)
            if sum < bestAlphaSum || (sum == bestAlphaSum && centerDistance < bestCenterDistance) {
                bestAlphaSum = sum
                bestCenterDistance = centerDistance
                bestIndex = index
            }
        }

        return bestIndex
    }

    private static func quadrantBounds(
        for role: CursorPackRole,
        width: Int,
        height: Int,
        seamX: Int,
        seamY: Int
    ) -> (xRange: Range<Int>, yRange: Range<Int>) {
        switch role {
        case .arrow:
            return (0..<seamX, 0..<seamY)
        case .pointingHand:
            return (seamX..<width, 0..<seamY)
        case .iBeam:
            return (0..<seamX, seamY..<height)
        case .wait:
            return (seamX..<width, seamY..<height)
        case .openHand, .closedHand, .resizeH, .resizeV, .crosshair:
            return (0..<seamX, 0..<seamY)
        }
    }

    private struct ConnectedComponent {
        let id: Int
        let area: Int
        let minX: Int
        let maxX: Int
        let minY: Int
        let maxY: Int
    }

    private static func extractCleanQuadrant(
        from sheet: RGBABuffer,
        xRange: Range<Int>,
        yRange: Range<Int>,
        role: CursorPackRole
    ) throws -> RGBABuffer {
        try extractCleanGlyph(from: sheet, xRange: xRange, yRange: yRange, role: role, singleGlyph: false).buffer
    }

    private static func extractCleanGlyph(
        from sheet: RGBABuffer,
        xRange: Range<Int>,
        yRange: Range<Int>,
        role: CursorPackRole,
        singleGlyph: Bool
    ) throws -> (buffer: RGBABuffer, originX: Int, originY: Int) {
        let cellW = xRange.count
        let cellH = yRange.count
        guard cellW > 0, cellH > 0 else {
            throw CursorSpriteSheetError.invalidQuadrant(role)
        }

        let cellCount = cellW * cellH
        var labels = [Int](repeating: 0, count: cellCount)
        var components: [ConnectedComponent] = []
        var stack: [Int] = []
        stack.reserveCapacity(1024)

        let originX = xRange.lowerBound
        let originY = yRange.lowerBound

        for localY in 0..<cellH {
            for localX in 0..<cellW {
                let cellIdx = localY * cellW + localX
                guard labels[cellIdx] == 0 else { continue }
                guard sheet.alpha(at: originX + localX, y: originY + localY) >= 24 else { continue }

                let compID = components.count + 1
                labels[cellIdx] = compID
                stack.append(cellIdx)

                var area = 0
                var minX = localX
                var maxX = localX
                var minY = localY
                var maxY = localY

                while let current = stack.popLast() {
                    let cx = current % cellW
                    let cy = current / cellW
                    area += 1
                    minX = min(minX, cx)
                    maxX = max(maxX, cx)
                    minY = min(minY, cy)
                    maxY = max(maxY, cy)

                    if cx > 0 {
                        let n = current - 1
                        if labels[n] == 0, sheet.alpha(at: originX + cx - 1, y: originY + cy) >= 24 {
                            labels[n] = compID
                            stack.append(n)
                        }
                    }
                    if cx + 1 < cellW {
                        let n = current + 1
                        if labels[n] == 0, sheet.alpha(at: originX + cx + 1, y: originY + cy) >= 24 {
                            labels[n] = compID
                            stack.append(n)
                        }
                    }
                    if cy > 0 {
                        let n = current - cellW
                        if labels[n] == 0, sheet.alpha(at: originX + cx, y: originY + cy - 1) >= 24 {
                            labels[n] = compID
                            stack.append(n)
                        }
                    }
                    if cy + 1 < cellH {
                        let n = current + cellW
                        if labels[n] == 0, sheet.alpha(at: originX + cx, y: originY + cy + 1) >= 24 {
                            labels[n] = compID
                            stack.append(n)
                        }
                    }
                }

                components.append(
                    ConnectedComponent(
                        id: compID,
                        area: area,
                        minX: minX,
                        maxX: maxX,
                        minY: minY,
                        maxY: maxY
                    )
                )
            }
        }

        guard let largest = components.max(by: {
            if $0.area != $1.area { return $0.area < $1.area }
            if $0.minY != $1.minY { return $0.minY > $1.minY }
            return $0.minX > $1.minX
        }) else {
            throw CursorSpriteSheetError.invalidQuadrant(role)
        }

        let cellDiagonal = hypot(Double(cellW), Double(cellH))
        let maxBBoxDistance = 0.16 * cellDiagonal
        let minSecondaryArea = max(1.0, Double(largest.area) * 0.02)

        var retainedIDs = Set<Int>([largest.id])
        var retainedComponents = [largest]
        var boundMinX = largest.minX
        var boundMaxX = largest.maxX
        var boundMinY = largest.minY
        var boundMaxY = largest.maxY
        var retainedPixels = largest.area

        // Expand transitively across nearby substantial components so disconnected
        // multi-part glyphs (such as segmented circular wait rings) keep all sectors,
        // while isolated corner dust and far-away stray fragments remain excluded.
        let candidates = components.filter { $0.id != largest.id && Double($0.area) >= minSecondaryArea }
        var added = true
        while added {
            added = false
            for comp in candidates where !retainedIDs.contains(comp.id) {
                guard retainedComponents.contains(where: { boundingBoxDistance(comp, $0) <= maxBBoxDistance }) else {
                    continue
                }
                retainedIDs.insert(comp.id)
                retainedComponents.append(comp)
                boundMinX = min(boundMinX, comp.minX)
                boundMaxX = max(boundMaxX, comp.maxX)
                boundMinY = min(boundMinY, comp.minY)
                boundMaxY = max(boundMaxY, comp.maxY)
                retainedPixels += comp.area
                added = true
            }
        }

        let bboxW = boundMaxX - boundMinX + 1
        let bboxH = boundMaxY - boundMinY + 1
        if singleGlyph {
            let maxSide = max(cellW, cellH)
            let minMajorSide = max(10, Int((Double(maxSide) * 0.08).rounded()))
            let isSlenderRole = (role == .iBeam || role == .resizeH || role == .resizeV)
            let minMinorSide = isSlenderRole ? 3 : max(10, Int((Double(maxSide) * 0.06).rounded()))
            let minOpaquePixels = max(24, Int((Double(minMajorSide) * Double(minMinorSide) * 0.25).rounded()))
            guard max(bboxW, bboxH) >= minMajorSide,
                  min(bboxW, bboxH) >= minMinorSide,
                  retainedPixels >= minOpaquePixels
            else {
                throw CursorSpriteSheetError.invalidQuadrant(role)
            }
        } else {
            let scale = Double(sheet.width) / 1024.0
            let minBBoxSide = max(16, Int((40.0 * scale).rounded()))
            let minOpaquePixels = max(64, Int((400.0 * scale * scale).rounded()))

            guard bboxW >= minBBoxSide,
                  bboxH >= minBBoxSide,
                  retainedPixels >= minOpaquePixels
            else {
                throw CursorSpriteSheetError.invalidQuadrant(role)
            }
        }

        var trimmed = RGBABuffer(width: bboxW, height: bboxH)
        for ty in 0..<bboxH {
            let localY = boundMinY + ty
            let sheetY = originY + localY
            for tx in 0..<bboxW {
                let localX = boundMinX + tx
                let sheetX = originX + localX
                let cellIdx = localY * cellW + localX
                let compID = labels[cellIdx]

                let shouldKeep: Bool
                if compID != 0 {
                    shouldKeep = retainedIDs.contains(compID)
                } else {
                    shouldKeep = hasNeighborInRetained(
                        localX: localX,
                        localY: localY,
                        cellW: cellW,
                        cellH: cellH,
                        labels: labels,
                        retainedIDs: retainedIDs
                    )
                }

                guard shouldKeep else { continue }
                let srcOffset = (sheetY * sheet.width + sheetX) * 4
                let dstOffset = (ty * bboxW + tx) * 4
                trimmed.bytes[dstOffset] = sheet.bytes[srcOffset]
                trimmed.bytes[dstOffset + 1] = sheet.bytes[srcOffset + 1]
                trimmed.bytes[dstOffset + 2] = sheet.bytes[srcOffset + 2]
                trimmed.bytes[dstOffset + 3] = sheet.bytes[srcOffset + 3]
            }
        }

        return (trimmed, originX + boundMinX, originY + boundMinY)
    }

    private static func boundingBoxDistance(_ a: ConnectedComponent, _ b: ConnectedComponent) -> Double {
        let dx = max(0, max(a.minX - b.maxX, b.minX - a.maxX))
        let dy = max(0, max(a.minY - b.maxY, b.minY - a.maxY))
        return hypot(Double(dx), Double(dy))
    }

    private static func hasNeighborInRetained(
        localX: Int,
        localY: Int,
        cellW: Int,
        cellH: Int,
        labels: [Int],
        retainedIDs: Set<Int>
    ) -> Bool {
        let minNY = max(0, localY - 1)
        let maxNY = min(cellH - 1, localY + 1)
        let minNX = max(0, localX - 1)
        let maxNX = min(cellW - 1, localX + 1)
        for ny in minNY...maxNY {
            for nx in minNX...maxNX {
                let id = labels[ny * cellW + nx]
                if id != 0 && retainedIDs.contains(id) {
                    return true
                }
            }
        }
        return false
    }

    // MARK: - 256x256 Normalization

    private static func normalizeQuadrant(
        _ trimmed: RGBABuffer,
        spec: RoleLayoutSpec,
        role: CursorPackRole
    ) throws -> (buffer: RGBABuffer, cgImage: CGImage, pngData: Data) {
        let result = try normalizeQuadrantWithRect(trimmed, spec: spec, role: role)
        return (result.buffer, result.cgImage, result.pngData)
    }

    private static func normalizeQuadrantWithRect(
        _ trimmed: RGBABuffer,
        spec: RoleLayoutSpec,
        role: CursorPackRole
    ) throws -> (buffer: RGBABuffer, cgImage: CGImage, pngData: Data, drawRect: CGRect) {
        guard let trimmedImage = trimmed.makeCGImage() else {
            throw CursorSpriteSheetError.invalidQuadrant(role)
        }

        let targetSize = normalizedGlyphPixelSize
        let cropW = Double(trimmed.width)
        let cropH = Double(trimmed.height)
        let drawRect: CGRect

        if spec.alignCenterOfMass {
            var sumA = 0.0
            var sumX = 0.0
            var sumY = 0.0
            for y in 0..<trimmed.height {
                for x in 0..<trimmed.width {
                    let a = Double(trimmed.alpha(at: x, y: y))
                    if a > 0 {
                        sumA += a
                        sumX += (Double(x) + 0.5) * a
                        sumY += (Double(y) + 0.5) * a
                    }
                }
            }
            let comX = sumA > 0 ? sumX / sumA : cropW * 0.5
            let comY = sumA > 0 ? sumY / sumA : cropH * 0.5

            var maxRadiusFromCOM = 1.0
            for y in 0..<trimmed.height {
                for x in 0..<trimmed.width where trimmed.alpha(at: x, y: y) >= 10 {
                    let r = hypot(Double(x) + 0.5 - comX, Double(y) + 0.5 - comY)
                    maxRadiusFromCOM = max(maxRadiusFromCOM, r)
                }
            }

            let maxHalfX = max(1.0, max(comX, cropW - comX))
            let maxHalfY = max(1.0, max(comY, cropH - comY))
            let halfFitW = spec.fitWidth * 0.5
            let halfFitH = spec.fitHeight * 0.5
            let maxSpinRadius = Double(targetSize) * 0.5 - 32.0
            let scale = min(
                halfFitW / maxHalfX,
                halfFitH / maxHalfY,
                maxSpinRadius / maxRadiusFromCOM
            )

            let drawW = cropW * scale
            let drawH = cropH * scale
            let topLeftX = Double(targetSize) * 0.5 - comX * scale
            let topLeftY = Double(targetSize) * 0.5 - comY * scale
            let cgY = Double(targetSize) - topLeftY - drawH
            drawRect = CGRect(x: topLeftX, y: cgY, width: drawW, height: drawH)
        } else {
            let scale = min(spec.fitWidth / cropW, spec.fitHeight / cropH)
            let drawW = cropW * scale
            let drawH = cropH * scale
            let cgX = (Double(targetSize) - drawW) * 0.5
            let cgY = (Double(targetSize) - drawH) * 0.5
            drawRect = CGRect(x: cgX, y: cgY, width: drawW, height: drawH)
        }

        var normalizedBuffer = RGBABuffer(width: targetSize, height: targetSize)
        var renderedImage: CGImage?
        let ok = normalizedBuffer.bytes.withUnsafeMutableBytes { ptr -> Bool in
            guard let ctx = CGContext(
                data: ptr.baseAddress,
                width: targetSize,
                height: targetSize,
                bitsPerComponent: 8,
                bytesPerRow: targetSize * 4,
                space: sRGBColorSpace,
                bitmapInfo: rgbaBitmapInfo
            ) else {
                return false
            }
            ctx.interpolationQuality = .high
            ctx.draw(trimmedImage, in: drawRect)
            renderedImage = ctx.makeImage()
            return renderedImage != nil
        }

        guard ok, let cgImage = renderedImage, let pngData = encodePNG(cgImage) else {
            throw CursorSpriteSheetError.invalidQuadrant(role)
        }
        return (normalizedBuffer, cgImage, pngData, drawRect)
    }

    // MARK: - Baseline HotSpot Calibration

    private static func detectBaselineHotSpot(
        in buffer: RGBABuffer,
        role: CursorPackRole,
        logicalSize: Double
    ) -> CursorPoint2D {
        let size = buffer.width
        let dSize = Double(size)

        switch role {
        case .arrow:
            if let tip = detectArrowBaselinePixel(in: buffer) {
                return CursorPoint2D(
                    x: (tip.x / dSize) * logicalSize,
                    y: (tip.y / dSize) * logicalSize
                )
            }
            return CursorPoint2D(x: logicalSize * 0.5, y: logicalSize * 0.5)

        case .pointingHand:
            if let tip = detectPointingHandBaselinePixel(in: buffer) {
                return CursorPoint2D(
                    x: (tip.x / dSize) * logicalSize,
                    y: (tip.y / dSize) * logicalSize
                )
            }
            return CursorPoint2D(x: logicalSize * 0.5, y: logicalSize * 0.5)

        case .iBeam:
            let midY = size / 2
            let center = dSize * 0.5
            var xs = opaqueXs(in: buffer, y: midY, minAlpha: 140)
            if xs.isEmpty {
                xs = opaqueXs(in: buffer, y: midY, minAlpha: 64)
            }
            let px: Double
            if !xs.isEmpty {
                let medianX = Double(xs[xs.count / 2]) + 0.5
                px = abs(medianX - center) <= dSize * 0.15 ? medianX : center
            } else {
                px = center
            }
            return CursorPoint2D(
                x: (px / dSize) * logicalSize,
                y: (center / dSize) * logicalSize
            )

        case .wait, .openHand, .closedHand, .resizeH, .resizeV, .crosshair:
            return CursorPoint2D(x: logicalSize * 0.5, y: logicalSize * 0.5)
        }
    }

    private static func detectArrowBaselinePixel(in buffer: RGBABuffer) -> (x: Double, y: Double)? {
        for threshold in [UInt8(140), UInt8(24)] {
            var bestSum = Int.max
            var tipX = 0
            var tipY = 0
            var sumAlpha = 0.0
            var sumX = 0.0
            var sumY = 0.0

            for y in 0..<buffer.height {
                for x in 0..<buffer.width {
                    let a = buffer.alpha(at: x, y: y)
                    guard a >= threshold else { continue }
                    let da = Double(a)
                    sumAlpha += da
                    sumX += (Double(x) + 0.5) * da
                    sumY += (Double(y) + 0.5) * da

                    let s = x + y
                    if s < bestSum || (s == bestSum && (y < tipY || (y == tipY && x < tipX))) {
                        bestSum = s
                        tipX = x
                        tipY = y
                    }
                }
            }

            guard sumAlpha > 0 else { continue }
            let centerX = sumX / sumAlpha
            let centerY = sumY / sumAlpha
            let baseX = Double(tipX) + 0.5
            let baseY = Double(tipY) + 0.5
            let dx = centerX - baseX
            let dy = centerY - baseY
            let len = hypot(dx, dy)
            guard len > 1e-6 else { return (baseX, baseY) }

            let nudgedX = min(Double(buffer.width) - 0.5, max(0.5, baseX + dx / len))
            let nudgedY = min(Double(buffer.height) - 0.5, max(0.5, baseY + dy / len))
            let ix = Int(floor(nudgedX))
            let iy = Int(floor(nudgedY))
            if buffer.alpha(at: ix, y: iy) >= 64 {
                return (nudgedX, nudgedY)
            }
            return (baseX, baseY)
        }
        return nil
    }

    private static func detectPointingHandBaselinePixel(in buffer: RGBABuffer) -> (x: Double, y: Double)? {
        for threshold in [UInt8(140), UInt8(24)] {
            var minY = Int.max
            for y in 0..<buffer.height {
                for x in 0..<buffer.width where buffer.alpha(at: x, y: y) >= threshold {
                    minY = y
                    break
                }
                if minY != Int.max { break }
            }
            guard minY != Int.max else { continue }

            let endY = min(buffer.height - 1, minY + 10)
            var sumAlpha = 0.0
            var sumX = 0.0
            for y in minY...endY {
                for x in 0..<buffer.width {
                    let a = buffer.alpha(at: x, y: y)
                    guard a >= threshold else { continue }
                    let da = Double(a)
                    sumAlpha += da
                    sumX += (Double(x) + 0.5) * da
                }
            }
            guard sumAlpha > 0 else { continue }
            let weightedX = sumX / sumAlpha
            let candidateY = min(Double(buffer.height) - 0.5, Double(minY) + 1.5)
            let ix = min(buffer.width - 1, max(0, Int(floor(weightedX))))
            let iy = min(buffer.height - 1, max(0, Int(floor(candidateY))))
            if buffer.alpha(at: ix, y: iy) >= 64 {
                return (weightedX, candidateY)
            }
            for scanY in minY...min(buffer.height - 1, minY + 12) where buffer.alpha(at: ix, y: scanY) >= 64 {
                return (weightedX, Double(scanY) + 0.5)
            }
            return (weightedX, candidateY)
        }
        return nil
    }

    private static func opaqueXs(in buffer: RGBABuffer, y: Int, minAlpha: UInt8) -> [Int] {
        guard (0..<buffer.height).contains(y) else { return [] }
        var xs: [Int] = []
        for x in 0..<buffer.width where buffer.alpha(at: x, y: y) >= minAlpha {
            xs.append(x)
        }
        return xs
    }

    // MARK: - Contact Sheet Rendering

    private static func renderVerificationContactSheet(
        glyphEntries: [(role: CursorPackRole, buffer: RGBABuffer, cgImage: CGImage, hotSpot: CursorPoint2D)]
    ) -> Data? {
        let size = contactSheetPixelSize
        let quad = normalizedGlyphPixelSize

        guard let ctx = CGContext(
            data: nil,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: size * 4,
            space: sRGBColorSpace,
            bitmapInfo: rgbaBitmapInfo
        ) else {
            return nil
        }

        // Mid-gray 16x16 checkerboard
        let tileSize = 16
        let darkTile = CGColor(srgbRed: 0.46, green: 0.48, blue: 0.51, alpha: 1.0)
        let lightTile = CGColor(srgbRed: 0.54, green: 0.56, blue: 0.59, alpha: 1.0)
        for row in 0..<(size / tileSize) {
            for col in 0..<(size / tileSize) {
                ctx.setFillColor((row + col).isMultiple(of: 2) ? darkTile : lightTile)
                ctx.fill(CGRect(x: col * tileSize, y: row * tileSize, width: tileSize, height: tileSize))
            }
        }

        // Draw 4 normalized glyphs in unflipped CG rects (TL=arrow, TR=pointingHand, BL=iBeam, BR=wait)
        for entry in glyphEntries {
            let rect = contactSheetCGQuadRect(for: entry.role, quadSize: quad)
            ctx.draw(entry.cgImage, in: rect)
        }

        // Quadrant dividers
        ctx.setStrokeColor(CGColor(srgbRed: 0.25, green: 0.27, blue: 0.30, alpha: 0.9))
        ctx.setLineWidth(1.0)
        ctx.move(to: CGPoint(x: CGFloat(quad), y: 0))
        ctx.addLine(to: CGPoint(x: CGFloat(quad), y: CGFloat(size)))
        ctx.move(to: CGPoint(x: 0, y: CGFloat(quad)))
        ctx.addLine(to: CGPoint(x: CGFloat(size), y: CGFloat(quad)))
        ctx.strokePath()

        // 0...100 normalized axis tick marks along top & left edges of each quadrant
        ctx.setStrokeColor(CGColor(srgbRed: 0.92, green: 0.94, blue: 0.96, alpha: 0.85))
        ctx.setLineWidth(1.0)
        for entry in glyphEntries {
            let rect = contactSheetCGQuadRect(for: entry.role, quadSize: quad)
            let topEdgeY = rect.maxY
            let leftEdgeX = rect.minX
            for pct in stride(from: 0, through: 100, by: 5) {
                let offset = CGFloat(pct) / 100.0 * CGFloat(quad)
                let tickLen: CGFloat = (pct % 50 == 0) ? 9 : ((pct % 10 == 0) ? 6 : 3)
                // Top edge downward tick
                ctx.move(to: CGPoint(x: leftEdgeX + offset, y: topEdgeY))
                ctx.addLine(to: CGPoint(x: leftEdgeX + offset, y: topEdgeY - tickLen))
                // Left edge rightward tick (measured top-down from topEdgeY)
                ctx.move(to: CGPoint(x: leftEdgeX, y: topEdgeY - offset))
                ctx.addLine(to: CGPoint(x: leftEdgeX + tickLen, y: topEdgeY - offset))
            }
        }
        ctx.strokePath()

        // Thin green baseline crosshairs for arrow and pointingHand
        ctx.setStrokeColor(CGColor(srgbRed: 0.13, green: 1.0, blue: 0.40, alpha: 0.95))
        ctx.setLineWidth(1.2)
        for entry in glyphEntries where entry.role == .arrow || entry.role == .pointingHand {
            guard let spec = coreRoleSpecs.first(where: { $0.role == entry.role }) else { continue }
            let topLeftQuadOrigin = contactSheetTopLeftOrigin(for: entry.role, quadSize: quad)
            let sx = topLeftQuadOrigin.x + (entry.hotSpot.x / spec.logicalSize) * Double(quad)
            let sy = topLeftQuadOrigin.y + (entry.hotSpot.y / spec.logicalSize) * Double(quad)
            let cgX = CGFloat(sx)
            let cgY = CGFloat(Double(size) - sy)

            ctx.move(to: CGPoint(x: cgX - 10, y: cgY))
            ctx.addLine(to: CGPoint(x: cgX - 2, y: cgY))
            ctx.move(to: CGPoint(x: cgX + 2, y: cgY))
            ctx.addLine(to: CGPoint(x: cgX + 10, y: cgY))
            ctx.move(to: CGPoint(x: cgX, y: cgY - 10))
            ctx.addLine(to: CGPoint(x: cgX, y: cgY - 2))
            ctx.move(to: CGPoint(x: cgX, y: cgY + 2))
            ctx.addLine(to: CGPoint(x: cgX, y: cgY + 10))
        }
        ctx.strokePath()

        guard let image = ctx.makeImage() else { return nil }
        return encodePNG(image)
    }

    private static func contactSheetCGQuadRect(for role: CursorPackRole, quadSize: Int) -> CGRect {
        let q = CGFloat(quadSize)
        switch role {
        case .arrow:
            return CGRect(x: 0, y: q, width: q, height: q)
        case .pointingHand:
            return CGRect(x: q, y: q, width: q, height: q)
        case .iBeam:
            return CGRect(x: 0, y: 0, width: q, height: q)
        case .wait:
            return CGRect(x: q, y: 0, width: q, height: q)
        case .openHand, .closedHand, .resizeH, .resizeV, .crosshair:
            return CGRect(x: 0, y: q, width: q, height: q)
        }
    }

    private static func contactSheetTopLeftOrigin(for role: CursorPackRole, quadSize: Int) -> (x: Double, y: Double) {
        let q = Double(quadSize)
        switch role {
        case .arrow:
            return (0, 0)
        case .pointingHand:
            return (q, 0)
        case .iBeam:
            return (0, q)
        case .wait:
            return (q, q)
        case .openHand, .closedHand, .resizeH, .resizeV, .crosshair:
            return (0, 0)
        }
    }

    // MARK: - Pixel Palette & Trail Ink Extraction

    private struct RGBBucket {
        var sumR: Double = 0
        var sumG: Double = 0
        var sumB: Double = 0
        var weight: Double = 0
    }

    private struct InkCluster {
        var sumR: Double
        var sumG: Double
        var sumB: Double
        var weight: Double

        var meanColor: CursorRGBA {
            let w = max(1e-9, weight)
            return CursorRGBA(
                red: min(1.0, max(0.0, sumR / w)),
                green: min(1.0, max(0.0, sumG / w)),
                blue: min(1.0, max(0.0, sumB / w)),
                alpha: 1.0
            )
        }
    }

    private static func rolePaletteWeight(for role: CursorPackRole) -> Double {
        switch role {
        case .arrow:
            return 3.0
        case .pointingHand:
            return 1.2
        case .wait:
            return 1.2
        case .iBeam:
            return 0.8
        case .openHand, .closedHand, .resizeH, .resizeV, .crosshair:
            return 0.7
        }
    }

    private static func extractPalette(
        from glyphBuffers: [(role: CursorPackRole, buffer: RGBABuffer)],
        provisionalPalette: CursorPackPalette
    ) -> (sampledInkColors: [String], refinedPalette: CursorPackPalette) {
        let bins = 32
        var buckets: [Int: RGBBucket] = [:]
        buckets.reserveCapacity(512)

        for (role, buffer) in glyphBuffers {
            let pixelCount = buffer.width * buffer.height
            var opaqueCount = 0
            for i in 0..<pixelCount where buffer.bytes[i * 4 + 3] >= 180 {
                opaqueCount += 1
            }
            guard opaqueCount > 0 else { continue }

            let perPixelWeight = rolePaletteWeight(for: role) / Double(opaqueCount)
            for i in 0..<pixelCount {
                let offset = i * 4
                let a = buffer.bytes[offset + 3]
                guard a >= 180 else { continue }

                let da = Double(a)
                let r = min(1.0, Double(buffer.bytes[offset]) / da)
                let g = min(1.0, Double(buffer.bytes[offset + 1]) / da)
                let b = min(1.0, Double(buffer.bytes[offset + 2]) / da)

                let br = min(bins - 1, max(0, Int(r * Double(bins - 1))))
                let bg = min(bins - 1, max(0, Int(g * Double(bins - 1))))
                let bb = min(bins - 1, max(0, Int(b * Double(bins - 1))))
                let key = (br << 10) | (bg << 5) | bb

                var bucket = buckets[key] ?? RGBBucket()
                bucket.sumR += r * perPixelWeight
                bucket.sumG += g * perPixelWeight
                bucket.sumB += b * perPixelWeight
                bucket.weight += perPixelWeight
                buckets[key] = bucket
            }
        }

        let sortedBuckets = buckets.values
            .filter { $0.weight > 0 }
            .sorted { $0.weight > $1.weight }

        var clusters: [InkCluster] = []
        let mergeDistance = 0.16

        for bucket in sortedBuckets {
            let bucketColor = CursorRGBA(
                red: bucket.sumR / bucket.weight,
                green: bucket.sumG / bucket.weight,
                blue: bucket.sumB / bucket.weight,
                alpha: 1.0
            )
            if let matchIdx = clusters.firstIndex(where: {
                rgbDistance($0.meanColor, bucketColor) < mergeDistance
            }) {
                clusters[matchIdx].sumR += bucket.sumR
                clusters[matchIdx].sumG += bucket.sumG
                clusters[matchIdx].sumB += bucket.sumB
                clusters[matchIdx].weight += bucket.weight
            } else {
                clusters.append(
                    InkCluster(
                        sumR: bucket.sumR,
                        sumG: bucket.sumG,
                        sumB: bucket.sumB,
                        weight: bucket.weight
                    )
                )
            }
        }

        clusters.sort { $0.weight > $1.weight }

        guard !clusters.isEmpty else {
            let fallbackColor = CursorRGBA.parseHex(provisionalPalette.primary) ?? CursorRGBA(red: 0.85, green: 0.88, blue: 0.92)
            let fallbackHex = formatHexRGB(fallbackColor)
            return ([fallbackHex], provisionalPalette)
        }

        let totalWeight = clusters.reduce(0.0) { $0 + $1.weight }
        var selectedClusters = Array(clusters.prefix(6))

        // Preserve any notable chromatic accent cluster if more than 6 clusters existed.
        if clusters.count > 6 {
            let extraChromatic = clusters.dropFirst(6)
                .filter { chroma(of: $0.meanColor) >= 0.35 && $0.weight >= totalWeight * 0.02 }
                .max { lhs, rhs in
                    chroma(of: lhs.meanColor) * lhs.weight < chroma(of: rhs.meanColor) * rhs.weight
                }
            if let extra = extraChromatic {
                selectedClusters[5] = extra
            }
        }

        var sampledInkColors: [String] = []
        sampledInkColors.reserveCapacity(selectedClusters.count)
        for cluster in selectedClusters {
            let hex = formatHexRGB(cluster.meanColor)
            if !sampledInkColors.contains(hex) {
                sampledInkColors.append(hex)
            }
        }

        let weightedChroma = clusters.reduce(0.0) { partial, cluster in
            partial + chroma(of: cluster.meanColor) * cluster.weight
        } / max(1e-9, totalWeight)

        let refinedPalette = buildRefinedPalette(
            clusters: selectedClusters,
            weightedChroma: weightedChroma,
            provisionalPalette: provisionalPalette
        )

        return (sampledInkColors, refinedPalette)
    }

    private static func buildRefinedPalette(
        clusters: [InkCluster],
        weightedChroma: Double,
        provisionalPalette: CursorPackPalette
    ) -> CursorPackPalette {
        let primaryColor = clusters[0].meanColor
        let secondaryColor: CursorRGBA
        if clusters.count >= 2 {
            secondaryColor = clusters[1].meanColor
        } else {
            secondaryColor = deriveCompanionColor(from: primaryColor)
        }

        let isVividSheet = clusters.contains { chroma(of: $0.meanColor) >= 0.25 }
        let accentColor: CursorRGBA
        if isVividSheet {
            let candidates = clusters.count > 1 ? Array(clusters.dropFirst()) : clusters
            accentColor = candidates.max { lhs, rhs in
                let scoreL = chroma(of: lhs.meanColor) * log(1.0 + lhs.weight * 50.0)
                let scoreR = chroma(of: rhs.meanColor) * log(1.0 + rhs.weight * 50.0)
                return scoreL < scoreR
            }?.meanColor ?? secondaryColor
        } else {
            accentColor = (clusters.count >= 3 ? clusters[2].meanColor : secondaryColor)
        }

        let primaryHex = formatHexRGB(primaryColor)
        let secondaryHex = formatHexRGB(secondaryColor)
        let accentHex = formatHexRGB(accentColor)

        let outlineHex: String
        if let provOutline = CursorRGBA.parseHex(provisionalPalette.outline),
           provOutline.alpha >= 0.6,
           abs(provOutline.luminance - primaryColor.luminance) >= 0.25 {
            outlineHex = provisionalPalette.outline
        } else {
            outlineHex = primaryColor.luminance > 0.45 ? "#141820" : "#F4F6FA"
        }

        let glowHex: String
        let isNeutralSheet = weightedChroma < 0.16
        if let provGlow = CursorRGBA.parseHex(provisionalPalette.glow),
           provGlow.alpha >= 0.12 && provGlow.alpha <= 0.80,
           (!isNeutralSheet || chroma(of: provGlow) < 0.20) {
            glowHex = provisionalPalette.glow
        } else {
            let glowSource = isNeutralSheet
                ? (primaryColor.luminance > 0.45 ? primaryColor : CursorRGBA(red: 0.85, green: 0.88, blue: 0.92))
                : accentColor
            glowHex = formatHexRGBA(glowSource, alphaByte: 0x78)
        }

        return CursorPackPalette(
            primary: primaryHex,
            secondary: secondaryHex,
            accent: accentHex,
            outline: outlineHex,
            glow: glowHex
        )
    }

    private static func deriveCompanionColor(from color: CursorRGBA) -> CursorRGBA {
        let factor = color.luminance > 0.5 ? 0.72 : 1.35
        return CursorRGBA(
            red: min(1.0, max(0.0, color.red * factor)),
            green: min(1.0, max(0.0, color.green * factor)),
            blue: min(1.0, max(0.0, color.blue * factor)),
            alpha: 1.0
        )
    }

    private static func rgbDistance(_ a: CursorRGBA, _ b: CursorRGBA) -> Double {
        hypot3(a.red - b.red, a.green - b.green, a.blue - b.blue)
    }

    private static func chroma(of color: CursorRGBA) -> Double {
        let maxC = max(color.red, max(color.green, color.blue))
        let minC = min(color.red, min(color.green, color.blue))
        return maxC - minC
    }

    private static func formatHexRGB(_ color: CursorRGBA) -> String {
        let r = min(255, max(0, Int((color.red * 255.0).rounded())))
        let g = min(255, max(0, Int((color.green * 255.0).rounded())))
        let b = min(255, max(0, Int((color.blue * 255.0).rounded())))
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    private static func formatHexRGBA(_ color: CursorRGBA, alphaByte: UInt8) -> String {
        let r = min(255, max(0, Int((color.red * 255.0).rounded())))
        let g = min(255, max(0, Int((color.green * 255.0).rounded())))
        let b = min(255, max(0, Int((color.blue * 255.0).rounded())))
        return String(format: "#%02X%02X%02X%02X", r, g, b, alphaByte)
    }
}

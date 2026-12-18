import Foundation

/// Validation failures returned by `CursorPackValidator.validateAndNormalize(_:)`.
public enum CursorPackValidationError: Error, Equatable, Sendable, LocalizedError {
    case unsupportedSchemaVersion(Int)
    case invalidPackID(String)
    case emptyName
    case invalidColor(String)
    case missingRequiredRole(CursorPackRole)
    case duplicateRole(CursorPackRole)
    case nonFiniteNumber
    case invalidCanvasSize(CursorPackRole)
    case invalidHotSpot
    case invalidLayerCount(CursorPackRole, Int)
    case invalidShape(CursorPackRole)
    case invalidPaint(CursorPackRole)
    case invalidStroke(CursorPackRole)
    case invalidGlow(CursorPackRole)
    case invalidOpacity(CursorPackRole)
    case invalidAnimation(CursorPackRole)
    case invalidRasterGlyph(CursorPackRole)

    public var errorDescription: String? {
        switch self {
        case .unsupportedSchemaVersion(let version):
            return "Неподдерживаемая версия схемы курсор-пака: \(version)."
        case .invalidPackID(let id):
            return "Некорректный идентификатор курсор-пака: \(id)."
        case .emptyName:
            return "Название курсор-пака не может быть пустым."
        case .invalidColor(let value):
            return "Некорректный hex-цвет: \(value)."
        case .missingRequiredRole(let role):
            return "Отсутствует обязательная роль курсора: \(role.rawValue)."
        case .duplicateRole(let role):
            return "Повторяющаяся роль курсора: \(role.rawValue)."
        case .nonFiniteNumber:
            return "Обнаружено некорректное числовое значение (NaN или бесконечность)."
        case .invalidCanvasSize(let role):
            return "Некорректный размер холста для роли \(role.rawValue)."
        case .invalidHotSpot:
            return "Точка клика (hotSpot) выходит за пределы холста курсора."
        case .invalidLayerCount(let role, let count):
            return "Недопустимое количество слоёв (\(count)) для роли \(role.rawValue)."
        case .invalidShape(let role):
            return "Некорректная векторная фигура в роли \(role.rawValue)."
        case .invalidPaint(let role):
            return "Некорректная заливка или градиент в роли \(role.rawValue)."
        case .invalidStroke(let role):
            return "Некорректная обводка в роли \(role.rawValue)."
        case .invalidGlow(let role):
            return "Некорректное свечение в роли \(role.rawValue)."
        case .invalidOpacity(let role):
            return "Некорректная прозрачность слоя в роли \(role.rawValue)."
        case .invalidAnimation(let role):
            return "Некорректные параметры анимации в роли \(role.rawValue)."
        case .invalidRasterGlyph(let role):
            return "Некорректное растровое изображение курсора для роли \(role.rawValue)."
        }
    }
}

/// Validates geometry, palette, animation loop bounds, and fills missing auxiliary cursor roles.
public enum CursorPackValidator {
    public static let canvasRange: ClosedRange<Double> = 18...48
    public static let animatedFrameCountRange = 8...24
    public static let fpsRange: ClosedRange<Double> = 12...24
    public static let maxLayersPerGlyph = 24
    public static let maxShapeCommands = 32
    public static let maxGradientStops = 6
    public static let maxAnimationsPerLayer = 4
    public static let animationCyclesRange = 1...4
    public static let animationTurnsRange = -3...3
    public static let maxStrokeWidth: Double = 4
    public static let maxGlowBlur: Double = 8
    public static let maxNameLength = 48
    public static let maxSummaryLength = 120
    public static let maxRasterPNGBytes = 512 * 1024
    public static let rasterPixelRange = 32...512
    public static let maxSampledInkColors = 8

    private static let pngSignature: [UInt8] = [137, 80, 78, 71, 13, 10, 26, 10]
    private static let ihdrChunkTag: [UInt8] = [73, 72, 68, 82]

    /// Validates `pack`, clamps normalized metadata/canvas/playback bounds, and synthesizes any absent auxiliary roles.
    public static func validateAndNormalize(_ pack: CursorPack) throws -> CursorPack {
        guard CursorPack.supportedSchemaVersions.contains(pack.schemaVersion) else {
            throw CursorPackValidationError.unsupportedSchemaVersion(pack.schemaVersion)
        }
        guard isValidPackID(pack.id) else {
            throw CursorPackValidationError.invalidPackID(pack.id)
        }

        let trimmedName = pack.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw CursorPackValidationError.emptyName
        }
        let normalizedName = String(trimmedName.prefix(maxNameLength))
        let normalizedSummary = String(
            pack.summary.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxSummaryLength)
        )

        try validatePalette(pack.palette)
        let normalizedSampledInkColors = try validateAndNormalizeSampledInkColors(pack.sampledInkColors)
        try requireFinite(pack.fps)

        let normalizedFPS = clamp(pack.fps, to: fpsRange)
        let normalizedFrameCount = pack.animated
            ? clamp(pack.frameCount, to: animatedFrameCountRange)
            : 1

        var seenRoles = Set<CursorPackRole>()
        var normalizedGlyphs: [CursorGlyphRecipe] = []
        normalizedGlyphs.reserveCapacity(CursorPackRole.allCases.count)

        for glyph in pack.glyphs {
            guard seenRoles.insert(glyph.role).inserted else {
                throw CursorPackValidationError.duplicateRole(glyph.role)
            }
            normalizedGlyphs.append(try validateAndNormalizeGlyph(glyph, animated: pack.animated))
        }

        for required in CursorPackRole.requiredRoles where !seenRoles.contains(required) {
            throw CursorPackValidationError.missingRequiredRole(required)
        }

        for role in CursorPackRole.allCases where !seenRoles.contains(role) {
            normalizedGlyphs.append(
                synthesizeAuxiliaryGlyph(role: role, palette: pack.palette, animated: pack.animated)
            )
        }

        let normalizedSchemaVersion = normalizedGlyphs.contains { $0.raster != nil }
            ? CursorPack.rasterSchemaVersion
            : CursorPack.currentSchemaVersion

        return CursorPack(
            schemaVersion: normalizedSchemaVersion,
            id: pack.id,
            name: normalizedName,
            summary: normalizedSummary,
            source: pack.source,
            palette: pack.palette,
            animated: pack.animated,
            frameCount: normalizedFrameCount,
            fps: normalizedFPS,
            glyphs: normalizedGlyphs,
            sampledInkColors: normalizedSampledInkColors
        )
    }

    /// Synthesizes a themed vector glyph in `palette` for auxiliary (or fallback) cursor roles.
    public static func synthesizeAuxiliaryGlyph(
        role: CursorPackRole,
        palette: CursorPackPalette,
        animated: Bool
    ) -> CursorGlyphRecipe {
        switch role {
        case .openHand:
            return synthesizeHandGlyph(role: .openHand, open: true, palette: palette, animated: animated)
        case .closedHand:
            return synthesizeHandGlyph(role: .closedHand, open: false, palette: palette, animated: animated)
        case .resizeH:
            return synthesizeResizeGlyph(horizontal: true, palette: palette, animated: animated)
        case .resizeV:
            return synthesizeResizeGlyph(horizontal: false, palette: palette, animated: animated)
        case .crosshair:
            return synthesizeCrosshairGlyph(palette: palette, animated: animated)
        case .arrow:
            return CursorGlyphRecipe(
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
                                CursorPoint2D(x: 17, y: 29),
                                CursorPoint2D(x: 20.5, y: 27),
                                CursorPoint2D(x: 14.5, y: 19),
                                CursorPoint2D(x: 23, y: 18),
                            ],
                            closed: true
                        ),
                        fill: .linearGradient(
                            x1: 4, y1: 3, x2: 22, y2: 28,
                            stops: [
                                CursorColorStop(location: 0, color: palette.primary),
                                CursorColorStop(location: 1, color: palette.secondary),
                            ]
                        ),
                        stroke: CursorStroke(color: palette.outline, width: 1.6, rounded: true),
                        glow: CursorGlow(color: palette.glow, blur: 2.5),
                        opacity: 1,
                        animations: []
                    ),
                ]
            )
        case .pointingHand:
            return synthesizeHandGlyph(role: .pointingHand, open: true, palette: palette, animated: animated)
        case .iBeam:
            return CursorGlyphRecipe(
                role: .iBeam,
                width: 24,
                height: 28,
                hotSpotX: 12,
                hotSpotY: 14,
                contrastRim: true,
                layers: [
                    CursorVectorLayer(
                        shape: .capsule(x1: 12, y1: 4, x2: 12, y2: 24, thickness: 2.4),
                        fill: .solid(palette.primary),
                        stroke: CursorStroke(color: palette.outline, width: 1.2, rounded: true),
                        glow: CursorGlow(color: palette.glow, blur: 2.0),
                        opacity: 1,
                        animations: []
                    ),
                    CursorVectorLayer(
                        shape: .capsule(x1: 8, y1: 4, x2: 16, y2: 4, thickness: 2.0),
                        fill: .solid(palette.accent),
                        stroke: CursorStroke(color: palette.outline, width: 1.0, rounded: true),
                        opacity: 1,
                        animations: []
                    ),
                    CursorVectorLayer(
                        shape: .capsule(x1: 8, y1: 24, x2: 16, y2: 24, thickness: 2.0),
                        fill: .solid(palette.accent),
                        stroke: CursorStroke(color: palette.outline, width: 1.0, rounded: true),
                        opacity: 1,
                        animations: []
                    ),
                ]
            )
        case .wait:
            return CursorGlyphRecipe(
                role: .wait,
                width: 28,
                height: 28,
                hotSpotX: 14,
                hotSpotY: 14,
                contrastRim: true,
                layers: [
                    CursorVectorLayer(
                        shape: .ellipse(cx: 14, cy: 14, rx: 9, ry: 9),
                        fill: nil,
                        stroke: CursorStroke(color: palette.secondary, width: 2.6, rounded: true),
                        glow: CursorGlow(color: palette.glow, blur: 2.5),
                        opacity: 1,
                        animations: []
                    ),
                    CursorVectorLayer(
                        shape: .star(cx: 14, cy: 14, outerRadius: 6, innerRadius: 3, points: 4),
                        fill: .solid(palette.accent),
                        stroke: CursorStroke(color: palette.outline, width: 1.0, rounded: true),
                        opacity: 1,
                        animations: animated ? [.spin(pivotX: 14, pivotY: 14, turns: 1)] : []
                    ),
                ]
            )
        }
    }

    // MARK: - Private Validation Helpers

    private static func isValidPackID(_ id: String) -> Bool {
        let prefix: String
        if id.hasPrefix("builtin.") {
            prefix = "builtin."
        } else if id.hasPrefix("custom.") {
            prefix = "custom."
        } else {
            return false
        }

        let slug = id.dropFirst(prefix.count)
        guard !slug.isEmpty, slug.count <= 64 else { return false }
        return slug.unicodeScalars.allSatisfy { scalar in
            ("a"..."z").contains(scalar)
                || ("A"..."Z").contains(scalar)
                || ("0"..."9").contains(scalar)
                || scalar == "_"
                || scalar == "-"
        }
    }

    private static func validatePalette(_ palette: CursorPackPalette) throws {
        for hex in [palette.primary, palette.secondary, palette.accent, palette.outline, palette.glow] {
            try validateColor(hex)
        }
    }

    private static func validateColor(_ hex: String) throws {
        guard CursorRGBA.parseHex(hex) != nil else {
            throw CursorPackValidationError.invalidColor(hex)
        }
    }

    private static func validateAndNormalizeSampledInkColors(_ inkColors: [String]?) throws -> [String]? {
        guard let inkColors else { return nil }
        for hex in inkColors {
            try validateColor(hex)
        }
        return Array(inkColors.prefix(maxSampledInkColors))
    }

    private static func validateAndNormalizeGlyph(
        _ glyph: CursorGlyphRecipe,
        animated: Bool
    ) throws -> CursorGlyphRecipe {
        try requireFinite(glyph.width, glyph.height, glyph.hotSpotX, glyph.hotSpotY)
        guard glyph.width > 0, glyph.height > 0 else {
            throw CursorPackValidationError.invalidCanvasSize(glyph.role)
        }

        let clampedWidth = clamp(glyph.width, to: canvasRange)
        let clampedHeight = clamp(glyph.height, to: canvasRange)

        guard glyph.hotSpotX >= 0,
              glyph.hotSpotX <= clampedWidth,
              glyph.hotSpotY >= 0,
              glyph.hotSpotY <= clampedHeight
        else {
            throw CursorPackValidationError.invalidHotSpot
        }

        let normalizedHotSpot1x = try validateOptionalHotSpot(glyph.hotSpot1x, width: clampedWidth, height: clampedHeight)
        let normalizedHotSpot4x = try validateOptionalHotSpot(glyph.hotSpot4x, width: clampedWidth, height: clampedHeight)

        let normalizedRaster = try glyph.raster.map {
            try validateAndNormalizeRasterGlyph($0, role: glyph.role, animated: animated)
        }

        if normalizedRaster == nil {
            guard !glyph.layers.isEmpty, glyph.layers.count <= maxLayersPerGlyph else {
                throw CursorPackValidationError.invalidLayerCount(glyph.role, glyph.layers.count)
            }
        } else {
            guard glyph.layers.count <= maxLayersPerGlyph else {
                throw CursorPackValidationError.invalidLayerCount(glyph.role, glyph.layers.count)
            }
        }

        var normalizedLayers: [CursorVectorLayer] = []
        normalizedLayers.reserveCapacity(glyph.layers.count)
        for layer in glyph.layers {
            normalizedLayers.append(try validateAndNormalizeLayer(layer, role: glyph.role, animated: animated))
        }

        return CursorGlyphRecipe(
            role: glyph.role,
            width: clampedWidth,
            height: clampedHeight,
            hotSpotX: glyph.hotSpotX,
            hotSpotY: glyph.hotSpotY,
            hotSpot1x: normalizedHotSpot1x,
            hotSpot4x: normalizedHotSpot4x,
            contrastRim: glyph.contrastRim,
            layers: normalizedLayers,
            raster: normalizedRaster
        )
    }

    private static func validateOptionalHotSpot(
        _ point: CursorPoint2D?,
        width: Double,
        height: Double
    ) throws -> CursorPoint2D? {
        guard let point else { return nil }
        try requireFinite(point.x, point.y)
        guard point.x >= 0, point.x <= width, point.y >= 0, point.y <= height else {
            throw CursorPackValidationError.invalidHotSpot
        }
        return point
    }

    private static func validatePNGData(_ data: Data, role: CursorPackRole) throws {
        guard !data.isEmpty,
              data.count <= maxRasterPNGBytes,
              data.count >= 24
        else {
            throw CursorPackValidationError.invalidRasterGlyph(role)
        }

        let header = Array(data.prefix(24))
        guard Array(header[0..<8]) == pngSignature,
              Array(header[12..<16]) == ihdrChunkTag
        else {
            throw CursorPackValidationError.invalidRasterGlyph(role)
        }

        guard let pixelWidth = Int(exactly: readBigEndianUInt32(header, offset: 16)),
              let pixelHeight = Int(exactly: readBigEndianUInt32(header, offset: 20)),
              rasterPixelRange.contains(pixelWidth),
              rasterPixelRange.contains(pixelHeight)
        else {
            throw CursorPackValidationError.invalidRasterGlyph(role)
        }
    }

    private static func validateAndNormalizeRasterGlyph(
        _ raster: CursorRasterGlyph,
        role: CursorPackRole,
        animated: Bool
    ) throws -> CursorRasterGlyph {
        try validatePNGData(raster.pngData, role: role)
        if let data1x = raster.pngData1x {
            try validatePNGData(data1x, role: role)
        }
        if let data4x = raster.pngData4x {
            try validatePNGData(data4x, role: role)
        }

        return CursorRasterGlyph(
            pngData: raster.pngData,
            pngData1x: raster.pngData1x,
            pngData4x: raster.pngData4x,
            animationPreset: animated ? raster.animationPreset : .none,
            sparkMotes: animated ? raster.sparkMotes : false
        )
    }

    private static func readBigEndianUInt32(_ bytes: [UInt8], offset: Int) -> UInt32 {
        (UInt32(bytes[offset]) << 24)
            | (UInt32(bytes[offset + 1]) << 16)
            | (UInt32(bytes[offset + 2]) << 8)
            | UInt32(bytes[offset + 3])
    }

    private static func validateAndNormalizeLayer(
        _ layer: CursorVectorLayer,
        role: CursorPackRole,
        animated: Bool
    ) throws -> CursorVectorLayer {
        try validateShape(layer.shape, role: role)
        if let fill = layer.fill {
            try validatePaint(fill, role: role)
        }
        if let stroke = layer.stroke {
            try validateStroke(stroke, role: role)
        }
        if let glow = layer.glow {
            try validateGlow(glow, role: role)
        }

        try requireFinite(layer.opacity)
        guard (0...1).contains(layer.opacity) else {
            throw CursorPackValidationError.invalidOpacity(role)
        }

        guard layer.animations.count <= maxAnimationsPerLayer else {
            throw CursorPackValidationError.invalidAnimation(role)
        }
        for animation in layer.animations {
            try validateAnimation(animation, role: role)
        }

        let normalizedAnimations = animated ? layer.animations : []
        return CursorVectorLayer(
            shape: layer.shape,
            fill: layer.fill,
            stroke: layer.stroke,
            glow: layer.glow,
            opacity: layer.opacity,
            animations: normalizedAnimations
        )
    }

    private static func validateShape(_ shape: CursorShape, role: CursorPackRole) throws {
        switch shape {
        case .polygon(let points, _):
            guard points.count >= 2, points.count <= maxShapeCommands else {
                throw CursorPackValidationError.invalidShape(role)
            }
            for point in points {
                try requireFinite(point.x, point.y)
            }
        case .bezierPath(let commands):
            guard !commands.isEmpty, commands.count <= maxShapeCommands else {
                throw CursorPackValidationError.invalidShape(role)
            }
            for command in commands {
                switch command {
                case .moveTo(let x, let y), .lineTo(let x, let y):
                    try requireFinite(x, y)
                case .quadTo(let cx, let cy, let x, let y):
                    try requireFinite(cx, cy, x, y)
                case .curveTo(let c1x, let c1y, let c2x, let c2y, let x, let y):
                    try requireFinite(c1x, c1y, c2x, c2y, x, y)
                case .close:
                    break
                }
            }
        case .ellipse(let cx, let cy, let rx, let ry):
            try requireFinite(cx, cy, rx, ry)
            guard rx > 0, ry > 0 else {
                throw CursorPackValidationError.invalidShape(role)
            }
        case .roundedRect(let x, let y, let width, let height, let radius):
            try requireFinite(x, y, width, height, radius)
            guard width > 0, height > 0, radius >= 0 else {
                throw CursorPackValidationError.invalidShape(role)
            }
        case .star(let cx, let cy, let outerRadius, let innerRadius, let points):
            try requireFinite(cx, cy, outerRadius, innerRadius)
            guard outerRadius > 0, innerRadius > 0, (3...12).contains(points) else {
                throw CursorPackValidationError.invalidShape(role)
            }
        case .capsule(let x1, let y1, let x2, let y2, let thickness):
            try requireFinite(x1, y1, x2, y2, thickness)
            guard thickness > 0 else {
                throw CursorPackValidationError.invalidShape(role)
            }
        }
    }

    private static func validatePaint(_ paint: CursorPaint, role: CursorPackRole) throws {
        switch paint {
        case .solid(let hex):
            try validateColor(hex)
        case .linearGradient(let x1, let y1, let x2, let y2, let stops):
            try requireFinite(x1, y1, x2, y2)
            try validateStops(stops, role: role)
        case .radialGradient(let cx, let cy, let radius, let stops):
            try requireFinite(cx, cy, radius)
            guard radius > 0 else {
                throw CursorPackValidationError.invalidPaint(role)
            }
            try validateStops(stops, role: role)
        }
    }

    private static func validateStops(_ stops: [CursorColorStop], role: CursorPackRole) throws {
        guard stops.count >= 2, stops.count <= maxGradientStops else {
            throw CursorPackValidationError.invalidPaint(role)
        }
        for stop in stops {
            try requireFinite(stop.location)
            guard (0...1).contains(stop.location) else {
                throw CursorPackValidationError.invalidPaint(role)
            }
            try validateColor(stop.color)
        }
    }

    private static func validateStroke(_ stroke: CursorStroke, role: CursorPackRole) throws {
        try validateColor(stroke.color)
        try requireFinite(stroke.width)
        guard (0...maxStrokeWidth).contains(stroke.width) else {
            throw CursorPackValidationError.invalidStroke(role)
        }
    }

    private static func validateGlow(_ glow: CursorGlow, role: CursorPackRole) throws {
        try validateColor(glow.color)
        try requireFinite(glow.blur, glow.offsetX, glow.offsetY)
        guard (0...maxGlowBlur).contains(glow.blur) else {
            throw CursorPackValidationError.invalidGlow(role)
        }
    }

    private static func validateAnimation(_ animation: CursorLayerAnimation, role: CursorPackRole) throws {
        switch animation {
        case .bob(let dx, let dy, let phaseOffset, let cycles):
            try requireFinite(dx, dy, phaseOffset)
            guard animationCyclesRange.contains(cycles) else {
                throw CursorPackValidationError.invalidAnimation(role)
            }
        case .sway(let pivotX, let pivotY, let angleDeg, let phaseOffset, let cycles):
            try requireFinite(pivotX, pivotY, angleDeg, phaseOffset)
            guard animationCyclesRange.contains(cycles) else {
                throw CursorPackValidationError.invalidAnimation(role)
            }
        case .spin(let pivotX, let pivotY, let turns):
            try requireFinite(pivotX, pivotY)
            guard animationTurnsRange.contains(turns), turns != 0 else {
                throw CursorPackValidationError.invalidAnimation(role)
            }
        case .pulseScale(let pivotX, let pivotY, let minScale, let maxScale, let phaseOffset, let cycles):
            try requireFinite(pivotX, pivotY, minScale, maxScale, phaseOffset)
            guard minScale > 0, maxScale > 0, animationCyclesRange.contains(cycles) else {
                throw CursorPackValidationError.invalidAnimation(role)
            }
        case .pulseOpacity(let minAlpha, let maxAlpha, let phaseOffset, let cycles):
            try requireFinite(minAlpha, maxAlpha, phaseOffset)
            guard (0...1).contains(minAlpha),
                  (0...1).contains(maxAlpha),
                  animationCyclesRange.contains(cycles)
            else {
                throw CursorPackValidationError.invalidAnimation(role)
            }
        case .hueShift(let cycles, let offset):
            try requireFinite(offset)
            guard animationCyclesRange.contains(cycles) else {
                throw CursorPackValidationError.invalidAnimation(role)
            }
        case .orbit(let centerX, let centerY, let rx, let ry, let phaseOffset, let turns):
            try requireFinite(centerX, centerY, rx, ry, phaseOffset)
            guard rx >= 0, ry >= 0, animationTurnsRange.contains(turns), turns != 0 else {
                throw CursorPackValidationError.invalidAnimation(role)
            }
        }
    }

    private static func requireFinite(_ values: Double...) throws {
        guard values.allSatisfy(\.isFinite) else {
            throw CursorPackValidationError.nonFiniteNumber
        }
    }

    private static func clamp<T: Comparable>(_ value: T, to range: ClosedRange<T>) -> T {
        min(max(value, range.lowerBound), range.upperBound)
    }

    // MARK: - Auxiliary Role Synthesis

    private static func synthesizeHandGlyph(
        role: CursorPackRole,
        open: Bool,
        palette: CursorPackPalette,
        animated: Bool
    ) -> CursorGlyphRecipe {
        let hotSpotX = role == .pointingHand ? 12.0 : 16.0
        let hotSpotY = role == .pointingHand ? 4.0 : 16.0

        let parts: [CursorShape]
        if role == .pointingHand {
            parts = [
                .capsule(x1: 12, y1: 4, x2: 12, y2: 15, thickness: 3.6),
                .capsule(x1: 16, y1: 10.5, x2: 16, y2: 15.5, thickness: 3.2),
                .capsule(x1: 19.8, y1: 11.5, x2: 19.8, y2: 16.5, thickness: 3.1),
                .capsule(x1: 23.2, y1: 13.5, x2: 23.2, y2: 18, thickness: 2.8),
                .capsule(x1: 7.5, y1: 16, x2: 11.5, y2: 20, thickness: 3.4),
                .roundedRect(x: 10, y: 14, width: 15, height: 12, radius: 5.5),
            ]
        } else if open {
            parts = [
                .capsule(x1: 9.2, y1: 6.2, x2: 9.2, y2: 15, thickness: 3.3),
                .capsule(x1: 13.6, y1: 4.5, x2: 13.6, y2: 15, thickness: 3.3),
                .capsule(x1: 18.0, y1: 5.5, x2: 18.0, y2: 15.5, thickness: 3.3),
                .capsule(x1: 22.2, y1: 8.5, x2: 22.2, y2: 17, thickness: 3.0),
                .capsule(x1: 5.8, y1: 15.5, x2: 9.8, y2: 19.5, thickness: 3.3),
                .roundedRect(x: 8.5, y: 14, width: 15.2, height: 11.5, radius: 5.2),
            ]
        } else {
            parts = [
                .capsule(x1: 9.5, y1: 10.2, x2: 9.5, y2: 15.2, thickness: 3.4),
                .capsule(x1: 13.7, y1: 9.5, x2: 13.7, y2: 15.2, thickness: 3.4),
                .capsule(x1: 17.9, y1: 9.8, x2: 17.9, y2: 15.4, thickness: 3.4),
                .capsule(x1: 21.8, y1: 11.0, x2: 21.8, y2: 16.0, thickness: 3.1),
                .capsule(x1: 7.5, y1: 14.5, x2: 13.0, y2: 17.5, thickness: 3.4),
                .roundedRect(x: 8.5, y: 12.5, width: 15.0, height: 11.5, radius: 5.0),
            ]
        }

        let outlineStroke = CursorStroke(color: palette.outline, width: 2.8, rounded: true)
        let handGlow = CursorGlow(color: palette.glow, blur: 2.2)
        let bodyFill = CursorPaint.linearGradient(
            x1: 8, y1: 6, x2: 24, y2: 26,
            stops: [
                CursorColorStop(location: 0, color: palette.primary),
                CursorColorStop(location: 1, color: palette.secondary),
            ]
        )

        var layers: [CursorVectorLayer] = []
        // First pass forms a seamless outer contour without internal finger-palm stroke crossings.
        for (index, shape) in parts.enumerated() {
            layers.append(
                CursorVectorLayer(
                    shape: shape,
                    fill: nil,
                    stroke: outlineStroke,
                    glow: index == parts.count - 1 ? handGlow : nil,
                    opacity: 1,
                    animations: []
                )
            )
        }
        for shape in parts {
            layers.append(
                CursorVectorLayer(
                    shape: shape,
                    fill: bodyFill,
                    stroke: nil,
                    glow: nil,
                    opacity: 1,
                    animations: []
                )
            )
        }

        let cuffAnimations: [CursorLayerAnimation] = animated
            ? [.pulseOpacity(minAlpha: 0.65, maxAlpha: 1.0, phaseOffset: 0, cycles: 1)]
            : []
        let cuffY = open ? 22.8 : 21.5
        layers.append(
            CursorVectorLayer(
                shape: .capsule(x1: 12.2, y1: cuffY, x2: 20.2, y2: cuffY, thickness: 1.9),
                fill: .solid(palette.accent),
                stroke: nil,
                glow: nil,
                opacity: 0.95,
                animations: cuffAnimations
            )
        )

        return CursorGlyphRecipe(
            role: role,
            width: 32,
            height: 32,
            hotSpotX: hotSpotX,
            hotSpotY: hotSpotY,
            contrastRim: true,
            layers: layers
        )
    }

    private static func synthesizeResizeGlyph(
        horizontal: Bool,
        palette: CursorPackPalette,
        animated: Bool
    ) -> CursorGlyphRecipe {
        let role: CursorPackRole = horizontal ? .resizeH : .resizeV
        let width: Double = horizontal ? 28 : 22
        let height: Double = horizontal ? 22 : 28
        let cx = width / 2
        let cy = height / 2

        let points: [CursorPoint2D]
        let accentShape: CursorShape
        let gradStart: CursorPoint2D
        let gradEnd: CursorPoint2D

        if horizontal {
            points = [
                CursorPoint2D(x: 2, y: 11),
                CursorPoint2D(x: 8, y: 5),
                CursorPoint2D(x: 8, y: 8.8),
                CursorPoint2D(x: 20, y: 8.8),
                CursorPoint2D(x: 20, y: 5),
                CursorPoint2D(x: 26, y: 11),
                CursorPoint2D(x: 20, y: 17),
                CursorPoint2D(x: 20, y: 13.2),
                CursorPoint2D(x: 8, y: 13.2),
                CursorPoint2D(x: 8, y: 17),
            ]
            accentShape = .capsule(x1: cx, y1: 7.5, x2: cx, y2: 14.5, thickness: 2.0)
            gradStart = CursorPoint2D(x: 2, y: cy)
            gradEnd = CursorPoint2D(x: 26, y: cy)
        } else {
            points = [
                CursorPoint2D(x: 11, y: 2),
                CursorPoint2D(x: 5, y: 8),
                CursorPoint2D(x: 8.8, y: 8),
                CursorPoint2D(x: 8.8, y: 20),
                CursorPoint2D(x: 5, y: 20),
                CursorPoint2D(x: 11, y: 26),
                CursorPoint2D(x: 17, y: 20),
                CursorPoint2D(x: 13.2, y: 20),
                CursorPoint2D(x: 13.2, y: 8),
                CursorPoint2D(x: 17, y: 8),
            ]
            accentShape = .capsule(x1: 7.5, y1: cy, x2: 14.5, y2: cy, thickness: 2.0)
            gradStart = CursorPoint2D(x: cx, y: 2)
            gradEnd = CursorPoint2D(x: cx, y: 26)
        }

        let pulseAnim: [CursorLayerAnimation] = animated
            ? [.pulseScale(pivotX: cx, pivotY: cy, minScale: 0.94, maxScale: 1.06, phaseOffset: 0, cycles: 1)]
            : []

        return CursorGlyphRecipe(
            role: role,
            width: width,
            height: height,
            hotSpotX: cx,
            hotSpotY: cy,
            contrastRim: true,
            layers: [
                CursorVectorLayer(
                    shape: .polygon(points: points, closed: true),
                    fill: .linearGradient(
                        x1: gradStart.x, y1: gradStart.y,
                        x2: gradEnd.x, y2: gradEnd.y,
                        stops: [
                            CursorColorStop(location: 0, color: palette.primary),
                            CursorColorStop(location: 0.5, color: palette.accent),
                            CursorColorStop(location: 1, color: palette.secondary),
                        ]
                    ),
                    stroke: CursorStroke(color: palette.outline, width: 1.6, rounded: true),
                    glow: CursorGlow(color: palette.glow, blur: 2.4),
                    opacity: 1,
                    animations: pulseAnim
                ),
                CursorVectorLayer(
                    shape: accentShape,
                    fill: .solid(palette.accent),
                    stroke: CursorStroke(color: palette.outline, width: 0.8, rounded: true),
                    opacity: 0.95,
                    animations: []
                ),
            ]
        )
    }

    private static func synthesizeCrosshairGlyph(
        palette: CursorPackPalette,
        animated: Bool
    ) -> CursorGlyphRecipe {
        let ringAnim: [CursorLayerAnimation] = animated
            ? [.pulseScale(pivotX: 13, pivotY: 13, minScale: 0.92, maxScale: 1.08, phaseOffset: 0, cycles: 1)]
            : []

        let ticks: [CursorShape] = [
            .capsule(x1: 13, y1: 2.5, x2: 13, y2: 8.5, thickness: 2.0),
            .capsule(x1: 13, y1: 17.5, x2: 13, y2: 23.5, thickness: 2.0),
            .capsule(x1: 2.5, y1: 13, x2: 8.5, y2: 13, thickness: 2.0),
            .capsule(x1: 17.5, y1: 13, x2: 23.5, y2: 13, thickness: 2.0),
        ]

        var layers: [CursorVectorLayer] = [
            CursorVectorLayer(
                shape: .ellipse(cx: 13, cy: 13, rx: 7.5, ry: 7.5),
                fill: nil,
                stroke: CursorStroke(color: palette.outline, width: 2.8, rounded: true),
                glow: CursorGlow(color: palette.glow, blur: 2.4),
                opacity: 0.85,
                animations: ringAnim
            ),
            CursorVectorLayer(
                shape: .ellipse(cx: 13, cy: 13, rx: 7.5, ry: 7.5),
                fill: nil,
                stroke: CursorStroke(color: palette.secondary, width: 1.4, rounded: true),
                opacity: 0.95,
                animations: ringAnim
            ),
        ]

        for tick in ticks {
            layers.append(
                CursorVectorLayer(
                    shape: tick,
                    fill: .solid(palette.primary),
                    stroke: CursorStroke(color: palette.outline, width: 1.0, rounded: true),
                    opacity: 1,
                    animations: []
                )
            )
        }

        layers.append(
            CursorVectorLayer(
                shape: .ellipse(cx: 13, cy: 13, rx: 1.7, ry: 1.7),
                fill: .solid(palette.accent),
                stroke: CursorStroke(color: palette.outline, width: 0.9, rounded: true),
                opacity: 1,
                animations: []
            )
        )

        return CursorGlyphRecipe(
            role: .crosshair,
            width: 26,
            height: 26,
            hotSpotX: 13,
            hotSpotY: 13,
            contrastRim: true,
            layers: layers
        )
    }
}

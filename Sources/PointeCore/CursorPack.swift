import CoreGraphics
import Foundation

/// Logical system cursor roles supported by hardware OS cursor packs.
public enum CursorPackRole: String, CaseIterable, Codable, Sendable {
    case arrow
    case pointingHand
    case iBeam
    case wait
    case openHand
    case closedHand
    case resizeH
    case resizeV
    case crosshair

    /// Minimum set of roles every pack must supply explicitly before synthesis fills the rest.
    public static let requiredRoles: [CursorPackRole] = [.arrow, .pointingHand, .iBeam, .wait]

    /// CoreGraphics / HIServices cursor identifiers mapped to this role.
    /// Intentionally excludes `com.apple.cursor.9` (system Cmd+Shift+4 screenshot crosshair),
    /// `com.apple.cursor.26` (vertical-layout rotated I-Beam), `com.apple.cursor.34` (Window NW-SE),
    /// and `com.apple.cursor.42`/`43` (Zoom In / Zoom Out).
    public var systemCursorKeys: [String] {
        switch self {
        case .arrow:
            return ["com.apple.coregraphics.ArrowS", "com.apple.coregraphics.Arrow", "com.apple.coregraphics.ArrowCtx"]
        case .pointingHand:
            return ["com.apple.cursor.13"]
        case .iBeam:
            return ["com.apple.coregraphics.IBeamS", "com.apple.coregraphics.IBeam", "com.apple.coregraphics.IBeamXOR"]
        case .wait:
            return ["com.apple.coregraphics.Wait", "com.apple.cursor.4"]
        case .openHand:
            return ["com.apple.cursor.12"]
        case .closedHand:
            return ["com.apple.cursor.11"]
        case .resizeH:
            return ["com.apple.cursor.19", "com.apple.cursor.28"]
        case .resizeV:
            return ["com.apple.cursor.23", "com.apple.cursor.32"]
        case .crosshair:
            return ["com.apple.cursor.7", "com.apple.cursor.8", "com.apple.cursor.20"]
        }
    }

    /// Subset of `systemCursorKeys` introduced on macOS 26 (Tahoe) and gated by OS support or presence.
    public var requiresTahoeAliasKeys: [String] {
        switch self {
        case .arrow:
            return ["com.apple.coregraphics.ArrowS"]
        case .iBeam:
            return ["com.apple.coregraphics.IBeamS"]
        case .pointingHand, .wait, .openHand, .closedHand, .resizeH, .resizeV, .crosshair:
            return []
        }
    }
}

/// Parsed sRGB color channels in `0...1`.
public struct CursorRGBA: Equatable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1.0) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    public var cgColor: CGColor {
        CGColor(srgbRed: CGFloat(red), green: CGFloat(green), blue: CGFloat(blue), alpha: CGFloat(alpha))
    }

    public var luminance: Double {
        0.2126 * red + 0.7152 * green + 0.0722 * blue
    }

    /// Parses `#RRGGBB` or `#RRGGBBAA` sRGB hex strings.
    public static func parseHex(_ hex: String) -> CursorRGBA? {
        guard hex.hasPrefix("#") else { return nil }
        let digits = hex.dropFirst()
        guard digits.count == 6 || digits.count == 8,
              digits.unicodeScalars.allSatisfy(isHexScalar),
              let value = UInt64(digits, radix: 16)
        else {
            return nil
        }

        if digits.count == 6 {
            return CursorRGBA(
                red: Double((value >> 16) & 0xFF) / 255.0,
                green: Double((value >> 8) & 0xFF) / 255.0,
                blue: Double(value & 0xFF) / 255.0,
                alpha: 1.0
            )
        }

        return CursorRGBA(
            red: Double((value >> 24) & 0xFF) / 255.0,
            green: Double((value >> 16) & 0xFF) / 255.0,
            blue: Double((value >> 8) & 0xFF) / 255.0,
            alpha: Double(value & 0xFF) / 255.0
        )
    }

    private static func isHexScalar(_ scalar: UnicodeScalar) -> Bool {
        ("0"..."9").contains(scalar) || ("a"..."f").contains(scalar) || ("A"..."F").contains(scalar)
    }
}

/// Five-color theme palette shared across glyphs and synthesized auxiliary roles.
public struct CursorPackPalette: Codable, Equatable, Sendable {
    public var primary: String
    public var secondary: String
    public var accent: String
    public var outline: String
    public var glow: String

    public init(primary: String, secondary: String, accent: String, outline: String, glow: String) {
        self.primary = primary
        self.secondary = secondary
        self.accent = accent
        self.outline = outline
        self.glow = glow
    }
}

/// 2D point in top-left logical cursor canvas coordinates.
public struct CursorPoint2D: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// Gradient stop with normalized `0...1` location and sRGB hex color.
public struct CursorColorStop: Codable, Equatable, Sendable {
    public var location: Double
    public var color: String

    public init(location: Double, color: String) {
        self.location = location
        self.color = color
    }
}

/// Fill paint style for a vector layer.
public enum CursorPaint: Codable, Equatable, Sendable {
    case solid(String)
    case linearGradient(x1: Double, y1: Double, x2: Double, y2: Double, stops: [CursorColorStop])
    case radialGradient(cx: Double, cy: Double, radius: Double, stops: [CursorColorStop])
}

/// Path command in top-left logical canvas coordinates.
public enum CursorPathCommand: Codable, Equatable, Sendable {
    case moveTo(Double, Double)
    case lineTo(Double, Double)
    case quadTo(cx: Double, cy: Double, x: Double, y: Double)
    case curveTo(c1x: Double, c1y: Double, c2x: Double, c2y: Double, x: Double, y: Double)
    case close
}

/// Vector primitive geometry for a single cursor layer.
public enum CursorShape: Codable, Equatable, Sendable {
    case polygon(points: [CursorPoint2D], closed: Bool)
    case bezierPath(commands: [CursorPathCommand])
    case ellipse(cx: Double, cy: Double, rx: Double, ry: Double)
    case roundedRect(x: Double, y: Double, width: Double, height: Double, radius: Double)
    case star(cx: Double, cy: Double, outerRadius: Double, innerRadius: Double, points: Int)
    case capsule(x1: Double, y1: Double, x2: Double, y2: Double, thickness: Double)
}

/// Stroke styling for a vector layer.
public struct CursorStroke: Codable, Equatable, Sendable {
    public var color: String
    public var width: Double
    public var rounded: Bool

    public init(color: String, width: Double, rounded: Bool = true) {
        self.color = color
        self.width = width
        self.rounded = rounded
    }
}

/// Drop glow/shadow parameters for a vector layer.
public struct CursorGlow: Codable, Equatable, Sendable {
    public var color: String
    public var blur: Double
    public var offsetX: Double
    public var offsetY: Double

    public init(color: String, blur: Double, offsetX: Double = 0, offsetY: Double = 0) {
        self.color = color
        self.blur = blur
        self.offsetX = offsetX
        self.offsetY = offsetY
    }
}

/// Seamless loop animation modifier parameterized by integer cycles/turns over `t ∈ [0, 1)`.
public enum CursorLayerAnimation: Codable, Equatable, Sendable {
    case bob(dx: Double, dy: Double, phaseOffset: Double, cycles: Int)
    case sway(pivotX: Double, pivotY: Double, angleDeg: Double, phaseOffset: Double, cycles: Int)
    case spin(pivotX: Double, pivotY: Double, turns: Int)
    case pulseScale(pivotX: Double, pivotY: Double, minScale: Double, maxScale: Double, phaseOffset: Double, cycles: Int)
    case pulseOpacity(minAlpha: Double, maxAlpha: Double, phaseOffset: Double, cycles: Int)
    case hueShift(cycles: Int, offset: Double)
    case orbit(centerX: Double, centerY: Double, rx: Double, ry: Double, phaseOffset: Double, turns: Int)
}

/// Composable vector layer with paint, stroke, glow, opacity, and periodic animations.
public struct CursorVectorLayer: Codable, Equatable, Sendable {
    public var shape: CursorShape
    public var fill: CursorPaint?
    public var stroke: CursorStroke?
    public var glow: CursorGlow?
    public var opacity: Double
    public var animations: [CursorLayerAnimation]

    public init(
        shape: CursorShape,
        fill: CursorPaint? = nil,
        stroke: CursorStroke? = nil,
        glow: CursorGlow? = nil,
        opacity: Double = 1.0,
        animations: [CursorLayerAnimation] = []
    ) {
        self.shape = shape
        self.fill = fill
        self.stroke = stroke
        self.glow = glow
        self.opacity = opacity
        self.animations = animations
    }
}

/// Procedural ambient animation preset applied to rasterized cursor glyphs at runtime.
public enum CursorRasterAnimationPreset: String, CaseIterable, Codable, Equatable, Sendable {
    case none
    /// Legacy diagonal specular sheen + gentle sway (retained for saved custom packs).
    case sheenAndSway
    /// Legacy vertical specular sheen + aura pulse (retained for saved custom packs).
    case pulseAndSheen
    /// Smooth 360° centered spin + subtle breathing aura (for `wait` spinners).
    case spinAndPulse
    /// Stationary crisp sprite with a whisper-soft breathing aura (for `iBeam` text cursors).
    case calmGlow
    /// Cozy plush breathing scale + gentle sway around `hotSpot`, no sheen (for matte organic themes).
    case softBreathe
    /// Airy two-harmonic sway + tiny drifting rose petals, no sheen (for `sakura`).
    case petalDrift
    /// Warm aura + rising glowing spores, no sheen (for `amanita`).
    case floatingSpores
    /// Staggered twinkling 4-point sparkles + gentle float, no sheen (for `starlight_comet`).
    case starTwinkle
    /// Dual-color opposing neon backlight across wings + airy paper glide, no sheen (for `neon_origami`).
    case edgeGlow
    /// Rigid sprite with continuous bottom-right → top-left RGB wave & cycling rim aura (for `cyberpunk_rgb`).
    case rgbSpectrum
    /// Soft elliptical caustic highlight orbiting across a glass lens surface (for `liquid_glass`).
    case glassCaustic
    /// Cross-facet iridescent dispersion sweep (bottom-left → top-right) + facet diamond glint (for `aurora_prism`).
    case prismRefract
    /// Rigid steel glint traveling upward from hilt to tip + tiny tip glint star (for `pixel_blade`).
    case bladeGlint
}

/// User-selectable logical cursor size tier paired with optional optical-size artwork.
public enum CursorSizeTier: String, CaseIterable, Identifiable, Codable, Sendable {
    /// Native macOS cursor scale (`24 pt` arrow, simplified optical-1× artwork when available).
    case standard = "1x"
    /// Enlarged `2×` cursor scale (`48 pt` arrow, balanced detailed artwork).
    case large = "2x"
    /// Giant `4×` cursor scale (`96 pt` arrow, ultra-crisp high-detail optical-4× artwork when available).
    case giant = "4x"

    public var id: String { rawValue }

    public var scaleMultiplier: Double {
        switch self {
        case .standard: return 1.0
        case .large: return 2.0
        case .giant: return 4.0
        }
    }

    public var badgeLabel: String {
        switch self {
        case .standard: return "1×"
        case .large: return "2×"
        case .giant: return "4×"
        }
    }

    /// Approximate primary arrow size in logical macOS points (`24`, `48`, `96`).
    public var displayPoints: Int {
        Int((24.0 * scaleMultiplier).rounded())
    }

    /// Backing pixel scales rendered for WindowServer registration at this logical size.
    /// Keeps `2×` and `4×` crisp on Retina displays while staying well within WindowServer strip budgets.
    public var renderScales: [CGFloat] {
        switch self {
        case .standard: return [1, 2, 5]
        case .large: return [1, 2]
        case .giant: return [1, 2]
        }
    }

    /// Sublinear contour thickness multiplier so contrast rims stay crisp without looking chunky at `4×`.
    public var rimSpreadMultiplier: Double {
        switch self {
        case .standard: return 1.0
        case .large: return 1.18
        case .giant: return 1.42
        }
    }
}

/// Pre-rendered PNG glyph payload and runtime animation metadata for a v2 raster cursor role.
/// Supports optional optical-size sprites (`pngData1x` for simplified tiny cursors, `pngData4x`
/// for high-detail giant cursors) while remaining fully backward compatible with single-PNG packs.
public struct CursorRasterGlyph: Codable, Equatable, Sendable {
    public var pngData: Data
    public var pngData1x: Data?
    public var pngData4x: Data?
    public var animationPreset: CursorRasterAnimationPreset
    public var sparkMotes: Bool

    public init(
        pngData: Data,
        pngData1x: Data? = nil,
        pngData4x: Data? = nil,
        animationPreset: CursorRasterAnimationPreset = .none,
        sparkMotes: Bool = false
    ) {
        self.pngData = pngData
        self.pngData1x = pngData1x
        self.pngData4x = pngData4x
        self.animationPreset = animationPreset
        self.sparkMotes = sparkMotes
    }

    /// Returns the best-matching optical-size PNG payload for `sizeTier`, falling back to `pngData`.
    public func pngData(for sizeTier: CursorSizeTier) -> Data {
        switch sizeTier {
        case .standard:
            if let pngData1x, !pngData1x.isEmpty { return pngData1x }
            return pngData
        case .large:
            return pngData
        case .giant:
            if let pngData4x, !pngData4x.isEmpty { return pngData4x }
            return pngData
        }
    }

    /// `true` when the glyph supplies a dedicated optical variant distinct from `pngData`.
    public var hasOpticalVariants: Bool {
        (pngData1x?.isEmpty == false) || (pngData4x?.isEmpty == false)
    }
}

/// Complete vector or raster recipe for a single cursor role, including canvas size and click hotspot.
public struct CursorGlyphRecipe: Codable, Equatable, Sendable {
    public var role: CursorPackRole
    public var width: Double
    public var height: Double
    public var hotSpotX: Double
    public var hotSpotY: Double
    public var hotSpot1x: CursorPoint2D?
    public var hotSpot4x: CursorPoint2D?
    public var contrastRim: Bool
    public var layers: [CursorVectorLayer]
    public var raster: CursorRasterGlyph?

    public init(
        role: CursorPackRole,
        width: Double,
        height: Double,
        hotSpotX: Double,
        hotSpotY: Double,
        hotSpot1x: CursorPoint2D? = nil,
        hotSpot4x: CursorPoint2D? = nil,
        contrastRim: Bool = true,
        layers: [CursorVectorLayer],
        raster: CursorRasterGlyph? = nil
    ) {
        self.role = role
        self.width = width
        self.height = height
        self.hotSpotX = hotSpotX
        self.hotSpotY = hotSpotY
        self.hotSpot1x = hotSpot1x
        self.hotSpot4x = hotSpot4x
        self.contrastRim = contrastRim
        self.layers = layers
        self.raster = raster
    }

    /// Returns the unscaled (`1×` coordinate space) click hotspot for the chosen optical size tier.
    public func hotSpot(for sizeTier: CursorSizeTier) -> CursorPoint2D {
        switch sizeTier {
        case .standard:
            return hotSpot1x ?? CursorPoint2D(x: hotSpotX, y: hotSpotY)
        case .large:
            return CursorPoint2D(x: hotSpotX, y: hotSpotY)
        case .giant:
            return hotSpot4x ?? CursorPoint2D(x: hotSpotX, y: hotSpotY)
        }
    }
}

/// Vector- or raster-animated OS cursor pack describing all cursor roles and playback timing.
public struct CursorPack: Codable, Equatable, Identifiable, Sendable {
    public static let currentSchemaVersion = 1
    public static let rasterSchemaVersion = 2
    public static let supportedSchemaVersions: ClosedRange<Int> = 1...2

    public enum Source: Codable, Equatable, Sendable {
        case builtin
        case generated(prompt: String, createdAt: Date)
    }

    public var schemaVersion: Int
    public var id: String
    public var name: String
    public var summary: String
    public var source: Source
    public var palette: CursorPackPalette
    public var animated: Bool
    public var frameCount: Int
    public var fps: Double
    public var glyphs: [CursorGlyphRecipe]
    public var sampledInkColors: [String]?

    public init(
        schemaVersion: Int = CursorPack.currentSchemaVersion,
        id: String,
        name: String,
        summary: String,
        source: Source,
        palette: CursorPackPalette,
        animated: Bool,
        frameCount: Int,
        fps: Double,
        glyphs: [CursorGlyphRecipe],
        sampledInkColors: [String]? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.name = name
        self.summary = summary
        self.source = source
        self.palette = palette
        self.animated = animated
        self.frameCount = frameCount
        self.fps = fps
        self.glyphs = glyphs
        self.sampledInkColors = sampledInkColors
    }

    /// Returns `true` when at least one glyph carries a pre-rendered raster PNG payload.
    public var containsRasterGlyphs: Bool {
        glyphs.contains { $0.raster != nil }
    }

    /// Frame interval in seconds for `CGSRegisterCursorWithImages` (`0` for static single-frame cursors).
    public var frameDuration: Double {
        guard animated, frameCount > 1, fps.isFinite, fps > 0 else { return 0 }
        return 1.0 / fps
    }

    /// Returns the glyph recipe matching `role`, if present in the pack.
    public func glyph(for role: CursorPackRole) -> CursorGlyphRecipe? {
        glyphs.first { $0.role == role }
    }
}

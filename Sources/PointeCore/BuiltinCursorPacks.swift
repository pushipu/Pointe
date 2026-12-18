import Foundation

/// Curated shelf tag attached to every built-in cursor pack in Pointe.
public enum CursorPackCollection: String, CaseIterable, Codable, Sendable {
    case winterDrop
    case signature
    case minimal
}

/// Catalog of the 14 built-in OS cursor packs (4 Winter Drop + 10 signature)
/// backed by bundled `256×256` RGBA PNG sprites (schema v2).
public enum BuiltinCursorPacks {
    /// All 14 built-in cursor packs in gallery display order, strictly validated and normalized.
    public static let all: [CursorPack] = specs.map(buildPack)

    /// Seasonal Winter Drop collection (4 festive animated 24 fps packs).
    public static let winterDrop: [CursorPack] = all.filter { collection(for: $0.id) == .winterDrop }

    private static let packsByID: [String: CursorPack] = Dictionary(
        uniqueKeysWithValues: all.map { ($0.id, $0) }
    )

    private static let specsByID: [String: PackSpec] = Dictionary(
        uniqueKeysWithValues: specs.map { ("builtin.\($0.slug)", $0) }
    )

    /// Returns the built-in pack matching `id`, or `nil` when no built-in theme has that identifier.
    public static func pack(id: String) -> CursorPack? {
        packsByID[id]
    }

    /// Returns the curated collection tag for a built-in pack identifier, or `nil` for custom packs.
    public static func collection(for id: String) -> CursorPackCollection? {
        specsByID[id]?.collection
    }

    /// Returns `true` when `id` belongs to the seasonal Winter Drop collection.
    public static func isWinterDrop(id: String) -> Bool {
        specsByID[id]?.collection == .winterDrop
    }

    /// Returns the bare slug (e.g. `"frost_crystal"`) for a built-in pack ID, used for localization keys.
    public static func slug(for id: String) -> String? {
        specsByID[id]?.slug
    }

    /// Localized display name for a built-in pack (falls back to `pack.name` for custom packs).
    public static func localizedName(for pack: CursorPack) -> String {
        guard let slug = slug(for: pack.id) else { return pack.name }
        let key = "pack.\(slug).name"
        let value = L(key)
        return value == key ? pack.name : value
    }

    /// Localized one-line summary for a built-in pack (falls back to `pack.summary` for custom packs).
    public static func localizedSummary(for pack: CursorPack) -> String {
        guard let slug = slug(for: pack.id) else { return pack.summary }
        let key = "pack.\(slug).summary"
        let value = L(key)
        return value == key ? pack.summary : value
    }

    // MARK: - Declarative v2 Raster Pack Specifications

    private struct PackSpec {
        let slug: String
        let collection: CursorPackCollection
        let name: String
        let summary: String
        let palette: CursorPackPalette
        let sampledInkColors: [String]
        let animated: Bool
        let frameCount: Int
        let arrowPreset: CursorRasterAnimationPreset
        let handPreset: CursorRasterAnimationPreset
        let iBeamPreset: CursorRasterAnimationPreset
        let waitPreset: CursorRasterAnimationPreset
        let arrowHotSpot: (x: Double, y: Double)
        let pointingHandHotSpot: (x: Double, y: Double)
        let iBeamHotSpot: (x: Double, y: Double)
        let waitHotSpot: (x: Double, y: Double)
        var arrowHotSpot1x: (x: Double, y: Double)? = nil
        var pointingHandHotSpot1x: (x: Double, y: Double)? = nil
    }

    private static let specs: [PackSpec] = [
        // MARK: Winter Drop (4)

        // 1. Frost Crystal (`builtin.frost_crystal`)
        PackSpec(
            slug: "frost_crystal",
            collection: .winterDrop,
            name: "Frost Crystal",
            summary: "Faceted glacial ice pointer with engraved frost and crystal snowflake spinner",
            palette: CursorPackPalette(
                primary: "#6EDBFF",
                secondary: "#38BDF8",
                accent: "#E0F7FF",
                outline: "#1D4ED8",
                glow: "#38BDF899"
            ),
            sampledInkColors: ["#6EDBFF", "#38BDF8", "#93E6FF", "#2563EB", "#E0F7FF"],
            animated: true,
            frameCount: 24,
            arrowPreset: .prismRefract,
            handPreset: .glassCaustic,
            iBeamPreset: .calmGlow,
            waitPreset: .spinAndPulse,
            arrowHotSpot: (4.78, 2.16),
            pointingHandHotSpot: (10.27, 2.16),
            iBeamHotSpot: (11.00, 11.00),
            waitHotSpot: (11.00, 11.00),
            arrowHotSpot1x: (4.80, 2.40),
            pointingHandHotSpot1x: (10.23, 2.40)
        ),
        // 2. Winter Pine (`builtin.winter_pine`)
        PackSpec(
            slug: "winter_pine",
            collection: .winterDrop,
            name: "Winter Pine",
            summary: "Enameled emerald evergreen crowned with a gleaming gold star and ruby berries",
            palette: CursorPackPalette(
                primary: "#1E9E4A",
                secondary: "#F5C542",
                accent: "#E11D48",
                outline: "#0E351D",
                glow: "#F5C54299"
            ),
            sampledInkColors: ["#1E9E4A", "#22C55E", "#F5C542", "#DC2626", "#D9F2E0"],
            animated: true,
            frameCount: 24,
            arrowPreset: .starTwinkle,
            handPreset: .softBreathe,
            iBeamPreset: .calmGlow,
            waitPreset: .spinAndPulse,
            arrowHotSpot: (4.59, 2.16),
            pointingHandHotSpot: (10.28, 2.25),
            iBeamHotSpot: (11.00, 11.00),
            waitHotSpot: (11.00, 11.00),
            arrowHotSpot1x: (4.35, 2.40),
            pointingHandHotSpot1x: (10.27, 2.40)
        ),
        // 3. Peppermint Swirl (`builtin.peppermint_swirl`)
        PackSpec(
            slug: "peppermint_swirl",
            collection: .winterDrop,
            name: "Peppermint Swirl",
            summary: "Glossy cherry-and-cream holiday candy glazed with warm metallic gold trim",
            palette: CursorPackPalette(
                primary: "#E11D48",
                secondary: "#FFF5E8",
                accent: "#F4B942",
                outline: "#5C1022",
                glow: "#FB718599"
            ),
            sampledInkColors: ["#E11D48", "#F43F5E", "#FFF5E8", "#F4B942", "#BE123C"],
            animated: true,
            frameCount: 24,
            arrowPreset: .glassCaustic,
            handPreset: .softBreathe,
            iBeamPreset: .calmGlow,
            waitPreset: .spinAndPulse,
            arrowHotSpot: (5.25, 2.25),
            pointingHandHotSpot: (10.20, 2.16),
            iBeamHotSpot: (11.00, 11.00),
            waitHotSpot: (11.00, 11.00),
            arrowHotSpot1x: (5.25, 2.55),
            pointingHandHotSpot1x: (10.18, 2.40)
        ),
        // 4. Midnight Sparkler (`builtin.midnight_sparkler`)
        PackSpec(
            slug: "midnight_sparkler",
            collection: .winterDrop,
            name: "Midnight Sparkler",
            summary: "Champagne gold and midnight-indigo art-deco starlight for New Year's Eve",
            palette: CursorPackPalette(
                primary: "#F6D365",
                secondary: "#1E3A8A",
                accent: "#FFF3C4",
                outline: "#2B1E08",
                glow: "#F6D365AA"
            ),
            sampledInkColors: ["#F6D365", "#D4A037", "#1E3A8A", "#FFF3C4", "#3B5998"],
            animated: true,
            frameCount: 24,
            arrowPreset: .starTwinkle,
            handPreset: .starTwinkle,
            iBeamPreset: .calmGlow,
            waitPreset: .spinAndPulse,
            arrowHotSpot: (4.78, 2.25),
            pointingHandHotSpot: (10.63, 2.16),
            iBeamHotSpot: (11.00, 11.00),
            waitHotSpot: (11.00, 11.00),
            arrowHotSpot1x: (4.95, 2.55),
            pointingHandHotSpot1x: (10.50, 2.40)
        ),

        // MARK: Signature & Minimal (10)

        // 5. Magic Amanita (`builtin.amanita`)
        PackSpec(
            slug: "amanita",
            collection: .signature,
            name: "Magic Amanita",
            summary: "Crimson spotted porcelain mushroom with floating golden spores",
            palette: CursorPackPalette(
                primary: "#E8303B",
                secondary: "#FFF2DC",
                accent: "#FFD166",
                outline: "#2B1416",
                glow: "#E6B655AA"
            ),
            sampledInkColors: ["#D11E08", "#F04A2A", "#E6B655", "#F4E9DA", "#B88438"],
            animated: true,
            frameCount: 24,
            arrowPreset: .floatingSpores,
            handPreset: .softBreathe,
            iBeamPreset: .calmGlow,
            waitPreset: .spinAndPulse,
            arrowHotSpot: (5.44, 2.37),
            pointingHandHotSpot: (10.32, 2.48),
            iBeamHotSpot: (11.04, 11.00),
            waitHotSpot: (11.00, 11.00)
        ),
        // 6. Cyberpunk RGB (`builtin.cyberpunk_rgb`)
        PackSpec(
            slug: "cyberpunk_rgb",
            collection: .signature,
            name: "Cyberpunk RGB",
            summary: "Neon techno pointer with a flowing RGB spectrum along its edges",
            palette: CursorPackPalette(
                primary: "#22E6FF",
                secondary: "#1B2230",
                accent: "#FF3D9A",
                outline: "#22E6FF",
                glow: "#7C4DFFAA"
            ),
            sampledInkColors: ["#22E6FF", "#FF3D9A", "#7C4DFF", "#00C8FF", "#282E39"],
            animated: true,
            frameCount: 24,
            arrowPreset: .rgbSpectrum,
            handPreset: .rgbSpectrum,
            iBeamPreset: .calmGlow,
            waitPreset: .spinAndPulse,
            arrowHotSpot: (4.51, 2.46),
            pointingHandHotSpot: (10.26, 2.48),
            iBeamHotSpot: (10.96, 11.00),
            waitHotSpot: (11.00, 11.00)
        ),
        // 7. Liquid Glass (`builtin.liquid_glass`)
        PackSpec(
            slug: "liquid_glass",
            collection: .minimal,
            name: "Liquid Glass",
            summary: "Translucent macOS glass lens with living caustic highlights",
            palette: CursorPackPalette(
                primary: "#E6ECF2D8",
                secondary: "#B4BBC3DA",
                accent: "#FFFFFF",
                outline: "#FFFFFFEE",
                glow: "#C6D4E288"
            ),
            sampledInkColors: ["#F0F2F4", "#D5D9DF", "#B4BBC3", "#9098A2"],
            animated: true,
            frameCount: 24,
            arrowPreset: .glassCaustic,
            handPreset: .glassCaustic,
            iBeamPreset: .calmGlow,
            waitPreset: .spinAndPulse,
            arrowHotSpot: (5.62, 2.47),
            pointingHandHotSpot: (10.01, 2.48),
            iBeamHotSpot: (11.04, 11.00),
            waitHotSpot: (11.00, 11.00)
        ),
        // 8. Aurora Prism (`builtin.aurora_prism`)
        PackSpec(
            slug: "aurora_prism",
            collection: .signature,
            name: "Aurora Prism",
            summary: "Faceted ice-crystal prism shimmering in iridescent cyan and violet",
            palette: CursorPackPalette(
                primary: "#33E0FF",
                secondary: "#9E61FF",
                accent: "#F56BE0",
                outline: "#FAFEFF",
                glow: "#6FA8FF99"
            ),
            sampledInkColors: ["#48E5FF", "#9E78FF", "#F08CE8", "#D3E3F3", "#6FA8FF"],
            animated: true,
            frameCount: 24,
            arrowPreset: .prismRefract,
            handPreset: .prismRefract,
            iBeamPreset: .calmGlow,
            waitPreset: .spinAndPulse,
            arrowHotSpot: (4.97, 2.38),
            pointingHandHotSpot: (10.19, 2.39),
            iBeamHotSpot: (10.96, 11.00),
            waitHotSpot: (11.00, 11.00)
        ),
        // 9. Pixel Blade (`builtin.pixel_blade`)
        PackSpec(
            slug: "pixel_blade",
            collection: .signature,
            name: "Pixel Blade",
            summary: "Crisp retro 8-bit steel sword with a sweeping specular glint",
            palette: CursorPackPalette(
                primary: "#DCE6F2",
                secondary: "#3B82F6",
                accent: "#F0C05A",
                outline: "#181A24",
                glow: "#60A5FA88"
            ),
            sampledInkColors: ["#3B82F6", "#F0C05A", "#60A5FA", "#B57F24", "#DCE6F2"],
            animated: true,
            frameCount: 24,
            arrowPreset: .bladeGlint,
            handPreset: .bladeGlint,
            iBeamPreset: .calmGlow,
            waitPreset: .spinAndPulse,
            arrowHotSpot: (3.02, 2.37),
            pointingHandHotSpot: (9.37, 2.48),
            iBeamHotSpot: (10.96, 11.00),
            waitHotSpot: (11.00, 11.00)
        ),
        // 10. Starlight Comet (`builtin.starlight_comet`)
        PackSpec(
            slug: "starlight_comet",
            collection: .signature,
            name: "Starlight Comet",
            summary: "Golden-blue celestial comet pointer surrounded by twinkling stars",
            palette: CursorPackPalette(
                primary: "#E8C670",
                secondary: "#38BDF8",
                accent: "#FFF6CC",
                outline: "#4A3A20",
                glow: "#6CC4F8AA"
            ),
            sampledInkColors: ["#E8C670", "#F5E1A7", "#6CC4F8", "#C8A152", "#93D4FA"],
            animated: true,
            frameCount: 24,
            arrowPreset: .starTwinkle,
            handPreset: .starTwinkle,
            iBeamPreset: .calmGlow,
            waitPreset: .spinAndPulse,
            arrowHotSpot: (4.60, 2.37),
            pointingHandHotSpot: (10.76, 2.39),
            iBeamHotSpot: (11.04, 11.00),
            waitHotSpot: (11.00, 11.00)
        ),
        // 11. Cat Paw (`builtin.cat_paw`)
        PackSpec(
            slug: "cat_paw",
            collection: .signature,
            name: "Cat Paw",
            summary: "Cozy cream-and-rose velvet paw with softly breathing pads",
            palette: CursorPackPalette(
                primary: "#FFF3E4",
                secondary: "#F4A2B2",
                accent: "#FF7AA2",
                outline: "#7A545E",
                glow: "#FF9EBB88"
            ),
            sampledInkColors: ["#F4A2B2", "#FF85A1", "#FBC4CF", "#FCF4E9", "#E57A93"],
            animated: true,
            frameCount: 24,
            arrowPreset: .softBreathe,
            handPreset: .softBreathe,
            iBeamPreset: .calmGlow,
            waitPreset: .spinAndPulse,
            arrowHotSpot: (4.52, 5.36),
            pointingHandHotSpot: (8.24, 2.39),
            iBeamHotSpot: (11.04, 11.00),
            waitHotSpot: (11.00, 11.00)
        ),
        // 12. Neon Origami (`builtin.neon_origami`)
        PackSpec(
            slug: "neon_origami",
            collection: .signature,
            name: "Neon Origami",
            summary: "Geometric paper plane gliding with teal and violet edge luminescence",
            palette: CursorPackPalette(
                primary: "#14F1D9",
                secondary: "#7B61FF",
                accent: "#E0FBFC",
                outline: "#13172B",
                glow: "#14F1D999"
            ),
            sampledInkColors: ["#53EACC", "#8B7FF8", "#3D5BD3", "#D4F4F6", "#14F1D9"],
            animated: true,
            frameCount: 24,
            arrowPreset: .edgeGlow,
            handPreset: .edgeGlow,
            iBeamPreset: .calmGlow,
            waitPreset: .spinAndPulse,
            arrowHotSpot: (2.64, 2.37),
            pointingHandHotSpot: (10.26, 2.39),
            iBeamHotSpot: (11.04, 11.00),
            waitHotSpot: (11.00, 11.00)
        ),
        // 13. Sakura Petal (`builtin.sakura`)
        PackSpec(
            slug: "sakura",
            collection: .signature,
            name: "Sakura Petal",
            summary: "Delicate cherry blossom pointer with gently drifting pink petals",
            palette: CursorPackPalette(
                primary: "#FFB7D5",
                secondary: "#F472B6",
                accent: "#FFF1F7",
                outline: "#5C1D3A",
                glow: "#F472B688"
            ),
            sampledInkColors: ["#F59BB4", "#F472B6", "#FBC8D4", "#D8A66C", "#FFE4EC"],
            animated: true,
            frameCount: 24,
            arrowPreset: .petalDrift,
            handPreset: .softBreathe,
            iBeamPreset: .calmGlow,
            waitPreset: .spinAndPulse,
            arrowHotSpot: (2.92, 2.37),
            pointingHandHotSpot: (10.59, 2.48),
            iBeamHotSpot: (10.96, 11.00),
            waitHotSpot: (11.00, 11.00)
        ),
        // 14. Swiss Mono (`builtin.swiss_mono`)
        PackSpec(
            slug: "swiss_mono",
            collection: .minimal,
            name: "Swiss Mono",
            summary: "High-contrast minimalist pointer with a crisp vermilion accent dot",
            palette: CursorPackPalette(
                primary: "#181A1F",
                secondary: "#32363F",
                accent: "#FA4616",
                outline: "#FFFFFF",
                glow: "#00000040"
            ),
            sampledInkColors: ["#0E0F11", "#F6F6F6", "#666768", "#D2D1D2"],
            animated: false,
            frameCount: 1,
            arrowPreset: .none,
            handPreset: .none,
            iBeamPreset: .none,
            waitPreset: .none,
            arrowHotSpot: (4.51, 2.56),
            pointingHandHotSpot: (10.15, 2.39),
            iBeamHotSpot: (11.04, 11.00),
            waitHotSpot: (11.00, 11.00)
        ),
    ]

    // MARK: - Bundle Loader

    private static func buildPack(from spec: PackSpec) -> CursorPack {
        let coreGlyphs: [CursorGlyphRecipe] = [
            loadRasterGlyph(
                slug: spec.slug,
                role: .arrow,
                logicalSize: 24,
                hotSpot: spec.arrowHotSpot,
                hotSpot1x: spec.arrowHotSpot1x,
                animationPreset: spec.animated ? spec.arrowPreset : .none,
                sparkMotes: false
            ),
            loadRasterGlyph(
                slug: spec.slug,
                role: .pointingHand,
                logicalSize: 24,
                hotSpot: spec.pointingHandHotSpot,
                hotSpot1x: spec.pointingHandHotSpot1x,
                animationPreset: spec.animated ? spec.handPreset : .none,
                sparkMotes: false
            ),
            loadRasterGlyph(
                slug: spec.slug,
                role: .iBeam,
                logicalSize: 22,
                hotSpot: spec.iBeamHotSpot,
                animationPreset: spec.animated ? spec.iBeamPreset : .none,
                sparkMotes: false
            ),
            loadRasterGlyph(
                slug: spec.slug,
                role: .wait,
                logicalSize: 22,
                hotSpot: spec.waitHotSpot,
                animationPreset: spec.animated ? spec.waitPreset : .none,
                sparkMotes: false
            ),
        ]

        let raw = CursorPack(
            schemaVersion: CursorPack.rasterSchemaVersion,
            id: "builtin.\(spec.slug)",
            name: spec.name,
            summary: spec.summary,
            source: .builtin,
            palette: spec.palette,
            animated: spec.animated,
            frameCount: spec.frameCount,
            fps: 24,
            glyphs: coreGlyphs,
            sampledInkColors: spec.sampledInkColors
        )
        do {
            return try CursorPackValidator.validateAndNormalize(raw)
        } catch {
            preconditionFailure("Built-in cursor pack builtin.\(spec.slug) failed validation: \(error)")
        }
    }

    private static func loadRasterGlyph(
        slug: String,
        role: CursorPackRole,
        logicalSize: Double,
        hotSpot: (x: Double, y: Double),
        hotSpot1x: (x: Double, y: Double)? = nil,
        animationPreset: CursorRasterAnimationPreset,
        sparkMotes: Bool
    ) -> CursorGlyphRecipe {
        let resourceName = "cursor_\(slug)_\(role.rawValue)"
        guard let url = Bundle.module.url(forResource: resourceName, withExtension: "png") else {
            preconditionFailure("Missing bundled cursor sprite \(resourceName).png in PointeCore resources")
        }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            preconditionFailure("Failed to read bundled cursor sprite \(resourceName).png: \(error)")
        }
        let data1x = Bundle.module.url(forResource: "\(resourceName)_1x", withExtension: "png")
            .flatMap { try? Data(contentsOf: $0) }
        let data4x = Bundle.module.url(forResource: "\(resourceName)_4x", withExtension: "png")
            .flatMap { try? Data(contentsOf: $0) }
        let resolvedHotSpot1x: CursorPoint2D? = hotSpot1x.map { CursorPoint2D(x: $0.x, y: $0.y) }
            ?? (data1x != nil ? CursorPoint2D(x: hotSpot.x, y: hotSpot.y) : nil)
        return CursorGlyphRecipe(
            role: role,
            width: logicalSize,
            height: logicalSize,
            hotSpotX: hotSpot.x,
            hotSpotY: hotSpot.y,
            hotSpot1x: resolvedHotSpot1x,
            contrastRim: true,
            layers: [],
            raster: CursorRasterGlyph(
                pngData: data,
                pngData1x: data1x,
                pngData4x: data4x,
                animationPreset: animationPreset,
                sparkMotes: sparkMotes
            )
        )
    }
}

import Foundation

/// Trail color rendering mode derived from a cursor pack's visual palette and glyph ink.
public enum CursorTrailColorMode: String, Equatable, Sendable {
    /// Colorful themes that preserve their saturated trail spectrum over all wallpapers.
    case vivid
    /// Monochrome or pale/dark tinted themes that adapt per-pixel against background luminance.
    case adaptiveContrast
}

/// Extracted trail spectrum, glow atmosphere, and adaptive contrast endpoints for a cursor pack.
public struct CursorTrailTheme: Equatable, Sendable {
    /// Rec.709 background luminance midpoint shared with the macOS GPU `CAFilter` pipeline.
    public static let contrastThreshold: Double = 0.56

    /// Luminance stretch slope around `contrastThreshold` shared with the GPU `cm1` color matrix.
    public static let contrastSlope: Double = 5.0

    /// Legacy neon trail spectrum (`cyan -> sapphire -> iris -> magenta`) for the system cursor.
    public static let defaultNeon = CursorTrailTheme(
        id: "default.neon",
        mode: .vivid,
        stops: defaultNeonStops,
        atmosphere: defaultNeonStops[1],
        coreTint: CursorRGBA(red: 0.98, green: 0.995, blue: 1.0, alpha: 1.0),
        lightOnDark: CursorRGBA(red: 0.96, green: 0.97, blue: 0.99, alpha: 1.0),
        darkOnLight: CursorRGBA(red: 0.09, green: 0.10, blue: 0.14, alpha: 1.0),
        accentPop: nil
    )

    public let id: String
    public let mode: CursorTrailColorMode
    public let stops: [CursorRGBA]
    public let atmosphere: CursorRGBA
    public let coreTint: CursorRGBA
    public let lightOnDark: CursorRGBA
    public let darkOnLight: CursorRGBA
    public let accentPop: CursorRGBA?

    public init(
        id: String,
        mode: CursorTrailColorMode,
        stops: [CursorRGBA],
        atmosphere: CursorRGBA,
        coreTint: CursorRGBA,
        lightOnDark: CursorRGBA,
        darkOnLight: CursorRGBA,
        accentPop: CursorRGBA? = nil
    ) {
        self.id = id
        self.mode = mode
        let sanitizedStops = stops.map(Self.sanitizedOpaque)
        self.stops = sanitizedStops.isEmpty ? Self.defaultNeonStops : sanitizedStops
        self.atmosphere = Self.sanitizedOpaque(atmosphere)
        self.coreTint = Self.sanitizedOpaque(coreTint)
        self.lightOnDark = Self.sanitizedOpaque(lightOnDark)
        self.darkOnLight = Self.sanitizedOpaque(darkOnLight)
        self.accentPop = accentPop.map(Self.sanitizedOpaque)
    }

    /// Extracts a trail theme and color mode strictly from `pack`'s rendered glyph colors and palette.
    public static func extract(from pack: CursorPack) -> CursorTrailTheme {
        let samples = harvestSamples(from: pack)
        guard !samples.isEmpty else {
            return CursorTrailTheme(
                id: pack.id,
                mode: defaultNeon.mode,
                stops: defaultNeon.stops,
                atmosphere: defaultNeon.atmosphere,
                coreTint: defaultNeon.coreTint,
                lightOnDark: defaultNeon.lightOnDark,
                darkOnLight: defaultNeon.darkOnLight,
                accentPop: nil
            )
        }

        let stats = classify(samples: samples)
        if stats.isAdaptiveContrast {
            return buildAdaptiveTheme(id: pack.id, samples: samples, stats: stats)
        }
        return buildVividTheme(id: pack.id, pack: pack, samples: samples)
    }

    /// Interpolates the trail spectrum continuously across `fraction ∈ [0, 1]`.
    public func spectralColor(at fraction: Double) -> CursorRGBA {
        guard !stops.isEmpty else { return Self.defaultNeon.stops[0] }
        guard stops.count > 1 else { return stops[0] }

        let clamped = fraction.isFinite ? min(1.0, max(0.0, fraction)) : 0.0
        let scaled = clamped * Double(stops.count - 1)
        let lowerIndex = min(stops.count - 2, max(0, Int(floor(scaled))))
        let localFraction = scaled - Double(lowerIndex)
        return Self.blend(stops[lowerIndex], stops[lowerIndex + 1], fraction: localFraction)
    }

    /// Deep atmospheric halo color paired with a trail color so light retains depth on bright walls.
    public func atmosphereTint(for color: CursorRGBA) -> CursorRGBA {
        Self.blend(Self.sanitizedOpaque(color), atmosphere, fraction: 0.48)
    }

    /// Exact adaptive luminance curve matching GPU `cm1 -> luminanceCurveMap([1, 1, 0, 0])`.
    public static func adaptiveLightFactor(forBackgroundLuminance luminance: Double) -> Double {
        let clampedLuminance = luminance.isFinite ? min(1.0, max(0.0, luminance)) : 0.0
        let stretched = 0.5 + contrastSlope * (clampedLuminance - contrastThreshold)
        let x = min(1.0, max(0.0, stretched))
        let y = 1.0 - 3.0 * x * x + 2.0 * x * x * x
        return min(1.0, max(0.0, y))
    }

    /// Interpolates between `darkOnLight` (`y = 0`) and `lightOnDark` (`y = 1`) for a background luminance.
    public func adaptiveColor(forBackgroundLuminance luminance: Double) -> CursorRGBA {
        let lightFactor = Self.adaptiveLightFactor(forBackgroundLuminance: luminance)
        return Self.blend(darkOnLight, lightOnDark, fraction: lightFactor)
    }

    // MARK: - Sample Harvesting

    private struct ColorSample {
        let color: CursorRGBA
        let weight: Double
        let chroma: Double
        let saturation: Double
        let hue: Double
        let luminance: Double
    }

    private struct ClassificationStats {
        let totalWeight: Double
        let averageChroma: Double
        let monoOrExtremeTintFraction: Double
        let vividWeightFraction: Double
        let isAdaptiveContrast: Bool
    }

    private struct ColorCluster {
        var representative: CursorRGBA
        var chroma: Double
        var hue: Double
        var luminance: Double
        var totalWeight: Double
        var weightedR: Double
        var weightedG: Double
        var weightedB: Double
        var peakChromaScore: Double
    }

    private static let defaultNeonStops: [CursorRGBA] = [
        CursorRGBA(red: 0.20, green: 0.88, blue: 1.0, alpha: 1.0),
        CursorRGBA(red: 0.16, green: 0.42, blue: 1.0, alpha: 1.0),
        CursorRGBA(red: 0.62, green: 0.38, blue: 1.0, alpha: 1.0),
        CursorRGBA(red: 0.96, green: 0.42, blue: 0.88, alpha: 1.0),
    ]

    private static func harvestSamples(from pack: CursorPack) -> [ColorSample] {
        var samples: [ColorSample] = []
        samples.reserveCapacity(64)

        if let inkColors = pack.sampledInkColors, !inkColors.isEmpty {
            for (idx, hex) in inkColors.enumerated() {
                let weight = 3.6 * max(0.35, 1.0 - Double(idx) * 0.12)
                appendSample(hex: hex, baseWeight: weight, to: &samples)
            }
        }

        for glyph in pack.glyphs {
            let roleWeight = roleWeight(for: glyph.role)
            for layer in glyph.layers {
                let layerOpacity = layer.opacity.isFinite ? min(1.0, max(0.0, layer.opacity)) : 1.0
                guard layerOpacity > 0 else { continue }

                if let fill = layer.fill {
                    appendPaintSamples(fill, baseWeight: roleWeight * layerOpacity, to: &samples)
                }
                if let stroke = layer.stroke {
                    appendSample(hex: stroke.color, baseWeight: roleWeight * layerOpacity * 0.45, to: &samples)
                }
                if let glow = layer.glow {
                    appendSample(hex: glow.color, baseWeight: roleWeight * layerOpacity * 0.55, to: &samples)
                }
            }
        }

        appendSample(hex: pack.palette.primary, baseWeight: 2.0, to: &samples)
        appendSample(hex: pack.palette.secondary, baseWeight: 1.5, to: &samples)
        appendSample(hex: pack.palette.accent, baseWeight: 1.8, to: &samples)
        appendSample(hex: pack.palette.glow, baseWeight: 1.2, to: &samples)

        if samples.isEmpty {
            appendSample(hex: pack.palette.outline, baseWeight: 1.0, to: &samples)
        }

        return samples
    }

    private static func roleWeight(for role: CursorPackRole) -> Double {
        switch role {
        case .arrow:
            return 3.0
        case .pointingHand, .wait:
            return 1.2
        case .iBeam, .openHand, .closedHand, .resizeH, .resizeV, .crosshair:
            return 0.7
        }
    }

    private static func appendPaintSamples(
        _ paint: CursorPaint,
        baseWeight: Double,
        to samples: inout [ColorSample]
    ) {
        switch paint {
        case let .solid(hex):
            appendSample(hex: hex, baseWeight: baseWeight * 1.0, to: &samples)
        case let .linearGradient(_, _, _, _, stops),
             let .radialGradient(_, _, _, stops):
            for stop in stops {
                appendSample(hex: stop.color, baseWeight: baseWeight * 0.85, to: &samples)
            }
        }
    }

    private static func appendSample(
        hex: String,
        baseWeight: Double,
        to samples: inout [ColorSample]
    ) {
        guard baseWeight.isFinite, baseWeight > 0,
              let parsed = CursorRGBA.parseHex(hex),
              parsed.red.isFinite, parsed.green.isFinite, parsed.blue.isFinite, parsed.alpha.isFinite
        else {
            return
        }

        let clamped = CursorRGBA(
            red: min(1.0, max(0.0, parsed.red)),
            green: min(1.0, max(0.0, parsed.green)),
            blue: min(1.0, max(0.0, parsed.blue)),
            alpha: min(1.0, max(0.0, parsed.alpha))
        )
        let effectiveWeight = baseWeight * clamped.alpha
        guard effectiveWeight > 0.02 else { return }

        let hsv = rgbToHSV(clamped)
        samples.append(
            ColorSample(
                color: sanitizedOpaque(clamped),
                weight: effectiveWeight,
                chroma: hsv.chroma,
                saturation: hsv.saturation,
                hue: hsv.hue,
                luminance: clamped.luminance
            )
        )
    }

    // MARK: - Classification

    private static func classify(samples: [ColorSample]) -> ClassificationStats {
        var totalWeight = 0.0
        var weightedChromaSum = 0.0
        var monoOrExtremeWeight = 0.0
        var vividWeight = 0.0

        for sample in samples {
            totalWeight += sample.weight
            weightedChromaSum += sample.chroma * sample.weight

            let isNearMono = sample.chroma < 0.22
            let isExtremePaleOrDarkTint = (sample.luminance > 0.80 || sample.luminance < 0.22) && sample.chroma < 0.42
            if isNearMono || isExtremePaleOrDarkTint {
                monoOrExtremeWeight += sample.weight
            }

            if sample.chroma >= 0.40 && !(sample.luminance > 0.84 && sample.chroma < 0.45) {
                vividWeight += sample.weight
            }
        }

        guard totalWeight > 0 else {
            return ClassificationStats(
                totalWeight: 0,
                averageChroma: 0,
                monoOrExtremeTintFraction: 1.0,
                vividWeightFraction: 0.0,
                isAdaptiveContrast: true
            )
        }

        let averageChroma = weightedChromaSum / totalWeight
        let monoOrExtremeFraction = monoOrExtremeWeight / totalWeight
        let vividFraction = vividWeight / totalWeight
        let isAdaptive = averageChroma < 0.22
            || (monoOrExtremeFraction >= 0.62 && vividFraction < 0.28)

        return ClassificationStats(
            totalWeight: totalWeight,
            averageChroma: averageChroma,
            monoOrExtremeTintFraction: monoOrExtremeFraction,
            vividWeightFraction: vividFraction,
            isAdaptiveContrast: isAdaptive
        )
    }

    // MARK: - Adaptive Contrast Theme Synthesis

    private static func buildAdaptiveTheme(
        id: String,
        samples: [ColorSample],
        stats: ClassificationStats
    ) -> CursorTrailTheme {
        let accentResult = extractAccentPop(from: samples, totalWeight: stats.totalWeight)
        let bodySamples = accentResult.remainingSamples.isEmpty ? samples : accentResult.remainingSamples

        let tint = computeTintProfile(from: bodySamples)
        let lightOnDark: CursorRGBA
        let darkOnLight: CursorRGBA

        if tint.isNeutral {
            lightOnDark = CursorRGBA(red: 0.953, green: 0.961, blue: 0.976, alpha: 1.0) // #F3F5F9 (L ~ 0.958)
            darkOnLight = CursorRGBA(red: 0.086, green: 0.098, blue: 0.125, alpha: 1.0) // #161920 (L ~ 0.097)
        } else {
            let lightSat = min(0.18, max(0.05, tint.lightSaturation))
            let darkSat = min(0.48, max(0.16, tint.darkSaturation))
            lightOnDark = synthesizeTintedLuminanceColor(
                hue: tint.hue,
                saturation: lightSat,
                targetLuminance: 0.90
            )
            darkOnLight = synthesizeTintedLuminanceColor(
                hue: tint.hue,
                saturation: darkSat,
                targetLuminance: 0.14
            )
        }

        let midTone = blend(lightOnDark, darkOnLight, fraction: 0.5)
        return CursorTrailTheme(
            id: id,
            mode: .adaptiveContrast,
            stops: [lightOnDark, midTone, darkOnLight],
            atmosphere: darkOnLight,
            coreTint: lightOnDark,
            lightOnDark: lightOnDark,
            darkOnLight: darkOnLight,
            accentPop: accentResult.accentColor
        )
    }

    private struct AccentExtractionResult {
        let accentColor: CursorRGBA?
        let remainingSamples: [ColorSample]
    }

    private static func extractAccentPop(
        from samples: [ColorSample],
        totalWeight: Double
    ) -> AccentExtractionResult {
        guard totalWeight > 0 else {
            return AccentExtractionResult(accentColor: nil, remainingSamples: samples)
        }

        let saturatedCandidates = samples.filter { $0.chroma >= 0.55 }
        guard !saturatedCandidates.isEmpty else {
            return AccentExtractionResult(accentColor: nil, remainingSamples: samples)
        }

        let clusters = clusterSamples(saturatedCandidates, distanceThreshold: 0.18)
        guard let topCluster = clusters.max(by: { $0.peakChromaScore < $1.peakChromaScore }) else {
            return AccentExtractionResult(accentColor: nil, remainingSamples: samples)
        }

        let accentWeightFraction = topCluster.totalWeight / totalWeight
        let remaining = samples.filter { rgbDistance($0.color, topCluster.representative) >= 0.18 }
        let remainingWeight = remaining.reduce(0.0) { $0 + $1.weight }
        let remainingChroma = remainingWeight > 0
            ? remaining.reduce(0.0) { $0 + $1.chroma * $1.weight } / remainingWeight
            : 0.0

        let standsOutFromNeutralBody = topCluster.chroma >= 0.55
            && accentWeightFraction < 0.25
            && remainingChroma < 0.12
        let isUltraVividSpot = topCluster.chroma >= 0.65 && accentWeightFraction < 0.25

        guard standsOutFromNeutralBody || isUltraVividSpot else {
            return AccentExtractionResult(accentColor: nil, remainingSamples: samples)
        }

        return AccentExtractionResult(
            accentColor: sanitizedOpaque(topCluster.representative),
            remainingSamples: remaining
        )
    }

    private struct TintProfile {
        let isNeutral: Bool
        let hue: Double
        let lightSaturation: Double
        let darkSaturation: Double
    }

    private static func computeTintProfile(from samples: [ColorSample]) -> TintProfile {
        var totalWeight = 0.0
        var weightedChromaSum = 0.0
        var weightedSatSum = 0.0
        var cosSum = 0.0
        var sinSum = 0.0

        for sample in samples {
            totalWeight += sample.weight
            weightedChromaSum += sample.chroma * sample.weight
            weightedSatSum += sample.saturation * sample.weight

            let hueWeight = sample.weight * max(sample.chroma, 0.005)
            let angle = sample.hue * 2.0 * .pi
            cosSum += cos(angle) * hueWeight
            sinSum += sin(angle) * hueWeight
        }

        guard totalWeight > 0 else {
            return TintProfile(isNeutral: true, hue: 0.6, lightSaturation: 0, darkSaturation: 0)
        }

        let meanChroma = weightedChromaSum / totalWeight
        let meanSat = weightedSatSum / totalWeight
        let vectorMag = hypot(cosSum, sinSum) / totalWeight

        // Very low chroma and low hue coherence indicates pure neutral graphite/black/white.
        guard meanChroma >= 0.032, vectorMag >= 0.025 else {
            return TintProfile(isNeutral: true, hue: 0.6, lightSaturation: 0, darkSaturation: 0)
        }

        var hue = atan2(sinSum, cosSum) / (2.0 * .pi)
        if hue < 0 { hue += 1.0 }

        let lightSat = min(0.18, max(0.06, meanChroma * 0.72 + meanSat * 0.12))
        let darkSat = min(0.48, max(0.20, meanChroma * 1.45 + meanSat * 0.45))
        return TintProfile(isNeutral: false, hue: hue, lightSaturation: lightSat, darkSaturation: darkSat)
    }

    private static func synthesizeTintedLuminanceColor(
        hue: Double,
        saturation: Double,
        targetLuminance: Double
    ) -> CursorRGBA {
        let clampedTarget = min(0.96, max(0.08, targetLuminance))
        let pureHue = hsvToRGB(hue: hue, saturation: 1.0, value: 1.0)
        let pureHueLuminance = pureHue.luminance

        if clampedTarget >= 0.5 {
            // Ensure v = 1.0 reaches at least targetLuminance without clipping RGB channels.
            let maxSatAtTarget = (1.0 - clampedTarget) / max(1e-6, 1.0 - pureHueLuminance)
            let effectiveSat = min(saturation, maxSatAtTarget)
            let atFullValue = hsvToRGB(hue: hue, saturation: effectiveSat, value: 1.0)
            let value = min(1.0, clampedTarget / max(1e-6, atFullValue.luminance))
            return hsvToRGB(hue: hue, saturation: effectiveSat, value: value)
        }

        let atFullValue = hsvToRGB(hue: hue, saturation: saturation, value: 1.0)
        let value = min(1.0, max(0.05, clampedTarget / max(1e-6, atFullValue.luminance)))
        return hsvToRGB(hue: hue, saturation: saturation, value: value)
    }

    // MARK: - Vivid Theme Extraction

    private static func buildVividTheme(
        id: String,
        pack: CursorPack,
        samples: [ColorSample]
    ) -> CursorTrailTheme {
        let hasChromaticColors = samples.contains { $0.chroma >= 0.25 && $0.luminance >= 0.18 }
        let bodySamples: [ColorSample]
        if hasChromaticColors {
            let filtered = samples.filter { !($0.luminance < 0.20 && $0.chroma < 0.28) }
            bodySamples = filtered.isEmpty ? samples : filtered
        } else {
            bodySamples = samples
        }

        let clusters = clusterSamples(bodySamples, distanceThreshold: 0.14)
        let scored = clusters.sorted { lhs, rhs in
            clusterPriorityScore(lhs) > clusterPriorityScore(rhs)
        }

        var selected: [ColorCluster] = []
        for candidate in scored {
            if selected.allSatisfy({ rgbDistance($0.representative, candidate.representative) >= 0.22 }) {
                selected.append(candidate)
            }
            if selected.count == 4 { break }
        }
        if selected.count < 2 {
            for candidate in scored where !selected.contains(where: { rgbDistance($0.representative, candidate.representative) < 0.14 }) {
                selected.append(candidate)
                if selected.count == 4 { break }
            }
        }

        if selected.isEmpty, let first = scored.first {
            selected = [first]
        }

        var stopColors = selected.map { boostLowLuminance($0.representative) }

        if stopColors.count == 1 {
            let base = stopColors[0]
            let companion = base.luminance > 0.65
                ? adjustValue(base, multiplier: 0.72, saturationBoost: 0.12)
                : blend(base, CursorRGBA(red: 1, green: 1, blue: 1, alpha: 1), fraction: 0.32)
            stopColors = base.luminance > 0.65 ? [base, companion] : [companion, base]
        }

        let primaryParsed = CursorRGBA.parseHex(pack.palette.primary).map(sanitizedOpaque)
        let orderedStops = orderVividStops(stopColors, primaryHint: primaryParsed)

        let deepestCluster = selected.max { lhs, rhs in
            deepAtmosphereScore(lhs) < deepAtmosphereScore(rhs)
        }
        let deepestStop = deepestCluster.map { boostLowLuminance($0.representative) }
            ?? orderedStops.last
            ?? defaultNeon.atmosphere

        let primaryAnchor = primaryParsed ?? orderedStops[0]
        let atmosphere = blend(deepestStop, primaryAnchor, fraction: 0.22)
        let coreTint = blend(CursorRGBA(red: 0.99, green: 0.995, blue: 1.0, alpha: 1.0), orderedStops[0], fraction: 0.14)

        let anchorHSV = rgbToHSV(primaryAnchor)
        let anchorIsTinted = anchorHSV.chroma >= 0.05
        let fallbackLight = anchorIsTinted
            ? synthesizeTintedLuminanceColor(hue: anchorHSV.hue, saturation: min(0.16, anchorHSV.saturation * 0.3), targetLuminance: 0.91)
            : CursorRGBA(red: 0.95, green: 0.96, blue: 0.98, alpha: 1.0)
        let fallbackDark = anchorIsTinted
            ? synthesizeTintedLuminanceColor(hue: anchorHSV.hue, saturation: min(0.45, anchorHSV.saturation * 0.7), targetLuminance: 0.14)
            : CursorRGBA(red: 0.09, green: 0.10, blue: 0.14, alpha: 1.0)

        return CursorTrailTheme(
            id: id,
            mode: .vivid,
            stops: orderedStops,
            atmosphere: atmosphere,
            coreTint: coreTint,
            lightOnDark: fallbackLight,
            darkOnLight: fallbackDark,
            accentPop: nil
        )
    }

    private static func clusterSamples(
        _ samples: [ColorSample],
        distanceThreshold: Double
    ) -> [ColorCluster] {
        var clusters: [ColorCluster] = []
        let sortedByWeight = samples.sorted { $0.weight * (0.2 + $0.chroma) > $1.weight * (0.2 + $1.chroma) }

        for sample in sortedByWeight {
            if let matchIndex = clusters.firstIndex(where: {
                rgbDistance($0.representative, sample.color) < distanceThreshold
            }) {
                var cluster = clusters[matchIndex]
                let newWeight = cluster.totalWeight + sample.weight
                cluster.weightedR += sample.color.red * sample.weight
                cluster.weightedG += sample.color.green * sample.weight
                cluster.weightedB += sample.color.blue * sample.weight
                cluster.totalWeight = newWeight

                let averaged = CursorRGBA(
                    red: cluster.weightedR / newWeight,
                    green: cluster.weightedG / newWeight,
                    blue: cluster.weightedB / newWeight,
                    alpha: 1.0
                )
                let hsv = rgbToHSV(averaged)
                cluster.representative = averaged
                cluster.chroma = hsv.chroma
                cluster.hue = hsv.hue
                cluster.luminance = averaged.luminance
                cluster.peakChromaScore = max(cluster.peakChromaScore, sample.weight * (0.2 + 1.8 * sample.chroma))
                clusters[matchIndex] = cluster
            } else {
                clusters.append(
                    ColorCluster(
                        representative: sample.color,
                        chroma: sample.chroma,
                        hue: sample.hue,
                        luminance: sample.luminance,
                        totalWeight: sample.weight,
                        weightedR: sample.color.red * sample.weight,
                        weightedG: sample.color.green * sample.weight,
                        weightedB: sample.color.blue * sample.weight,
                        peakChromaScore: sample.weight * (0.2 + 1.8 * sample.chroma)
                    )
                )
            }
        }

        return clusters
    }

    private static func clusterPriorityScore(_ cluster: ColorCluster) -> Double {
        cluster.totalWeight * (0.16 + 2.0 * cluster.chroma)
    }

    private static func orderVividStops(_ stops: [CursorRGBA], primaryHint: CursorRGBA?) -> [CursorRGBA] {
        guard stops.count > 2 else {
            return stops.sorted {
                headOrderScore($0, primaryHint: primaryHint) > headOrderScore($1, primaryHint: primaryHint)
            }
        }

        var remaining = stops
        let headIndex = remaining.indices.max { lhs, rhs in
            headOrderScore(remaining[lhs], primaryHint: primaryHint) < headOrderScore(remaining[rhs], primaryHint: primaryHint)
        } ?? 0
        var ordered = [remaining.remove(at: headIndex)]

        while !remaining.isEmpty {
            let current = ordered[ordered.count - 1]
            let nextIndex = remaining.indices.min { lhs, rhs in
                let dL = rgbDistance(current, remaining[lhs])
                let dR = rgbDistance(current, remaining[rhs])
                if abs(dL - dR) > 0.02 { return dL < dR }
                return remaining[lhs].luminance > remaining[rhs].luminance
            } ?? 0
            ordered.append(remaining.remove(at: nextIndex))
        }

        return ordered
    }

    private static func headOrderScore(_ color: CursorRGBA, primaryHint: CursorRGBA?) -> Double {
        let primaryBonus: Double
        if let primaryHint {
            let dist = rgbDistance(color, primaryHint)
            primaryBonus = dist < 0.25 ? 0.08 : 0.0
        } else {
            primaryBonus = 0.0
        }
        return color.luminance + primaryBonus
    }

    private static func deepAtmosphereScore(_ cluster: ColorCluster) -> Double {
        let weightFactor = log(1.0 + max(0.0, cluster.totalWeight))
        let depthFactor = max(0.15, 1.15 - cluster.luminance)
        return weightFactor * (0.25 + cluster.chroma) * depthFactor
    }

    private static func boostLowLuminance(_ color: CursorRGBA) -> CursorRGBA {
        guard color.luminance < 0.26 else { return sanitizedOpaque(color) }
        var hsv = rgbToHSV(color)
        hsv.value = max(hsv.value, 0.42)
        return hsvToRGB(hue: hsv.hue, saturation: hsv.saturation, value: hsv.value)
    }

    private static func adjustValue(_ color: CursorRGBA, multiplier: Double, saturationBoost: Double) -> CursorRGBA {
        let hsv = rgbToHSV(color)
        return hsvToRGB(
            hue: hsv.hue,
            saturation: min(1.0, hsv.saturation + saturationBoost),
            value: min(1.0, max(0.12, hsv.value * multiplier))
        )
    }

    // MARK: - Color Space Math

    private static func sanitizedOpaque(_ color: CursorRGBA) -> CursorRGBA {
        CursorRGBA(
            red: color.red.isFinite ? min(1.0, max(0.0, color.red)) : 0.0,
            green: color.green.isFinite ? min(1.0, max(0.0, color.green)) : 0.0,
            blue: color.blue.isFinite ? min(1.0, max(0.0, color.blue)) : 0.0,
            alpha: 1.0
        )
    }

    private static func blend(_ lhs: CursorRGBA, _ rhs: CursorRGBA, fraction: Double) -> CursorRGBA {
        let t = fraction.isFinite ? min(1.0, max(0.0, fraction)) : 0.0
        return CursorRGBA(
            red: lhs.red + (rhs.red - lhs.red) * t,
            green: lhs.green + (rhs.green - lhs.green) * t,
            blue: lhs.blue + (rhs.blue - lhs.blue) * t,
            alpha: lhs.alpha + (rhs.alpha - lhs.alpha) * t
        )
    }

    private static func rgbDistance(_ lhs: CursorRGBA, _ rhs: CursorRGBA) -> Double {
        let dr = lhs.red - rhs.red
        let dg = lhs.green - rhs.green
        let db = lhs.blue - rhs.blue
        return sqrt(dr * dr + dg * dg + db * db)
    }

    private static func rgbToHSV(_ color: CursorRGBA) -> (hue: Double, saturation: Double, value: Double, chroma: Double) {
        let r = min(1.0, max(0.0, color.red))
        let g = min(1.0, max(0.0, color.green))
        let b = min(1.0, max(0.0, color.blue))

        let maxC = max(r, max(g, b))
        let minC = min(r, min(g, b))
        let chroma = maxC - minC
        let saturation = maxC > 1e-6 ? chroma / maxC : 0.0

        var hue = 0.0
        if chroma > 1e-6 {
            if maxC == r {
                hue = ((g - b) / chroma).truncatingRemainder(dividingBy: 6.0)
                if hue < 0 { hue += 6.0 }
            } else if maxC == g {
                hue = (b - r) / chroma + 2.0
            } else {
                hue = (r - g) / chroma + 4.0
            }
            hue /= 6.0
        }

        return (hue: hue, saturation: saturation, value: maxC, chroma: chroma)
    }

    private static func hsvToRGB(hue: Double, saturation: Double, value: Double) -> CursorRGBA {
        let h = ((hue.truncatingRemainder(dividingBy: 1.0)) + 1.0).truncatingRemainder(dividingBy: 1.0)
        let s = min(1.0, max(0.0, saturation))
        let v = min(1.0, max(0.0, value))

        let sector = h * 6.0
        let i = Int(floor(sector)) % 6
        let f = sector - floor(sector)
        let p = v * (1.0 - s)
        let q = v * (1.0 - f * s)
        let t = v * (1.0 - (1.0 - f) * s)

        switch i {
        case 0: return CursorRGBA(red: v, green: t, blue: p, alpha: 1.0)
        case 1: return CursorRGBA(red: q, green: v, blue: p, alpha: 1.0)
        case 2: return CursorRGBA(red: p, green: v, blue: t, alpha: 1.0)
        case 3: return CursorRGBA(red: p, green: q, blue: v, alpha: 1.0)
        case 4: return CursorRGBA(red: t, green: p, blue: v, alpha: 1.0)
        default: return CursorRGBA(red: v, green: p, blue: q, alpha: 1.0)
        }
    }
}

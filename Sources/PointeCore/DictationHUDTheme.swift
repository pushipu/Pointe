import CoreGraphics
import Foundation

/// Selectable visual instrument style for Pointe's cursor-following dictation HUD.
public enum DictationHUDStyle: String, CaseIterable, Identifiable, Codable, Sendable {
    /// Matte fine-grain ABS / anodized graphite pocket dictaphone (TP-7 × Braun) with spinning reel,
    /// ballistic 10-segment VU meter, recessed OLED display, and silkscreened chin markings.
    case pocketRecorder
    /// Warm archival cotton paper / charcoal letterpress slip (iA Writer × Moleskine) with
    /// upright-vs-italic serif word solidification and dual-line ink seismograph.
    case inkAndSlip
    /// Frameless smoked optical glass viewfinder (Leica × Cinema subtitles) with corner L-brackets,
    /// subtle depth-of-field fade, and a live vibrating acoustic string.
    case studioAperture

    public var id: String { rawValue }
}

/// Material-preserving color palette for all three dictation HUD styles, harmonized to the
/// active cursor pack without turning physical materials (ABS, paper, smoked optics) into neon.
public struct DictationHUDPalette: Equatable, Sendable {
    /// Primary calibrated cursor accent (used for LEDs, VU meter, acoustic string head, active caret).
    public let signalAccent: CursorRGBA
    /// Secondary complementary stop from the active cursor pack (used for gradients and dual-line ink).
    public let secondaryAccent: CursorRGBA
    /// Grounded print-calibrated pigment for Ink & Slip editorial rules and wet ink.
    public let editorialInk: CursorRGBA

    // MARK: Pocket Recorder (ABS / Anodized Graphite + Recessed OLED)
    public let recorderChassis: CursorRGBA
    public let recorderChassisEdgeLight: CursorRGBA
    public let recorderSeam: CursorRGBA
    public let recorderOLED: CursorRGBA
    public let recorderWheelBase: CursorRGBA
    public let recorderWheelHighlight: CursorRGBA
    public let recorderLED: CursorRGBA
    public let recorderVULow: CursorRGBA
    public let recorderVUMid: CursorRGBA
    public let recorderVUPeak: CursorRGBA
    public let recorderSilkscreen: CursorRGBA
    public let recorderTextPrimary: CursorRGBA
    public let recorderTextOpen: CursorRGBA

    // MARK: Ink & Slip (Archival Cotton Paper / Charcoal Letterpress)
    public let paperBase: CursorRGBA
    public let paperEdgeShadow: CursorRGBA
    public let paperInkPrimary: CursorRGBA
    public let paperInkOpen: CursorRGBA
    public let paperInkSecondary: CursorRGBA
    public let paperMarginRule: CursorRGBA
    public let paperWavePrimary: CursorRGBA
    public let paperWaveSecondary: CursorRGBA

    // MARK: Studio Aperture (Leica Smoked Optical Glass + Acoustic String)
    public let apertureLensTint: CursorRGBA
    public let apertureBracket: CursorRGBA
    public let apertureTally: CursorRGBA
    public let apertureTextPrimary: CursorRGBA
    public let apertureTextOpen: CursorRGBA
    public let apertureTelemetry: CursorRGBA
    public let apertureStringPrimary: CursorRGBA
    public let apertureStringSecondary: CursorRGBA

    /// Builds a material-preserving HUD palette harmonized to `pack` and `trailTheme`.
    public static func make(
        pack: CursorPack?,
        trailTheme: CursorTrailTheme,
        isDark: Bool
    ) -> DictationHUDPalette {
        let extracted = extractAnchors(pack: pack, trailTheme: trailTheme)
        let signal = extracted.primary
        let secondary = extracted.secondary
        let ambient = extracted.ambient

        // 1. Pocket Recorder — physical matte ABS (#E9E6DE) / anodized graphite (#1D1D1B)
        // with only 5–7% cursor ambient temperature wash so material authenticity is preserved.
        let baseLightABS = CursorRGBA(red: 0.914, green: 0.902, blue: 0.871, alpha: 1.0) // #E9E6DE
        let baseDarkAnodized = CursorRGBA(red: 0.114, green: 0.114, blue: 0.106, alpha: 1.0) // #1D1D1B
        let chassis = isDark
            ? blend(baseDarkAnodized, tintWithLuminance(ambient, targetValue: 0.22, maxSat: 0.30), fraction: 0.08)
            : blend(baseLightABS, tintWithLuminance(ambient, targetValue: 0.90, maxSat: 0.26), fraction: 0.06)

        let chassisEdge = isDark
            ? CursorRGBA(red: 1.0, green: 0.99, blue: 0.97, alpha: 0.11)
            : CursorRGBA(red: 1.0, green: 1.0, blue: 0.99, alpha: 0.85)
        let seam = isDark
            ? CursorRGBA(red: 0.04, green: 0.04, blue: 0.04, alpha: 0.85)
            : CursorRGBA(red: 0.68, green: 0.665, blue: 0.635, alpha: 0.65)
        let oled = blend(
            CursorRGBA(red: 0.075, green: 0.075, blue: 0.068, alpha: 1.0),
            tintWithLuminance(ambient, targetValue: 0.12, maxSat: 0.25),
            fraction: 0.05
        )
        let wheelBase = isDark
            ? blend(CursorRGBA(red: 0.20, green: 0.20, blue: 0.195, alpha: 1.0), ambient, fraction: 0.06)
            : blend(CursorRGBA(red: 0.27, green: 0.265, blue: 0.255, alpha: 1.0), ambient, fraction: 0.07)
        let wheelHighlight = isDark
            ? blend(CursorRGBA(red: 0.62, green: 0.61, blue: 0.59, alpha: 1.0), signal, fraction: 0.10)
            : blend(CursorRGBA(red: 0.72, green: 0.71, blue: 0.68, alpha: 1.0), signal, fraction: 0.10)

        let led = calibrateLuminousAccent(signal, minLum: 0.36, maxLum: 0.72, minSat: 0.62)
        let vuLow = calibrateLuminousAccent(secondary, minLum: 0.34, maxLum: 0.68, minSat: 0.52)
        let vuMid = calibrateLuminousAccent(signal, minLum: 0.42, maxLum: 0.76, minSat: 0.64)
        let vuPeak = blend(CursorRGBA(red: 1.0, green: 0.29, blue: 0.14, alpha: 1.0), signal, fraction: 0.16)
        let silkscreen = isDark
            ? CursorRGBA(red: 0.62, green: 0.61, blue: 0.58, alpha: 0.90)
            : CursorRGBA(red: 0.34, green: 0.33, blue: 0.305, alpha: 0.92)
        let recorderTextPrimary = CursorRGBA(red: 0.955, green: 0.945, blue: 0.915, alpha: 0.97)
        let recorderTextOpen = blend(
            CursorRGBA(red: 0.62, green: 0.60, blue: 0.56, alpha: 0.94),
            led,
            fraction: 0.14
        )

        // 2. Ink & Slip — warm cotton rag paper (#F6F1E6) / deep warm inkstone (#191815)
        // with print-calibrated fountain-pen pigment derived from the cursor pack.
        let rawPaperLight = CursorRGBA(red: 0.965, green: 0.945, blue: 0.902, alpha: 1.0) // #F6F1E6
        let rawPaperDark = CursorRGBA(red: 0.098, green: 0.094, blue: 0.084, alpha: 1.0) // #191815
        let paperBase = isDark
            ? blend(rawPaperDark, tintWithLuminance(ambient, targetValue: 0.18, maxSat: 0.24), fraction: 0.055)
            : blend(rawPaperLight, tintWithLuminance(ambient, targetValue: 0.95, maxSat: 0.22), fraction: 0.045)
        let paperEdge = isDark
            ? CursorRGBA(red: 1.0, green: 0.98, blue: 0.94, alpha: 0.09)
            : CursorRGBA(red: 0.42, green: 0.38, blue: 0.32, alpha: 0.16)

        let editorialInk = isDark
            ? calibrateLuminousAccent(signal, minLum: 0.46, maxLum: 0.74, minSat: 0.50)
            : calibratePrintPigment(signal, targetLuminance: 0.31, minSat: 0.56, maxSat: 0.84)
        let paperInkPrimary = isDark
            ? CursorRGBA(red: 0.949, green: 0.925, blue: 0.882, alpha: 0.96) // #F2ECE1
            : CursorRGBA(red: 0.106, green: 0.098, blue: 0.086, alpha: 0.95) // #1B1916
        let paperInkOpen = isDark
            ? blend(CursorRGBA(red: 0.68, green: 0.645, blue: 0.59, alpha: 0.92), editorialInk, fraction: 0.18)
            : blend(CursorRGBA(red: 0.43, green: 0.395, blue: 0.345, alpha: 0.92), editorialInk, fraction: 0.18)
        let paperInkSecondary = isDark
            ? CursorRGBA(red: 0.66, green: 0.635, blue: 0.595, alpha: 0.90)
            : CursorRGBA(red: 0.45, green: 0.42, blue: 0.375, alpha: 0.90)
        let paperWavePrimary = isDark
            ? CursorRGBA(red: 0.84, green: 0.80, blue: 0.74, alpha: 0.76)
            : CursorRGBA(red: 0.18, green: 0.165, blue: 0.145, alpha: 0.76)
        let paperWaveSecondary = editorialInk

        // 3. Studio Aperture — neutral smoked optical glass (#121211) with subtle lens multi-coating
        // corner brackets and dual-stop vibrating acoustic string.
        let lensBase = isDark
            ? CursorRGBA(red: 0.068, green: 0.068, blue: 0.065, alpha: 0.84)
            : CursorRGBA(red: 0.095, green: 0.095, blue: 0.092, alpha: 0.82)
        let lensTint = blend(
            lensBase,
            CursorRGBA(red: ambient.red * 0.25, green: ambient.green * 0.25, blue: ambient.blue * 0.25, alpha: lensBase.alpha),
            fraction: 0.07
        )
        let bracket = blend(
            CursorRGBA(red: 0.96, green: 0.955, blue: 0.935, alpha: 0.36),
            CursorRGBA(red: signal.red, green: signal.green, blue: signal.blue, alpha: 0.48),
            fraction: 0.24
        )
        let tally = blend(
            CursorRGBA(red: 1.0, green: 0.26, blue: 0.20, alpha: 1.0),
            led,
            fraction: 0.35
        )
        let apertureTextPrimary = CursorRGBA(red: 0.969, green: 0.965, blue: 0.949, alpha: 0.97) // #F7F6F2
        let apertureTextOpen = CursorRGBA(red: 0.69, green: 0.68, blue: 0.65, alpha: 0.92)
        let apertureTelemetry = CursorRGBA(red: 0.72, green: 0.71, blue: 0.68, alpha: 0.82)
        let stringPrimary = calibrateLuminousAccent(signal, minLum: 0.42, maxLum: 0.78, minSat: 0.60)
        let stringSecondary = calibrateLuminousAccent(secondary, minLum: 0.38, maxLum: 0.74, minSat: 0.56)

        return DictationHUDPalette(
            signalAccent: led,
            secondaryAccent: stringSecondary,
            editorialInk: editorialInk,
            recorderChassis: chassis,
            recorderChassisEdgeLight: chassisEdge,
            recorderSeam: seam,
            recorderOLED: oled,
            recorderWheelBase: wheelBase,
            recorderWheelHighlight: wheelHighlight,
            recorderLED: led,
            recorderVULow: vuLow,
            recorderVUMid: vuMid,
            recorderVUPeak: vuPeak,
            recorderSilkscreen: silkscreen,
            recorderTextPrimary: recorderTextPrimary,
            recorderTextOpen: recorderTextOpen,
            paperBase: paperBase,
            paperEdgeShadow: paperEdge,
            paperInkPrimary: paperInkPrimary,
            paperInkOpen: paperInkOpen,
            paperInkSecondary: paperInkSecondary,
            paperMarginRule: editorialInk,
            paperWavePrimary: paperWavePrimary,
            paperWaveSecondary: paperWaveSecondary,
            apertureLensTint: lensTint,
            apertureBracket: bracket,
            apertureTally: tally,
            apertureTextPrimary: apertureTextPrimary,
            apertureTextOpen: apertureTextOpen,
            apertureTelemetry: apertureTelemetry,
            apertureStringPrimary: stringPrimary,
            apertureStringSecondary: stringSecondary
        )
    }

    // MARK: - Cursor Palette Extraction & Color Calibration

    private struct Anchors {
        let primary: CursorRGBA
        let secondary: CursorRGBA
        let ambient: CursorRGBA
    }

    private static let defaultVermilion = CursorRGBA(red: 1.0, green: 0.302, blue: 0.102, alpha: 1.0) // #FF4D1A
    private static let defaultAmber = CursorRGBA(red: 0.96, green: 0.62, blue: 0.16, alpha: 1.0)

    private static func extractAnchors(pack: CursorPack?, trailTheme: CursorTrailTheme) -> Anchors {
        // Monochrome/adaptive packs (like Swiss Mono) use their pop accent if present,
        // or Braun vermilion-orange so hardware/editorial accents stay purposeful and crisp.
        if trailTheme.mode == .adaptiveContrast {
            let pop = trailTheme.accentPop ?? defaultVermilion
            let sec = blend(pop, defaultAmber, fraction: 0.38)
            return Anchors(primary: pop, secondary: sec, ambient: pop)
        }

        // Gather candidates from trail stops + pack palette, picking the most distinctive chromatic hero.
        var candidates: [CursorRGBA] = trailTheme.stops
        if let pack {
            for hex in [pack.palette.primary, pack.palette.accent, pack.palette.secondary] {
                if let parsed = CursorRGBA.parseHex(hex) {
                    candidates.append(CursorRGBA(red: parsed.red, green: parsed.green, blue: parsed.blue, alpha: 1.0))
                }
            }
        }

        let scored = candidates.map { color -> (CursorRGBA, Double) in
            let hsv = rgbToHSV(color)
            let midLumBonus = 1.0 - min(1.0, abs(color.luminance - 0.50) * 1.4)
            let score = hsv.saturation * 0.72 + hsv.chroma * 0.20 + midLumBonus * 0.18
            return (color, score)
        }

        let primary = scored.max(by: { $0.1 < $1.1 })?.0 ?? defaultVermilion

        // Pick a second distinct stop that harmonizes with primary (prefers meaningful hue/value spread).
        let secondary: CursorRGBA = scored
            .filter { rgbDistance($0.0, primary) > 0.16 }
            .max { lhs, rhs in
                let dL = min(0.55, rgbDistance(lhs.0, primary))
                let dR = min(0.55, rgbDistance(rhs.0, primary))
                return (lhs.1 * 0.65 + dL * 0.7) < (rhs.1 * 0.65 + dR * 0.7)
            }?.0 ?? shiftHue(primary, delta: 0.08)

        let ambient = blend(primary, secondary, fraction: 0.28)
        return Anchors(primary: primary, secondary: secondary, ambient: ambient)
    }

    private static func calibrateLuminousAccent(
        _ color: CursorRGBA,
        minLum: Double,
        maxLum: Double,
        minSat: Double
    ) -> CursorRGBA {
        let hsv = rgbToHSV(color)
        var sat = max(minSat, min(0.92, hsv.saturation))
        var value = max(0.58, hsv.value)
        var candidate = hsvToRGB(hue: hsv.hue, saturation: sat, value: value)
        for _ in 0..<12 {
            let lum = candidate.luminance
            if lum < minLum {
                if value < 0.99 {
                    value = min(1.0, value + (minLum - lum) * 0.95)
                } else {
                    sat = max(0.32, sat - (minLum - lum) * 0.90)
                }
                candidate = hsvToRGB(hue: hsv.hue, saturation: sat, value: value)
            } else if lum > maxLum {
                value = max(0.35, value - (lum - maxLum) * 0.75)
                candidate = hsvToRGB(hue: hsv.hue, saturation: sat, value: value)
            } else {
                break
            }
        }
        return candidate
    }

    private static func calibratePrintPigment(
        _ color: CursorRGBA,
        targetLuminance: Double,
        minSat: Double,
        maxSat: Double
    ) -> CursorRGBA {
        let hsv = rgbToHSV(color)
        let sat = min(maxSat, max(minSat, hsv.saturation * 0.92))
        var val = min(0.76, max(0.28, hsv.value))
        var candidate = hsvToRGB(hue: hsv.hue, saturation: sat, value: val)
        for _ in 0..<8 {
            let lum = candidate.luminance
            if abs(lum - targetLuminance) < 0.025 { break }
            val = min(0.84, max(0.24, val + (targetLuminance - lum) * 0.9))
            candidate = hsvToRGB(hue: hsv.hue, saturation: sat, value: val)
        }
        return candidate
    }

    private static func tintWithLuminance(_ color: CursorRGBA, targetValue: Double, maxSat: Double) -> CursorRGBA {
        let hsv = rgbToHSV(color)
        return hsvToRGB(hue: hsv.hue, saturation: min(maxSat, hsv.saturation), value: targetValue)
    }

    private static func shiftHue(_ color: CursorRGBA, delta: Double) -> CursorRGBA {
        let hsv = rgbToHSV(color)
        return hsvToRGB(hue: hsv.hue + delta, saturation: hsv.saturation, value: hsv.value)
    }

    private static func blend(_ lhs: CursorRGBA, _ rhs: CursorRGBA, fraction: Double) -> CursorRGBA {
        let t = min(1.0, max(0.0, fraction))
        return CursorRGBA(
            red: lhs.red + (rhs.red - lhs.red) * t,
            green: lhs.green + (rhs.green - lhs.green) * t,
            blue: lhs.blue + (rhs.blue - lhs.blue) * t,
            alpha: lhs.alpha + (rhs.alpha - lhs.alpha) * t
        )
    }

    private static func rgbDistance(_ a: CursorRGBA, _ b: CursorRGBA) -> Double {
        sqrt(pow(a.red - b.red, 2) + pow(a.green - b.green, 2) + pow(a.blue - b.blue, 2))
    }

    private static func rgbToHSV(_ color: CursorRGBA) -> (hue: Double, saturation: Double, value: Double, chroma: Double) {
        let r = min(1.0, max(0.0, color.red))
        let g = min(1.0, max(0.0, color.green))
        let b = min(1.0, max(0.0, color.blue))
        let maxC = max(r, max(g, b))
        let minC = min(r, min(g, b))
        let chroma = maxC - minC
        let sat = maxC > 1e-6 ? chroma / maxC : 0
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
        return (hue, sat, maxC, chroma)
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

/// Real-time physical audio dynamics shared by all three Metal HUD instruments:
/// - Ballistic VU meter with lingering peak hold (Pocket Recorder)
/// - Inertial spinning tape wheel angular momentum (Pocket Recorder)
/// - Rolling 48-sample voice amplitude history (Ink & Slip seismograph + Studio Aperture string)
/// - String pluck excitation when voice peaks or words arrive (Studio Aperture)
public struct DictationAudioDynamics: Equatable, Sendable {
    public static let historyCount = 48

    public private(set) var smoothedLevel: Float = 0
    public private(set) var vuLevel: Float = 0
    public private(set) var vuPeakHold: Float = 0
    public private(set) var wheelAngle: Double = 0
    public private(set) var wheelVelocity: Double = 0
    public private(set) var stringExcitation: Float = 0
    public private(set) var stringPluckX: Float = 0.56
    public private(set) var phase: Double = 0
    public private(set) var elapsedSeconds: Double = 0
    public private(set) var history: [Float]

    private var peakHoldTimer: Double = 0
    private var historySampleAccumulator: Double = 0
    private var rawInputLevel: Float = 0

    public init() {
        history = [Float](repeating: 0, count: Self.historyCount)
    }

    public mutating func reset() {
        smoothedLevel = 0
        vuLevel = 0
        vuPeakHold = 0
        wheelVelocity = 0
        stringExcitation = 0
        stringPluckX = 0.52
        elapsedSeconds = 0
        peakHoldTimer = 0
        historySampleAccumulator = 0
        rawInputLevel = 0
        history = [Float](repeating: 0, count: Self.historyCount)
    }

    public mutating func pushAudioLevel(_ level: Float) {
        let clamped = level.isFinite ? min(1.0, max(0.0, level)) : 0
        rawInputLevel = max(clamped, rawInputLevel * 0.55)
    }

    public mutating func triggerWordImpulse(progressHint: Float = 0.62) {
        let x = progressHint.isFinite ? min(0.88, max(0.18, progressHint)) : 0.62
        stringPluckX = stringPluckX * 0.4 + x * 0.6
        stringExcitation = min(1.0, max(stringExcitation, 0.52) + 0.28)
        wheelVelocity = min(4.2, wheelVelocity + 0.75)
    }

    /// Advances all physical integrators by `dt` seconds.
    public mutating func advance(dt rawDT: Double, isListening: Bool, isFinishing: Bool, reducedMotion: Bool) {
        let dt = min(0.05, max(0.002, rawDT.isFinite ? rawDT : 1.0 / 60.0))
        phase += dt
        if isListening {
            elapsedSeconds += dt
        }

        let targetLevel: Float = isListening ? rawInputLevel : 0
        rawInputLevel *= Float(exp(-7.5 * dt))

        // Fast attack / smooth release envelope
        let envRate = targetLevel > smoothedLevel ? 22.0 : 8.5
        smoothedLevel += (targetLevel - smoothedLevel) * Float(1.0 - exp(-envRate * dt))

        // Ballistic VU meter (fast rise, natural gravity fall, 0.45s peak hold)
        let vuRate = targetLevel > vuLevel ? 28.0 : 5.2
        vuLevel += (targetLevel - vuLevel) * Float(1.0 - exp(-vuRate * dt))
        if vuLevel >= vuPeakHold {
            vuPeakHold = vuLevel
            peakHoldTimer = 0.42
        } else if peakHoldTimer > 0 {
            peakHoldTimer = max(0, peakHoldTimer - dt)
        } else {
            vuPeakHold = max(vuLevel, vuPeakHold - Float(dt * 0.85))
        }

        // TP-7 spinning tape wheel inertia
        if reducedMotion {
            wheelVelocity = 0
        } else {
            let targetVel: Double
            if isListening {
                targetVel = 0.78 + Double(smoothedLevel) * 2.45
            } else if isFinishing {
                targetVel = 0.22
            } else {
                targetVel = 0.0
            }
            let inertiaRate = targetVel > wheelVelocity ? 5.5 : 3.2
            wheelVelocity += (targetVel - wheelVelocity) * (1.0 - exp(-inertiaRate * dt))
            wheelAngle = (wheelAngle + wheelVelocity * dt).truncatingRemainder(dividingBy: .pi * 2.0)
        }

        // Studio Aperture acoustic string excitation
        if targetLevel > 0.14 && isListening {
            let energyBoost = min(1.0, targetLevel * 0.95)
            stringExcitation = max(stringExcitation, energyBoost)
        }
        stringExcitation *= Float(exp(-3.4 * dt))

        // Rolling 48-sample strip-chart history (~28 Hz scroll = ~1.7s visible voice trace)
        historySampleAccumulator += dt
        let samplePeriod = 1.0 / 28.0
        while historySampleAccumulator >= samplePeriod {
            historySampleAccumulator -= samplePeriod
            history.removeFirst()
            history.append(isListening ? smoothedLevel : 0)
        }
    }

    /// Seeds realistic mid-speech dynamics for headless audits and Studio previews.
    public static func samplePreviewState(seedPhase: Double = 1.65) -> DictationAudioDynamics {
        var d = DictationAudioDynamics()
        d.elapsedSeconds = 11.4
        d.phase = seedPhase
        d.wheelAngle = 0.85
        d.wheelVelocity = 1.9
        d.smoothedLevel = 0.68
        d.vuLevel = 0.74
        d.vuPeakHold = 0.88
        d.stringExcitation = 0.78
        d.stringPluckX = 0.62
        d.history = (0..<historyCount).map { idx in
            let t = Double(idx) / Double(historyCount - 1)
            let phrase = pow(sin(t * .pi), 0.75)
            let syllable = 0.45 + 0.55 * abs(sin(t * 15.5 + seedPhase) * cos(t * 6.2 - 0.4))
            return Float(min(0.95, max(0.05, phrase * syllable * 0.92)))
        }
        return d
    }

    public var formattedElapsed: String {
        let total = max(0, Int(elapsedSeconds.rounded(.down)))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}

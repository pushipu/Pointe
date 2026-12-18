import AppKit
import CoreGraphics
import PointeCore

/// Shared cinema-grade volumetric light rendering primitives for cursor trails,
/// Shake-to-Locate waves, gesture easter eggs, and window drag wakes.
/// Replaces hard-edged concentric tubes with smooth inverse-square radial blooms,
/// tapered organic silk ribbons, anamorphic optical flares, and additive light cores.
enum MBVolumetricLight {
    static let sapphire = NSColor(srgbRed: 0.16, green: 0.42, blue: 1.0, alpha: 1)
    static let cyan = NSColor(srgbRed: 0.20, green: 0.88, blue: 1.0, alpha: 1)
    static let iris = NSColor(srgbRed: 0.62, green: 0.38, blue: 1.0, alpha: 1)
    static let magenta = NSColor(srgbRed: 0.96, green: 0.42, blue: 0.88, alpha: 1)
    static let coreWhite = NSColor(srgbRed: 0.98, green: 0.995, blue: 1.0, alpha: 1)

    private static let maskWhite = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    /// Continuous volumetric light spectrum evaluated across `theme`'s extracted stops.
    static func spectralColor(_ fraction: CGFloat, theme: CursorTrailTheme = .defaultNeon) -> NSColor {
        theme.spectralNSColor(fraction)
    }

    /// Deep atmospheric tint paired with any spectral color so light keeps volumetric depth
    /// on both dark and bright white wallpapers.
    static func atmosphereTint(for color: NSColor,
                               theme: CursorTrailTheme = .defaultNeon,
                               alphaMaskOnly: Bool = false) -> NSColor {
        if alphaMaskOnly { return maskWhite }
        let atmo = theme.nsColor(theme.atmosphere)
        return color.blended(withFraction: 0.48, of: atmo) ?? atmo
    }

    private static func maskedColor(_ color: NSColor, alphaMaskOnly: Bool) -> NSColor {
        alphaMaskOnly ? maskWhite : color
    }

    private static func coreColor(for theme: CursorTrailTheme, alphaMaskOnly: Bool) -> NSColor {
        alphaMaskOnly ? maskWhite : theme.nsColor(theme.coreTint)
    }

    /// True 5-stop inverse-square volumetric light bloom with zero hard circular edge.
    static func drawVolumetricBloom(at center: CGPoint,
                                    radius: CGFloat,
                                    color: NSColor,
                                    alpha: CGFloat,
                                    coreBoost: CGFloat = 0.75,
                                    theme: CursorTrailTheme = .defaultNeon,
                                    alphaMaskOnly: Bool = false,
                                    in context: CGContext) {
        guard radius > 0.5, alpha > 0.003 else { return }
        let clamped = max(0, min(1, alpha))
        let base = maskedColor(color, alphaMaskOnly: alphaMaskOnly)
        let core = coreColor(for: theme, alphaMaskOnly: alphaMaskOnly)
        let atmo = atmosphereTint(for: base, theme: theme, alphaMaskOnly: alphaMaskOnly)
        let hotCore = alphaMaskOnly
            ? maskWhite
            : (base.blended(withFraction: max(0, min(1, coreBoost)), of: core) ?? core)
        guard let gradient = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                hotCore.withAlphaComponent(clamped).cgColor,
                base.withAlphaComponent(clamped * 0.62).cgColor,
                base.withAlphaComponent(clamped * 0.24).cgColor,
                atmo.withAlphaComponent(clamped * 0.065).cgColor,
                atmo.withAlphaComponent(0).cgColor,
            ] as CFArray,
            locations: [0.0, 0.14, 0.36, 0.68, 1.0]
        ) else { return }

        context.drawRadialGradient(
            gradient,
            startCenter: center, startRadius: 0,
            endCenter: center, endRadius: radius,
            options: []
        )
    }

    /// Cinema anamorphic optical flare: atmospheric bloom + chromatically shifted horizontal
    /// tapered light beam + subtle cross-diffraction glint + incandescent white-hot pinpoint core.
    static func drawAnamorphicFlare(at center: CGPoint,
                                    radius: CGFloat,
                                    angle: CGFloat,
                                    color: NSColor,
                                    alpha: CGFloat,
                                    theme: CursorTrailTheme = .defaultNeon,
                                    alphaMaskOnly: Bool = false,
                                    in context: CGContext) {
        guard radius > 2, alpha > 0.004 else { return }
        let clamped = max(0, min(1, alpha))
        let base = maskedColor(color, alphaMaskOnly: alphaMaskOnly)
        let core = coreColor(for: theme, alphaMaskOnly: alphaMaskOnly)

        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: center.x, y: center.y)
        context.rotate(by: angle)

        // 1) Wide soft spherical atmosphere
        drawVolumetricBloom(at: .zero, radius: radius * 0.96, color: base,
                            alpha: clamped * 0.56, coreBoost: 0.45,
                            theme: theme, alphaMaskOnly: alphaMaskOnly, in: context)

        // 2) Additive optical streaks so intersections naturally over-expose white-hot
        let extent = radius * 2.5
        let layerBounds = CGRect(x: -extent, y: -extent, width: extent * 2, height: extent * 2)
        context.beginTransparencyLayer(in: layerBounds, auxiliaryInfo: nil)
        context.setBlendMode(.plusLighter)

        let headAccent = spectralColor(0.08, theme: theme)
        let midAccent = spectralColor(0.58, theme: theme)
        let tailAccent = spectralColor(0.92, theme: theme)
        let leftTint = alphaMaskOnly ? maskWhite : (base.blended(withFraction: 0.45, of: headAccent) ?? headAccent)
        let rightTint = alphaMaskOnly ? maskWhite : (base.blended(withFraction: 0.45, of: tailAccent) ?? midAccent)
        drawOpticalBeam(halfLength: radius * 2.15, halfThickness: max(2.2, radius * 0.19),
                        leftColor: leftTint, centerColor: core, rightColor: rightTint,
                        alpha: clamped * 0.85, theme: theme, alphaMaskOnly: alphaMaskOnly, in: context)
        // Razor incandescent filament right down the axis of the primary flare
        drawOpticalBeam(halfLength: radius * 1.45, halfThickness: max(1.0, radius * 0.065),
                        leftColor: base, centerColor: core, rightColor: base,
                        alpha: clamped * 0.96, theme: theme, alphaMaskOnly: alphaMaskOnly, in: context)

        // Secondary diagonal diffraction glint (offset angle so it reads optical, never a '+' stick)
        context.saveGState()
        context.rotate(by: .pi * 0.44)
        drawOpticalBeam(halfLength: radius * 1.05, halfThickness: max(1.4, radius * 0.11),
                        leftColor: base, centerColor: core, rightColor: base,
                        alpha: clamped * 0.55, theme: theme, alphaMaskOnly: alphaMaskOnly, in: context)
        context.restoreGState()

        context.saveGState()
        context.rotate(by: -.pi * 0.32)
        drawOpticalBeam(halfLength: radius * 0.72, halfThickness: max(1.1, radius * 0.085),
                        leftColor: alphaMaskOnly ? maskWhite : midAccent,
                        centerColor: core,
                        rightColor: alphaMaskOnly ? maskWhite : headAccent,
                        alpha: clamped * 0.36, theme: theme, alphaMaskOnly: alphaMaskOnly, in: context)
        context.restoreGState()

        // Incandescent pinpoint core
        drawVolumetricBloom(at: .zero, radius: max(4, radius * 0.30), color: base,
                            alpha: min(1, clamped * 1.05), coreBoost: 0.96,
                            theme: theme, alphaMaskOnly: alphaMaskOnly, in: context)

        context.endTransparencyLayer()
    }

    /// Thick, flat, modern converging light-wave band with a crisp inward leading edge
    /// and a wide melting trail dissolving behind the contracting wavefront.
    static func drawVolumetricRingWave(center: CGPoint,
                                       radius: CGFloat,
                                       bandWidth: CGFloat,
                                       wakeLength: CGFloat = 0,
                                       color: NSColor,
                                       alpha: CGFloat,
                                       theme: CursorTrailTheme = .defaultNeon,
                                       alphaMaskOnly: Bool = false,
                                       in context: CGContext) {
        let clampedWake = max(bandWidth * 1.4, wakeLength)
        let innerFeather = min(5.0, max(2.0, bandWidth * 0.28))
        let innerR = max(0, radius - innerFeather)
        let bandEndR = radius + bandWidth
        let outerR = bandEndR + clampedWake
        guard radius > 1, bandWidth > 1, outerR > 2, alpha > 0.004 else { return }
        let clamped = max(0, min(1, alpha))

        func loc(_ r: CGFloat) -> CGFloat {
            max(0, min(1, r / outerR))
        }

        let innerLoc = loc(innerR)
        let leadLoc = max(innerLoc + 0.004, loc(radius))
        let plateauLoc = max(leadLoc + 0.004, loc(radius + bandWidth * 0.58))
        let shoulderLoc = max(plateauLoc + 0.004, loc(bandEndR))
        let wakeMidLoc = max(shoulderLoc + 0.004, loc(bandEndR + clampedWake * 0.34))
        let wakeFarLoc = max(wakeMidLoc + 0.004, min(0.992, loc(bandEndR + clampedWake * 0.72)))

        let base = maskedColor(color, alphaMaskOnly: alphaMaskOnly)
        let core = coreColor(for: theme, alphaMaskOnly: alphaMaskOnly)
        let secondary = spectralColor(0.70, theme: theme)
        let leadColor = alphaMaskOnly ? maskWhite : (base.blended(withFraction: 0.26, of: core) ?? base)
        let wakeMidColor = alphaMaskOnly ? maskWhite : (base.blended(withFraction: 0.42, of: secondary) ?? secondary)
        let atmo = atmosphereTint(for: wakeMidColor, theme: theme, alphaMaskOnly: alphaMaskOnly)

        guard let gradient = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                atmo.withAlphaComponent(0).cgColor,
                atmo.withAlphaComponent(0).cgColor,
                leadColor.withAlphaComponent(clamped * 0.72).cgColor,
                base.withAlphaComponent(clamped * 0.62).cgColor,
                wakeMidColor.withAlphaComponent(clamped * 0.38).cgColor,
                wakeMidColor.withAlphaComponent(clamped * 0.17).cgColor,
                atmo.withAlphaComponent(clamped * 0.05).cgColor,
                atmo.withAlphaComponent(0).cgColor,
            ] as CFArray,
            locations: [0.0, innerLoc, leadLoc, plateauLoc, shoulderLoc, wakeMidLoc, wakeFarLoc, 1.0]
        ) else { return }

        context.drawRadialGradient(
            gradient,
            startCenter: center, startRadius: 0,
            endCenter: center, endRadius: outerR,
            options: []
        )
    }

    /// Flat, modern expanding light wave with a crisp outward leading front and a wide
    /// melting vapor wake dissolving softly inward behind the expanding edge (zero dark hole).
    static func drawExpandingLightWave(center: CGPoint,
                                       outerRadius: CGFloat,
                                       bandWidth: CGFloat,
                                       wakeLength: CGFloat,
                                       color: NSColor,
                                       alpha: CGFloat,
                                       theme: CursorTrailTheme = .defaultNeon,
                                       alphaMaskOnly: Bool = false,
                                       in context: CGContext) {
        let outerFeather = min(5.0, max(2.2, bandWidth * 0.24))
        let maxR = outerRadius + outerFeather
        guard outerRadius > 2, bandWidth > 1, maxR > 3, alpha > 0.004 else { return }
        let clamped = max(0, min(1, alpha))
        let clampedWake = max(bandWidth * 1.1, wakeLength)

        let plateauR = max(0, outerRadius - bandWidth * 0.56)
        let shoulderR = max(0, outerRadius - bandWidth)
        let wakeMidR = max(0, shoulderR - clampedWake * 0.42)
        let wakeInnerR = max(0, shoulderR - clampedWake)

        func loc(_ r: CGFloat) -> CGFloat {
            max(0, min(1, r / maxR))
        }

        let innerLoc = loc(wakeInnerR)
        let wakeMidLoc = max(innerLoc + 0.004, loc(wakeMidR))
        let shoulderLoc = max(wakeMidLoc + 0.004, loc(shoulderR))
        let plateauLoc = max(shoulderLoc + 0.004, loc(plateauR))
        let leadLoc = max(plateauLoc + 0.004, min(0.994, loc(outerRadius)))

        let base = maskedColor(color, alphaMaskOnly: alphaMaskOnly)
        let core = coreColor(for: theme, alphaMaskOnly: alphaMaskOnly)
        let secondary = spectralColor(0.70, theme: theme)
        let leadColor = alphaMaskOnly ? maskWhite : (base.blended(withFraction: 0.30, of: core) ?? base)
        let wakeTint = alphaMaskOnly ? maskWhite : (base.blended(withFraction: 0.45, of: secondary) ?? secondary)
        let atmo = atmosphereTint(for: wakeTint, theme: theme, alphaMaskOnly: alphaMaskOnly)

        guard let gradient = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                atmo.withAlphaComponent(0).cgColor,
                atmo.withAlphaComponent(0).cgColor,
                wakeTint.withAlphaComponent(clamped * 0.14).cgColor,
                wakeTint.withAlphaComponent(clamped * 0.34).cgColor,
                base.withAlphaComponent(clamped * 0.56).cgColor,
                leadColor.withAlphaComponent(clamped * 0.72).cgColor,
                atmo.withAlphaComponent(0).cgColor,
            ] as CFArray,
            locations: [0.0, innerLoc, wakeMidLoc, shoulderLoc, plateauLoc, leadLoc, 1.0]
        ) else { return }

        context.drawRadialGradient(
            gradient,
            startCenter: center, startRadius: 0,
            endCenter: center, endRadius: maxR,
            options: []
        )
    }

    /// Rich 3-sheath volumetric silk ribbon for bold spatial ribbons (Infinity Möbius ribbon
    /// and kinetic Portal arcs): soft atmospheric bloom + saturated colored ribbon body +
    /// sleek luminous highlight spine. Supports seamless cyclic normals when `closed == true`.
    static func drawVolumetricPlushRibbon(points: [CGPoint],
                                          widths: [CGFloat],
                                          alphas: [CGFloat],
                                          colorForFraction: (CGFloat) -> NSColor,
                                          coreWidthRatio: CGFloat = 0.36,
                                          coreMix: CGFloat = 0.78,
                                          glowBlur: CGFloat = 11,
                                          closed: Bool = false,
                                          theme: CursorTrailTheme = .defaultNeon,
                                          alphaMaskOnly: Bool = false,
                                          in context: CGContext) {
        let count = min(points.count, min(widths.count, alphas.count))
        guard count >= 3 else { return }

        var normals: [CGPoint] = []
        normals.reserveCapacity(count)
        var rawBounds = CGRect.null

        for idx in 0..<count {
            let prev: CGPoint
            let next: CGPoint
            if closed && count >= 4 {
                if idx == 0 || idx == count - 1 {
                    prev = points[count - 2]
                    next = points[1]
                } else {
                    prev = points[idx - 1]
                    next = points[idx + 1]
                }
            } else {
                prev = points[max(0, idx - 1)]
                next = points[min(count - 1, idx + 1)]
            }
            let tx = next.x - prev.x
            let ty = next.y - prev.y
            let len = hypot(tx, ty)
            let nx = len > 1e-4 ? -ty / len : 0
            let ny = len > 1e-4 ?  tx / len : 1
            normals.append(CGPoint(x: nx, y: ny))
            let pad = max(3, widths[idx] * 2.1)
            rawBounds = rawBounds.union(CGRect(x: points[idx].x - pad, y: points[idx].y - pad,
                                               width: pad * 2, height: pad * 2))
        }
        guard !rawBounds.isNull else { return }
        let layerBounds = rawBounds.insetBy(dx: -(glowBlur + 6), dy: -(glowBlur + 6))
        let core = coreColor(for: theme, alphaMaskOnly: alphaMaskOnly)

        func renderSheath(widthScale: CGFloat, alphaScale: CGFloat,
                          whiteMix: CGFloat, useAtmosphere: Bool, shadowBlur: CGFloat) {
            let clip = CGMutablePath()
            var quads: [(CGPath, CGColor)] = []
            quads.reserveCapacity(count)

            for idx in 1..<count {
                let p0 = points[idx - 1]
                let p1 = points[idx]
                let w0 = max(0.08, widths[idx - 1] * widthScale)
                let w1 = max(0.08, widths[idx] * widthScale)
                let a = max(0, min(1, (alphas[idx - 1] + alphas[idx]) * 0.5 * alphaScale))
                guard a > 0.003 else { continue }

                let n0 = normals[idx - 1]
                let n1 = normals[idx]
                let q0 = CGPoint(x: p0.x + n0.x * w0, y: p0.y + n0.y * w0)
                let q1 = CGPoint(x: p0.x - n0.x * w0, y: p0.y - n0.y * w0)
                let q2 = CGPoint(x: p1.x - n1.x * w1, y: p1.y - n1.y * w1)
                let q3 = CGPoint(x: p1.x + n1.x * w1, y: p1.y + n1.y * w1)

                let area2 = (q0.x * q1.y - q1.x * q0.y)
                    + (q1.x * q2.y - q2.x * q1.y)
                    + (q2.x * q3.y - q3.x * q2.y)
                    + (q3.x * q0.y - q0.x * q3.y)
                guard abs(area2) > 0.0005 else { continue }

                let quad = CGMutablePath()
                let verts = [q0, q1, q2, q3]
                quad.addLines(between: area2 > 0 ? verts : Array(verts.reversed()))
                quad.closeSubpath()
                clip.addPath(quad)

                let fill: NSColor
                if alphaMaskOnly {
                    fill = maskWhite
                } else {
                    let frac = CGFloat(idx) / CGFloat(count - 1)
                    let base = colorForFraction(frac)
                    if useAtmosphere {
                        fill = atmosphereTint(for: base, theme: theme)
                    } else if whiteMix > 0.001 {
                        fill = base.blended(withFraction: whiteMix, of: core) ?? core
                    } else {
                        fill = base
                    }
                }
                quads.append((quad, fill.withAlphaComponent(a).cgColor))
            }

            guard !clip.isEmpty, !quads.isEmpty else { return }

            context.saveGState()
            if shadowBlur > 0.5 {
                let glowBase = alphaMaskOnly ? maskWhite : colorForFraction(0.5)
                let glowColor = glowBase.withAlphaComponent(0.55).cgColor
                context.setShadow(offset: .zero, blur: shadowBlur, color: glowColor)
                context.beginTransparencyLayer(in: layerBounds, auxiliaryInfo: nil)
            }
            context.saveGState()
            context.setShouldAntialias(true)
            context.addPath(clip)
            context.clip()
            context.beginTransparencyLayer(in: rawBounds.insetBy(dx: -2, dy: -2), auxiliaryInfo: nil)
            context.setShouldAntialias(false)
            context.setBlendMode(.copy)
            for (path, color) in quads {
                context.setFillColor(color)
                context.addPath(path)
                context.fillPath()
            }
            context.endTransparencyLayer()
            context.restoreGState()
            if shadowBlur > 0.5 {
                context.endTransparencyLayer()
            }
            context.restoreGState()
        }

        // Smooth 6-layer Gaussian cross-section stack (eliminates hard concentric banding while
        // keeping a lush, wide colored volume and a sleek glowing highlight spine).
        let coreW = max(0.18, min(0.60, coreWidthRatio))
        renderSheath(widthScale: 1.48, alphaScale: 0.08, whiteMix: 0.00, useAtmosphere: true,  shadowBlur: glowBlur * 1.15)
        renderSheath(widthScale: 1.20, alphaScale: 0.14, whiteMix: 0.00, useAtmosphere: true,  shadowBlur: glowBlur * 0.75)
        renderSheath(widthScale: 0.96, alphaScale: 0.24, whiteMix: 0.05, useAtmosphere: false, shadowBlur: max(3.5, glowBlur * 0.48))
        renderSheath(widthScale: 0.74, alphaScale: 0.38, whiteMix: 0.14, useAtmosphere: false, shadowBlur: max(2.0, glowBlur * 0.28))
        renderSheath(widthScale: 0.50, alphaScale: 0.56, whiteMix: 0.34, useAtmosphere: false, shadowBlur: max(1.2, glowBlur * 0.14))
        renderSheath(widthScale: coreW, alphaScale: 0.90, whiteMix: coreMix, useAtmosphere: false, shadowBlur: 0)
    }

    enum ElectricTaper {
        case none
        case tip
        case bothEnds
    }

    /// Razor-sharp high-voltage electric arc with crisp mitered vertices, ionized corona glow,
    /// electric jacket, and incandescent white-hot plasma filament (zero soft ribbon wobble).
    static func drawElectricBolt(points: [CGPoint],
                                 width: CGFloat,
                                 taper: ElectricTaper = .none,
                                 color: NSColor,
                                 alpha: CGFloat,
                                 glowBlur: CGFloat = 12,
                                 theme: CursorTrailTheme = .defaultNeon,
                                 alphaMaskOnly: Bool = false,
                                 in context: CGContext) {
        guard points.count >= 2, width > 0.1, alpha > 0.004 else { return }
        let clamped = max(0, min(1, alpha))
        let base = maskedColor(color, alphaMaskOnly: alphaMaskOnly)
        let core = coreColor(for: theme, alphaMaskOnly: alphaMaskOnly)
        let atmo = theme.nsColor(theme.atmosphere)
        let coronaTint = alphaMaskOnly ? maskWhite : (atmo.blended(withFraction: 0.42, of: base) ?? base)

        // Build crisp mitered polyline sections so main bolts taper cleanly into needle ends
        // and branching forks vanish into sharp sparks without blunt butt caps.
        var sections: [(path: CGPath, scale: CGFloat, alphaScale: CGFloat)] = []
        let totalEdges = points.count - 1
        switch taper {
        case .none:
            let path = CGMutablePath()
            path.move(to: points[0])
            for i in 1..<points.count { path.addLine(to: points[i]) }
            sections.append((path, 1.0, 1.0))
        case .tip:
            let segmentCount = min(4, max(1, totalEdges))
            for sec in 0..<segmentCount {
                let startIdx = (sec * totalEdges) / segmentCount
                let endIdx = min(totalEdges, ((sec + 1) * totalEdges) / segmentCount)
                guard endIdx > startIdx else { continue }
                let path = CGMutablePath()
                path.move(to: points[startIdx])
                for i in (startIdx + 1)...endIdx { path.addLine(to: points[i]) }
                let frac = CGFloat(sec) / CGFloat(max(1, segmentCount - 1))
                let scale = max(0.18, 1.0 - frac * 0.78)
                let aScale = max(0.45, 1.0 - frac * 0.45)
                sections.append((path, scale, aScale))
            }
        case .bothEnds:
            let segmentCount = min(7, max(1, totalEdges))
            for sec in 0..<segmentCount {
                let startIdx = (sec * totalEdges) / segmentCount
                let endIdx = min(totalEdges, ((sec + 1) * totalEdges) / segmentCount)
                guard endIdx > startIdx else { continue }
                let path = CGMutablePath()
                path.move(to: points[startIdx])
                for i in (startIdx + 1)...endIdx { path.addLine(to: points[i]) }
                let u = (CGFloat(sec) + 0.5) / CGFloat(segmentCount)
                let envelope = pow(sin(u * .pi), 0.65)
                let scale = max(0.22, envelope)
                let aScale = max(0.58, 0.55 + 0.45 * envelope)
                sections.append((path, scale, aScale))
            }
        }

        context.saveGState()
        defer { context.restoreGState() }
        context.setLineJoin(.miter)
        context.setMiterLimit(2.6)
        context.setLineCap(.round)

        // 1) Wide ionized air corona around the discharge channel
        context.saveGState()
        context.setShadow(offset: .zero, blur: glowBlur,
                          color: base.withAlphaComponent(clamped * 0.68).cgColor)
        for sec in sections {
            context.setStrokeColor(coronaTint.withAlphaComponent(clamped * sec.alphaScale * 0.24).cgColor)
            context.setLineWidth(max(1.0, width * sec.scale * 3.0))
            context.addPath(sec.path)
            context.strokePath()
        }
        context.restoreGState()

        // 2) Crisp electric plasma jacket hugging every sharp angle
        context.saveGState()
        context.setShadow(offset: .zero, blur: max(2.2, glowBlur * 0.28),
                          color: base.withAlphaComponent(clamped * 0.86).cgColor)
        for sec in sections {
            context.setStrokeColor(base.withAlphaComponent(clamped * sec.alphaScale * 0.88).cgColor)
            context.setLineWidth(max(0.70, width * sec.scale * 1.44))
            context.addPath(sec.path)
            context.strokePath()
        }
        context.restoreGState()

        // 3) Razor-sharp incandescent white-hot core filament
        for sec in sections {
            context.setStrokeColor(core.withAlphaComponent(min(1, clamped * sec.alphaScale * 0.98)).cgColor)
            context.setLineWidth(max(0.55, width * sec.scale * 0.60))
            context.addPath(sec.path)
            context.strokePath()
        }
    }

    /// Renders a smooth, organically tapered volumetric silk light ribbon along `points`.
    /// Builds true variable-width ribbon quads (zero round-cap beads, zero plastic tube edges)
    /// with a soft atmospheric bloom underlay and an incandescent core.
    static func drawTaperedSilkRibbon(points: [CGPoint],
                                      widths: [CGFloat],
                                      alphas: [CGFloat],
                                      colorForFraction: (CGFloat) -> NSColor,
                                      coreMix: CGFloat = 0.58,
                                      glowBlur: CGFloat = 9,
                                      theme: CursorTrailTheme = .defaultNeon,
                                      alphaMaskOnly: Bool = false,
                                      in context: CGContext) {
        let count = min(points.count, min(widths.count, alphas.count))
        guard count >= 3 else { return }

        var normals: [CGPoint] = []
        normals.reserveCapacity(count)
        var rawBounds = CGRect.null

        for idx in 0..<count {
            let prev = points[max(0, idx - 1)]
            let next = points[min(count - 1, idx + 1)]
            let tx = next.x - prev.x
            let ty = next.y - prev.y
            let len = hypot(tx, ty)
            let nx = len > 1e-4 ? -ty / len : 0
            let ny = len > 1e-4 ?  tx / len : 1
            normals.append(CGPoint(x: nx, y: ny))
            let pad = max(2, widths[idx] * 2.5)
            rawBounds = rawBounds.union(CGRect(x: points[idx].x - pad, y: points[idx].y - pad,
                                               width: pad * 2, height: pad * 2))
        }
        guard !rawBounds.isNull else { return }
        let layerBounds = rawBounds.insetBy(dx: -(glowBlur + 4), dy: -(glowBlur + 4))
        let core = coreColor(for: theme, alphaMaskOnly: alphaMaskOnly)

        func renderRibbonPass(widthScale: CGFloat, alphaScale: CGFloat,
                              useCore: Bool, shadowBlur: CGFloat) {
            let clip = CGMutablePath()
            var quads: [(CGPath, CGColor)] = []
            quads.reserveCapacity(count)

            for idx in 1..<count {
                let p0 = points[idx - 1]
                let p1 = points[idx]
                let w0 = max(0.05, widths[idx - 1] * widthScale)
                let w1 = max(0.05, widths[idx] * widthScale)
                let a = max(0, min(1, (alphas[idx - 1] + alphas[idx]) * 0.5 * alphaScale))
                guard a > 0.003 else { continue }

                let n0 = normals[idx - 1]
                let n1 = normals[idx]
                let q0 = CGPoint(x: p0.x + n0.x * w0, y: p0.y + n0.y * w0)
                let q1 = CGPoint(x: p0.x - n0.x * w0, y: p0.y - n0.y * w0)
                let q2 = CGPoint(x: p1.x - n1.x * w1, y: p1.y - n1.y * w1)
                let q3 = CGPoint(x: p1.x + n1.x * w1, y: p1.y + n1.y * w1)

                let area2 = (q0.x * q1.y - q1.x * q0.y)
                    + (q1.x * q2.y - q2.x * q1.y)
                    + (q2.x * q3.y - q3.x * q2.y)
                    + (q3.x * q0.y - q0.x * q3.y)
                guard abs(area2) > 0.0005 else { continue }

                let quad = CGMutablePath()
                let verts = [q0, q1, q2, q3]
                quad.addLines(between: area2 > 0 ? verts : Array(verts.reversed()))
                quad.closeSubpath()
                clip.addPath(quad)

                let fill: NSColor
                if alphaMaskOnly {
                    fill = maskWhite
                } else {
                    let frac = CGFloat(idx) / CGFloat(count - 1)
                    let base = colorForFraction(frac)
                    fill = useCore
                        ? (base.blended(withFraction: coreMix, of: core) ?? core)
                        : atmosphereTint(for: base, theme: theme)
                }
                quads.append((quad, fill.withAlphaComponent(a).cgColor))
            }

            guard !clip.isEmpty, !quads.isEmpty else { return }

            context.saveGState()
            if shadowBlur > 0.5 {
                let glowBase = alphaMaskOnly ? maskWhite : colorForFraction(0.55)
                let glowColor = glowBase.withAlphaComponent(0.58).cgColor
                context.setShadow(offset: .zero, blur: shadowBlur, color: glowColor)
                context.beginTransparencyLayer(in: layerBounds, auxiliaryInfo: nil)
            }
            context.saveGState()
            context.setShouldAntialias(true)
            context.addPath(clip)
            context.clip()
            context.beginTransparencyLayer(in: rawBounds.insetBy(dx: -2, dy: -2), auxiliaryInfo: nil)
            context.setShouldAntialias(false)
            context.setBlendMode(.copy)
            for (path, color) in quads {
                context.setFillColor(color)
                context.addPath(path)
                context.fillPath()
            }
            context.endTransparencyLayer()
            context.restoreGState()
            if shadowBlur > 0.5 {
                context.endTransparencyLayer()
            }
            context.restoreGState()
        }

        // 1) Wide atmospheric light halo with genuine Gaussian shadow bloom
        renderRibbonPass(widthScale: 1.95, alphaScale: 0.36, useCore: false, shadowBlur: glowBlur)
        // 2) Sleek incandescent silk core
        renderRibbonPass(widthScale: 0.82, alphaScale: 0.94, useCore: true, shadowBlur: 0)
    }

    /// Sleek shooting-comet surge with an incandescent coma head and a long silky
    /// volumetric vapor tail tapering smoothly backward along `-angle` (zero cross-star spikes).
    static func drawCometSurge(at head: CGPoint,
                               angle: CGFloat,
                               length: CGFloat,
                               width: CGFloat,
                               color: NSColor,
                               alpha: CGFloat,
                               theme: CursorTrailTheme = .defaultNeon,
                               alphaMaskOnly: Bool = false,
                               in context: CGContext) {
        guard length > 4, width > 0.5, alpha > 0.004 else { return }
        let clamped = max(0, min(1, alpha))
        let base = maskedColor(color, alphaMaskOnly: alphaMaskOnly)
        let core = coreColor(for: theme, alphaMaskOnly: alphaMaskOnly)
        let secondary = spectralColor(0.72, theme: theme)
        let tailTint = alphaMaskOnly ? maskWhite : (base.blended(withFraction: 0.55, of: secondary) ?? secondary)
        let atmo = atmosphereTint(for: tailTint, theme: theme, alphaMaskOnly: alphaMaskOnly)

        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: head.x, y: head.y)
        context.rotate(by: angle)

        // 1) Wide soft atmospheric comet vapor plume sweeping backward (-x)
        context.saveGState()
        context.translateBy(x: -length * 0.42, y: 0)
        context.scaleBy(x: length * 0.58, y: max(3.5, width * 1.9))
        if let auraGrad = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                base.withAlphaComponent(clamped * 0.46).cgColor,
                tailTint.withAlphaComponent(clamped * 0.22).cgColor,
                atmo.withAlphaComponent(clamped * 0.05).cgColor,
                atmo.withAlphaComponent(0).cgColor,
            ] as CFArray,
            locations: [0.0, 0.35, 0.72, 1.0]
        ) {
            context.drawRadialGradient(auraGrad, startCenter: .zero, startRadius: 0,
                                       endCenter: .zero, endRadius: 1.0, options: [])
        }
        context.restoreGState()

        // 2) Silky aerodynamic comet tail tapering to a fine vanishing point at (-length, 0)
        let tip = CGPoint(x: width * 0.65, y: 0)
        let tailEnd = CGPoint(x: -length, y: 0)
        let tailPath = CGMutablePath()
        tailPath.move(to: tip)
        tailPath.addQuadCurve(to: tailEnd, control: CGPoint(x: -length * 0.14, y: width * 0.92))
        tailPath.addQuadCurve(to: tip, control: CGPoint(x: -length * 0.14, y: -width * 0.92))
        tailPath.closeSubpath()

        context.saveGState()
        context.addPath(tailPath)
        context.clip()
        if let tailGrad = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                core.withAlphaComponent(clamped * 0.96).cgColor,
                base.withAlphaComponent(clamped * 0.68).cgColor,
                tailTint.withAlphaComponent(clamped * 0.26).cgColor,
                atmo.withAlphaComponent(0).cgColor,
            ] as CFArray,
            locations: [0.0, 0.24, 0.62, 1.0]
        ) {
            context.drawLinearGradient(tailGrad, start: tip, end: tailEnd, options: [])
        }
        context.restoreGState()

        // 3) Bright incandescent coma head
        drawVolumetricBloom(at: .zero, radius: max(6, width * 2.8), color: base,
                            alpha: min(1, clamped * 0.95), coreBoost: 0.94,
                            theme: theme, alphaMaskOnly: alphaMaskOnly, in: context)
    }

    /// Renders a gradient-tinted mini-cursor sprite on an unrotated CPU bitmap context using
    /// `.sourceIn` compositing instead of rotated `CGContext.clip(to:mask:)`.
    /// Drawing the pre-tinted `CGImage` directly avoids a macOS CoreGraphics display-list
    /// rasterizer bug where rotated `clip(to:mask:)` + `drawLinearGradient` fills unmasked
    /// corner triangles outside the rotated sprite rect, creating a square frame artifact.
    static func makeTintedSprite(from spriteMask: CGImage,
                                 base: NSColor,
                                 theme: CursorTrailTheme = .defaultNeon) -> CGImage? {
        let width = spriteMask.width
        let height = spriteMask.height
        guard width > 0, height > 0,
              let ctx = CGContext(
                  data: nil,
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bytesPerRow: width * 4,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }

        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        ctx.draw(spriteMask, in: rect)
        ctx.setBlendMode(.sourceIn)

        let core = coreColor(for: theme, alphaMaskOnly: false)
        let headLit = base.blended(withFraction: 0.55, of: core) ?? core
        let tailShade = base.blended(withFraction: 0.22, of: atmosphereTint(for: base, theme: theme)) ?? base
        if let spriteGrad = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                headLit.withAlphaComponent(0.98).cgColor,
                base.withAlphaComponent(0.94).cgColor,
                tailShade.withAlphaComponent(0.88).cgColor,
            ] as CFArray,
            locations: [0.0, 0.45, 1.0]
        ) {
            ctx.drawLinearGradient(
                spriteGrad,
                start: CGPoint(x: rect.minX, y: rect.maxY),
                end: CGPoint(x: rect.maxX, y: rect.minY),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        } else {
            ctx.setFillColor(base.withAlphaComponent(0.95).cgColor)
            ctx.fill(rect)
        }
        return ctx.makeImage()
    }

    /// Velocity-streaked luminous mini-cursor spark (or needle-comet fallback when no sprite is available).
    static func drawSparkStreak(from prev: CGPoint,
                                to pos: CGPoint,
                                size: CGFloat,
                                color: NSColor,
                                alpha: CGFloat,
                                rotation: CGFloat = 0,
                                spriteMask: CGImage? = nil,
                                tintedSprite: CGImage? = nil,
                                theme: CursorTrailTheme = .defaultNeon,
                                alphaMaskOnly: Bool = false,
                                in context: CGContext) {
        guard alpha > 0.008, size > 0.2 else { return }
        let dx = pos.x - prev.x
        let dy = pos.y - prev.y
        let dist = hypot(dx, dy)
        let safeRotation = rotation.isFinite ? rotation : 0
        let ux: CGFloat
        let uy: CGFloat
        if dist > 0.05 {
            ux = dx / dist
            uy = dy / dist
        } else {
            ux = cos(safeRotation)
            uy = sin(safeRotation)
        }
        let nx = -uy
        let ny = ux

        let base = maskedColor(color, alphaMaskOnly: alphaMaskOnly)
        let core = coreColor(for: theme, alphaMaskOnly: alphaMaskOnly)
        let secondary = spectralColor(0.70, theme: theme)
        let tailTint = alphaMaskOnly ? maskWhite : (base.blended(withFraction: 0.45, of: secondary) ?? secondary)

        let resolvedSprite: CGImage?
        if alphaMaskOnly {
            resolvedSprite = spriteMask
        } else if let tintedSprite {
            resolvedSprite = tintedSprite
        } else if let spriteMask {
            resolvedSprite = makeTintedSprite(from: spriteMask, base: base, theme: theme)
        } else {
            resolvedSprite = nil
        }

        if let resolvedSprite {
            let spriteSize = 7.5 + size * 2.8
            let tailLen = max(size * 4.5, min(32, dist * 2.4))
            let tail = CGPoint(x: pos.x - ux * tailLen, y: pos.y - uy * tailLen)

            // 1) Soft short velocity comet tail trailing behind the mini-cursor
            drawSparkTailAura(tip: pos, tail: tail, ux: ux, uy: uy, nx: nx, ny: ny,
                              tailLen: tailLen, halfWidth: max(1.3, size * 1.15),
                              headColor: base.withAlphaComponent(alpha * 0.42),
                              midColor: tailTint.withAlphaComponent(alpha * 0.16),
                              endColor: tailTint.withAlphaComponent(0),
                              in: context)

            // 2) Soft optical bloom halo
            drawVolumetricBloom(at: pos, radius: spriteSize * 0.95, color: base,
                                alpha: alpha * 0.62, coreBoost: 0.80,
                                theme: theme, alphaMaskOnly: alphaMaskOnly, in: context)

            // 3) Rotated mini-cursor silhouette drawn directly from the pre-tinted/white RGBA image
            //    (no rotated `clip(to:mask:)` so display-list rasterization never leaks square corners).
            context.saveGState()
            context.translateBy(x: pos.x, y: pos.y)
            context.rotate(by: safeRotation)
            let spriteRect = CGRect(
                x: -spriteSize * 0.5,
                y: -spriteSize * 0.5,
                width: spriteSize,
                height: spriteSize
            )
            let drawAlpha = alphaMaskOnly ? min(1, alpha * 0.96) : min(1, alpha)
            context.setAlpha(drawAlpha)
            context.interpolationQuality = .high
            context.draw(resolvedSprite, in: spriteRect)
            context.restoreGState()
            return
        }

        // Legacy needle-comet fallback when spriteMask == nil
        drawVolumetricBloom(at: pos, radius: size * 4.6, color: base,
                            alpha: alpha * 0.76, coreBoost: 0.90,
                            theme: theme, alphaMaskOnly: alphaMaskOnly, in: context)

        let tailLen = max(size * 9.5, min(64, dist * 4.2))
        let tip = CGPoint(x: pos.x + ux * size * 0.7, y: pos.y + uy * size * 0.7)
        let tail = CGPoint(x: pos.x - ux * tailLen, y: pos.y - uy * tailLen)
        drawSparkTailAura(tip: tip, tail: tail, ux: ux, uy: uy, nx: nx, ny: ny,
                          tailLen: tailLen, halfWidth: max(1.6, size * 1.45),
                          headColor: base.withAlphaComponent(alpha * 0.45),
                          midColor: tailTint.withAlphaComponent(alpha * 0.18),
                          endColor: tailTint.withAlphaComponent(0),
                          in: context)

        let coreHalfW = max(0.55, size * 0.55)
        let left = CGPoint(x: pos.x + nx * coreHalfW, y: pos.y + ny * coreHalfW)
        let right = CGPoint(x: pos.x - nx * coreHalfW, y: pos.y - ny * coreHalfW)
        let coreTail = CGPoint(x: pos.x - ux * tailLen * 0.78, y: pos.y - uy * tailLen * 0.78)
        let streak = CGMutablePath()
        streak.move(to: tip)
        streak.addLine(to: left)
        streak.addLine(to: coreTail)
        streak.addLine(to: right)
        streak.closeSubpath()

        context.saveGState()
        context.addPath(streak)
        context.clip()
        if let grad = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                core.withAlphaComponent(alpha * 0.96).cgColor,
                base.withAlphaComponent(alpha * 0.58).cgColor,
                base.withAlphaComponent(0).cgColor,
            ] as CFArray,
            locations: [0.0, 0.35, 1.0]
        ) {
            context.drawLinearGradient(grad, start: tip, end: coreTail, options: [])
        }
        context.restoreGState()
    }

    // MARK: - Private helpers

    private static func drawSparkTailAura(tip: CGPoint,
                                          tail: CGPoint,
                                          ux: CGFloat,
                                          uy: CGFloat,
                                          nx: CGFloat,
                                          ny: CGFloat,
                                          tailLen: CGFloat,
                                          halfWidth: CGFloat,
                                          headColor: NSColor,
                                          midColor: NSColor,
                                          endColor: NSColor,
                                          in context: CGContext) {
        let baseX = tip.x - ux * tailLen * 0.18
        let baseY = tip.y - uy * tailLen * 0.18
        let ctrlL = CGPoint(x: baseX + nx * halfWidth, y: baseY + ny * halfWidth)
        let ctrlR = CGPoint(x: baseX - nx * halfWidth, y: baseY - ny * halfWidth)

        let aura = CGMutablePath()
        aura.move(to: tip)
        aura.addQuadCurve(to: tail, control: ctrlL)
        aura.addQuadCurve(to: tip, control: ctrlR)
        aura.closeSubpath()

        context.saveGState()
        context.addPath(aura)
        context.clip()
        if let auraGrad = CGGradient(
            colorsSpace: colorSpace,
            colors: [headColor.cgColor, midColor.cgColor, endColor.cgColor] as CFArray,
            locations: [0.0, 0.45, 1.0]
        ) {
            context.drawLinearGradient(auraGrad, start: tip, end: tail, options: [])
        }
        context.restoreGState()
    }

    /// True 2D inverse-square optical flare streak rendered via an anisotropically scaled
    /// radial gradient (100% smooth falloff in both X and Y with zero hard polygon edges)
    /// plus subtle left/right chromatic dispersion wings.
    private static func drawOpticalBeam(halfLength: CGFloat,
                                        halfThickness: CGFloat,
                                        leftColor: NSColor,
                                        centerColor: NSColor,
                                        rightColor: NSColor,
                                        alpha: CGFloat,
                                        theme: CursorTrailTheme,
                                        alphaMaskOnly: Bool,
                                        in context: CGContext) {
        guard halfLength > 1, halfThickness > 0.3, alpha > 0.004 else { return }
        let center = alphaMaskOnly ? maskWhite : centerColor
        let left = maskedColor(leftColor, alphaMaskOnly: alphaMaskOnly)
        let right = maskedColor(rightColor, alphaMaskOnly: alphaMaskOnly)
        let midColor = alphaMaskOnly ? maskWhite : (left.blended(withFraction: 0.5, of: right) ?? left)
        let atmo = atmosphereTint(for: midColor, theme: theme, alphaMaskOnly: alphaMaskOnly)

        context.saveGState()
        context.scaleBy(x: halfLength, y: halfThickness)
        if let grad = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                center.withAlphaComponent(alpha).cgColor,
                midColor.withAlphaComponent(alpha * 0.60).cgColor,
                midColor.withAlphaComponent(alpha * 0.20).cgColor,
                atmo.withAlphaComponent(alpha * 0.045).cgColor,
                atmo.withAlphaComponent(0).cgColor,
            ] as CFArray,
            locations: [0.0, 0.16, 0.42, 0.72, 1.0]
        ) {
            context.drawRadialGradient(
                grad,
                startCenter: .zero, startRadius: 0,
                endCenter: .zero, endRadius: 1.0,
                options: []
            )
        }
        context.restoreGState()

        let wingHalfLen = halfLength * 0.62
        let wingHalfThick = halfThickness * 0.74
        for (sign, tint) in [(CGFloat(-1), left), (CGFloat(1), right)] {
            context.saveGState()
            context.translateBy(x: sign * halfLength * 0.30, y: 0)
            context.scaleBy(x: wingHalfLen, y: wingHalfThick)
            if let wingGrad = CGGradient(
                colorsSpace: colorSpace,
                colors: [
                    tint.withAlphaComponent(alpha * 0.32).cgColor,
                    tint.withAlphaComponent(alpha * 0.09).cgColor,
                    tint.withAlphaComponent(0).cgColor,
                ] as CFArray,
                locations: [0.0, 0.48, 1.0]
            ) {
                context.drawRadialGradient(
                    wingGrad,
                    startCenter: .zero, startRadius: 0,
                    endCenter: .zero, endRadius: 1.0,
                    options: []
                )
            }
            context.restoreGState()
        }
    }
}

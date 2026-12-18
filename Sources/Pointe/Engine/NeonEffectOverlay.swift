import AppKit
import PointeCore
import QuartzCore

/// Renders a single screen-anchored volumetric light gesture effect
/// (`portal`, `infinity`, `lightning`, `star`).
/// Uses inverse-square optical blooms, organically tapered silk ribbons, additive
/// light superposition, and anamorphic lens flares instead of flat stroked tubes.
final class MBNeonEffectView: NSView {
    static let duration: TimeInterval = 1.35
    private static let maskWhite = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)

    let event: NeonGestureEvent
    var trailAppearance: MBCursorTrailAppearance {
        didSet {
            if trailAppearance.packID != oldValue.packID || trailAppearance.theme != oldValue.theme {
                syncBackingMode()
                needsDisplay = true
            }
        }
    }
    /// Offline/snapshot hook for evaluating split dark/light background luminance in view coordinates.
    var simulatedBackgroundLuminanceAt: ((CGPoint) -> CGFloat)? = nil {
        didSet {
            syncBackingMode()
            needsDisplay = true
        }
    }
    var progress: CGFloat = 0 {
        didSet { needsDisplay = true }
    }

    override var isOpaque: Bool { false }

    private var theme: CursorTrailTheme { trailAppearance.theme }
    private let backdropController = MBAdaptiveBackdropController()

    var isBackdropActiveForTesting: Bool { backdropController.isActive }
    var forceLiveConfigureFailureForTesting: Bool {
        get { backdropController.forceConfigureFailureForTesting }
        set { backdropController.forceConfigureFailureForTesting = newValue }
    }

    private var shouldUseLiveAdaptiveBackdrop: Bool {
        theme.mode == .adaptiveContrast
            && MBAdaptiveBackdropController.isRuntimeBackdropSupported
            && window != nil
            && simulatedBackgroundLuminanceAt == nil
    }

    private var hueOffset: CGFloat {
        event.seed == 0 ? 0 : NeonKineticPhysics.signedFloat(seed: event.seed, slot: 901) * 0.13
    }

    private func spectral(_ fraction: CGFloat) -> NSColor {
        let wrapped = (fraction + hueOffset).truncatingRemainder(dividingBy: 1)
        return MBVolumetricLight.spectralColor(wrapped < 0 ? wrapped + 1 : wrapped, theme: theme)
    }

    init(frame: CGRect, event: NeonGestureEvent, trailAppearance: MBCursorTrailAppearance = .defaultSystem) {
        self.event = event
        self.trailAppearance = trailAppearance
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        syncBackingMode()
    }

    func deactivateBackdrop() {
        backdropController.deactivateAndReleaseBuffers()
    }

    private func syncBackingMode() {
        if shouldUseLiveAdaptiveBackdrop {
            if !wantsLayer {
                wantsLayer = true
            }
            layerContentsRedrawPolicy = .onSetNeedsDisplay
            if let layer {
                if layer.contents != nil {
                    layer.contents = nil
                }
                backdropController.attach(to: layer)
            }
        } else if theme.mode != .adaptiveContrast {
            backdropController.deactivateAndReleaseBuffers()
        } else {
            backdropController.deactivate()
        }
    }

    private func renderEffect(in context: CGContext, t: CGFloat, pose: NeonKineticPhysics.Pose,
                              alphaMaskOnly: Bool) {
        context.saveGState()
        defer { context.restoreGState() }

        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let baseRadius = min(bounds.width, bounds.height) * 0.256
        context.translateBy(x: center.x, y: center.y)
        if abs(pose.stretchX - 1) > 0.002 {
            context.rotate(by: pose.stretchAngle)
            context.scaleBy(x: pose.stretchX, y: pose.stretchY)
            context.rotate(by: -pose.stretchAngle)
        }
        context.scaleBy(x: pose.scale, y: pose.scale)

        switch event.kind {
        case .portal:
            drawPortal(in: context, radius: baseRadius, t: t, pose: pose,
                       direction: event.direction, alphaMaskOnly: alphaMaskOnly)
        case .infinity:
            drawInfinity(in: context, radius: baseRadius, t: t, pose: pose,
                         alphaMaskOnly: alphaMaskOnly)
        case .lightning:
            drawLightning(in: context, radius: baseRadius, t: t, pose: pose,
                          alphaMaskOnly: alphaMaskOnly)
        case .star:
            drawStar(in: context, radius: baseRadius, t: t, pose: pose,
                     alphaMaskOnly: alphaMaskOnly)
        }
    }

    private func drawEffectAccentGlints(in context: CGContext, t: CGFloat,
                                        pose: NeonKineticPhysics.Pose) {
        guard let accentRGBA = theme.accentPop, pose.alpha > 0.004 else { return }
        let accent = theme.nsColor(accentRGBA)
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let baseRadius = min(bounds.width, bounds.height) * 0.256

        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: center.x, y: center.y)
        context.scaleBy(x: pose.scale, y: pose.scale)

        MBVolumetricLight.drawVolumetricBloom(
            at: .zero,
            radius: max(10, baseRadius * (0.34 + 0.08 * pose.flashBoost)),
            color: accent,
            alpha: min(0.78, pose.alpha * 0.65),
            coreBoost: 0.22,
            theme: theme,
            in: context
        )
    }

    override func draw(_ dirtyRect: NSRect) {
        let t = max(0, min(1, progress))
        let pose = NeonKineticPhysics.evaluate(for: event, progress: t, duration: Self.duration)

        let shouldAttemptLiveBackdrop = shouldUseLiveAdaptiveBackdrop
            || (theme.mode == .adaptiveContrast && backdropController.forceConfigureFailureForTesting)

        if shouldAttemptLiveBackdrop {
            guard pose.alpha > 0.004 else {
                if let context = NSGraphicsContext.current?.cgContext {
                    context.clear(dirtyRect)
                }
                backdropController.deactivate()
                return
            }
            let scale = min(2.0, max(1.0, window?.backingScaleFactor ?? 2.0))
            if backdropController.renderLiveIfActive(
                on: self,
                dirtyRect: dirtyRect,
                theme: theme,
                bounds: bounds,
                scale: scale,
                maskDirtyRect: nil,
                hasAccent: theme.accentPop != nil,
                drawMask: { maskCtx in
                    renderEffect(in: maskCtx, t: t, pose: pose, alphaMaskOnly: true)
                },
                drawAccent: { accentCtx in
                    drawEffectAccentGlints(in: accentCtx, t: t, pose: pose)
                }
            ) {
                return
            }
        }

        backdropController.deactivate()
        guard let context = NSGraphicsContext.current?.cgContext, pose.alpha > 0.004 else { return }

        if theme.mode == .adaptiveContrast {
            let scale = MBAdaptiveBackdropController.targetScale(for: context)
            MBAdaptiveBackdropController.renderOfflineAdaptive(
                bounds: bounds,
                scale: scale,
                theme: theme,
                simulatedBackgroundLuminanceAt: simulatedBackgroundLuminanceAt,
                in: context,
                drawMask: { maskCtx in
                    renderEffect(in: maskCtx, t: t, pose: pose, alphaMaskOnly: true)
                },
                drawAccent: theme.accentPop != nil ? { accentCtx in
                    self.drawEffectAccentGlints(in: accentCtx, t: t, pose: pose)
                } : nil
            )
            return
        }

        renderEffect(in: context, t: t, pose: pose, alphaMaskOnly: false)
    }

    /// Aerodynamic teardrop profile: 0 at both endpoints, lush peak near u ≈ 0.79 (zero blunt tips).
    private static func teardropProfile(_ u: CGFloat) -> CGFloat {
        let clamped = max(0, min(1, u))
        guard clamped > 0.0001 && clamped < 0.9999 else { return 0 }
        // Max of u^1.45 * (1-u)^0.38 occurs at u = 1.45 / 1.83 ≈ 0.792 with value ≈ 0.394
        return min(1, pow(clamped, 1.45) * pow(1 - clamped, 0.38) / 0.394)
    }

    private func randSigned(_ slot: Int) -> CGFloat {
        event.seed == 0 ? 0 : NeonKineticPhysics.signedFloat(seed: event.seed, slot: slot)
    }

    private func randUnit(_ slot: Int) -> CGFloat {
        event.seed == 0 ? 0.5 : NeonKineticPhysics.unitFloat(seed: event.seed, slot: slot)
    }

    private static func clampPoint(_ p: CGPoint, maxRadius: CGFloat) -> CGPoint {
        let len = hypot(p.x, p.y)
        guard len > maxRadius, len > 1e-4 else { return p }
        let s = maxRadius / len
        return CGPoint(x: p.x * s, y: p.y * s)
    }

    // MARK: - 1. Portal (Kinetic 3D Precessing Vortex + Expanding Light Waves)

    private func drawPortal(in context: CGContext, radius: CGFloat, t: CGFloat, pose: NeonKineticPhysics.Pose,
                            direction: NeonRotationDirection, alphaMaskOnly: Bool) {
        let alpha = pose.alpha
        let energy = max(0, min(1, event.energy))
        let elapsed = Double(t) * Self.duration
        let spinSign: CGFloat = direction == .clockwise ? -1 : 1
        // Whip-spin inertia combining stroke's real angular momentum with graceful rotational glide.
        let whip = 1.05 * t + (1.25 + 0.65 * energy) * (1 - pow(1 - t, 2.7))
        let primaryAngle = event.angle + spinSign * whip * (2.5 + 0.9 * energy) * .pi + pose.spin * 0.42
        let aspectX = max(0.88, min(1.14, sqrt(max(0.5, event.aspect))))
        let aspectY = 1 / aspectX

        // 1) Soft luminous spatial core drifting gently along the rotational exit axis
        let coreOrbit = radius * (0.08 + 0.04 * energy)
        let coreOffset = CGPoint(x: cos(primaryAngle * 0.55) * coreOrbit,
                                 y: sin(primaryAngle * 0.55) * coreOrbit)
        MBVolumetricLight.drawVolumetricBloom(
            at: coreOffset, radius: radius * (0.94 + 0.10 * pose.flashBoost),
            color: spectral(0.28 + 0.32 * sin(t * .pi * 1.5)),
            alpha: alpha * (0.34 + 0.10 * pose.flashBoost), coreBoost: 0.32, theme: theme, alphaMaskOnly: alphaMaskOnly, in: context
        )

        // 2) Two expanding flat modern shockwaves with wide inward-melting vapor wakes
        let u1 = min(1, t * (1.35 + 0.25 * energy))
        let ease1 = 1 - pow(1 - u1, 2.4)
        MBVolumetricLight.drawExpandingLightWave(
            center: .zero,
            outerRadius: radius * (0.46 + 0.64 * ease1),
            bandWidth: radius * (0.21 - 0.05 * u1),
            wakeLength: radius * 0.54,
            color: spectral(0.14 + 0.42 * u1),
            alpha: alpha * (1 - u1 * 0.58) * (0.56 + 0.12 * energy),
            theme: theme,
            alphaMaskOnly: alphaMaskOnly,
            in: context
        )
        let u2 = max(0, min(1, (t - 0.14) * 1.32))
        if u2 > 0.01 {
            let ease2 = 1 - pow(1 - u2, 2.2)
            MBVolumetricLight.drawExpandingLightWave(
                center: .zero,
                outerRadius: radius * (0.30 + 0.66 * ease2),
                bandWidth: radius * 0.17,
                wakeLength: radius * 0.46,
                color: spectral(0.64 + 0.26 * u2),
                alpha: alpha * sin(u2 * .pi) * 0.48,
                theme: theme,
                alphaMaskOnly: alphaMaskOnly,
                in: context
            )
        }

        // 3) Spatial 3D precessing light orbits + sweeping vortex spiral arcs
        let layerBounds = CGRect(x: -radius * 1.66, y: -radius * 1.66,
                                 width: radius * 3.32, height: radius * 3.32)
        context.saveGState()
        context.beginTransparencyLayer(in: layerBounds, auxiliaryInfo: nil)
        context.setBlendMode(.plusLighter)

        // Two balanced tilted 3D gyroscopic comet orbits seeded per trigger
        let tiltJitter0 = randSigned(11) * 0.42
        let tiltJitter1 = randSigned(12) * 0.42
        let phaseJitter0 = randSigned(13) * 1.25
        let phaseJitter1 = randSigned(14) * 1.25
        let orbitSpecs: [(tilt: CGFloat, tiltRate: CGFloat, rx: CGFloat, ry: CGFloat,
                          speed: CGFloat, span: CGFloat, width: CGFloat, hue: CGFloat, phase: CGFloat)] = [
            ( 0.44 + tiltJitter0,  0.64 + 0.26 * energy, 1.04 * aspectX, 0.70 * aspectY,
              1.02 + randSigned(15) * 0.10, .pi * (1.36 + 0.18 * randUnit(16)), 5.0, 0.10, 0.25 + phaseJitter0),
            (-0.54 + tiltJitter1,  0.50 + 0.22 * energy, 1.00 * aspectY, 0.68 * aspectX,
              1.14 + randSigned(17) * 0.10, .pi * (1.32 + 0.18 * randUnit(18)), 4.6, 0.80, 2.95 + phaseJitter1),
        ]
        for spec in orbitSpecs {
            let steps = 46
            var pts: [CGPoint] = []
            var widths: [CGFloat] = []
            var alphas: [CGFloat] = []
            pts.reserveCapacity(steps + 1)
            widths.reserveCapacity(steps + 1)
            alphas.reserveCapacity(steps + 1)

            let tiltAngle = spec.tilt + spinSign * t * spec.tiltRate
            let cosT = cos(tiltAngle)
            let sinT = sin(tiltAngle)
            let headA = primaryAngle * spec.speed + spec.phase

            for i in 0...steps {
                let u = CGFloat(i) / CGFloat(steps)
                let a = headA - spinSign * (1 - u) * spec.span
                let lx = cos(a) * radius * spec.rx
                let ly = sin(a) * radius * spec.ry
                let px = lx * cosT - ly * sinT
                let py = lx * sinT + ly * cosT
                pts.append(CGPoint(x: px, y: py))

                // Subtle 3D depth modulation: nearer half reads bolder and brighter
                let depth = 0.80 + 0.30 * (0.5 + 0.5 * sin(a))
                let profile = Self.teardropProfile(u)
                widths.append(max(0.14, spec.width * profile * depth))
                alphas.append(alpha * pow(u, 1.10) * sin(u * .pi) * (0.48 + 0.52 * depth) * 1.25)
            }
            MBVolumetricLight.drawVolumetricPlushRibbon(
                points: pts, widths: widths, alphas: alphas,
                colorForFraction: { u in
                    let hue = (spec.hue + (1 - u) * 0.36).truncatingRemainder(dividingBy: 1)
                    return spectral(hue < 0 ? hue + 1 : hue)
                },
                coreWidthRatio: 0.34, coreMix: 0.82, glowBlur: 9, closed: false,
                theme: theme, alphaMaskOnly: alphaMaskOnly, in: context
            )
            // Soft incandescent comet head slightly behind the tapered nose (at peak u ≈ 0.84)
            let headIdx = min(pts.count - 1, Int(CGFloat(steps) * 0.86))
            MBVolumetricLight.drawVolumetricBloom(
                at: pts[headIdx], radius: 13,
                color: spectral(spec.hue),
                alpha: alpha * 0.78, coreBoost: 0.94, theme: theme, alphaMaskOnly: alphaMaskOnly, in: context
            )
        }

        // Two balanced planar vortex spirals: outer sweeping wing + inner swirling funnel
        let spiralSpecs: [(rTail: CGFloat, rHead: CGFloat, speed: CGFloat, span: CGFloat,
                           width: CGFloat, hue: CGFloat, phase: CGFloat, coreMix: CGFloat)] = [
            (0.74, 1.02, 0.96 + randSigned(21) * 0.08, .pi * (1.20 + 0.16 * randUnit(22)),
             5.0, 0.22, 4.45 + randSigned(23) * 1.4, 0.80),
            (0.72, 0.34, 1.34 + randSigned(24) * 0.12, .pi * (1.36 + 0.16 * randUnit(25)),
             3.4, 0.62, 1.55 + randSigned(26) * 1.4, 0.66),
        ]
        for spec in spiralSpecs {
            let steps = 42
            var pts: [CGPoint] = []
            var widths: [CGFloat] = []
            var alphas: [CGFloat] = []
            pts.reserveCapacity(steps + 1)
            widths.reserveCapacity(steps + 1)
            alphas.reserveCapacity(steps + 1)

            let headA = primaryAngle * spec.speed + spec.phase
            for i in 0...steps {
                let u = CGFloat(i) / CGFloat(steps)
                let a = headA - spinSign * (1 - u) * spec.span
                let r = radius * (spec.rTail + (spec.rHead - spec.rTail) * pow(u, 0.85))
                pts.append(CGPoint(x: cos(a) * r, y: sin(a) * r))
                let profile = Self.teardropProfile(u)
                widths.append(max(0.14, spec.width * profile))
                alphas.append(alpha * pow(u, 1.05) * sin(u * .pi) * 1.25)
            }
            MBVolumetricLight.drawVolumetricPlushRibbon(
                points: pts, widths: widths, alphas: alphas,
                colorForFraction: { u in
                    let hue = (spec.hue + (1 - u) * 0.28).truncatingRemainder(dividingBy: 1)
                    return spectral(hue < 0 ? hue + 1 : hue)
                },
                coreWidthRatio: 0.32, coreMix: spec.coreMix, glowBlur: 8, closed: false,
                theme: theme, alphaMaskOnly: alphaMaskOnly, in: context
            )
            let headIdx = min(pts.count - 1, Int(CGFloat(steps) * 0.86))
            MBVolumetricLight.drawVolumetricBloom(
                at: pts[headIdx], radius: 11,
                color: spectral(spec.hue),
                alpha: alpha * 0.72, coreBoost: 0.92, theme: theme, alphaMaskOnly: alphaMaskOnly, in: context
            )
        }

        // 4) Curved silky slipstream wisps peeling smoothly off the vortex rim
        let wispCount = energy > 0.62 ? 5 : 4
        for idx in 0..<wispCount {
            let slot = 30 + idx * 3
            let headA = primaryAngle * 0.78 + CGFloat(idx) * (2 * .pi / CGFloat(wispCount)) + 0.65 + randSigned(slot) * 0.35
            let wispSteps = 14
            var wPts: [CGPoint] = []
            var wWidths: [CGFloat] = []
            var wAlphas: [CGFloat] = []
            let arcLen: CGFloat = 0.50 + 0.18 * randUnit(slot + 1)
            let driftOut = 0.06 + (0.16 + 0.08 * energy) * pow(t, 0.8)
            for s in 0...wispSteps {
                let u = CGFloat(s) / CGFloat(wispSteps)
                let a = headA - spinSign * (1 - u) * arcLen
                let r = radius * (0.90 + driftOut * (0.45 + 0.55 * u))
                wPts.append(CGPoint(x: cos(a) * r, y: sin(a) * r))
                wWidths.append(max(0.12, 1.50 * Self.teardropProfile(u)))
                wAlphas.append(alpha * sin(u * .pi) * max(0, 1 - t * 0.48) * 0.82)
            }
            let hue: CGFloat = idx.isMultiple(of: 2) ? 0.12 : 0.84
            MBVolumetricLight.drawTaperedSilkRibbon(
                points: wPts, widths: wWidths, alphas: wAlphas,
                colorForFraction: { _ in spectral(hue) },
                coreMix: 0.76, glowBlur: 5, theme: theme, alphaMaskOnly: alphaMaskOnly, in: context
            )
        }

        context.endTransparencyLayer()
        context.restoreGState()

        // 5) Ballistic stardust motes flung tangentially off the vortex rim with drag & gentle swirl
        let sparkCount = 6 + Int((energy * 3.0).rounded())
        let sparkMaxR = radius * 1.44
        for idx in 0..<sparkCount {
            let slot = 60 + idx * 5
            let spawnDelay = Double(idx % 3) * 0.045 + Double(randUnit(slot + 4)) * 0.04
            let launchAngle = event.angle + CGFloat(idx) * (2 * .pi / CGFloat(sparkCount)) + 0.35 + randSigned(slot) * 0.38
            let rimR = radius * (0.78 + 0.18 * randUnit(slot + 1))
            let origin = CGPoint(x: cos(launchAngle) * rimR, y: sin(launchAngle) * rimR)
            let tangentAngle = launchAngle + spinSign * (.pi * 0.42) + randSigned(slot + 2) * 0.24
            let speed = (48 + 56 * energy) * (0.72 + 0.48 * randUnit(slot + 3))
            let vel = CGPoint(x: cos(tangentAngle) * speed, y: sin(tangentAngle) * speed)
            guard let sp = NeonKineticPhysics.ballisticSpark(
                origin: origin, initialVelocity: vel, elapsed: elapsed - spawnDelay,
                drag: 3.1, gravity: -42, swirl: spinSign * 2.2, trailDt: 0.028, lifetime: 1.05
            ) else { continue }
            let pos = Self.clampPoint(sp.position, maxRadius: sparkMaxR)
            let prev = Self.clampPoint(sp.previousPosition, maxRadius: sparkMaxR)
            let moteHue: CGFloat = idx.isMultiple(of: 2) ? 0.14 : 0.82
            MBVolumetricLight.drawSparkStreak(
                from: prev, to: pos, size: 1.25 + 0.35 * randUnit(slot + 1),
                color: spectral(moteHue), alpha: alpha * sp.alpha * 0.86,
                rotation: sp.angle,
                spriteMask: trailAppearance.spriteMask,
                tintedSprite: trailAppearance.tintedSprite(forSpectrum: moteHue),
                theme: theme, alphaMaskOnly: alphaMaskOnly, in: context
            )
        }
    }

    // MARK: - 2. Infinity (Bold 3D Möbius Light Ribbon + Twin Plasma Surges)

    private func drawInfinity(in context: CGContext, radius: CGFloat, t: CGFloat, pose: NeonKineticPhysics.Pose,
                              alphaMaskOnly: Bool) {
        let alpha = pose.alpha
        let energy = max(0, min(1, event.energy))
        let elapsed = Double(t) * Self.duration
        let flowSign: CGFloat = event.direction == .clockwise ? -1 : 1
        let a = radius * 1.22
        let lobeAspect: CGFloat = 1.32 * max(0.84, min(1.20, event.aspect))

        context.saveGState()
        defer { context.restoreGState() }
        // Align with the user's drawn figure-8 axis plus subtle damped rotational inertia.
        context.rotate(by: event.angle + pose.spin * 0.035)

        func lemniscate(_ theta: CGFloat) -> CGPoint {
            let s = sin(theta)
            let c = cos(theta)
            let denom = 1 + s * s
            return CGPoint(x: a * c / denom, y: a * s * c / denom * lobeAspect)
        }

        // Twin subtle atmospheric pools behind left & right loops for luminous depth
        MBVolumetricLight.drawVolumetricBloom(
            at: CGPoint(x: -a * 0.44, y: 0), radius: radius * 0.82,
            color: spectral(0.08), alpha: alpha * 0.22, coreBoost: 0.22,
            theme: theme, alphaMaskOnly: alphaMaskOnly, in: context
        )
        MBVolumetricLight.drawVolumetricBloom(
            at: CGPoint(x:  a * 0.44, y: 0), radius: radius * 0.82,
            color: spectral(0.72), alpha: alpha * 0.22, coreBoost: 0.22,
            theme: theme, alphaMaskOnly: alphaMaskOnly, in: context
        )

        // 1) Bold, silky 3D Möbius ribbon across the full ∞ trajectory (Gaussian-smooth, never skinny)
        let bodySteps = 96
        var bodyPts: [CGPoint] = []
        var bodyWidths: [CGFloat] = []
        var bodyAlphas: [CGFloat] = []
        bodyPts.reserveCapacity(bodySteps + 1)
        bodyWidths.reserveCapacity(bodySteps + 1)
        bodyAlphas.reserveCapacity(bodySteps + 1)
        for i in 0...bodySteps {
            let u = CGFloat(i) / CGFloat(bodySteps)
            let theta = u * 2 * .pi
            bodyPts.append(lemniscate(theta))
            // Calligraphic 3D Möbius profile: lush wide outer arches tapering slightly at the crossing
            let loopOuter = abs(cos(theta))
            let ribbonWidth = 3.8 + 3.0 * pow(loopOuter, 0.72)
            bodyWidths.append(ribbonWidth)
            bodyAlphas.append(alpha * (0.72 + 0.16 * loopOuter))
        }
        MBVolumetricLight.drawVolumetricPlushRibbon(
            points: bodyPts, widths: bodyWidths, alphas: bodyAlphas,
            colorForFraction: { u in
                let wave = 0.5 - 0.5 * cos((u + t * 0.55) * 2 * .pi)
                return spectral(0.06 + 0.88 * wave)
            },
            coreWidthRatio: 0.30, coreMix: 0.46, glowBlur: 11, closed: true,
            theme: theme, alphaMaskOnly: alphaMaskOnly, in: context
        )

        // 2) Twin bold plasma surges + centrifugal slipstream filaments in additive light space
        let layerBounds = CGRect(x: -radius * 1.72, y: -radius * 1.72,
                                 width: radius * 3.44, height: radius * 3.44)
        context.saveGState()
        context.beginTransparencyLayer(in: layerBounds, auxiliaryInfo: nil)
        context.setBlendMode(.plusLighter)

        let seedPhase = event.seed == 0 ? 0 : randUnit(120) * 2 * .pi
        let surgeCadence = 2.55 + 1.45 * energy
        let inertiaKick = (1 - pow(1 - t, 2.5)) * 0.75 * energy * .pi
        var crossingEnergy: CGFloat = 0
        for idx in 0..<2 {
            // Subtle gravitational cadence: accelerates through the crossing, glides over outer arches
            let basePhase = flowSign * (t * surgeCadence * .pi + inertiaKick) + seedPhase + CGFloat(idx) * .pi
            let headTheta = basePhase + 0.18 * sin(basePhase * 2)
            let cometSteps = 48
            let arcSpan: CGFloat = 2.55 + 0.42 * energy
            var pts: [CGPoint] = []
            var widths: [CGFloat] = []
            var alphas: [CGFloat] = []
            var slipPts: [CGPoint] = []
            var slipWidths: [CGFloat] = []
            var slipAlphas: [CGFloat] = []
            pts.reserveCapacity(cometSteps + 1)
            widths.reserveCapacity(cometSteps + 1)
            alphas.reserveCapacity(cometSteps + 1)
            slipPts.reserveCapacity(cometSteps + 1)
            slipWidths.reserveCapacity(cometSteps + 1)
            slipAlphas.reserveCapacity(cometSteps + 1)

            for s in 0...cometSteps {
                let u = CGFloat(s) / CGFloat(cometSteps)
                let theta = headTheta - flowSign * (1 - u) * arcSpan
                let p = lemniscate(theta)
                pts.append(p)
                let profile = Self.teardropProfile(u)
                widths.append(max(0.16, 6.8 * profile))
                alphas.append(alpha * pow(u, 1.12) * sin(u * .pi) * 1.25)

                // Centrifugal slipstream filament drifting outward on the outer loop apexes
                let pAhead = lemniscate(theta + 0.04)
                let dx = pAhead.x - p.x
                let dy = pAhead.y - p.y
                let dLen = max(0.001, hypot(dx, dy))
                let signOut: CGFloat = p.x >= 0 ? 1 : -1
                var nx = -dy / dLen
                var ny =  dx / dLen
                if nx * (p.x - signOut * a * 0.45) + ny * p.y < 0 {
                    nx = -nx
                    ny = -ny
                }
                let outerLift = pow(abs(cos(theta)), 1.45) * (4.4 + 2.4 * energy) * sin(u * .pi)
                slipPts.append(CGPoint(x: p.x + nx * outerLift, y: p.y + ny * outerLift))
                slipWidths.append(max(0.12, 1.35 * Self.teardropProfile(u)))
                slipAlphas.append(alpha * sin(u * .pi) * pow(u, 0.85) * 0.42)
            }

            let baseHue: CGFloat = idx == 0 ? 0.08 : 0.86
            MBVolumetricLight.drawVolumetricPlushRibbon(
                points: pts, widths: widths, alphas: alphas,
                colorForFraction: { u in
                    let drift = idx == 0 ? (1 - u) * 0.36 : -(1 - u) * 0.34
                    return spectral(max(0, min(1, baseHue + drift)))
                },
                coreWidthRatio: 0.38, coreMix: 0.86, glowBlur: 9, closed: false,
                theme: theme, alphaMaskOnly: alphaMaskOnly, in: context
            )
            MBVolumetricLight.drawTaperedSilkRibbon(
                points: slipPts, widths: slipWidths, alphas: slipAlphas,
                colorForFraction: { u in
                    let drift = idx == 0 ? (1 - u) * 0.25 : -(1 - u) * 0.25
                    return spectral(max(0, min(1, baseHue + drift)))
                },
                coreMix: 0.65, glowBlur: 5, theme: theme, alphaMaskOnly: alphaMaskOnly, in: context
            )

            let headPos = lemniscate(headTheta - flowSign * 0.14 * arcSpan)
            MBVolumetricLight.drawVolumetricBloom(
                at: headPos, radius: 16,
                color: spectral(baseHue),
                alpha: alpha * 0.88, coreBoost: 0.96, theme: theme, alphaMaskOnly: alphaMaskOnly, in: context
            )
            let centerDist = hypot(headPos.x, headPos.y) / max(1, radius)
            crossingEnergy = max(crossingEnergy, max(0, 1 - centerDist * 2.0))
        }

        // Dynamic volumetric bloom + compact optical glint at the center crossing
        let flareStrength = max(0.28, crossingEnergy)
        MBVolumetricLight.drawVolumetricBloom(
            at: .zero, radius: radius * (0.42 + 0.24 * flareStrength),
            color: spectral(0.32 + 0.30 * flareStrength),
            alpha: alpha * (0.40 + 0.38 * flareStrength), coreBoost: 0.85,
            theme: theme, alphaMaskOnly: alphaMaskOnly, in: context
        )
        MBVolumetricLight.drawAnamorphicFlare(
            at: .zero, radius: radius * (0.28 + 0.22 * flareStrength),
            angle: 0.12 * sin(t * .pi * 4),
            color: spectral(0.34 + 0.28 * flareStrength),
            alpha: alpha * flareStrength * 0.78, theme: theme, alphaMaskOnly: alphaMaskOnly, in: context
        )

        context.endTransparencyLayer()
        context.restoreGState()

        // 3) Ballistic sparks shed centrifugally off the outer loop apexes
        let sparkCount = 4 + Int((energy * 3.0).rounded())
        let sparkMaxR = radius * 1.46
        for idx in 0..<sparkCount {
            let slot = 150 + idx * 5
            let lobeSign: CGFloat = idx.isMultiple(of: 2) ? 1 : -1
            let apexTheta: CGFloat = (lobeSign > 0 ? 0 : .pi) + randSigned(slot) * 0.48
            let origin = lemniscate(apexTheta)
            let ahead = lemniscate(apexTheta + flowSign * 0.06)
            let tangent = atan2(ahead.y - origin.y, ahead.x - origin.x) + randSigned(slot + 1) * 0.30
            let speed = (42 + 48 * energy) * (0.7 + 0.5 * randUnit(slot + 2))
            let delay = Double(idx % 3) * 0.08 + Double(randUnit(slot + 3)) * 0.06
            guard let sp = NeonKineticPhysics.ballisticSpark(
                origin: origin, initialVelocity: CGPoint(x: cos(tangent) * speed, y: sin(tangent) * speed),
                elapsed: elapsed - delay, drag: 3.4, gravity: -55, swirl: 0, trailDt: 0.025, lifetime: 0.90
            ) else { continue }
            let pos = Self.clampPoint(sp.position, maxRadius: sparkMaxR)
            let prev = Self.clampPoint(sp.previousPosition, maxRadius: sparkMaxR)
            let hue: CGFloat = idx.isMultiple(of: 2) ? 0.10 : 0.84
            MBVolumetricLight.drawSparkStreak(
                from: prev, to: pos, size: 1.15,
                color: spectral(hue), alpha: alpha * sp.alpha * 0.78,
                rotation: sp.angle,
                spriteMask: trailAppearance.spriteMask,
                tintedSprite: trailAppearance.tintedSprite(forSpectrum: hue),
                theme: theme, alphaMaskOnly: alphaMaskOnly, in: context
            )
        }
    }

    // MARK: - 3. Lightning (Razor-Sharp High-Voltage Restrike Discharge — Zero Jelly)

    private func drawLightning(in context: CGContext, radius: CGFloat, t: CGFloat, pose: NeonKineticPhysics.Pose,
                               alphaMaskOnly: Bool) {
        let alpha = pose.alpha
        let energy = max(0, min(1, event.energy))
        let elapsed = Double(t) * Self.duration
        let s = radius * 1.02
        let seedMix = Int(truncatingIfNeeded: NeonKineticPhysics.mixSeed(event.seed, 0xA511E9B3))

        // Discrete restrike cadence: geometry stays taut and motionless between sharp electric jumps
        let strikeIndex: Int
        let localU: CGFloat
        if t < 0.24 {
            strikeIndex = 0; localU = t / 0.24
        } else if t < 0.48 {
            strikeIndex = 1; localU = (t - 0.24) / 0.24
        } else if t < 0.72 {
            strikeIndex = 2; localU = (t - 0.48) / 0.24
        } else {
            strikeIndex = 3; localU = (t - 0.72) / 0.28
        }

        // Faster stroke propagates the leader downward even more explosively
        let leaderWindow = max(0.055, 0.105 - 0.040 * energy)
        let strikeReach = min(1, t / leaderWindow)
        let restrikeFlash = pow(max(0, 1 - localU * 3.4), 2)
        // High-frequency stepped electrical strobe (crisp voltage crackle, never sinusoidal wave)
        let strobeStep = Int(t * 54) &+ (abs(seedMix) % 3)
        let strobe: CGFloat = strobeStep.isMultiple(of: 3) ? 1.0 : (strobeStep % 3 == 1 ? 0.84 : 0.95)
        let boltAlpha = min(1, alpha * strobe * (0.88 + 0.22 * restrikeFlash + 0.08 * pose.flashBoost))

        // Crisp electric atmosphere flash centered on the discharge corridor
        let primaryElectric = alphaMaskOnly ? Self.maskWhite : spectral(0.08)
        let secondaryElectric = alphaMaskOnly ? Self.maskWhite : spectral(0.34)
        let tertiaryElectric = alphaMaskOnly ? Self.maskWhite : spectral(0.72)
        MBVolumetricLight.drawVolumetricBloom(
            at: .zero, radius: radius * (1.02 + 0.18 * restrikeFlash + 0.08 * energy),
            color: secondaryElectric,
            alpha: alpha * (0.28 + 0.28 * restrikeFlash), coreBoost: 0.45,
            theme: theme, alphaMaskOnly: alphaMaskOnly, in: context
        )

        // Subtle discrete vertex jump per restrike so each re-ignition snaps onto a fresh sharp channel
        func restrikeOffset(_ slot: Int, scale: CGFloat) -> CGPoint {
            let base = seedMix &+ strikeIndex &* 97 &+ slot &* 31
            return CGPoint(x: Self.signedHash(base &+ 5) * scale,
                           y: Self.signedHash(base &+ 19) * scale)
        }
        let j0 = restrikeOffset(0, scale: s * 0.045)
        let j1 = restrikeOffset(1, scale: s * 0.065)
        let j2 = restrikeOffset(2, scale: s * 0.065)
        let j3 = restrikeOffset(3, scale: s * 0.045)

        let baseAnchors: [CGPoint]
        if event.anchorPoints.count == 4 {
            // Snap directly onto the user's drawn 4-vertex Z-bolt proportions.
            let scaleA = s * 0.84
            baseAnchors = event.anchorPoints.map { pt in
                Self.clampPoint(CGPoint(x: pt.x * scaleA, y: pt.y * scaleA), maxRadius: s * 0.94)
            }
        } else {
            let mirrorX: CGFloat = (event.seed != 0 && event.direction == .counterClockwise) ? -1 : 1
            let canonical: [CGPoint] = [
                CGPoint(x: -s * 0.44 * mirrorX, y:  s * 0.88),
                CGPoint(x:  s * (0.34 + randSigned(201) * 0.08) * mirrorX, y:  s * (0.18 + randSigned(202) * 0.08)),
                CGPoint(x: -s * (0.28 + randSigned(203) * 0.08) * mirrorX, y: -s * (0.08 + randSigned(204) * 0.08)),
                CGPoint(x:  s * 0.46 * mirrorX, y: -s * 0.88),
            ]
            let rot = event.angle + randSigned(205) * 0.14
            let cr = cos(rot)
            let sr = sin(rot)
            baseAnchors = canonical.map { p in
                CGPoint(x: p.x * cr - p.y * sr, y: p.x * sr + p.y * cr)
            }
        }
        let anchors: [CGPoint] = [
            Self.clampPoint(CGPoint(x: baseAnchors[0].x + j0.x, y: baseAnchors[0].y + j0.y), maxRadius: s * 0.98),
            Self.clampPoint(CGPoint(x: baseAnchors[1].x + j1.x, y: baseAnchors[1].y + j1.y), maxRadius: s * 0.98),
            Self.clampPoint(CGPoint(x: baseAnchors[2].x + j2.x, y: baseAnchors[2].y + j2.y), maxRadius: s * 0.98),
            Self.clampPoint(CGPoint(x: baseAnchors[3].x + j3.x, y: baseAnchors[3].y + j3.y), maxRadius: s * 0.98),
        ]

        var mainArc: [CGPoint] = []
        var segmentIndices: [Int] = [0]
        let jaggedAmp = s * (0.135 + 0.035 * energy)
        for seg in 0..<(anchors.count - 1) {
            let sub = Self.sharpLightningBolt(
                from: anchors[seg], to: anchors[seg + 1],
                seed: seedMix &+ strikeIndex &* 211 &+ seg &* 53 &+ 11,
                amplitude: jaggedAmp, depth: 4
            )
            if !mainArc.isEmpty { mainArc.removeLast() }
            mainArc.append(contentsOf: sub)
            segmentIndices.append(mainArc.count - 1)
        }

        let visibleCount = max(2, Int(ceil(CGFloat(mainArc.count) * strikeReach)))
        let visibleMain = Array(mainArc.prefix(visibleCount))

        // Airy atmospheric shadow underlay outside additive layer so lightning stays crisp on white backgrounds
        context.saveGState()
        context.setLineJoin(.miter)
        context.setMiterLimit(2.6)
        context.setLineCap(.round)
        context.setShadow(offset: .zero, blur: 10,
                          color: secondaryElectric.withAlphaComponent(boltAlpha * 0.62).cgColor)
        context.setStrokeColor(secondaryElectric.withAlphaComponent(boltAlpha * 0.22).cgColor)
        context.setLineWidth(1.8)
        let underlayPath = CGMutablePath()
        underlayPath.move(to: visibleMain[0])
        for pt in visibleMain.dropFirst() { underlayPath.addLine(to: pt) }
        context.addPath(underlayPath)
        context.strokePath()
        context.restoreGState()

        let layerBounds = CGRect(x: -radius * 1.58, y: -radius * 1.58,
                                 width: radius * 3.16, height: radius * 3.16)
        context.saveGState()
        context.beginTransparencyLayer(in: layerBounds, auxiliaryInfo: nil)
        context.setBlendMode(.plusLighter)

        // 1) Secondary fine Tesla corona arc arcing across the middle corridor
        if strikeReach > 0.65 {
            let coronaStart = mainArc[min(mainArc.count - 1, max(1, segmentIndices[1] / 2))]
            let coronaEnd = mainArc[min(mainArc.count - 1, (segmentIndices[2] + segmentIndices[3]) / 2)]
            let coronaPts = Self.sharpLightningBolt(
                from: coronaStart, to: coronaEnd,
                seed: seedMix &+ strikeIndex &* 313 &+ 77,
                amplitude: s * 0.22, depth: 4
            )
            MBVolumetricLight.drawElectricBolt(
                points: coronaPts, width: 0.90, taper: .bothEnds,
                color: tertiaryElectric, alpha: boltAlpha * 0.54,
                glowBlur: 7, theme: theme, alphaMaskOnly: alphaMaskOnly, in: context
            )
        }

        // 2) Main razor-sharp high-voltage discharge channel tapering cleanly to needle tips
        MBVolumetricLight.drawElectricBolt(
            points: visibleMain, width: 1.85 + 0.55 * restrikeFlash, taper: .bothEnds,
            color: primaryElectric, alpha: boltAlpha,
            glowBlur: 11, theme: theme, alphaMaskOnly: alphaMaskOnly, in: context
        )

        // 3) Five-to-six sharp branching forks oriented relative to real channel segments (+ unique seed variation)
        let bend1 = mainArc[min(mainArc.count - 1, segmentIndices[1])]
        let bend2 = mainArc[min(mainArc.count - 1, segmentIndices[2])]
        let branchMaxR = s * 1.18
        func segFrame(_ seg: Int, frac: CGFloat, side: CGFloat, len: CGFloat, sweep: CGFloat) -> (origin: CGPoint, end: CGPoint) {
            let i0 = segmentIndices[seg]
            let i1 = segmentIndices[seg + 1]
            let clampedF = max(0.05, min(0.95, frac))
            let idx = min(mainArc.count - 1, i0 + Int(CGFloat(i1 - i0) * clampedF))
            let origin = mainArc[idx]
            let dir = CGPoint(x: anchors[seg + 1].x - anchors[seg].x, y: anchors[seg + 1].y - anchors[seg].y)
            let dLen = max(1, hypot(dir.x, dir.y))
            let tx = dir.x / dLen
            let ty = dir.y / dLen
            let nx = -ty * side
            let ny =  tx * side
            let angleVec = CGPoint(x: tx * cos(sweep) + nx * sin(sweep), y: ty * cos(sweep) + ny * sin(sweep))
            let rawEnd = CGPoint(x: origin.x + angleVec.x * len, y: origin.y + angleVec.y * len)
            return (origin, Self.clampPoint(rawEnd, maxRadius: branchMaxR))
        }
        let branchTemplates: [(seg: Int, frac: CGFloat, side: CGFloat, gate: CGFloat, len: CGFloat, hue: CGFloat, width: CGFloat)] = [
            (0, 0.50 + randSigned(210) * 0.16,  1, 0.24, s * (0.34 + 0.10 * randUnit(211)), 0.12, 1.10),
            (0, 0.94,                          -1, 0.36, s * (0.40 + 0.12 * randUnit(212)), 0.72, 1.28),
            (1, 0.48 + randSigned(213) * 0.18,  1, 0.52, s * (0.36 + 0.12 * randUnit(214)), 0.16, 1.08),
            (1, 0.94,                          -1, 0.64, s * (0.42 + 0.10 * randUnit(215)), 0.78, 1.22),
            (2, 0.52 + randSigned(216) * 0.16,  1, 0.80, s * (0.32 + 0.10 * randUnit(217)), 0.14, 0.98),
        ]
        for (bIdx, tmpl) in branchTemplates.enumerated() where strikeReach >= tmpl.gate {
            let sweep: CGFloat = 0.62 + randSigned(220 + bIdx) * 0.32
            let frame = segFrame(tmpl.seg, frac: tmpl.frac, side: tmpl.side, len: tmpl.len * (0.86 + 0.24 * energy), sweep: sweep)
            let bSeed = seedMix &+ strikeIndex &* 193 &+ bIdx &* 47 &+ 41
            let pts = Self.sharpLightningBolt(
                from: frame.origin, to: frame.end,
                seed: bSeed, amplitude: s * 0.095, depth: 3
            )
            MBVolumetricLight.drawElectricBolt(
                points: pts, width: tmpl.width, taper: .tip,
                color: spectral(tmpl.hue),
                alpha: boltAlpha * 0.86, glowBlur: 7, theme: theme, alphaMaskOnly: alphaMaskOnly, in: context
            )
            if (bIdx == 1 || bIdx == 3 || (energy > 0.75 && bIdx == 2)), pts.count >= 5 {
                let twigRoot = pts[pts.count / 2]
                let bx = frame.end.x - frame.origin.x
                let by = frame.end.y - frame.origin.y
                let twigRot: CGFloat = (bIdx == 1 ? -0.68 : 0.68) + randSigned(230 + bIdx) * 0.28
                let ct = cos(twigRot), st = sin(twigRot)
                let rawTwig = CGPoint(
                    x: twigRoot.x + (bx * ct - by * st) * 0.56,
                    y: twigRoot.y + (bx * st + by * ct) * 0.56
                )
                let twigPts = Self.sharpLightningBolt(
                    from: twigRoot, to: Self.clampPoint(rawTwig, maxRadius: branchMaxR),
                    seed: seedMix &+ strikeIndex &* 257 &+ bIdx &* 83,
                    amplitude: s * 0.055, depth: 2
                )
                MBVolumetricLight.drawElectricBolt(
                    points: twigPts, width: 0.75, taper: .tip,
                    color: primaryElectric,
                    alpha: boltAlpha * 0.72, glowBlur: 5, theme: theme, alphaMaskOnly: alphaMaskOnly, in: context
                )
            }
        }

        // 4) Crisp compact impact glints at the two primary bends (keeps sharp corners razor-visible)
        if strikeReach >= 0.36 {
            MBVolumetricLight.drawAnamorphicFlare(
                at: bend1, radius: radius * (0.32 + 0.14 * restrikeFlash), angle: -0.20,
                color: primaryElectric, alpha: boltAlpha * 0.82,
                theme: theme, alphaMaskOnly: alphaMaskOnly, in: context
            )
        }
        if strikeReach >= 0.64 {
            MBVolumetricLight.drawAnamorphicFlare(
                at: bend2, radius: radius * (0.26 + 0.12 * restrikeFlash), angle: 0.30,
                color: tertiaryElectric, alpha: boltAlpha * 0.72,
                theme: theme, alphaMaskOnly: alphaMaskOnly, in: context
            )
        }

        if strikeReach >= 0.94 {
            MBVolumetricLight.drawAnamorphicFlare(
                at: anchors[3], radius: radius * (0.20 + 0.10 * restrikeFlash), angle: event.angle,
                color: primaryElectric, alpha: boltAlpha * 0.62,
                theme: theme, alphaMaskOnly: alphaMaskOnly, in: context
            )
        }

        context.endTransparencyLayer()
        context.restoreGState()

        // 5) Ballistic electric sparks snapping off the discharge nodes with gravity & drag
        let sparkCount = 8 + Int((energy * 4.0).rounded())
        let sparkMaxR = radius * 1.46
        for idx in 0..<sparkCount {
            let slot = 260 + idx * 4
            let origin: CGPoint
            switch idx % 3 {
            case 0: origin = bend1
            case 1: origin = bend2
            default: origin = anchors[3]
            }
            let angle = CGFloat(idx) * (2 * .pi / CGFloat(sparkCount)) + 0.25 + randSigned(slot) * 0.65
            let speed = (65 + 75 * energy) * (0.65 + 0.55 * randUnit(slot + 1))
            let delay = Double(idx % 3) * 0.025
            guard let sp = NeonKineticPhysics.ballisticSpark(
                origin: origin, initialVelocity: CGPoint(x: cos(angle) * speed, y: sin(angle) * speed),
                elapsed: elapsed - delay, drag: 4.5, gravity: -135, swirl: 0, trailDt: 0.022, lifetime: 0.85
            ) else { continue }
            let pos = Self.clampPoint(sp.position, maxRadius: sparkMaxR)
            let prev = Self.clampPoint(sp.previousPosition, maxRadius: sparkMaxR)
            let sparkHue: CGFloat = idx.isMultiple(of: 2) ? 0.10 : 0.82
            MBVolumetricLight.drawSparkStreak(
                from: prev, to: pos, size: 0.95 + 0.30 * randUnit(slot + 2),
                color: spectral(sparkHue),
                alpha: alpha * sp.alpha * 0.92,
                rotation: sp.angle,
                spriteMask: trailAppearance.spriteMask,
                tintedSprite: trailAppearance.tintedSprite(forSpectrum: sparkHue),
                theme: theme,
                alphaMaskOnly: alphaMaskOnly,
                in: context
            )
        }
    }

    // MARK: - 4. Star (Celestial Volumetric Starburst & Flying Aurora Petals)

    private func drawStar(in context: CGContext, radius: CGFloat, t: CGFloat, pose: NeonKineticPhysics.Pose,
                          alphaMaskOnly: Bool) {
        let alpha = pose.alpha
        let energy = max(0, min(1, event.energy))
        let elapsed = Double(t) * Self.duration
        let spinSign: CGFloat = event.direction == .clockwise ? -1 : 1
        context.saveGState()
        // Align with drawn star orientation and carry damped rotational inertia.
        let kineticSpin = event.angle + spinSign * (t - 0.30) * (0.36 + 0.20 * energy) + pose.spin * 0.28
        context.rotate(by: kineticSpin)

        // Luminous volumetric nebula core + soft expanding shockwave halo
        MBVolumetricLight.drawVolumetricBloom(
            at: .zero, radius: radius * (1.18 + 0.12 * pose.flashBoost),
            color: spectral(0.45 + 0.25 * t),
            alpha: alpha * 0.62, coreBoost: 0.65, theme: theme, alphaMaskOnly: alphaMaskOnly, in: context
        )
        MBVolumetricLight.drawVolumetricRingWave(
            center: .zero, radius: radius * (0.54 + 0.50 * t), bandWidth: radius * 0.24,
            color: spectral(0.72), alpha: alpha * max(0, (1 - t * 0.85)) * (0.58 + 0.14 * energy),
            theme: theme, alphaMaskOnly: alphaMaskOnly, in: context
        )

        let layerBounds = CGRect(x: -radius * 1.62, y: -radius * 1.62,
                                 width: radius * 3.24, height: radius * 3.24)
        context.saveGState()
        context.beginTransparencyLayer(in: layerBounds, auxiliaryInfo: nil)
        context.setBlendMode(.plusLighter)

        // Five gracefully curved flying aurora ribbons blooming outward into a celestial 5-fold star
        for arm in 0..<5 {
            let armLenScale = 0.92 + 0.16 * randUnit(310 + arm)
            let swirlJitter = 0.22 + randSigned(320 + arm) * 0.08
            let baseAngle = CGFloat.pi / 2 + CGFloat(arm) * (2 * .pi / 5) + randSigned(330 + arm) * 0.04
            let steps = 20
            var pts: [CGPoint] = []
            var widths: [CGFloat] = []
            var alphas: [CGFloat] = []
            let swirlDir: CGFloat = arm.isMultiple(of: 2) ? spinSign : -spinSign
            for i in 0...steps {
                let u = CGFloat(i) / CGFloat(steps)
                let dist = radius * (0.10 + 1.04 * u) * armLenScale * (0.86 + 0.16 * sin(t * .pi))
                let curve = swirlDir * swirlJitter * sin(u * .pi) + spinSign * 0.14 * u * u
                let a = baseAngle + curve
                pts.append(CGPoint(x: cos(a) * dist, y: sin(a) * dist))
                widths.append(max(0.2, 3.6 * sin(u * .pi) * pow(1 - u * 0.55, 1.1)))
                alphas.append(alpha * sin(min(1, u * 1.1) * .pi) * (1 - u * 0.35))
            }
            let armHue: CGFloat = arm.isMultiple(of: 2) ? 0.14 : 0.78
            MBVolumetricLight.drawTaperedSilkRibbon(
                points: pts, widths: widths, alphas: alphas,
                colorForFraction: { u in spectral(max(0, min(1, armHue + u * 0.22))) },
                coreMix: 0.70, glowBlur: 9, theme: theme, alphaMaskOnly: alphaMaskOnly, in: context
            )
        }

        // Cinema 5-way optical starburst flare with incandescent white-hot supernova heart
        MBVolumetricLight.drawAnamorphicFlare(
            at: .zero, radius: radius * (0.70 + 0.14 * energy), angle: 0,
            color: spectral(0.08), alpha: alpha * 0.95, theme: theme, alphaMaskOnly: alphaMaskOnly, in: context
        )
        MBVolumetricLight.drawAnamorphicFlare(
            at: .zero, radius: radius * (0.52 + 0.12 * energy), angle: .pi / 2.5,
            color: spectral(0.92), alpha: alpha * 0.62, theme: theme, alphaMaskOnly: alphaMaskOnly, in: context
        )

        context.endTransparencyLayer()
        context.restoreGState()

        // Ballistic stardust motes bursting outward with gentle spin swirl & gravity
        let moteCount = 8 + Int((energy * 4.0).rounded())
        let moteMaxR = radius * 1.46
        for tip in 0..<moteCount {
            let slot = 350 + tip * 4
            let angle = CGFloat(tip) * (2 * .pi / CGFloat(moteCount)) + 0.22 + randSigned(slot) * 0.28
            let startR = radius * (0.48 + 0.16 * randUnit(slot + 1))
            let origin = CGPoint(x: cos(angle) * startR, y: sin(angle) * startR)
            let speed = (58 + 56 * energy) * (0.68 + 0.52 * randUnit(slot + 2))
            guard let sp = NeonKineticPhysics.ballisticSpark(
                origin: origin, initialVelocity: CGPoint(x: cos(angle) * speed, y: sin(angle) * speed),
                elapsed: elapsed, drag: 3.2, gravity: -68, swirl: spinSign * 1.4, trailDt: 0.026, lifetime: 1.15
            ) else { continue }
            let pos = Self.clampPoint(sp.position, maxRadius: moteMaxR)
            let prev = Self.clampPoint(sp.previousPosition, maxRadius: moteMaxR)
            let tipHue: CGFloat = tip.isMultiple(of: 2) ? 0.14 : 0.86
            MBVolumetricLight.drawSparkStreak(
                from: prev, to: pos, size: 1.25 + 0.35 * randUnit(slot + 3),
                color: spectral(tipHue),
                alpha: alpha * sp.alpha * 0.90,
                rotation: sp.angle,
                spriteMask: trailAppearance.spriteMask,
                tintedSprite: trailAppearance.tintedSprite(forSpectrum: tipHue),
                theme: theme,
                alphaMaskOnly: alphaMaskOnly,
                in: context
            )
        }
        context.restoreGState()
    }

    /// Deterministic integer hash in [-1, 1] for crisp, motionless high-voltage geometry per strike.
    private static func signedHash(_ input: Int) -> CGFloat {
        var x = UInt32(bitPattern: Int32(truncatingIfNeeded: input))
        x = (x ^ 61) ^ (x >> 16)
        x = x &+ (x << 3)
        x = x ^ (x >> 4)
        x = x &* 0x27d4eb2d
        x = x ^ (x >> 15)
        let unit = CGFloat(x & 0xFFFF) / 32767.5 - 1.0
        return unit
    }

    /// Generates a crisp, angular electric discharge polyline using discrete integer hashing
    /// (zero continuous time wobble) and uneven split ratios for authentic lightning kinks.
    private static func sharpLightningBolt(from a: CGPoint, to b: CGPoint, seed: Int,
                                           amplitude: CGFloat, depth: Int) -> [CGPoint] {
        var pts = [a, b]
        var amp = amplitude
        for level in 0..<depth {
            var next: [CGPoint] = [pts[0]]
            next.reserveCapacity(pts.count * 2)
            for idx in 0..<(pts.count - 1) {
                let p0 = pts[idx]
                let p1 = pts[idx + 1]
                let dx = p1.x - p0.x
                let dy = p1.y - p0.y
                let len = max(1, hypot(dx, dy))
                let nx = -dy / len
                let ny =  dx / len
                let rawH = signedHash(seed &* 73 &+ level &* 197 &+ idx &* 41)
                // Push displacement away from zero so kinks read crisp and jagged rather than gently curved
                let kink = (rawH >= 0 ? 1 : -1) * (0.34 + 0.66 * abs(rawH))
                let split = 0.5 + signedHash(seed &* 131 &+ level &* 59 &+ idx &* 83) * 0.11
                let mid = CGPoint(x: p0.x + dx * split + nx * kink * amp,
                                  y: p0.y + dy * split + ny * kink * amp)
                next.append(mid)
                next.append(p1)
            }
            pts = next
            amp *= 0.54
        }
        return pts
    }
}

/// Manages short-lived click-through screen-anchored neon gesture effects.
/// Zero windows and zero display links exist while idle.
final class MBNeonEffectOverlay {
    private final class DisplayLinkProxy: NSObject {
        weak var owner: MBNeonEffectOverlay?
        var id: UUID
        init(owner: MBNeonEffectOverlay, id: UUID) {
            self.owner = owner
            self.id = id
        }
        @objc func step(_ link: CADisplayLink) {
            owner?.tick(id: id)
        }
    }

    private final class ActiveEffect {
        let id = UUID()
        let panel: NSPanel
        let view: MBNeonEffectView
        let screenFrame: CGRect
        let startedAt: TimeInterval
        var displayLink: CADisplayLink?
        var proxy: DisplayLinkProxy?

        init(panel: NSPanel, view: MBNeonEffectView, screenFrame: CGRect, startedAt: TimeInterval) {
            self.panel = panel
            self.view = view
            self.screenFrame = screenFrame
            self.startedAt = startedAt
        }
    }

    private static let maxConcurrent = 3
    private var effects: [ActiveEffect] = []

    var trailAppearance: MBCursorTrailAppearance = .defaultSystem {
        didSet {
            for effect in effects {
                effect.view.trailAppearance = trailAppearance
            }
        }
    }

    var activeCount: Int { effects.count }
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    static func panelFrame(for event: NeonGestureEvent, in screenFrame: CGRect) -> CGRect {
        guard [event.center.x, event.center.y, event.radius,
               screenFrame.minX, screenFrame.minY, screenFrame.width, screenFrame.height].allSatisfy(\.isFinite),
              screenFrame.width > 0, screenFrame.height > 0 else {
            return .zero
        }
        let desired = max(168, min(240, event.radius * 2.8))
        let size = min(desired.rounded(), floor(min(screenFrame.width, screenFrame.height)))
        let maxX = screenFrame.maxX - size
        let maxY = screenFrame.maxY - size
        let x = min(max((event.center.x - size / 2).rounded(), ceil(screenFrame.minX)), floor(maxX))
        let y = min(max((event.center.y - size / 2).rounded(), ceil(screenFrame.minY)), floor(maxY))
        return CGRect(x: x, y: y, width: size, height: size)
    }

    func trigger(_ event: NeonGestureEvent, in screenFrame: CGRect,
                 runtimeAllowed: Bool, reducedMotion: Bool) {
        guard runtimeAllowed, !reducedMotion,
              NSApp != nil, NSApp.activationPolicy() != .prohibited else { return }
        let frame = Self.panelFrame(for: event, in: screenFrame)
        guard frame.width > 10, frame.height > 10 else { return }

        while effects.count >= Self.maxConcurrent {
            finish(id: effects[0].id)
        }

        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        // Keep decorative cursor flashes excluded from macOS screenshots and capture utilities.
        panel.sharingType = .none
        panel.identifier = PointeEnvironment.privateOverlayID
        panel.isExcludedFromWindowsMenu = true

        let view = MBNeonEffectView(
            frame: CGRect(origin: .zero, size: frame.size),
            event: event,
            trailAppearance: trailAppearance
        )
        panel.contentView = view
        panel.orderFrontRegardless()

        let active = ActiveEffect(panel: panel, view: view, screenFrame: screenFrame, startedAt: now)
        let proxy = DisplayLinkProxy(owner: self, id: active.id)
        let link = view.displayLink(target: proxy, selector: #selector(DisplayLinkProxy.step(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        active.proxy = proxy
        active.displayLink = link
        effects.append(active)
    }

    func ownsWindow(_ window: NSWindow) -> Bool {
        effects.contains { $0.panel === window }
    }

    func refreshSharingType() {
        for effect in effects {
            effect.panel.sharingType = .none
        }
    }

    func cancelAll() {
        for effect in effects {
            effect.displayLink?.invalidate()
            effect.displayLink = nil
            effect.view.deactivateBackdrop()
            effect.panel.orderOut(nil)
        }
        effects.removeAll()
    }

    private func tick(id: UUID) {
        guard let effect = effects.first(where: { $0.id == id }) else { return }
        let elapsed = max(0, now - effect.startedAt)
        let progress = CGFloat(elapsed / MBNeonEffectView.duration)
        if progress >= 1.0 {
            finish(id: id)
            return
        }
        effect.view.progress = progress
        let pose = NeonKineticPhysics.evaluate(for: effect.view.event, progress: progress, duration: MBNeonEffectView.duration)
        if hypot(pose.drift.x, pose.drift.y) > 0.25 {
            let size = effect.panel.frame.width
            let sf = effect.screenFrame
            let cx = effect.view.event.center.x + pose.drift.x
            let cy = effect.view.event.center.y + pose.drift.y
            let nextOrigin = CGPoint(
                x: min(max((cx - size / 2).rounded(), ceil(sf.minX)), floor(sf.maxX - size)),
                y: min(max((cy - size / 2).rounded(), ceil(sf.minY)), floor(sf.maxY - size))
            )
            if nextOrigin != effect.panel.frame.origin {
                effect.panel.setFrameOrigin(nextOrigin)
            }
        }
    }

    private func finish(id: UUID) {
        guard let index = effects.firstIndex(where: { $0.id == id }) else { return }
        let effect = effects.remove(at: index)
        effect.displayLink?.invalidate()
        effect.displayLink = nil
        effect.view.deactivateBackdrop()
        effect.panel.orderOut(nil)
    }

    deinit {
        cancelAll()
    }

    // MARK: - Headless snapshot & isolation verification

    static func makeSnapshot() -> NSView {
        let kinds = NeonGestureKind.allCases
        let titles: [NeonGestureKind: String] = [
            .portal: "Портал (3 круга)",
            .infinity: "Бесконечность (∞)",
            .lightning: "Молния (Z)",
            .star: "Звезда (★)",
        ]
        let tileSize = 196
        let canvas = NSView(frame: CGRect(x: 0, y: 0, width: tileSize * kinds.count, height: tileSize * 2))
        for row in 0..<2 {
            let light = row == 0
            for (col, kind) in kinds.enumerated() {
                let tile = NSView(frame: CGRect(x: col * tileSize, y: row * tileSize, width: tileSize, height: tileSize))
                tile.wantsLayer = true
                tile.layer?.backgroundColor = (light ? NSColor.white : NSColor(white: 0.08, alpha: 1)).cgColor
                canvas.addSubview(tile)

                let event = NeonGestureEvent(kind: kind, center: .zero, radius: 64,
                                             direction: .counterClockwise, timestamp: 0)
                let effectView = MBNeonEffectView(frame: CGRect(x: 8, y: 24, width: tileSize - 16, height: tileSize - 28),
                                                  event: event)
                effectView.progress = 0.34
                tile.addSubview(effectView)

                let label = NSTextField(labelWithString: titles[kind] ?? kind.rawValue)
                label.font = .systemFont(ofSize: 11, weight: .medium)
                label.textColor = light ? .black : .white
                label.alignment = .center
                label.frame = CGRect(x: 6, y: 6, width: CGFloat(tileSize - 12), height: 16)
                tile.addSubview(label)
            }
        }
        return canvas
    }

    static func makeShakeLocatorSnapshot() -> NSView {
        let tileW = 380
        let tileH = 340
        let canvas = NSView(frame: CGRect(x: 0, y: 0, width: tileW * 2, height: tileH))
        let viewport = CGRect(x: -500, y: -500, width: 1000, height: 1000)
        func scaled(_ s: CGFloat) -> [CGPoint] {
            CursorView.emitterEdge(radius: CursorView.emitterRadius(for: .standard, hasCustomPack: false, shakeScale: s))
        }
        var trail = NeonCursorTrail()
        let waypoints: [(CGPoint, CGFloat)] = [
            (CGPoint(x: -115, y: -12), 1.4),
            (CGPoint(x: -42, y: 22), 2.3),
            (CGPoint(x: -98, y: -18), 3.1),
            (CGPoint(x: 0, y: 0), 3.8),
        ]
        for (i, item) in waypoints.enumerated() {
            trail.record(position: item.0, edge: scaled(item.1), visibleFrame: viewport, now: Double(i) * 0.032)
        }
        let nodes = trail.renderPoints(relativeTo: .zero, now: 3 * 0.032)
        let anchor = CGPoint(x: -44, y: 2)
        let waves: [NeonShakeLocator.Wave] = [
            .init(id: 1, progress: 0.24, radius: 132, alpha: 0.90, center: anchor),
            .init(id: 2, progress: 0.56, radius: 74, alpha: 0.98, center: anchor),
            .init(id: 3, progress: 0.84, radius: 22, alpha: 0.92, center: anchor),
        ]
        let flashes: [NeonLightFlashEmitter.Flash] = [
            .init(position: CGPoint(x: -42, y: 22), angle: -0.35, intensity: 0.85,
                  radius: 44, hue: 0.18, progress: 0.25, alpha: 0.72),
        ]
        let sparks: [NeonLightFlashEmitter.Spark] = [
            .init(position: CGPoint(x: -68, y: 46), previousPosition: CGPoint(x: -54, y: 34), alpha: 0.88, hue: 0.15, size: 2.2),
            .init(position: CGPoint(x: 56, y: -38), previousPosition: CGPoint(x: 42, y: -28), alpha: 0.82, hue: 0.82, size: 2.0),
            .init(position: CGPoint(x: -88, y: -44), previousPosition: CGPoint(x: -74, y: -34), alpha: 0.75, hue: 0.45, size: 1.8),
            .init(position: CGPoint(x: 48, y: 52), previousPosition: CGPoint(x: 36, y: 40), alpha: 0.84, hue: 0.72, size: 2.1),
        ]

        for col in 0..<2 {
            let light = col == 1
            let tile = NSView(frame: CGRect(x: col * tileW, y: 0, width: tileW, height: tileH))
            tile.wantsLayer = true
            tile.layer?.masksToBounds = true
            tile.layer?.backgroundColor = (light ? NSColor.white : NSColor(white: 0.08, alpha: 1)).cgColor
            canvas.addSubview(tile)

            let view = MBNeonTrailView(frame: CGRect(x: 0, y: 24, width: tileW, height: tileH - 24))
            view.update(nodes: nodes, headOffset: CGPoint(x: 24, y: 0), currentEdge: scaled(3.8),
                        locatorWaves: waves, flashes: flashes, sparks: sparks,
                        phase: 1.4, hueShift: 0.25, visibility: 1.0, panelMoved: true)
            tile.addSubview(view)

            let label = NSTextField(labelWithString: light ? "Тряска: объёмный свет (светлый фон)" : "Тряска: объёмные потоки + вспышка")
            label.font = .systemFont(ofSize: 11, weight: .medium)
            label.textColor = light ? .black : .white
            label.alignment = .center
            label.frame = CGRect(x: 10, y: 6, width: CGFloat(tileW - 20), height: 16)
            tile.addSubview(label)
        }
        return canvas
    }

    static func verifyIsolation() {
        MBCursorTrailAppearance.verifyInvariants()
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                MBAdaptiveBackdropController.verifyIsolation()
            }
        }

        let overlay = MBNeonEffectOverlay()
        let primary = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let external = CGRect(x: -1920, y: -120, width: 1920, height: 1080)

        let cornerEvent = NeonGestureEvent(kind: .portal, center: CGPoint(x: -1910, y: 950),
                                           radius: 70, direction: .clockwise, timestamp: 1)
        let clamped = panelFrame(for: cornerEvent, in: external)
        precondition(external.contains(clamped), "Effect panel must clamp inside negative-origin external screen: \(clamped)")
        precondition(clamped.width >= 150 && clamped.width <= 240)

        let halfPixelEdgeEvent = NeonGestureEvent(kind: .star, center: CGPoint(x: 1510, y: 980),
                                                  radius: 67.5, direction: .neutral, timestamp: 1)
        let clampedEdge = panelFrame(for: halfPixelEdgeEvent, in: primary)
        precondition(primary.contains(clampedEdge), "Half-pixel radius rounding must not exceed screen bounds: \(clampedEdge)")

        // Headless / reduced motion must never spawn live windows or display links.
        overlay.trigger(cornerEvent, in: primary, runtimeAllowed: false, reducedMotion: false)
        precondition(overlay.activeCount == 0, "Headless mode must never spawn effect panels")
        overlay.trigger(cornerEvent, in: primary, runtimeAllowed: true, reducedMotion: true)
        precondition(overlay.activeCount == 0, "Reduced Motion must suppress effect panels")

        // Verify all 4 icons render rich visible volumetric pixels cleanly inside bounds without border clipping.
        let side = 200
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let ctx = NSGraphicsContext(bitmapImageRep: bitmap) else {
            preconditionFailure("Effect bitmap unavailable")
        }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = ctx
        for kind in NeonGestureKind.allCases {
            let event = NeonGestureEvent(kind: kind, center: .zero, radius: 64,
                                         direction: .counterClockwise, timestamp: 0)
            let view = MBNeonEffectView(frame: CGRect(x: 0, y: 0, width: side, height: side), event: event)
            view.progress = 0.34
            ctx.cgContext.clear(view.bounds)
            view.draw(view.bounds)
            ctx.flushGraphics()
            var litPixels = 0
            for y in 0..<side {
                for x in 0..<side where (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.25 {
                    litPixels += 1
                }
            }
            precondition(litPixels > 180, "Volumetric gesture effect \(kind.rawValue) rendered too few visible pixels: \(litPixels)")
            for border in [0, side - 1] {
                for idx in stride(from: 0, to: side, by: 10) {
                    precondition((bitmap.colorAt(x: border, y: idx)?.alphaComponent ?? 1) < 0.08
                                 && (bitmap.colorAt(x: idx, y: border)?.alphaComponent ?? 1) < 0.08,
                                 "Volumetric gesture effect \(kind.rawValue) clipped at view border")
                }
            }
        }

        // Verify distinct kinetic seeds produce visibly distinct renders and remain unclipped inside 200x200.
        for kind in NeonGestureKind.allCases {
            var signatures: [[UInt8]] = []
            for variant in 0..<2 {
                let seed: UInt64 = variant == 0 ? 0x1111_2222 : 0x9999_AAAA
                let ev = NeonGestureEvent(
                    kind: kind, center: .zero, radius: 64,
                    direction: variant == 0 ? .counterClockwise : .clockwise,
                    timestamp: 0,
                    velocity: CGPoint(x: variant == 0 ? 1800 : -1600, y: variant == 0 ? 900 : -1100),
                    speed: 2200,
                    angle: variant == 0 ? 0.35 : -0.45,
                    energy: 0.95,
                    angularVelocity: variant == 0 ? 18 : -16,
                    aspect: variant == 0 ? 1.15 : 0.86,
                    seed: seed
                )
                let view = MBNeonEffectView(frame: CGRect(x: 0, y: 0, width: side, height: side), event: ev)
                view.progress = 0.28
                ctx.cgContext.clear(view.bounds)
                view.draw(view.bounds)
                ctx.flushGraphics()
                for border in [0, side - 1] {
                    for idx in stride(from: 0, to: side, by: 10) {
                        precondition((bitmap.colorAt(x: border, y: idx)?.alphaComponent ?? 1) < 0.08
                                     && (bitmap.colorAt(x: idx, y: border)?.alphaComponent ?? 1) < 0.08,
                                     "High-energy kinetic \(kind.rawValue) variant \(variant) clipped at view border")
                    }
                }
                var sig: [UInt8] = []
                for y in stride(from: 20, to: side - 20, by: 16) {
                    for x in stride(from: 20, to: side - 20, by: 16) {
                        let c = bitmap.colorAt(x: x, y: y)
                        sig.append(UInt8(min(255, Int((c?.alphaComponent ?? 0) * 255))))
                    }
                }
                signatures.append(sig)
            }
            let diff = zip(signatures[0], signatures[1]).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
            precondition(diff > 180, "Kinetic \(kind.rawValue) variants must render visibly distinct pixels (diff=\(diff))")
        }

        // Verify themed rendering (builtin.amanita) + alphaMaskOnly pure-white geometry output.
        if let amanita = BuiltinCursorPacks.pack(id: "builtin.amanita") {
            let amanitaAppearance = MBCursorTrailAppearance.make(for: amanita)
            let starEvent = NeonGestureEvent(kind: .star, center: .zero, radius: 64,
                                             direction: .counterClockwise, timestamp: 0)
            let themedView = MBNeonEffectView(
                frame: CGRect(x: 0, y: 0, width: side, height: side),
                event: starEvent,
                trailAppearance: amanitaAppearance
            )
            themedView.progress = 0.34
            ctx.cgContext.clear(themedView.bounds)
            themedView.draw(themedView.bounds)
            ctx.flushGraphics()
            var warmRedPixels = 0
            for y in 0..<side {
                for x in 0..<side {
                    if let c = bitmap.colorAt(x: x, y: y), c.alphaComponent > 0.25, c.redComponent > c.blueComponent + 0.1 {
                        warmRedPixels += 1
                    }
                }
            }
            precondition(warmRedPixels > 50, "Themed star effect for builtin.amanita must render warm pack colors: \(warmRedPixels)")

            // Verify alphaMaskOnly emits pure white (R == G == B) across bloom + mini-cursor spark.
            ctx.cgContext.clear(CGRect(x: 0, y: 0, width: side, height: side))
            MBVolumetricLight.drawVolumetricBloom(
                at: CGPoint(x: 70, y: 100), radius: 28,
                color: amanitaAppearance.spectralNSColor(0.5),
                alpha: 0.9, theme: amanitaAppearance.theme, alphaMaskOnly: true, in: ctx.cgContext
            )
            MBVolumetricLight.drawSparkStreak(
                from: CGPoint(x: 110, y: 95), to: CGPoint(x: 130, y: 105),
                size: 2.2, color: amanitaAppearance.spectralNSColor(0.3), alpha: 0.95,
                rotation: 0.4, spriteMask: amanitaAppearance.spriteMask,
                theme: amanitaAppearance.theme, alphaMaskOnly: true, in: ctx.cgContext
            )
            ctx.flushGraphics()
            var maskLit = 0
            for y in 0..<side {
                for x in 0..<side {
                    if let c = bitmap.colorAt(x: x, y: y), c.alphaComponent > 0.05 {
                        maskLit += 1
                        precondition(
                            abs(c.redComponent - c.greenComponent) < 0.03
                                && abs(c.greenComponent - c.blueComponent) < 0.03
                                && c.redComponent > 0.92,
                            "alphaMaskOnly pixel at (\(x),\(y)) was not pure white: r=\(c.redComponent) g=\(c.greenComponent) b=\(c.blueComponent)"
                        )
                    }
                }
            }
            precondition(maskLit > 100, "alphaMaskOnly primitives rendered too few mask pixels: \(maskLit)")
        }

        // Verify adaptive contrast split-seam rendering on MBNeonEffectView (builtin.swiss_mono).
        if let swissMono = BuiltinCursorPacks.pack(id: "builtin.swiss_mono") {
            let swissAppearance = MBCursorTrailAppearance.make(for: swissMono)
            let infinityEvent = NeonGestureEvent(kind: .infinity, center: .zero, radius: 64,
                                                 direction: .counterClockwise, timestamp: 0)
            let adaptiveView = MBNeonEffectView(
                frame: CGRect(x: 0, y: 0, width: side, height: side),
                event: infinityEvent,
                trailAppearance: swissAppearance
            )
            adaptiveView.progress = 0.34
            let midX = CGFloat(side) * 0.5
            adaptiveView.simulatedBackgroundLuminanceAt = { pt in pt.x < midX ? 0.08 : 0.95 }
            ctx.cgContext.clear(adaptiveView.bounds)
            adaptiveView.draw(adaptiveView.bounds)
            ctx.flushGraphics()

            precondition(!adaptiveView.isBackdropActiveForTesting,
                         "Isolated MBNeonEffectView must never activate runtime CABackdropLayer")

            var darkHalfBright = 0
            var lightHalfDark = 0
            for y in 0..<side {
                for x in 0..<side {
                    guard let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                          c.alphaComponent > 0.25,
                          abs(c.redComponent - c.blueComponent) < 0.12 else { continue }
                    let lum = 0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent
                    if CGFloat(x) < midX - 6 && lum > 0.70 {
                        darkHalfBright += 1
                    } else if CGFloat(x) > midX + 6 && lum < 0.30 {
                        lightHalfDark += 1
                    }
                }
            }
            precondition(darkHalfBright > 80, "Adaptive effect dark half must render bright pixels: \(darkHalfBright)")
            precondition(lightHalfDark > 80, "Adaptive effect light half must render dark pixels: \(lightHalfDark)")

            // Verify live-backdrop configure() failure falls through to CoreGraphics renderOfflineAdaptive.
            adaptiveView.forceLiveConfigureFailureForTesting = true
            defer { adaptiveView.forceLiveConfigureFailureForTesting = false }
            ctx.cgContext.clear(adaptiveView.bounds)
            adaptiveView.draw(adaptiveView.bounds)
            ctx.flushGraphics()
            precondition(!adaptiveView.isBackdropActiveForTesting,
                         "Failed live effect backdrop configure must remain inactive")
            var fallbackBright = 0
            var fallbackDark = 0
            for y in 0..<side {
                for x in 0..<side {
                    guard let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                          c.alphaComponent > 0.25,
                          abs(c.redComponent - c.blueComponent) < 0.12 else { continue }
                    let lum = 0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent
                    if CGFloat(x) < midX - 6 && lum > 0.70 { fallbackBright += 1 }
                    else if CGFloat(x) > midX + 6 && lum < 0.30 { fallbackDark += 1 }
                }
            }
            precondition(fallbackBright > 80 && fallbackDark > 80,
                         "Effect live configure failure must fall back to CoreGraphics: bright=\(fallbackBright) dark=\(fallbackDark)")
            adaptiveView.forceLiveConfigureFailureForTesting = false

            adaptiveView.simulatedBackgroundLuminanceAt = nil
            adaptiveView.deactivateBackdrop()
            precondition(!adaptiveView.isBackdropActiveForTesting,
                         "deactivateBackdrop() must leave effect backdrop inactive")
        }
    }
}

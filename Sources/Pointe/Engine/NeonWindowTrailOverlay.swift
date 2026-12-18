import AppKit
import PointeCore
import OSLog
import QuartzCore

/// Renders a continuous neon silhouette comet, lateral corner light-rails, subtle fast-motion
/// echo contours, and an exterior rim glow behind a dragged macOS window, with an interior
/// punch-out mask so the window's own content is never obscured.
final class MBNeonWindowTrailView: NSView {
    static let neonCyan = NSColor(srgbRed: 0.31, green: 0.86, blue: 0.97, alpha: 1)
    static let neonLavender = NSColor(srgbRed: 0.76, green: 0.57, blue: 1.0, alpha: 1)
    static let neonCore = NSColor(srgbRed: 0.92, green: 0.98, blue: 1.0, alpha: 1)
    static let windowCornerRadius: CGFloat = 12
    private static let maskWhite = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)

    var samples: [NeonWindowDragTrail.RenderSample] = []
    var currentWindowFrame: CGRect?
    var headIntensity: CGFloat = 0
    var hueShift: CGFloat = 0
    var screenOrigin: CGPoint = .zero
    var trailAppearance: MBCursorTrailAppearance = .defaultSystem {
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
    var onDraw: (() -> Void)?

    private var lastDirtyRect: CGRect = .null
    private let backdropController = MBAdaptiveBackdropController()

    var isBackdropActiveForTesting: Bool { backdropController.isActive }
    var forceLiveConfigureFailureForTesting: Bool {
        get { backdropController.forceConfigureFailureForTesting }
        set { backdropController.forceConfigureFailureForTesting = newValue }
    }

    override var isOpaque: Bool { false }

    private var shouldUseLiveAdaptiveBackdrop: Bool {
        trailAppearance.theme.mode == .adaptiveContrast
            && MBAdaptiveBackdropController.isRuntimeBackdropSupported
            && window != nil
            && simulatedBackgroundLuminanceAt == nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        syncBackingMode()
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
        } else if trailAppearance.theme.mode != .adaptiveContrast {
            backdropController.deactivateAndReleaseBuffers()
        } else {
            backdropController.deactivate()
        }
    }

    private func currentDirtyRect() -> CGRect {
        var worldRect = CGRect.null
        for sample in samples {
            worldRect = worldRect.union(sample.frame)
        }
        if let head = currentWindowFrame {
            worldRect = worldRect.union(head)
        }
        guard !worldRect.isNull else { return .null }
        return worldRect
            .offsetBy(dx: -screenOrigin.x, dy: -screenOrigin.y)
            .insetBy(dx: -54, dy: -54)
            .integral
            .intersection(bounds)
    }

    func update(samples: [NeonWindowDragTrail.RenderSample],
                currentWindowFrame: CGRect?,
                headIntensity: CGFloat,
                hueShift: CGFloat,
                screenOrigin: CGPoint,
                panelMoved: Bool) {
        self.samples = samples
        self.currentWindowFrame = currentWindowFrame
        self.headIntensity = headIntensity
        self.hueShift = hueShift
        self.screenOrigin = screenOrigin

        syncBackingMode()
        let currentDirty = currentDirtyRect()

        if panelMoved {
            needsDisplay = true
        } else {
            let combined = lastDirtyRect.union(currentDirty)
            if !combined.isNull && combined.width > 0 && combined.height > 0 {
                setNeedsDisplay(combined)
            }
        }
        lastDirtyRect = currentDirty
    }

    func clearDirtyTracking() {
        samples.removeAll()
        currentWindowFrame = nil
        headIntensity = 0
        lastDirtyRect = .null
        backdropController.deactivateAndReleaseBuffers()
    }

    override func draw(_ dirtyRect: NSRect) {
        let hasSamples = samples.count >= 2
        let localSamples = hasSamples ? samples.map { sample in
            NeonWindowDragTrail.RenderSample(
                frame: sample.frame.offsetBy(dx: -screenOrigin.x, dy: -screenOrigin.y),
                alpha: sample.alpha,
                arcFraction: sample.arcFraction,
                velocity: sample.velocity
            )
        } : []
        let headRect = hasSamples
            ? (currentWindowFrame ?? samples.last?.frame)?.offsetBy(dx: -screenOrigin.x, dy: -screenOrigin.y)
            : nil

        let shouldAttemptLiveBackdrop = shouldUseLiveAdaptiveBackdrop
            || (trailAppearance.theme.mode == .adaptiveContrast && backdropController.forceConfigureFailureForTesting)

        if shouldAttemptLiveBackdrop {
            guard hasSamples else {
                if let context = NSGraphicsContext.current?.cgContext {
                    context.clear(dirtyRect)
                }
                backdropController.deactivate()
                onDraw?()
                return
            }
            let backingScale = window?.backingScaleFactor ?? 2.0
            let scale = MBAdaptiveBackdropController.cappedWindowTrailScale(for: bounds, backingScale: backingScale)
            let theme = trailAppearance.theme
            let dirtyMaskRect = currentDirtyRect()
            let currentBounds = bounds
            let currentAppearance = trailAppearance
            let currentHeadIntensity = headIntensity
            let currentHueShift = hueShift
            if backdropController.renderLiveIfActive(
                on: self,
                dirtyRect: dirtyRect,
                theme: theme,
                bounds: currentBounds,
                scale: scale,
                maskDirtyRect: dirtyMaskRect,
                hasAccent: theme.accentPop != nil,
                drawMask: { maskCtx in
                    Self.drawWindowComet(samples: localSamples,
                                         headRect: headRect,
                                         headIntensity: currentHeadIntensity,
                                         hueShift: currentHueShift,
                                         bounds: currentBounds,
                                         trailAppearance: currentAppearance,
                                         alphaMaskOnly: true,
                                         in: maskCtx)
                },
                drawAccent: { accentCtx in
                    Self.drawWindowAccentGlints(samples: localSamples,
                                                headRect: headRect,
                                                headIntensity: currentHeadIntensity,
                                                bounds: currentBounds,
                                                trailAppearance: currentAppearance,
                                                in: accentCtx)
                }
            ) {
                onDraw?()
                return
            }
        }

        backdropController.deactivate()
        guard let context = NSGraphicsContext.current?.cgContext, hasSamples else {
            onDraw?()
            return
        }

        if trailAppearance.theme.mode == .adaptiveContrast {
            let theme = trailAppearance.theme
            let scale = MBAdaptiveBackdropController.cappedWindowTrailScale(
                for: bounds,
                backingScale: MBAdaptiveBackdropController.targetScale(for: context)
            )
            let currentBounds = bounds
            let currentAppearance = trailAppearance
            let currentHeadIntensity = headIntensity
            let currentHueShift = hueShift
            MBAdaptiveBackdropController.renderOfflineAdaptive(
                bounds: currentBounds,
                scale: scale,
                theme: theme,
                simulatedBackgroundLuminanceAt: simulatedBackgroundLuminanceAt,
                in: context,
                drawMask: { maskCtx in
                    Self.drawWindowComet(samples: localSamples,
                                         headRect: headRect,
                                         headIntensity: currentHeadIntensity,
                                         hueShift: currentHueShift,
                                         bounds: currentBounds,
                                         trailAppearance: currentAppearance,
                                         alphaMaskOnly: true,
                                         in: maskCtx)
                },
                drawAccent: theme.accentPop != nil ? { accentCtx in
                    Self.drawWindowAccentGlints(samples: localSamples,
                                                headRect: headRect,
                                                headIntensity: currentHeadIntensity,
                                                bounds: currentBounds,
                                                trailAppearance: currentAppearance,
                                                in: accentCtx)
                } : nil
            )
            onDraw?()
            return
        }

        Self.drawWindowComet(samples: localSamples,
                             headRect: headRect,
                             headIntensity: headIntensity,
                             hueShift: hueShift,
                             bounds: bounds,
                             trailAppearance: trailAppearance,
                             alphaMaskOnly: false,
                             in: context)
        onDraw?()
    }

    static func drawWindowComet(samples: [NeonWindowDragTrail.RenderSample],
                                headRect: CGRect?,
                                headIntensity: CGFloat,
                                hueShift: CGFloat,
                                bounds: CGRect,
                                trailAppearance: MBCursorTrailAppearance = .defaultSystem,
                                alphaMaskOnly: Bool = false,
                                in context: CGContext) {
        guard samples.count >= 2 else { return }
        let theme = trailAppearance.theme

        func neonColor(arcFraction: CGFloat) -> NSColor {
            if alphaMaskOnly { return maskWhite }
            // Luminous head stop right behind the moving window -> deeper tail stops into the wake.
            let spectrum = max(0, min(1, hueShift * 0.24 + (1 - arcFraction) * 0.78))
            return MBVolumetricLight.spectralColor(spectrum, theme: theme)
        }

        // Clip out the interior of the dragged window up front so CoreGraphics skips
        // rasterizing the large interior area across all wake, rail, flare, and halo passes.
        context.saveGState()
        if let head = headRect, head.width > 4, head.height > 4 {
            let radius = min(windowCornerRadius, min(head.width, head.height) * 0.25)
            let punchOut = head.insetBy(dx: 0.5, dy: 0.5)
            if punchOut.width > 2 && punchOut.height > 2 {
                let punchRadius = max(0, radius - 0.5)
                let exterior = CGMutablePath()
                exterior.addRect(bounds)
                exterior.addRoundedRect(in: punchOut, cornerWidth: punchRadius, cornerHeight: punchRadius)
                context.addPath(exterior)
                context.clip(using: .evenOdd)
            }
        }

        // 1) Volumetric translucent wake matching the exact rounded-rect silhouette of the window.
        struct WakeStrip {
            let path: CGPath
            let color: CGColor
        }
        let wakeClip = CGMutablePath()
        var strips: [WakeStrip] = []
        strips.reserveCapacity(samples.count * 2)

        for index in 1..<samples.count {
            let a = samples[index - 1]
            let b = samples[index]
            let dx = b.frame.minX - a.frame.minX
            let dy = b.frame.minY - a.frame.minY
            guard hypot(dx, dy) >= 0.15 else { continue }
            let delta = CGPoint(x: dx, y: dy)

            let deltaAlpha = abs(b.alpha - a.alpha)
            let substeps = max(1, min(4, Int(ceil(deltaAlpha / 0.032))))
            for s in 0..<substeps {
                let t0 = CGFloat(s) / CGFloat(substeps)
                let t1 = CGFloat(s + 1) / CGFloat(substeps)
                let midT = (t0 + t1) * 0.5
                let r0 = lerpRect(a.frame, b.frame, t: t0)
                let r1 = lerpRect(a.frame, b.frame, t: t1)
                let r = min(windowCornerRadius, min(r0.width, r0.height) * 0.25)

                let stripPath = CGMutablePath()
                stripPath.addRoundedRect(in: r0, cornerWidth: r, cornerHeight: r)
                stripPath.addRoundedRect(in: r1, cornerWidth: r, cornerHeight: r)
                if let tan0 = NeonWindowDragTrail.roundedSilhouetteTangents(for: r0, direction: delta, cornerRadius: r),
                   let tan1 = NeonWindowDragTrail.roundedSilhouetteTangents(for: r1, direction: delta, cornerRadius: r) {
                    stripPath.addLines(between: [tan0.left, tan0.right, tan1.right, tan1.left])
                    stripPath.closeSubpath()
                }
                wakeClip.addPath(stripPath)

                let baseAlpha = a.alpha + (b.alpha - a.alpha) * midT
                let wakeAlpha = max(0, min(0.52, baseAlpha * 0.58))
                guard wakeAlpha > 0.002 else { continue }
                let arc = a.arcFraction + (b.arcFraction - a.arcFraction) * midT
                let color = neonColor(arcFraction: arc).withAlphaComponent(wakeAlpha).cgColor
                strips.append(WakeStrip(path: stripPath, color: color))
            }
        }

        if !wakeClip.isEmpty && !strips.isEmpty {
            let layerBounds = wakeClip.boundingBox.insetBy(dx: -4, dy: -4).intersection(bounds)
            let haloBounds = wakeClip.boundingBox.insetBy(dx: -20, dy: -20).intersection(bounds)
            if !layerBounds.isNull && layerBounds.width > 0 && layerBounds.height > 0 {
                context.saveGState()
                let glowColor = MBVolumetricLight.atmosphereTint(
                    for: neonColor(arcFraction: 0.72),
                    theme: theme,
                    alphaMaskOnly: alphaMaskOnly
                ).withAlphaComponent(min(0.48, headIntensity * 0.52)).cgColor
                context.setShadow(offset: .zero, blur: 16, color: glowColor)
                context.beginTransparencyLayer(in: haloBounds, auxiliaryInfo: nil)

                context.saveGState()
                context.setShouldAntialias(true)
                context.addPath(wakeClip)
                context.clip()
                context.beginTransparencyLayer(in: layerBounds, auxiliaryInfo: nil)
                context.setShouldAntialias(false)
                context.setBlendMode(.copy)
                for strip in strips {
                    context.setFillColor(strip.color)
                    context.addPath(strip.path)
                    context.fillPath()
                }
                context.endTransparencyLayer()
                context.restoreGState()

                context.endTransparencyLayer()
                context.restoreGState()
            }
        }

        // 2) Flowing volumetric silk light-ribbons peeling cleanly off the outer rounded tangents.
        drawTangentRails(samples: samples, neonColor: neonColor, theme: theme,
                         alphaMaskOnly: alphaMaskOnly, bounds: bounds, in: context)

        // 3) Soft 3D volumetric under-glow + specular optical corner glints on brisk throws.
        if let head = headRect, head.width > 4, head.height > 4 {
            let rimAlpha = max(headIntensity, samples.last?.alpha ?? 0)
            let radius = min(windowCornerRadius, min(head.width, head.height) * 0.25)
            let rimColor = neonColor(arcFraction: 1.0)

            if rimAlpha > 0.004 {
                context.saveGState()
                let haloPath = CGPath(roundedRect: head, cornerWidth: radius, cornerHeight: radius, transform: nil)
                context.setShadow(offset: .zero, blur: 16,
                                  color: MBVolumetricLight.atmosphereTint(for: rimColor, theme: theme, alphaMaskOnly: alphaMaskOnly)
                                      .withAlphaComponent(rimAlpha * 0.55).cgColor)
                context.addPath(haloPath)
                context.setLineWidth(3.2)
                context.setStrokeColor(rimColor.withAlphaComponent(rimAlpha * 0.42).cgColor)
                context.strokePath()
                context.restoreGState()
            }

            // Sleek volumetric comet streaks peeling off the outer tangent corners on brisk window throws.
            if rimAlpha > 0.52, let last = samples.last {
                let speedLen = hypot(last.velocity.x, last.velocity.y)
                if speedLen > 10.0,
                   let tangents = NeonWindowDragTrail.roundedSilhouetteTangents(for: head, direction: last.velocity, cornerRadius: radius) {
                    let motionAngle = atan2(last.velocity.y, last.velocity.x)
                    let surgeAlpha = min(0.82, (rimAlpha - 0.45) * 1.35)
                    let surgeLength: CGFloat = 46 + 44 * min(1, speedLen / 45)
                    MBVolumetricLight.drawCometSurge(
                        at: tangents.left, angle: motionAngle,
                        length: surgeLength, width: 3.4,
                        color: alphaMaskOnly ? maskWhite : MBVolumetricLight.spectralColor(0.08, theme: theme),
                        alpha: surgeAlpha * 0.80, theme: theme, alphaMaskOnly: alphaMaskOnly, in: context
                    )
                    MBVolumetricLight.drawCometSurge(
                        at: tangents.right, angle: motionAngle,
                        length: surgeLength * 0.92, width: 3.0,
                        color: alphaMaskOnly ? maskWhite : MBVolumetricLight.spectralColor(0.72, theme: theme),
                        alpha: surgeAlpha * 0.72, theme: theme, alphaMaskOnly: alphaMaskOnly, in: context
                    )
                }
            }
        }
        context.restoreGState()

        // 4) Razor-clean exterior volumetric rim hugging just outside the dragged window border.
        if let head = headRect, head.width > 4, head.height > 4 {
            let rimAlpha = max(headIntensity, samples.last?.alpha ?? 0)
            let radius = min(windowCornerRadius, min(head.width, head.height) * 0.25)
            let rimColor = neonColor(arcFraction: 1.0)
            let coreColor = alphaMaskOnly ? maskWhite : theme.nsColor(theme.coreTint)

            if rimAlpha > 0.004 {
                let outerFrame = head.insetBy(dx: -0.75, dy: -0.75)
                let outerRadius = radius + 0.75
                let outerPath = CGPath(roundedRect: outerFrame, cornerWidth: outerRadius, cornerHeight: outerRadius, transform: nil)
                context.saveGState()
                context.addPath(outerPath)
                context.setLineWidth(1.6)
                context.setStrokeColor(rimColor.withAlphaComponent(rimAlpha * 0.82).cgColor)
                context.strokePath()
                context.addPath(outerPath)
                context.setLineWidth(0.65)
                context.setStrokeColor(coreColor.withAlphaComponent(rimAlpha * 0.68).cgColor)
                context.strokePath()
                context.restoreGState()
            }
        }
    }

    private static func drawWindowAccentGlints(samples: [NeonWindowDragTrail.RenderSample],
                                               headRect: CGRect?,
                                               headIntensity: CGFloat,
                                               bounds: CGRect,
                                               trailAppearance: MBCursorTrailAppearance,
                                               in context: CGContext) {
        let theme = trailAppearance.theme
        guard let accentRGBA = theme.accentPop,
              let head = headRect, head.width > 4, head.height > 4,
              let last = samples.last else {
            return
        }
        let rimAlpha = max(headIntensity, last.alpha)
        let speedLen = hypot(last.velocity.x, last.velocity.y)
        guard rimAlpha > 0.52, speedLen > 10.0 else { return }

        let radius = min(windowCornerRadius, min(head.width, head.height) * 0.25)
        guard let tangents = NeonWindowDragTrail.roundedSilhouetteTangents(for: head, direction: last.velocity, cornerRadius: radius) else {
            return
        }

        context.saveGState()
        defer { context.restoreGState() }
        let punchOut = head.insetBy(dx: 0.5, dy: 0.5)
        if punchOut.width > 2 && punchOut.height > 2 {
            let punchRadius = max(0, radius - 0.5)
            let exterior = CGMutablePath()
            exterior.addRect(bounds)
            exterior.addRoundedRect(in: punchOut, cornerWidth: punchRadius, cornerHeight: punchRadius)
            context.addPath(exterior)
            context.clip(using: .evenOdd)
        }

        let accent = theme.nsColor(accentRGBA)
        let glintAlpha = min(0.75, (rimAlpha - 0.45) * 1.2)
        MBVolumetricLight.drawVolumetricBloom(
            at: tangents.left, radius: 14, color: accent,
            alpha: glintAlpha, coreBoost: 0.22, theme: theme, in: context
        )
        MBVolumetricLight.drawVolumetricBloom(
            at: tangents.right, radius: 11, color: accent,
            alpha: glintAlpha * 0.85, coreBoost: 0.22, theme: theme, in: context
        )
    }

    private static func drawTangentRails(samples: [NeonWindowDragTrail.RenderSample],
                                         neonColor: (CGFloat) -> NSColor,
                                         theme: CursorTrailTheme,
                                         alphaMaskOnly: Bool,
                                         bounds: CGRect,
                                         in context: CGContext) {
        var leftPoints: [CGPoint] = []
        var rightPoints: [CGPoint] = []
        var widths: [CGFloat] = []
        var alphas: [CGFloat] = []
        leftPoints.reserveCapacity(samples.count)
        rightPoints.reserveCapacity(samples.count)
        widths.reserveCapacity(samples.count)
        alphas.reserveCapacity(samples.count)

        for index in samples.indices {
            let sample = samples[index]
            let prev = samples[max(0, index - 1)].frame.origin
            let next = samples[min(samples.count - 1, index + 1)].frame.origin
            let delta = CGPoint(x: next.x - prev.x, y: next.y - prev.y)
            guard hypot(delta.x, delta.y) >= 0.25 else { continue }
            let r = min(windowCornerRadius, min(sample.frame.width, sample.frame.height) * 0.25)
            guard let tan = NeonWindowDragTrail.roundedSilhouetteTangents(for: sample.frame, direction: delta, cornerRadius: r) else {
                continue
            }
            leftPoints.append(tan.left)
            rightPoints.append(tan.right)
            let arc = sample.arcFraction
            widths.append(max(0.25, 2.8 * pow(arc, 0.85)))
            alphas.append(sample.alpha)
        }

        guard leftPoints.count >= 3 else { return }

        MBVolumetricLight.drawTaperedSilkRibbon(
            points: leftPoints, widths: widths, alphas: alphas,
            colorForFraction: { u in neonColor(u) },
            coreMix: 0.66, glowBlur: 9, theme: theme, alphaMaskOnly: alphaMaskOnly, in: context
        )
        MBVolumetricLight.drawTaperedSilkRibbon(
            points: rightPoints, widths: widths, alphas: alphas,
            colorForFraction: { u in
                if alphaMaskOnly { return maskWhite }
                let shifted = max(0, min(1, 0.22 + (1 - u) * 0.74))
                return MBVolumetricLight.spectralColor(shifted, theme: theme)
            },
            coreMix: 0.66, glowBlur: 9, theme: theme, alphaMaskOnly: alphaMaskOnly, in: context
        )
    }

    private static func lerpRect(_ a: CGRect, _ b: CGRect, t: CGFloat) -> CGRect {
        CGRect(
            x: a.origin.x + (b.origin.x - a.origin.x) * t,
            y: a.origin.y + (b.origin.y - a.origin.y) * t,
            width: a.width + (b.width - a.width) * t,
            height: a.height + (b.height - a.height) * t
        )
    }
}

/// Manages per-display click-through neon window-drag trail overlays.
/// Creates zero panels and holds zero backing-store memory while idle; excluded from screenshots.
final class MBNeonWindowTrailOverlay {
    private final class ScreenLayer {
        let displayID: CGDirectDisplayID
        let panel: NSPanel
        let view: MBNeonWindowTrailView
        var orderedForWindowID: UInt32?

        init(displayID: CGDirectDisplayID, panel: NSPanel, view: MBNeonWindowTrailView) {
            self.displayID = displayID
            self.panel = panel
            self.view = view
        }
    }

    private var tracker = NeonWindowDragTracker()
    private var trail = NeonWindowDragTrail()
    private var layers: [CGDirectDisplayID: ScreenLayer] = [:]
    private var lastWindowID: UInt32?
    private var lastWindowLayer: Int = NSWindow.Level.normal.rawValue
    private var lastWindowQueryAt: TimeInterval = 0
    private var lastRearmProbeAt: TimeInterval = 0
    private var pressPointer: CGPoint = .zero
    private var leftButtonWasDown = false
    private var pendingReorder = false
    private let log = Logger(subsystem: "io.pointe.mac", category: "WindowDragTrail")

    var trailAppearance: MBCursorTrailAppearance = .defaultSystem {
        didSet {
            for layer in layers.values {
                layer.view.trailAppearance = trailAppearance
                layer.view.needsDisplay = true
            }
        }
    }
    var onDraw: (() -> Void)?
    var isDraggingWindow: Bool { tracker.isDragging }
    var isTracking: Bool { tracker.isArmed || tracker.isDragging }
    var isActive: Bool { tracker.isDragging || !trail.isEmpty || !layers.isEmpty }
    var activePanelCount: Int { layers.count }

    func ownsWindow(_ window: NSWindow) -> Bool {
        layers.values.contains { $0.panel === window }
    }

    func ownWindowNumbers() -> [Int] {
        layers.values.map { $0.panel.windowNumber }
    }

    func refreshSharingType() {
        for layer in layers.values {
            layer.panel.sharingType = .none
        }
    }

    func flushVisibleLayers() {
        for layer in layers.values where layer.panel.isVisible {
            layer.view.displayIfNeeded()
        }
    }

    func handleMouseDown(pointer: CGPoint, now: TimeInterval,
                         excludingWindowNumbers: Set<Int>,
                         runtimeAllowed: Bool, reducedMotion: Bool) {
        guard runtimeAllowed, !reducedMotion else {
            reset()
            return
        }
        leftButtonWasDown = true
        pressPointer = pointer
        lastWindowQueryAt = 0
        lastRearmProbeAt = now
        let candidates = Self.topWindows(at: pointer, excludingWindowNumbers: excludingWindowNumbers, limit: 4)
        tracker.beginPress(pointer: pointer, candidates: candidates, now: now)
    }

    /// Processes a `leftMouseDragged` event (or display-link poll while the left button is held,
    /// covering native macOS WindowServer titlebar drags that suppress global drag events).
    /// Returns `true` when an active window drag emitted or updated the window trail.
    @discardableResult
    func handleMouseDragged(pointer: CGPoint, now: TimeInterval,
                            excludingWindowNumbers: Set<Int>,
                            runtimeAllowed: Bool, reducedMotion: Bool,
                            displayNow: Bool) -> Bool {
        guard runtimeAllowed, !reducedMotion else {
            reset()
            return false
        }
        leftButtonWasDown = true

        if !tracker.isDragging && !tracker.isArmed {
            if now - lastRearmProbeAt >= 0.06 {
                lastRearmProbeAt = now
                let candidates = Self.topWindows(at: pointer, excludingWindowNumbers: excludingWindowNumbers, limit: 4)
                tracker.rearmIfUnmoved(pointer: pointer, candidates: candidates, now: now)
            }
        }

        var observedFrames: [UInt32: CGRect] = [:]
        if let activeID = tracker.activeWindowID {
            if now - lastWindowQueryAt >= 0.010 {
                lastWindowQueryAt = now
                if let frame = Self.windowFrame(for: activeID) {
                    observedFrames[activeID] = frame
                }
            }
        } else {
            let armedIDs = tracker.armedWindowIDs
            guard !armedIDs.isEmpty else { return false }
            if now - lastWindowQueryAt >= 0.012 {
                lastWindowQueryAt = now
                for id in armedIDs {
                    if let frame = Self.windowFrame(for: id) {
                        observedFrames[id] = frame
                    }
                }
            } else {
                return false
            }
        }

        guard let emission = tracker.updateDrag(pointer: pointer, observedFrames: observedFrames, now: now) else {
            // Catch detached browser tabs spawned after dragging away from the host tab bar.
            if tracker.isArmed,
               hypot(pointer.x - pressPointer.x, pointer.y - pressPointer.y) >= 18,
               now - lastRearmProbeAt >= 0.05 {
                lastRearmProbeAt = now
                let candidates = Self.topWindows(at: pointer, excludingWindowNumbers: excludingWindowNumbers, limit: 4)
                tracker.rearmIfUnmoved(pointer: pointer, candidates: candidates, now: now)
            }
            return false
        }

        lastWindowID = emission.windowID
        lastWindowLayer = emission.layer
        if let seed = emission.seedFrame {
            trail.reset()
            pendingReorder = true
            trail.record(frame: seed, now: now - 0.012, reducedMotion: false)
            log.notice("Window drag trail started: id=\(emission.windowID) layer=\(emission.layer) size=\(Int(emission.currentFrame.width))x\(Int(emission.currentFrame.height))")
        }
        trail.record(frame: emission.currentFrame, now: now, reducedMotion: false)
        render(now: now, runtimeAllowed: runtimeAllowed, reducedMotion: false, displayNow: displayNow)
        return true
    }

    func handleMouseUp(now: TimeInterval) {
        leftButtonWasDown = false
        tracker.endPress()
    }

    /// Synchronizes press/drag/release state and fades the wake on display-link ticks.
    /// Ensures native macOS titlebar drags (e.g. Finder) stay locked at 60–120 Hz even if
    /// WindowServer consumes global `.leftMouseDragged` / `.leftMouseUp` notifications.
    func syncTick(leftButtonDown: Bool, pointer: CGPoint, now: TimeInterval,
                  excludingWindowNumbers: Set<Int>,
                  runtimeAllowed: Bool, reducedMotion: Bool) {
        guard runtimeAllowed, !reducedMotion else {
            reset()
            return
        }
        if leftButtonDown {
            if !leftButtonWasDown {
                handleMouseDown(pointer: pointer, now: now,
                                excludingWindowNumbers: excludingWindowNumbers,
                                runtimeAllowed: runtimeAllowed, reducedMotion: false)
            } else if tracker.isArmed || tracker.isDragging {
                let updated = handleMouseDragged(pointer: pointer, now: now,
                                                 excludingWindowNumbers: excludingWindowNumbers,
                                                 runtimeAllowed: runtimeAllowed, reducedMotion: false,
                                                 displayNow: false)
                if updated { return }
            }
        } else if leftButtonWasDown || tracker.isArmed || tracker.isDragging {
            handleMouseUp(now: now)
        }
        trail.advance(now: now, reducedMotion: false)
        render(now: now, runtimeAllowed: runtimeAllowed, reducedMotion: false, displayNow: false)
    }

    func tick(now: TimeInterval, runtimeAllowed: Bool, reducedMotion: Bool) {
        guard runtimeAllowed, !reducedMotion else {
            reset()
            return
        }
        trail.advance(now: now, reducedMotion: false)
        render(now: now, runtimeAllowed: runtimeAllowed, reducedMotion: false, displayNow: false)
    }

    func reset() {
        leftButtonWasDown = false
        pendingReorder = false
        tracker.reset()
        trail.reset()
        lastWindowID = nil
        hideAll()
    }

    private func hideAll() {
        for layer in layers.values {
            layer.view.clearDirtyTracking()
            layer.panel.orderOut(nil)
        }
        layers.removeAll()
    }

    private func render(now: TimeInterval, runtimeAllowed: Bool, reducedMotion: Bool, displayNow: Bool) {
        guard runtimeAllowed, !reducedMotion,
              NSApp != nil, NSApp.activationPolicy() != .prohibited else {
            hideAll()
            return
        }
        let samples = trail.renderSamples(at: now)
        guard samples.count >= 2, let worldBounds = trail.worldBounds(at: now, padding: 28) else {
            hideAll()
            return
        }

        let headFrame = trail.latestFrame
        let headIntensity = trail.headIntensity(at: now)
        let hueShift = CGFloat((1 - cos(now * 2 * .pi / 9)) / 2)
        let targetLevel = NSWindow.Level(rawValue: max(NSWindow.Level.normal.rawValue, lastWindowLayer))

        var activeDisplayIDs = Set<CGDirectDisplayID>()
        for screen in NSScreen.screens where screen.frame.intersects(worldBounds) {
            guard let displayID = Self.displayID(for: screen) else { continue }
            activeDisplayIDs.insert(displayID)

            let layer: ScreenLayer
            let isNew: Bool
            if let existing = layers[displayID] {
                layer = existing
                isNew = false
            } else {
                let panel = makePanel(frame: screen.frame, level: targetLevel)
                let view = MBNeonWindowTrailView(frame: CGRect(origin: .zero, size: screen.frame.size))
                view.trailAppearance = trailAppearance
                view.onDraw = onDraw
                panel.contentView = view
                layer = ScreenLayer(displayID: displayID, panel: panel, view: view)
                layers[displayID] = layer
                isNew = true
            }

            let frameChanged = layer.panel.frame != screen.frame
            if frameChanged {
                layer.panel.setFrame(screen.frame, display: false)
                layer.view.frame = CGRect(origin: .zero, size: screen.frame.size)
            }
            layer.panel.level = targetLevel
            layer.panel.sharingType = .none

            let wasHidden = !layer.panel.isVisible
            layer.view.update(
                samples: samples,
                currentWindowFrame: headFrame,
                headIntensity: headIntensity,
                hueShift: hueShift,
                screenOrigin: screen.frame.origin,
                panelMoved: isNew || frameChanged || wasHidden
            )

            if wasHidden || pendingReorder || layer.orderedForWindowID != lastWindowID {
                if let targetID = lastWindowID {
                    layer.panel.order(.below, relativeTo: Int(targetID))
                }
                if !layer.panel.isVisible {
                    layer.panel.orderFrontRegardless()
                }
                layer.orderedForWindowID = lastWindowID
            }
            if displayNow {
                layer.view.displayIfNeeded()
            }
        }
        pendingReorder = false

        let staleIDs = layers.keys.filter { !activeDisplayIDs.contains($0) }
        for id in staleIDs {
            if let layer = layers.removeValue(forKey: id) {
                layer.view.clearDirtyTracking()
                layer.panel.orderOut(nil)
            }
        }
    }

    private func makePanel(frame: CGRect, level: NSWindow.Level) -> NSPanel {
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.level = level
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        // Always exclude decorative window trails from macOS screenshots and capture utilities.
        panel.sharingType = .none
        panel.identifier = PointeEnvironment.privateOverlayID
        panel.isExcludedFromWindowsMenu = true
        return panel
    }

    private static func displayID(for screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    private static func topWindows(at pointer: CGPoint,
                                   excludingWindowNumbers: Set<Int>,
                                   limit: Int) -> [NeonWindowDragTracker.WindowSnapshot] {
        guard limit > 0,
              let primaryMaxY = NSScreen.screens.first?.frame.maxY,
              let records = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                       kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        var results: [NeonWindowDragTracker.WindowSnapshot] = []
        results.reserveCapacity(limit)
        for record in records {
            guard let id = record[kCGWindowNumber as String] as? UInt32,
                  !excludingWindowNumbers.contains(Int(id)),
                  let layer = record[kCGWindowLayer as String] as? Int,
                  let ownerPID = record[kCGWindowOwnerPID as String] as? Int32,
                  let boundsDict = record[kCGWindowBounds as String] as? [String: Any],
                  let quartz = CGRect(dictionaryRepresentation: boundsDict as CFDictionary) else {
                continue
            }
            let alpha = record[kCGWindowAlpha as String] as? Double ?? 1.0
            let ownerName = record[kCGWindowOwnerName as String] as? String
            let appKitFrame = NeonWindowDragTracker.appKitRect(fromQuartz: quartz, primaryScreenMaxY: primaryMaxY)
            guard appKitFrame.contains(pointer) else { continue }
            let snapshot = NeonWindowDragTracker.WindowSnapshot(
                windowID: id, layer: layer, frame: appKitFrame, ownerPID: ownerPID, alpha: alpha,
                ownerName: ownerName
            )
            if NeonWindowDragTracker.isEligible(snapshot) {
                results.append(snapshot)
                if results.count >= limit { break }
            }
        }
        return results
    }

    private static func windowFrame(for windowID: UInt32) -> CGRect? {
        guard let primaryMaxY = NSScreen.screens.first?.frame.maxY,
              let records = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(windowID)) as? [[String: Any]],
              let first = records.first,
              let boundsDict = first[kCGWindowBounds as String] as? [String: Any],
              let quartz = CGRect(dictionaryRepresentation: boundsDict as CFDictionary) else {
            return nil
        }
        return NeonWindowDragTracker.appKitRect(fromQuartz: quartz, primaryScreenMaxY: primaryMaxY)
    }

    deinit {
        hideAll()
    }

    // MARK: - Headless snapshot & isolation verification

    static func makeSnapshot() -> NSView {
        let tileW = 460
        let tileH = 300
        let canvas = NSView(frame: CGRect(x: 0, y: 0, width: tileW * 2, height: tileH))

        var trail = NeonWindowDragTrail()
        let windowSize = CGSize(width: 170, height: 112)
        for step in 0...14 {
            let u = CGFloat(step) / 14
            let x = 44 + u * 195
            let y = 62 + u * 88 + sin(u * .pi) * 24
            trail.record(frame: CGRect(origin: CGPoint(x: x, y: y), size: windowSize),
                         now: 1.0 + Double(step) * 0.016)
        }
        let samples = trail.renderSamples(at: 1.224)
        let head = trail.latestFrame
        let headIntensity = trail.headIntensity(at: 1.224)

        for col in 0..<2 {
            let light = col == 1
            let tile = NSView(frame: CGRect(x: col * tileW, y: 0, width: tileW, height: tileH))
            tile.wantsLayer = true
            tile.layer?.backgroundColor = (light
                ? NSColor(srgbRed: 0.94, green: 0.95, blue: 0.97, alpha: 1)
                : NSColor(white: 0.09, alpha: 1)).cgColor
            canvas.addSubview(tile)

            let trailView = MBNeonWindowTrailView(frame: CGRect(x: 0, y: 24, width: tileW, height: tileH - 24))
            trailView.update(samples: samples, currentWindowFrame: head,
                             headIntensity: headIntensity, hueShift: 0.2,
                             screenOrigin: .zero, panelMoved: true)
            tile.addSubview(trailView)

            // Draw a subtle mock macOS window frame inside the punched-out region for visual inspection.
            if let head {
                let mockWindow = NSView(frame: head.offsetBy(dx: 0, dy: 24))
                mockWindow.wantsLayer = true
                mockWindow.layer?.cornerRadius = MBNeonWindowTrailView.windowCornerRadius
                mockWindow.layer?.backgroundColor = (light
                    ? NSColor.white.withAlphaComponent(0.92)
                    : NSColor(white: 0.16, alpha: 0.94)).cgColor
                mockWindow.layer?.borderWidth = 0.5
                mockWindow.layer?.borderColor = NSColor.gray.withAlphaComponent(0.35).cgColor
                for (dotIdx, dotColor) in [NSColor.systemRed, .systemYellow, .systemGreen].enumerated() {
                    let dot = NSView(frame: CGRect(x: 12 + dotIdx * 16, y: Int(head.height) - 20, width: 9, height: 9))
                    dot.wantsLayer = true
                    dot.layer?.cornerRadius = 4.5
                    dot.layer?.backgroundColor = dotColor.withAlphaComponent(0.85).cgColor
                    mockWindow.addSubview(dot)
                }
                tile.addSubview(mockWindow)
            }

            let label = NSTextField(labelWithString: light ? "Шлейф окна (светлый фон)" : "Неоновый шлейф при перетаскивании окна")
            label.font = .systemFont(ofSize: 11, weight: .medium)
            label.textColor = light ? .black : .white
            label.alignment = .center
            label.frame = CGRect(x: 10, y: 6, width: CGFloat(tileW - 20), height: 16)
            tile.addSubview(label)
        }
        return canvas
    }

    static func verifyIsolation() {
        let overlay = MBNeonWindowTrailOverlay()
        overlay.handleMouseDown(pointer: CGPoint(x: 200, y: 200), now: 1.0,
                                excludingWindowNumbers: [], runtimeAllowed: false, reducedMotion: false)
        _ = overlay.handleMouseDragged(pointer: CGPoint(x: 260, y: 240), now: 1.02,
                                       excludingWindowNumbers: [], runtimeAllowed: false, reducedMotion: false,
                                       displayNow: false)
        overlay.tick(now: 1.05, runtimeAllowed: false, reducedMotion: false)
        precondition(overlay.activePanelCount == 0 && !overlay.isActive,
                     "Headless mode must never spawn window-trail panels")

        // Verify offscreen bitmap rendering: visible wake behind window + clean punched-out interior.
        var trail = NeonWindowDragTrail()
        let windowSize = CGSize(width: 140, height: 90)
        for step in 0...10 {
            trail.record(frame: CGRect(origin: CGPoint(x: 40 + CGFloat(step) * 16, y: 60 + CGFloat(step) * 8),
                                       size: windowSize),
                         now: 1.0 + Double(step) * 0.016)
        }
        let samples = trail.renderSamples(at: 1.16)
        guard let head = trail.latestFrame else { preconditionFailure("Missing window trail head frame") }
        let width = 420
        let height = 280
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let ctx = NSGraphicsContext(bitmapImageRep: bitmap) else {
            preconditionFailure("Window trail bitmap unavailable")
        }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = ctx

        let view = MBNeonWindowTrailView(frame: CGRect(x: 0, y: 0, width: width, height: height))
        view.update(samples: samples, currentWindowFrame: head,
                    headIntensity: trail.headIntensity(at: 1.16), hueShift: 0.2,
                    screenOrigin: .zero, panelMoved: true)
        ctx.cgContext.clear(view.bounds)
        view.draw(view.bounds)
        ctx.flushGraphics()

        // Interior of dragged window must remain strictly punched out (alpha == 0).
        let centerX = Int(head.midX)
        let centerY = height - 1 - Int(head.midY)
        let interiorAlpha = bitmap.colorAt(x: centerX, y: centerY)?.alphaComponent ?? 1
        precondition(interiorAlpha < 0.02, "Window interior must be punched out cleanly: alpha=\(interiorAlpha)")

        // Wake behind the moving window must contain visible neon pixels.
        var wakeLitPixels = 0
        for y in 0..<height {
            for x in 0..<width {
                let appKitY = CGFloat(height - 1 - y)
                if head.contains(CGPoint(x: CGFloat(x), y: appKitY)) { continue }
                if (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.12 {
                    wakeLitPixels += 1
                }
            }
        }
        precondition(wakeLitPixels > 600, "Window drag neon wake rendered too few pixels: \(wakeLitPixels)")

        // Verify themed window wake rendering (builtin.amanita).
        if let amanita = BuiltinCursorPacks.pack(id: "builtin.amanita") {
            view.trailAppearance = MBCursorTrailAppearance.make(for: amanita)
            ctx.cgContext.clear(view.bounds)
            view.draw(view.bounds)
            ctx.flushGraphics()

            let themedInteriorAlpha = bitmap.colorAt(x: centerX, y: centerY)?.alphaComponent ?? 1
            precondition(themedInteriorAlpha < 0.02, "Themed window interior must remain punched out: alpha=\(themedInteriorAlpha)")

            var themedWarmPixels = 0
            for y in 0..<height {
                for x in 0..<width {
                    let appKitY = CGFloat(height - 1 - y)
                    if head.contains(CGPoint(x: CGFloat(x), y: appKitY)) { continue }
                    if let c = bitmap.colorAt(x: x, y: y), c.alphaComponent > 0.12, c.redComponent > c.blueComponent + 0.08 {
                        themedWarmPixels += 1
                    }
                }
            }
            precondition(themedWarmPixels > 300, "Themed window drag wake for builtin.amanita rendered too few warm pixels: \(themedWarmPixels)")
        }

        // Verify adaptive contrast split-seam window wake (builtin.swiss_mono) with clean interior punch-out.
        if let swissMono = BuiltinCursorPacks.pack(id: "builtin.swiss_mono") {
            view.trailAppearance = MBCursorTrailAppearance.make(for: swissMono)
            let seamX = head.minX - 24
            view.simulatedBackgroundLuminanceAt = { pt in pt.x < seamX ? 0.08 : 0.95 }
            ctx.cgContext.clear(view.bounds)
            view.draw(view.bounds)
            ctx.flushGraphics()

            precondition(!view.isBackdropActiveForTesting,
                         "Isolated MBNeonWindowTrailView must never activate runtime CABackdropLayer")
            let adaptiveInteriorAlpha = bitmap.colorAt(x: centerX, y: centerY)?.alphaComponent ?? 1
            precondition(adaptiveInteriorAlpha < 0.02,
                         "Adaptive window interior must remain punched out: alpha=\(adaptiveInteriorAlpha)")

            var darkHalfBright = 0
            var lightHalfDark = 0
            for y in 0..<height {
                for x in 0..<width {
                    let appKitY = CGFloat(height - 1 - y)
                    if head.contains(CGPoint(x: CGFloat(x), y: appKitY)) { continue }
                    guard let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                          c.alphaComponent > 0.20,
                          abs(c.redComponent - c.blueComponent) < 0.12 else { continue }
                    let lum = 0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent
                    if CGFloat(x) < seamX - 6 && lum > 0.70 {
                        darkHalfBright += 1
                    } else if CGFloat(x) > seamX + 6 && lum < 0.30 {
                        lightHalfDark += 1
                    }
                }
            }
            precondition(darkHalfBright > 80, "Adaptive window wake dark half must render bright pixels: \(darkHalfBright)")
            precondition(lightHalfDark > 80, "Adaptive window wake light half must render dark pixels: \(lightHalfDark)")

            // Verify live-backdrop configure() failure falls through to CoreGraphics renderOfflineAdaptive.
            view.forceLiveConfigureFailureForTesting = true
            defer { view.forceLiveConfigureFailureForTesting = false }
            ctx.cgContext.clear(view.bounds)
            view.draw(view.bounds)
            ctx.flushGraphics()
            precondition(!view.isBackdropActiveForTesting,
                         "Failed live window backdrop configure must remain inactive")
            var fallbackBright = 0
            var fallbackDark = 0
            for y in 0..<height {
                for x in 0..<width {
                    let appKitY = CGFloat(height - 1 - y)
                    if head.contains(CGPoint(x: CGFloat(x), y: appKitY)) { continue }
                    guard let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                          c.alphaComponent > 0.20,
                          abs(c.redComponent - c.blueComponent) < 0.12 else { continue }
                    let lum = 0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent
                    if CGFloat(x) < seamX - 6 && lum > 0.70 { fallbackBright += 1 }
                    else if CGFloat(x) > seamX + 6 && lum < 0.30 { fallbackDark += 1 }
                }
            }
            precondition(fallbackBright > 80 && fallbackDark > 80,
                         "Window trail live configure failure must fall back to CoreGraphics: bright=\(fallbackBright) dark=\(fallbackDark)")
            view.forceLiveConfigureFailureForTesting = false

            view.simulatedBackgroundLuminanceAt = nil
            view.clearDirtyTracking()
            precondition(!view.isBackdropActiveForTesting,
                         "clearDirtyTracking() must deactivate window trail backdrop")
        }
    }
}

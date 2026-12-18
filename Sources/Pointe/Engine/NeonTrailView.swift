import AppKit
import PointeCore
import QuartzCore

/// Dedicated screen-anchored view rendering the smooth neon trail ribbon and Shake-to-Locate
/// converging waves so the compact cursor-edge panel tracks HID input with zero redraw lag.
final class MBNeonTrailView: NSView {
    var nodes: [NeonCursorTrail.RenderPoint] = []
    var headOffset: CGPoint = .zero
    var currentEdge: [CGPoint] = []
    var silhouetteHull: CursorView.SilhouetteHull?
    var locatorWaves: [NeonShakeLocator.Wave] = []
    var flashes: [NeonLightFlashEmitter.Flash] = []
    var sparks: [NeonLightFlashEmitter.Spark] = []
    var phase: TimeInterval = 0
    var hueShift: CGFloat = 0
    var visibility: CGFloat = 1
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
        let halfX = bounds.midX
        let halfY = bounds.midY
        var rawBounds = CursorView.neonRibbonBounds(nodes: nodes, headOffset: headOffset, currentEdge: currentEdge)
        for wave in locatorWaves {
            let pad = wave.radius + 122
            let waveRect = CGRect(x: wave.center.x - pad, y: wave.center.y - pad, width: pad * 2, height: pad * 2)
            rawBounds = rawBounds.isNull ? waveRect : rawBounds.union(waveRect)
        }
        for flash in flashes {
            let ext = flash.radius * 2.8
            let fRect = CGRect(x: flash.position.x - ext, y: flash.position.y - ext, width: ext * 2, height: ext * 2)
            rawBounds = rawBounds.isNull ? fRect : rawBounds.union(fRect)
        }
        for spark in sparks {
            let sRect = CGRect(x: min(spark.position.x, spark.previousPosition.x) - 68,
                               y: min(spark.position.y, spark.previousPosition.y) - 68,
                               width: abs(spark.position.x - spark.previousPosition.x) + 136,
                               height: abs(spark.position.y - spark.previousPosition.y) + 136)
            rawBounds = rawBounds.isNull ? sRect : rawBounds.union(sRect)
        }
        return rawBounds.isNull
            ? CGRect.null
            : rawBounds.offsetBy(dx: halfX, dy: halfY).insetBy(dx: -6, dy: -6).integral.intersection(bounds)
    }

    func update(nodes: [NeonCursorTrail.RenderPoint], headOffset: CGPoint, currentEdge: [CGPoint],
                silhouetteHull: CursorView.SilhouetteHull? = nil,
                locatorWaves: [NeonShakeLocator.Wave] = [],
                flashes: [NeonLightFlashEmitter.Flash] = [],
                sparks: [NeonLightFlashEmitter.Spark] = [],
                phase: TimeInterval = 0,
                hueShift: CGFloat,
                visibility: CGFloat, panelMoved: Bool) {
        self.nodes = nodes
        self.headOffset = headOffset
        self.currentEdge = currentEdge
        self.silhouetteHull = silhouetteHull
        self.locatorWaves = locatorWaves
        self.flashes = flashes
        self.sparks = sparks
        self.phase = phase
        self.hueShift = hueShift
        self.visibility = visibility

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
        nodes.removeAll()
        locatorWaves.removeAll()
        flashes.removeAll()
        sparks.removeAll()
        lastDirtyRect = .null
        backdropController.deactivate()
    }

    private func drawTrailElements(in context: CGContext, alphaMaskOnly: Bool) {
        context.translateBy(x: bounds.midX, y: bounds.midY)
        if nodes.count >= 2 {
            CursorView.drawNeonRibbon(nodes: nodes, headOffset: headOffset, currentEdge: currentEdge,
                                      phase: phase, hueShift: hueShift, opacity: visibility,
                                      trailAppearance: trailAppearance, silhouetteHull: silhouetteHull,
                                      alphaMaskOnly: alphaMaskOnly, in: context)
        }
        if !locatorWaves.isEmpty {
            CursorView.drawConvergingWaves(locatorWaves,
                                           phase: phase, hueShift: hueShift, opacity: visibility,
                                           trailAppearance: trailAppearance, alphaMaskOnly: alphaMaskOnly,
                                           in: context)
        }
        if !flashes.isEmpty || !sparks.isEmpty {
            CursorView.drawDynamicFlashes(flashes, sparks: sparks, opacity: visibility,
                                          trailAppearance: trailAppearance, alphaMaskOnly: alphaMaskOnly,
                                          in: context)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let hasContent = visibility > 0.004
            && (nodes.count >= 2 || !locatorWaves.isEmpty || !flashes.isEmpty || !sparks.isEmpty)
        let shouldAttemptLiveBackdrop = shouldUseLiveAdaptiveBackdrop
            || (trailAppearance.theme.mode == .adaptiveContrast && backdropController.forceConfigureFailureForTesting)

        if shouldAttemptLiveBackdrop {
            guard hasContent else {
                if let context = NSGraphicsContext.current?.cgContext {
                    context.clear(dirtyRect)
                }
                backdropController.deactivate()
                onDraw?()
                return
            }
            let scale = min(2.0, max(1.0, window?.backingScaleFactor ?? 2.0))
            let theme = trailAppearance.theme
            let dirtyMaskRect = currentDirtyRect()
            let hasAccent = theme.accentPop != nil && (!flashes.isEmpty || !sparks.isEmpty)
            let currentBounds = bounds
            let currentAppearance = trailAppearance
            let currentFlashes = flashes
            let currentSparks = sparks
            let currentVisibility = visibility
            if backdropController.renderLiveIfActive(
                on: self,
                dirtyRect: dirtyRect,
                theme: theme,
                bounds: currentBounds,
                scale: scale,
                maskDirtyRect: dirtyMaskRect,
                hasAccent: hasAccent,
                drawMask: { maskCtx in
                    drawTrailElements(in: maskCtx, alphaMaskOnly: true)
                },
                drawAccent: { accentCtx in
                    accentCtx.translateBy(x: currentBounds.midX, y: currentBounds.midY)
                    CursorView.drawAdaptiveAccentGlints(
                        flashes: currentFlashes, sparks: currentSparks, opacity: currentVisibility,
                        trailAppearance: currentAppearance, in: accentCtx
                    )
                }
            ) {
                onDraw?()
                return
            }
        }

        backdropController.deactivate()
        guard let context = NSGraphicsContext.current?.cgContext, hasContent else {
            onDraw?()
            return
        }

        if trailAppearance.theme.mode == .adaptiveContrast {
            let theme = trailAppearance.theme
            let scale = MBAdaptiveBackdropController.targetScale(for: context)
            let hasAccent = theme.accentPop != nil && (!flashes.isEmpty || !sparks.isEmpty)
            let currentBounds = bounds
            let currentAppearance = trailAppearance
            let currentFlashes = flashes
            let currentSparks = sparks
            let currentVisibility = visibility
            MBAdaptiveBackdropController.renderOfflineAdaptive(
                bounds: currentBounds,
                scale: scale,
                theme: theme,
                simulatedBackgroundLuminanceAt: simulatedBackgroundLuminanceAt,
                in: context,
                drawMask: { maskCtx in
                    drawTrailElements(in: maskCtx, alphaMaskOnly: true)
                },
                drawAccent: hasAccent ? { accentCtx in
                    accentCtx.translateBy(x: currentBounds.midX, y: currentBounds.midY)
                    CursorView.drawAdaptiveAccentGlints(
                        flashes: currentFlashes, sparks: currentSparks, opacity: currentVisibility,
                        trailAppearance: currentAppearance, in: accentCtx
                    )
                } : nil
            )
            onDraw?()
            return
        }

        context.saveGState()
        drawTrailElements(in: context, alphaMaskOnly: false)
        context.restoreGState()
        onDraw?()
    }
}

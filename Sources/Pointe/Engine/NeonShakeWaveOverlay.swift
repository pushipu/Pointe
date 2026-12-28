import AppKit
import PointeCore
import QuartzCore

/// Dedicated stationary view rendering world-anchored Shake-to-Locate converging waves.
/// Because its hosting `NSPanel` never moves or resizes after spawn, vigorous cursor
/// shaking can never sweep a panel edge across a collapsing ring or trigger frame-vs-buffer desync.
final class MBNeonShakeWaveView: NSView {
    var locatorWaves: [NeonShakeLocator.Wave] = []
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

    func deactivateBackdrop() {
        locatorWaves.removeAll()
        lastDirtyRect = .null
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
        } else if trailAppearance.theme.mode != .adaptiveContrast {
            backdropController.deactivateAndReleaseBuffers()
        } else {
            backdropController.deactivate()
        }
    }

    private func currentDirtyRect() -> CGRect {
        let halfX = bounds.midX
        let halfY = bounds.midY
        var rawBounds = CGRect.null
        for wave in locatorWaves {
            let pad = wave.radius + 128
            let waveRect = CGRect(x: wave.center.x - pad, y: wave.center.y - pad, width: pad * 2, height: pad * 2)
            rawBounds = rawBounds.isNull ? waveRect : rawBounds.union(waveRect)
        }
        return rawBounds.isNull
            ? CGRect.null
            : rawBounds.offsetBy(dx: halfX, dy: halfY).insetBy(dx: -6, dy: -6).integral.intersection(bounds)
    }

    func update(
        locatorWaves: [NeonShakeLocator.Wave],
        phase: TimeInterval,
        hueShift: CGFloat,
        visibility: CGFloat,
        forceFullRedraw: Bool
    ) {
        self.locatorWaves = locatorWaves
        self.phase = phase
        self.hueShift = hueShift
        self.visibility = visibility

        syncBackingMode()
        let currentDirty = currentDirtyRect()

        if forceFullRedraw {
            needsDisplay = true
        } else {
            let combined = lastDirtyRect.union(currentDirty)
            if !combined.isNull && combined.width > 0 && combined.height > 0 {
                setNeedsDisplay(combined)
            }
        }
        lastDirtyRect = currentDirty
    }

    private func drawWaveElements(in context: CGContext, alphaMaskOnly: Bool) {
        context.translateBy(x: bounds.midX, y: bounds.midY)
        guard !locatorWaves.isEmpty else { return }
        CursorView.drawConvergingWaves(
            locatorWaves,
            phase: phase,
            hueShift: hueShift,
            opacity: visibility,
            trailAppearance: trailAppearance,
            alphaMaskOnly: alphaMaskOnly,
            in: context
        )
    }

    override func draw(_ dirtyRect: NSRect) {
        let hasContent = visibility > 0.004 && !locatorWaves.isEmpty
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
            let currentBounds = bounds
            if backdropController.renderLiveIfActive(
                on: self,
                dirtyRect: dirtyRect,
                theme: theme,
                bounds: currentBounds,
                scale: scale,
                maskDirtyRect: dirtyMaskRect,
                hasAccent: false,
                drawMask: { maskCtx in
                    drawWaveElements(in: maskCtx, alphaMaskOnly: true)
                },
                drawAccent: { _ in }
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
            MBAdaptiveBackdropController.renderOfflineAdaptive(
                bounds: bounds,
                scale: scale,
                theme: theme,
                simulatedBackgroundLuminanceAt: simulatedBackgroundLuminanceAt,
                in: context,
                drawMask: { maskCtx in
                    drawWaveElements(in: maskCtx, alphaMaskOnly: true)
                }
            )
            onDraw?()
            return
        }

        context.saveGState()
        drawWaveElements(in: context, alphaMaskOnly: false)
        context.restoreGState()
        onDraw?()
    }
}

/// Manages short-lived stationary click-through panels for world-anchored Shake-to-Locate waves.
/// Zero windows exist while idle; each burst panel remains immobile in screen space until all
/// waves pinned to it expire.
final class MBNeonShakeWaveOverlay {
    private final class ActiveWavePanel {
        let id = UUID()
        let panel: NSPanel
        let view: MBNeonShakeWaveView
        let frame: CGRect
        let screenFrame: CGRect?

        init(panel: NSPanel, view: MBNeonShakeWaveView, frame: CGRect, screenFrame: CGRect?) {
            self.panel = panel
            self.view = view
            self.frame = frame
            self.screenFrame = screenFrame
        }
    }

    private static let maxConcurrentPanels = 6
    private var panels: [ActiveWavePanel] = []
    private var panelIDByWaveID: [Int: UUID] = [:]

    var trailAppearance: MBCursorTrailAppearance = .defaultSystem {
        didSet {
            for active in panels {
                active.view.trailAppearance = trailAppearance
            }
        }
    }

    var activePanelCount: Int { panels.count }

    func ownWindowNumbers() -> [Int] {
        panels.compactMap { active in
            let n = active.panel.windowNumber
            return n > 0 ? n : nil
        }
    }

    func ownsWindow(_ window: NSWindow) -> Bool {
        panels.contains { $0.panel === window }
    }

    func refreshSharingType(_ sharing: NSWindow.SharingType) {
        for active in panels {
            active.panel.sharingType = sharing
        }
    }

    func cancelAll() {
        for active in panels {
            active.view.deactivateBackdrop()
            active.panel.orderOut(nil)
        }
        panels.removeAll()
        panelIDByWaveID.removeAll()
    }

    func update(
        waves: [NeonShakeLocator.Wave],
        screenFrameForPoint: (CGPoint) -> CGRect?,
        phase: TimeInterval,
        hueShift: CGFloat,
        visibility: CGFloat,
        sharingType: NSWindow.SharingType,
        runtimeAllowed: Bool,
        reducedMotion: Bool
    ) {
        guard runtimeAllowed,
              !reducedMotion,
              visibility > 0.004,
              !waves.isEmpty,
              NSApp != nil,
              NSApp.activationPolicy() != .prohibited else {
            if !panels.isEmpty || !panelIDByWaveID.isEmpty {
                cancelAll()
            }
            return
        }

        let liveIDs = Set(waves.map(\.id))
        panelIDByWaveID = panelIDByWaveID.filter { liveIDs.contains($0.key) }

        var wavesByPanelID: [UUID: [NeonShakeLocator.Wave]] = [:]
        var newlyCreatedPanelIDs = Set<UUID>()

        for wave in waves {
            let assignedPanel: ActiveWavePanel
            if let existingID = panelIDByWaveID[wave.id],
               let existing = panels.first(where: { $0.id == existingID }) {
                assignedPanel = existing
            } else {
                let waveScreenFrame = screenFrameForPoint(wave.center)
                if let reusable = findReusablePanel(forAnchor: wave.center, in: waveScreenFrame) {
                    assignedPanel = reusable
                } else {
                    let frame = NeonShakeWavePanelLayout.panelFrame(forAnchor: wave.center, in: waveScreenFrame)
                    assignedPanel = spawnPanel(frame: frame, screenFrame: waveScreenFrame, sharingType: sharingType)
                    newlyCreatedPanelIDs.insert(assignedPanel.id)
                }
                panelIDByWaveID[wave.id] = assignedPanel.id
            }
            wavesByPanelID[assignedPanel.id, default: []].append(wave)
        }

        // Tear down any stationary panel whose assigned waves have all finished.
        var surviving: [ActiveWavePanel] = []
        surviving.reserveCapacity(panels.count)
        for active in panels {
            if wavesByPanelID[active.id]?.isEmpty ?? true {
                active.view.deactivateBackdrop()
                active.panel.orderOut(nil)
                panelIDByWaveID = panelIDByWaveID.filter { $0.value != active.id }
            } else {
                surviving.append(active)
            }
        }
        panels = surviving

        for active in panels {
            guard let assigned = wavesByPanelID[active.id], !assigned.isEmpty else { continue }
            let panelCenter = CGPoint(x: active.frame.midX, y: active.frame.midY)
            let localWaves = assigned.map { wave in
                NeonShakeLocator.Wave(
                    id: wave.id,
                    progress: wave.progress,
                    radius: wave.radius,
                    alpha: wave.alpha,
                    center: CGPoint(x: wave.center.x - panelCenter.x, y: wave.center.y - panelCenter.y)
                )
            }
            active.panel.sharingType = sharingType
            let wasHidden = !active.panel.isVisible || newlyCreatedPanelIDs.contains(active.id)
            active.view.update(
                locatorWaves: localWaves,
                phase: phase,
                hueShift: hueShift,
                visibility: visibility,
                forceFullRedraw: wasHidden
            )
            if wasHidden {
                active.panel.orderFrontRegardless()
                active.view.displayIfNeeded()
            }
        }
    }

    private func findReusablePanel(forAnchor anchor: CGPoint, in screenFrame: CGRect?) -> ActiveWavePanel? {
        var best: ActiveWavePanel?
        var bestDistance = CGFloat.greatestFiniteMagnitude
        for active in panels {
            guard active.screenFrame == screenFrame else { continue }
            guard NeonShakeWavePanelLayout.panelFrame(active.frame, containsVisibleWaveAt: anchor, in: screenFrame) else {
                continue
            }
            let dist = hypot(anchor.x - active.frame.midX, anchor.y - active.frame.midY)
            if dist < bestDistance {
                bestDistance = dist
                best = active
            }
        }
        return best
    }

    private func spawnPanel(
        frame: CGRect,
        screenFrame: CGRect?,
        sharingType: NSWindow.SharingType
    ) -> ActiveWavePanel {
        while panels.count >= Self.maxConcurrentPanels {
            let oldest = panels.removeFirst()
            oldest.view.deactivateBackdrop()
            oldest.panel.orderOut(nil)
            panelIDByWaveID = panelIDByWaveID.filter { $0.value != oldest.id }
        }

        let panel = NSPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        panel.sharingType = sharingType
        panel.identifier = PointeEnvironment.privateOverlayID
        panel.isExcludedFromWindowsMenu = true

        let view = MBNeonShakeWaveView(frame: CGRect(origin: .zero, size: frame.size))
        view.trailAppearance = trailAppearance
        panel.contentView = view

        let active = ActiveWavePanel(panel: panel, view: view, frame: frame, screenFrame: screenFrame)
        panels.append(active)
        return active
    }

    deinit {
        cancelAll()
    }

    // MARK: - Headless isolation & unclipped rendering verification

    static func verifyIsolation() {
        let overlay = MBNeonShakeWaveOverlay()
        let primary = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        let externalLeft = CGRect(x: -1440, y: -460, width: 1440, height: 2560)

        let sampleWave = NeonShakeLocator.Wave(
            id: 1,
            progress: 0.04,
            radius: 178,
            alpha: 0.92,
            center: CGPoint(x: 1280, y: 720)
        )

        // Headless and reduced-motion runs must never spawn live windows.
        overlay.update(
            waves: [sampleWave],
            screenFrameForPoint: { _ in primary },
            phase: 0.5,
            hueShift: 0.2,
            visibility: 1.0,
            sharingType: .none,
            runtimeAllowed: false,
            reducedMotion: false
        )
        precondition(overlay.activePanelCount == 0, "Headless mode must never spawn shake wave panels")
        overlay.update(
            waves: [sampleWave],
            screenFrameForPoint: { _ in primary },
            phase: 0.5,
            hueShift: 0.2,
            visibility: 1.0,
            sharingType: .none,
            runtimeAllowed: true,
            reducedMotion: true
        )
        precondition(overlay.activePanelCount == 0, "Reduced Motion must suppress shake wave panels")

        // Verify clamping across primary and negative-origin external displays.
        let leftEdgeAnchor = CGPoint(x: 24, y: 720)
        let clampedPrimary = NeonShakeWavePanelLayout.panelFrame(forAnchor: leftEdgeAnchor, in: primary)
        precondition(primary.contains(clampedPrimary), "Clamped shake panel must fit strictly inside primary screen: \(clampedPrimary)")
        precondition(NeonShakeWavePanelLayout.panelFrame(clampedPrimary, containsVisibleWaveAt: leftEdgeAnchor, in: primary))

        let extAnchor = CGPoint(x: -1410, y: 400)
        let clampedExt = NeonShakeWavePanelLayout.panelFrame(forAnchor: extAnchor, in: externalLeft)
        precondition(externalLeft.contains(clampedExt), "Clamped shake panel must fit strictly inside negative-origin external screen: \(clampedExt)")
        precondition(NeonShakeWavePanelLayout.panelFrame(clampedExt, containsVisibleWaveAt: extAnchor, in: externalLeft))

        // Verify offscreen pixel rendering: full-size wave at spawn (p = 0.03, r = 182) plus a
        // slightly drifted follow-up ping (+52 pt) render rich visible pixels with ZERO clipping on
        // all four 680x680 panel borders.
        let side = Int(NeonShakeWavePanelLayout.panelSize)
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: side, pixelsHigh: side,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ), let ctx = NSGraphicsContext(bitmapImageRep: bitmap) else {
            preconditionFailure("Shake wave verification bitmap unavailable")
        }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = ctx

        let waveView = MBNeonShakeWaveView(frame: CGRect(x: 0, y: 0, width: side, height: side))
        if let starlight = BuiltinCursorPacks.pack(id: "builtin.starlight_comet") {
            waveView.trailAppearance = MBCursorTrailAppearance.make(for: starlight)
        }
        waveView.update(
            locatorWaves: [
                NeonShakeLocator.Wave(id: 1, progress: 0.03, radius: 182, alpha: 0.90, center: .zero),
                NeonShakeLocator.Wave(id: 2, progress: 0.24, radius: 105, alpha: 1.0, center: CGPoint(x: 52, y: -12)),
                NeonShakeLocator.Wave(id: 3, progress: 0.58, radius: 42, alpha: 0.96, center: .zero),
            ],
            phase: 1.25,
            hueShift: 0.2,
            visibility: 1.0,
            forceFullRedraw: true
        )
        ctx.cgContext.clear(waveView.bounds)
        waveView.draw(waveView.bounds)
        ctx.flushGraphics()

        var litPixels = 0
        for y in stride(from: 0, to: side, by: 4) {
            for x in stride(from: 0, to: side, by: 4) {
                if (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.20 {
                    litPixels += 1
                }
            }
        }
        precondition(litPixels > 400, "Shake wave view rendered too few visible pixels: \(litPixels)")

        for border in [0, side - 1] {
            for idx in stride(from: 0, to: side, by: 6) {
                let edgeAlphaV = bitmap.colorAt(x: border, y: idx)?.alphaComponent ?? 1
                let edgeAlphaH = bitmap.colorAt(x: idx, y: border)?.alphaComponent ?? 1
                precondition(
                    edgeAlphaV < 0.02 && edgeAlphaH < 0.02,
                    "Shake wave clipped at 680x680 stationary panel border (border=\(border), idx=\(idx), v=\(edgeAlphaV), h=\(edgeAlphaH))"
                )
            }
        }

        // Also verify adaptive contrast fallback remains isolated (zero live backdrop layers) and renders cleanly.
        if let swissMono = BuiltinCursorPacks.pack(id: "builtin.swiss_mono") {
            waveView.trailAppearance = MBCursorTrailAppearance.make(for: swissMono)
            waveView.simulatedBackgroundLuminanceAt = { pt in pt.x < CGFloat(side) * 0.5 ? 0.08 : 0.95 }
            ctx.cgContext.clear(waveView.bounds)
            waveView.draw(waveView.bounds)
            ctx.flushGraphics()
            precondition(!waveView.isBackdropActiveForTesting, "Isolated shake wave view must keep CABackdropLayer disabled")
        }
    }
}

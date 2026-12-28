import AppKit
import OSLog
import PointeCore
import QuartzCore

/// Coordinates the 120 Hz volumetric cursor trail, motion flashes/sparks, shake-to-locate
/// beacon waves, hidden magic gestures, and window drag comet overlays.
final class PointeCursorOverlay {
    private final class DisplayLinkProxy: NSObject {
        weak var owner: PointeCursorOverlay?
        init(owner: PointeCursorOverlay) { self.owner = owner }
        @objc func step(_ link: CADisplayLink) {
            owner?.displayLinkTick()
        }
    }

    private let preferences: PointePreferences
    private let packController: MBOsCursorPackController

    private var trailPanel: NSPanel?
    private let trailView = MBNeonTrailView(frame: CGRect(
        origin: .zero,
        size: CGSize(width: NeonTrailPanelAnchor.panelSize, height: NeonTrailPanelAnchor.panelSize)
    ))
    private var trailAnchor = NeonTrailPanelAnchor()
    private var neonTrail = NeonCursorTrail()
    private var shakeLocator = NeonShakeLocator()
    private var lightFlashes = NeonLightFlashEmitter()
    private var gestureRecognizer = NeonGestureRecognizer()
    private let neonEffects = MBNeonEffectOverlay()
    private let shakeWaveOverlay = MBNeonShakeWaveOverlay()
    private let windowTrailOverlay = MBNeonWindowTrailOverlay()
    private let screenCaptureObserver = MBScreenCaptureObserver()

    private var displayLink: CADisplayLink?
    private var displayLinkProxy: DisplayLinkProxy?
    private var displayLinkScreenID: CGDirectDisplayID?
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var pollTimer: Timer?

    private var currentRole: CursorPackRole = .arrow
    private var lastVisibilitySampleAt: TimeInterval = 0
    private var previewGestureSequence: UInt64 = 0
    private struct OverlayPrefsSnapshot: Equatable {
        let cursorSize: CursorSizeTier
        let isCursorEnabled: Bool
        let effectsEnabled: Bool
        let trailEnabled: Bool
        let flashesAndSparksEnabled: Bool
        let shakeLocatorEnabled: Bool
        let gesturesEnabled: Bool
        let windowDragTrailEnabled: Bool
        let showInScreenRecordings: Bool
        let osCursorPackID: String
        let reducedMotion: Bool
    }

    private var lastAppliedPrefs: OverlayPrefsSnapshot?
    private var lastSyncedCursorSize: CursorSizeTier
    private var lastSyncedCursorEnabled: Bool
    private var captureSuppressed = false
    private var cursorSuppressed = false

    private var trailAppearance: MBCursorTrailAppearance = .defaultSystem
    private var syncedEffectivePack: CursorPack?
    private var hasSyncedTrailAppearance = false

    private var activePackObserver: NSObjectProtocol?
    private var preferencesObserver: NSObjectProtocol?
    private var accessibilityObserver: NSObjectProtocol?

    private let log = Logger(subsystem: "io.pointe.mac", category: "CursorOverlay")

    private var runtimeAllowed: Bool {
        !PointeEnvironment.isIsolatedRun
            && !PointeEnvironment.isRenderingSnapshots
            && !PointeEnvironment.isStandaloneCheck
            && NSApp != nil
            && NSApp.activationPolicy() != .prohibited
    }

    private var reducedMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private var anyEffectEnabled: Bool {
        preferences.effectsEnabled && (
            preferences.trailEnabled
                || preferences.flashesAndSparksEnabled
                || preferences.shakeLocatorEnabled
                || preferences.gesturesEnabled
                || preferences.windowDragTrailEnabled
        )
    }

    init(preferences: PointePreferences = .shared, packController: MBOsCursorPackController) {
        self.preferences = preferences
        self.packController = packController
        self.lastSyncedCursorSize = preferences.cursorSize
        self.lastSyncedCursorEnabled = preferences.isCursorEnabled

        if runtimeAllowed {
            screenCaptureObserver.start { [weak self] in self?.handleScreenCaptureStateChanged() }
            activePackObserver = NotificationCenter.default.addObserver(
                forName: MBOsCursorPackController.activePackDidChangeNotification,
                object: packController,
                queue: .main
            ) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let pack = (note.object as? MBOsCursorPackController)?.activeEffectivePack
                        ?? self.packController.activeEffectivePack
                    self.refreshTrailAppearance(for: pack, cursorReapplied: true)
                }
            }
            preferencesObserver = NotificationCenter.default.addObserver(
                forName: PointePreferences.changedNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.applyPreferences()
            }
            accessibilityObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.applyPreferences()
            }
        }
    }

    func applyPreferences() {
        guard runtimeAllowed else {
            stop()
            return
        }
        let snapshot = OverlayPrefsSnapshot(
            cursorSize: preferences.cursorSize,
            isCursorEnabled: preferences.isCursorEnabled,
            effectsEnabled: preferences.effectsEnabled,
            trailEnabled: preferences.trailEnabled,
            flashesAndSparksEnabled: preferences.flashesAndSparksEnabled,
            shakeLocatorEnabled: preferences.shakeLocatorEnabled,
            gesturesEnabled: preferences.gesturesEnabled,
            windowDragTrailEnabled: preferences.windowDragTrailEnabled,
            showInScreenRecordings: preferences.showInScreenRecordings,
            osCursorPackID: preferences.osCursorPackID,
            reducedMotion: reducedMotion
        )
        if lastAppliedPrefs == snapshot && hasSyncedTrailAppearance {
            return
        }
        lastAppliedPrefs = snapshot

        let cursorGeometryChanged = preferences.cursorSize != lastSyncedCursorSize
            || preferences.isCursorEnabled != lastSyncedCursorEnabled
        lastSyncedCursorSize = preferences.cursorSize
        lastSyncedCursorEnabled = preferences.isCursorEnabled
        if cursorGeometryChanged {
            resetTrailForCursorGeometryChange()
        }

        if Thread.isMainThread {
            MainActor.assumeIsolated {
                refreshTrailAppearance(for: packController.activeEffectivePack)
            }
        }
        let sharing: NSWindow.SharingType = preferences.showInScreenRecordings ? .readOnly : .none
        trailPanel?.sharingType = sharing
        shakeWaveOverlay.refreshSharingType(sharing)
        neonEffects.refreshSharingType()
        windowTrailOverlay.refreshSharingType()

        if !preferences.effectsEnabled || reducedMotion {
            resetTransientEffects()
        } else {
            if !preferences.trailEnabled { neonTrail.reset() }
            if !preferences.flashesAndSparksEnabled { lightFlashes.reset() }
            if !preferences.shakeLocatorEnabled {
                shakeLocator.reset()
                shakeWaveOverlay.cancelAll()
            }
            if !preferences.gesturesEnabled {
                gestureRecognizer.reset()
                neonEffects.cancelAll()
            }
            if !preferences.windowDragTrailEnabled {
                windowTrailOverlay.reset()
            }
        }

        if anyEffectEnabled && !reducedMotion {
            screenCaptureObserver.start { [weak self] in self?.handleScreenCaptureStateChanged() }
            installMonitors()
            tick()
        } else {
            screenCaptureObserver.stop()
            captureSuppressed = false
            removeMonitors()
            setDisplayLinkActive(false, on: nil)
            setPollTimerActive(false)
            hideTrailPanel()
        }
    }

    func stop() {
        screenCaptureObserver.stop()
        captureSuppressed = false
        cursorSuppressed = false
        removeMonitors()
        setPollTimerActive(false)
        tearDownDisplayLink()
        resetTransientEffects()
        lastVisibilitySampleAt = 0
    }

    /// Triggers a preview gesture centered at the given global AppKit screen point,
    /// cycling deterministic kinetic impulses so repeated clicks feel alive and distinct.
    func previewGesture(_ kind: NeonGestureKind, at screenPoint: CGPoint) {
        guard runtimeAllowed, !reducedMotion, let screen = screen(at: screenPoint) else { return }
        previewGestureSequence &+= 1
        let kindSalt: UInt64
        switch kind {
        case .portal: kindSalt = 1
        case .infinity: kindSalt = 2
        case .lightning: kindSalt = 3
        case .star: kindSalt = 4
        }
        let seed = NeonKineticPhysics.mixSeed(previewGestureSequence, kindSalt) | 1
        let uDir = NeonKineticPhysics.unitFloat(seed: seed, slot: 1)
        let uAngle = NeonKineticPhysics.signedFloat(seed: seed, slot: 2)
        let uVelAngle = NeonKineticPhysics.unitFloat(seed: seed, slot: 3) * 2 * .pi
        let uEnergy = NeonKineticPhysics.unitFloat(seed: seed, slot: 4)
        let uAspect = NeonKineticPhysics.signedFloat(seed: seed, slot: 5)

        let energy: CGFloat = 0.40 + 0.56 * uEnergy
        let speed: CGFloat = 950 + 1450 * energy
        let impulseSpeed: CGFloat = 700 + 1250 * energy
        let velocity = CGPoint(x: cos(uVelAngle) * impulseSpeed, y: sin(uVelAngle) * impulseSpeed)
        let direction: NeonRotationDirection = (previewGestureSequence &+ (uDir > 0.5 ? 1 : 0)).isMultiple(of: 2)
            ? .counterClockwise : .clockwise
        let angle: CGFloat
        switch kind {
        case .portal:
            angle = uAngle * .pi
        case .infinity:
            angle = uAngle * 0.58
        case .lightning:
            angle = uAngle * 0.52
        case .star:
            angle = uAngle * 0.62
        }
        let spinSign: CGFloat = direction == .clockwise ? -1 : 1
        let angularVelocity: CGFloat = kind == .lightning ? 0 : spinSign * (8 + 13 * energy)
        let event = NeonGestureEvent(
            kind: kind,
            center: screenPoint,
            radius: 56 + 10 * energy,
            direction: direction,
            timestamp: now,
            velocity: velocity,
            speed: speed,
            angle: angle,
            energy: energy,
            angularVelocity: angularVelocity,
            aspect: 1.0 + uAspect * 0.16,
            seed: seed
        )
        neonEffects.trigger(event, in: screen.frame, runtimeAllowed: runtimeAllowed, reducedMotion: false)
    }

    private func resetTransientEffects() {
        neonTrail.reset()
        shakeLocator.reset()
        lightFlashes.reset()
        gestureRecognizer.reset()
        neonEffects.cancelAll()
        shakeWaveOverlay.cancelAll()
        windowTrailOverlay.reset()
        hideTrailPanel()
        setDisplayLinkActive(false, on: nil)
    }

    private func resetTrailForCursorGeometryChange() {
        currentRole = .arrow
        lastVisibilitySampleAt = 0
        MBSystemCursorVisibility.resetCache()
        neonTrail.reset()
        shakeLocator.reset()
        lightFlashes.reset()
        shakeWaveOverlay.cancelAll()
        hideTrailPanel()
    }

    private func refreshTrailAppearance(for pack: CursorPack?, cursorReapplied: Bool = false) {
        let packChanged = hasSyncedTrailAppearance && syncedEffectivePack?.id != pack?.id
        let sizeChanged = preferences.cursorSize != lastSyncedCursorSize
            || preferences.isCursorEnabled != lastSyncedCursorEnabled
        if sizeChanged {
            lastSyncedCursorSize = preferences.cursorSize
            lastSyncedCursorEnabled = preferences.isCursorEnabled
        }
        if packChanged || sizeChanged {
            resetTrailForCursorGeometryChange()
        } else if cursorReapplied {
            // WindowServer just finished applying the new pack/size asynchronously; drop cached cursor identity
            // so the very next visibility tick reads the freshly registered hotspot instead of a stale one.
            currentRole = .arrow
            lastVisibilitySampleAt = 0
            MBSystemCursorVisibility.resetCache()
        }
        if hasSyncedTrailAppearance, syncedEffectivePack == pack { return }
        syncedEffectivePack = pack
        hasSyncedTrailAppearance = true

        let next = MBCursorTrailAppearance.make(for: pack)
        trailAppearance = next
        trailView.trailAppearance = next
        shakeWaveOverlay.trailAppearance = next
        neonEffects.trailAppearance = next
        windowTrailOverlay.trailAppearance = next
        if trailPanel?.isVisible == true {
            trailView.needsDisplay = true
        }
    }

    private var activeVisualPack: CursorPack? {
        preferences.isCursorEnabled ? syncedEffectivePack : nil
    }

    private func emitterState(for pointer: CGPoint) -> (center: CGPoint, edge: [CGPoint]) {
        let pack = activeVisualPack
        let sizeTier = preferences.cursorSize
        let offset = CursorView.emitterOffset(for: currentRole, pack: pack, sizeTier: sizeTier)
        let center = CGPoint(x: pointer.x + offset.x, y: pointer.y + offset.y)
        let radius = CursorView.emitterRadius(
            for: sizeTier,
            hasCustomPack: pack != nil,
            shakeScale: shakeLocator.scale,
            role: currentRole
        )
        return (center, CursorView.emitterEdge(radius: radius))
    }

    private func privateOverlayWindowNumbers() -> Set<Int> {
        var ids = Set<Int>()
        if let n = trailPanel?.windowNumber, n > 0 { ids.insert(n) }
        for n in shakeWaveOverlay.ownWindowNumbers() where n > 0 { ids.insert(n) }
        for n in windowTrailOverlay.ownWindowNumbers() where n > 0 { ids.insert(n) }
        return ids
    }

    private func makeTrailPanel(size: CGSize) -> NSPanel {
        let panel = NSPanel(
            contentRect: CGRect(origin: .zero, size: size),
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
        panel.sharingType = preferences.showInScreenRecordings ? .readOnly : .none
        panel.identifier = PointeEnvironment.privateOverlayID
        panel.isExcludedFromWindowsMenu = true
        return panel
    }

    private func hideTrailPanel() {
        trailPanel?.orderOut(nil)
        trailView.clearDirtyTracking()
        trailAnchor.reset()
    }

    private func installMonitors() {
        guard globalMonitor == nil, localMonitor == nil else { return }
        let mask: NSEvent.EventTypeMask = [
            .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
            .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
            .otherMouseDown, .otherMouseUp, .scrollWheel,
        ]
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            self?.receive(event)
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            self?.receive(event)
            return event
        }
    }

    private func removeMonitors() {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        globalMonitor = nil
        localMonitor = nil
    }

    private func receive(_ event: NSEvent) {
        guard runtimeAllowed, anyEffectEnabled, !reducedMotion else { return }
        let timestamp = now
        if screenCaptureObserver.isCaptureActive(now: timestamp) {
            suppressForScreenCapture()
            return
        }
        if captureSuppressed {
            captureSuppressed = false
        }

        let isMotionEvent: Bool
        switch event.type {
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            isMotionEvent = true
        case .leftMouseDown, .rightMouseDown, .otherMouseDown,
             .leftMouseUp, .rightMouseUp, .otherMouseUp, .scrollWheel:
            isMotionEvent = false
            gestureRecognizer.clearMotionBuffer()
            shakeLocator.clearStrokeTracking()
        default:
            isMotionEvent = false
        }

        let pointer = NSEvent.mouseLocation
        if event.type == .leftMouseDown {
            if preferences.windowDragTrailEnabled {
                windowTrailOverlay.handleMouseDown(
                    pointer: pointer,
                    now: timestamp,
                    excludingWindowNumbers: privateOverlayWindowNumbers(),
                    runtimeAllowed: runtimeAllowed,
                    reducedMotion: false
                )
            }
            if preferences.flashesAndSparksEnabled, !cursorSuppressed, let clickScreen = screen(at: pointer) {
                let emitter = emitterState(for: pointer)
                lightFlashes.recordClick(
                    position: emitter.center,
                    visibleFrame: clickScreen.visibleFrame,
                    now: timestamp,
                    reducedMotion: false
                )
            }
        } else if event.type == .leftMouseUp {
            if preferences.windowDragTrailEnabled || windowTrailOverlay.isTracking {
                windowTrailOverlay.handleMouseUp(now: timestamp)
            }
        }

        if isMotionEvent, !cursorSuppressed, let screen = screen(at: pointer) {
            let buttonsDown = NSEvent.pressedMouseButtons != 0 || event.type != .mouseMoved

            let emitterOffset = CursorView.emitterOffset(
                for: currentRole,
                pack: activeVisualPack,
                sizeTier: preferences.cursorSize
            )
            let emitterCenter = CGPoint(x: pointer.x + emitterOffset.x, y: pointer.y + emitterOffset.y)

            if preferences.shakeLocatorEnabled {
                shakeLocator.record(
                    position: emitterCenter,
                    visibleFrame: screen.visibleFrame,
                    now: timestamp,
                    buttonsPressed: buttonsDown,
                    reducedMotion: false,
                    enabled: true
                )
            } else if shakeLocator.isActive {
                shakeLocator.reset()
            }

            let emitter = emitterState(for: pointer)
            let origin = CursorView.neonOrigin(at: emitter.center)
            let activeEdge = emitter.edge
            let draggingWindow = (event.type == .leftMouseDragged && preferences.windowDragTrailEnabled)
                ? windowTrailOverlay.handleMouseDragged(
                    pointer: pointer,
                    now: timestamp,
                    excludingWindowNumbers: privateOverlayWindowNumbers(),
                    runtimeAllowed: runtimeAllowed,
                    reducedMotion: false,
                    displayNow: false
                )
                : false

            if draggingWindow {
                neonTrail.advance(to: origin, edge: [], visibleFrame: screen.visibleFrame, now: timestamp, reducedMotion: false)
                lightFlashes.advance(now: timestamp, reducedMotion: false)
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                windowTrailOverlay.flushVisibleLayers()
                CATransaction.commit()
            } else {
                if preferences.trailEnabled || preferences.flashesAndSparksEnabled {
                    neonTrail.record(position: origin, edge: activeEdge, visibleFrame: screen.visibleFrame, now: timestamp, reducedMotion: false)
                }
                if preferences.flashesAndSparksEnabled {
                    lightFlashes.recordMotion(
                        position: origin,
                        visibleFrame: screen.visibleFrame,
                        now: timestamp,
                        speed: neonTrail.smoothedSpeed,
                        accelerationBoost: neonTrail.accelerationBoost,
                        reducedMotion: false
                    )
                }
            }

            if preferences.gesturesEnabled,
               let gesture = gestureRecognizer.record(
                   position: pointer,
                   visibleFrame: screen.visibleFrame,
                   now: timestamp,
                   buttonsPressed: buttonsDown,
                   enabled: !shakeLocator.isActive
               ) {
                neonEffects.trigger(gesture, in: screen.frame, runtimeAllowed: runtimeAllowed, reducedMotion: false)
            }

            // Record every HID sample immediately for smooth spline fidelity, while letting CADisplayLink
            // present at native vsync (avoiding synchronous 250 Hz `CATransaction.flush()` stalls).
            if displayLink == nil || displayLink?.isPaused == true {
                tick()
            }
            return
        }

        if displayLink == nil || displayLink?.isPaused == true {
            tick()
        }
    }

    private func renderTrail(
        origin: CGPoint,
        activeEdge: [CGPoint],
        screenFrame: CGRect,
        timestamp: TimeInterval,
        displayNow: Bool
    ) {
        let hueShift = CGFloat((1 - cos(timestamp * 2 * .pi / 9)) / 2)
        let intensity = min(1.0, CGFloat(preferences.trailIntensity))
        let sharing: NSWindow.SharingType = preferences.showInScreenRecordings ? .readOnly : .none

        let worldWaves = preferences.shakeLocatorEnabled ? shakeLocator.activeWaves(at: timestamp) : []
        shakeWaveOverlay.update(
            waves: worldWaves,
            screenFrameForPoint: { [weak self] pt in
                self?.screen(at: pt)?.frame ?? screenFrame
            },
            phase: timestamp,
            hueShift: hueShift,
            visibility: intensity,
            sharingType: sharing,
            runtimeAllowed: runtimeAllowed,
            reducedMotion: reducedMotion
        )

        let hasDynamicLight = preferences.flashesAndSparksEnabled && !lightFlashes.isEmpty
        let hasTrail = preferences.trailEnabled && !neonTrail.isEmpty

        if !hasTrail && !hasDynamicLight {
            if trailPanel?.isVisible == true { hideTrailPanel() }
            return
        }

        let rawTrailCenter = trailAnchor.center(for: origin)
        let trailFrame = NeonTrailPanelAnchor.panelFrame(forCenter: rawTrailCenter, in: screenFrame)
        let trailCenter = CGPoint(x: trailFrame.midX, y: trailFrame.midY)
        let renderedNodes = hasTrail ? neonTrail.renderPoints(relativeTo: trailCenter, now: timestamp) : []
        let flashes = hasDynamicLight ? lightFlashes.activeFlashes(relativeTo: trailCenter, now: timestamp) : []
        let sparks = hasDynamicLight ? lightFlashes.activeSparks(relativeTo: trailCenter, now: timestamp) : []

        guard renderedNodes.count >= 2 || !flashes.isEmpty || !sparks.isEmpty else {
            if trailPanel?.isVisible == true { hideTrailPanel() }
            return
        }

        if trailPanel == nil {
            let panel = makeTrailPanel(size: trailFrame.size)
            panel.contentView = trailView
            trailPanel = panel
        }
        trailPanel?.sharingType = sharing

        let headOffset = CGPoint(x: origin.x - trailCenter.x, y: origin.y - trailCenter.y)
        let wasHidden = trailPanel?.isVisible != true
        let panelMoved = trailPanel?.frame.origin != trailFrame.origin
        if panelMoved { trailPanel?.setFrameOrigin(trailFrame.origin) }

        let hull = CursorView.silhouetteHull(for: currentRole, pack: activeVisualPack, sizeTier: preferences.cursorSize)
        trailView.update(
            nodes: renderedNodes,
            headOffset: headOffset,
            currentEdge: activeEdge,
            silhouetteHull: hull,
            locatorWaves: [],
            flashes: flashes,
            sparks: sparks,
            phase: timestamp,
            hueShift: hueShift,
            visibility: intensity,
            panelMoved: panelMoved || wasHidden
        )

        if wasHidden {
            trailPanel?.orderFrontRegardless()
        }
        if displayNow || panelMoved || wasHidden {
            trailView.displayIfNeeded()
        }
    }

    private func presentationAllowed() -> Bool {
        let sample = MBSystemCursorVisibility.sampleVisibilityAndRole(
            pack: activeVisualPack,
            sizeTier: preferences.cursorSize
        )
        currentRole = sample.role
        return sample.shown
    }

    private func handleScreenCaptureStateChanged() {
        guard runtimeAllowed else { return }
        if screenCaptureObserver.isCaptureActive(now: now, forceRefresh: true) {
            suppressForScreenCapture()
        } else if captureSuppressed {
            captureSuppressed = false
            tick()
        }
    }

    private func suppressForScreenCapture() {
        captureSuppressed = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hideTrailPanel()
        neonEffects.cancelAll()
        shakeWaveOverlay.cancelAll()
        windowTrailOverlay.reset()
        CATransaction.commit()
        CATransaction.flush()
        neonTrail.reset()
        shakeLocator.reset()
        lightFlashes.reset()
        gestureRecognizer.reset()
        setDisplayLinkActive(false, on: nil)
        setPollTimerActive(anyEffectEnabled)
    }

    private func suppressForSystemCursor() {
        if !cursorSuppressed {
            cursorSuppressed = true
            resetTransientEffects()
        }
        setPollTimerActive(anyEffectEnabled)
    }

    private func displayLinkTick() {
        guard runtimeAllowed, anyEffectEnabled, !reducedMotion else {
            setDisplayLinkActive(false, on: nil)
            return
        }
        let timestamp = now
        let shown: Bool
        if timestamp - lastVisibilitySampleAt >= 1.0 / 15.0 {
            lastVisibilitySampleAt = timestamp
            shown = presentationAllowed()
        } else {
            shown = !cursorSuppressed
        }
        tick(systemCursorShown: shown)
    }

    private func tick(systemCursorShown: Bool? = nil) {
        guard runtimeAllowed, anyEffectEnabled, !reducedMotion else {
            setDisplayLinkActive(false, on: nil)
            setPollTimerActive(false)
            return
        }
        let timestamp = now
        let pointer = NSEvent.mouseLocation
        guard let screen = screen(at: pointer) else {
            resetTransientEffects()
            setPollTimerActive(false)
            return
        }
        if screenCaptureObserver.isCaptureActive(now: timestamp) {
            suppressForScreenCapture()
            return
        }
        if captureSuppressed {
            captureSuppressed = false
        }
        let shown = systemCursorShown ?? {
            lastVisibilitySampleAt = timestamp
            return presentationAllowed()
        }()
        guard shown else {
            suppressForSystemCursor()
            return
        }
        cursorSuppressed = false

        let hadTrail = !neonTrail.isEmpty || trailPanel?.isVisible == true || shakeWaveOverlay.activePanelCount > 0
        let hadWindowTrail = windowTrailOverlay.isActive
        let leftButtonDown = (NSEvent.pressedMouseButtons & 1) != 0

        if preferences.windowDragTrailEnabled
            && (leftButtonDown || windowTrailOverlay.isTracking || windowTrailOverlay.isActive) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            windowTrailOverlay.syncTick(
                leftButtonDown: leftButtonDown,
                pointer: pointer,
                now: timestamp,
                excludingWindowNumbers: privateOverlayWindowNumbers(),
                runtimeAllowed: runtimeAllowed,
                reducedMotion: false
            )
            CATransaction.commit()
        }

        if preferences.shakeLocatorEnabled {
            shakeLocator.advance(now: timestamp, reducedMotion: false)
        }
        if preferences.flashesAndSparksEnabled {
            lightFlashes.advance(now: timestamp, reducedMotion: false)
        }

        let emitter = emitterState(for: pointer)
        let origin = CursorView.neonOrigin(at: emitter.center)
        let activeEdge = emitter.edge

        if preferences.trailEnabled || preferences.flashesAndSparksEnabled {
            neonTrail.advance(
                to: origin,
                edge: windowTrailOverlay.isDraggingWindow ? [] : activeEdge,
                visibleFrame: screen.visibleFrame,
                now: timestamp,
                reducedMotion: false
            )
        }

        let hasLight = preferences.flashesAndSparksEnabled && !lightFlashes.isEmpty
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        renderTrail(
            origin: origin,
            activeEdge: activeEdge,
            screenFrame: screen.frame,
            timestamp: timestamp,
            displayNow: false
        )
        CATransaction.commit()

        let needsDisplayLink = !neonTrail.isEmpty || hadTrail || hasLight
            || windowTrailOverlay.isTracking || windowTrailOverlay.isActive || hadWindowTrail
            || shakeLocator.isActive || shakeWaveOverlay.activePanelCount > 0
        if needsDisplayLink {
            setDisplayLinkActive(true, on: screen)
            setPollTimerActive(false)
        } else {
            setDisplayLinkActive(false, on: nil)
            setPollTimerActive(true)
        }
    }

    private func setPollTimerActive(_ active: Bool) {
        if !active {
            pollTimer?.invalidate()
            pollTimer = nil
            return
        }
        guard pollTimer == nil else { return }
        let timer = Timer(timeInterval: 0.12, repeats: true) { [weak self] _ in
            guard let self else { return }
            let timestamp = self.now
            if self.screenCaptureObserver.isCaptureActive(now: timestamp) {
                self.suppressForScreenCapture()
                return
            }
            if self.captureSuppressed {
                self.captureSuppressed = false
                self.tick()
                return
            }
            self.lastVisibilitySampleAt = timestamp
            let shown = self.presentationAllowed()
            if shown == self.cursorSuppressed {
                self.tick(systemCursorShown: shown)
            }
        }
        timer.tolerance = 0.02
        pollTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func setDisplayLinkActive(_ active: Bool, on screen: NSScreen?) {
        guard runtimeAllowed else {
            tearDownDisplayLink()
            return
        }
        if !active {
            displayLink?.isPaused = true
            return
        }
        let targetID = displayID(for: screen)
        if displayLink == nil || (targetID != nil && targetID != displayLinkScreenID) {
            tearDownDisplayLink()
            guard let screen else { return }
            let proxy = DisplayLinkProxy(owner: self)
            let link = screen.displayLink(target: proxy, selector: #selector(DisplayLinkProxy.step(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            link.add(to: .main, forMode: .common)
            displayLinkProxy = proxy
            displayLink = link
            displayLinkScreenID = targetID
        }
        displayLink?.isPaused = false
    }

    private func tearDownDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
        displayLinkProxy = nil
        displayLinkScreenID = nil
    }

    private func screen(at pointer: CGPoint) -> NSScreen? {
        NSScreen.screens.first { frameContains(pointer, in: $0.frame) }
            ?? NSScreen.screens.first { $0.frame.contains(pointer) }
    }

    private func frameContains(_ point: CGPoint, in frame: CGRect) -> Bool {
        frame.minX <= point.x && point.x < frame.maxX && frame.minY < point.y && point.y <= frame.maxY
    }

    private func displayID(for screen: NSScreen?) -> CGDirectDisplayID? {
        (screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    deinit {
        stop()
        if let activePackObserver { NotificationCenter.default.removeObserver(activePackObserver) }
        if let preferencesObserver { NotificationCenter.default.removeObserver(preferencesObserver) }
        if let accessibilityObserver { NSWorkspace.shared.notificationCenter.removeObserver(accessibilityObserver) }
    }
}

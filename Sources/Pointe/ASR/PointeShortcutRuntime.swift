import AppKit
import Carbon
import Foundation
import OSLog
import PointeCore

/// Hosts global & local shortcut monitoring for Pointe dictation:
/// - Modifier-only chords (`⌃ ⌥` hold, `⌃ ⌥ ×2` double-tap) via `NSEvent` monitors + `PointeModifierGestureDetector`.
/// - Conventional key combinations (`⌘ ⇧ D`, `⌥ Space`, `F5`) via Carbon `RegisterEventHotKey` (works without Accessibility).
/// - Escape key cancellation while hands-free dictation is active.
@MainActor
final class PointeShortcutRuntime {
    private static let holdActionID = "dictation.hold"
    private static let handsFreeActionID = "dictation.handsfree"
    private static let carbonSignature: OSType = 0x504E5445 // 'PNTE'
    private static let carbonHandsFreeID: UInt32 = 1
    private static let log = Logger(subsystem: PointeEnvironment.bundleIdentifier, category: "Shortcuts")

    private struct ConfigSnapshot: Equatable {
        let dictationEnabled: Bool
        let holdShortcut: String
        let handsFreeShortcut: String
        let canListenGlobalModifiers: Bool
        let isPausedForRecorder: Bool
    }

    private let preferences: PointePreferences
    private let access: PointeShortcutAccess
    private var lastAppliedConfig: ConfigSnapshot?

    var onHoldBegan: (() -> Void)?
    var onHoldEnded: (() -> Void)?
    var onHandsFreeToggled: (() -> Void)?
    var onEscapePressed: (() -> Void)?

    private var detector = PointeModifierGestureDetector(actions: [])
    private var holdTimer: Timer?
    private var localFlagsMonitor: Any?
    private var globalFlagsMonitor: Any?
    private var localKeyDownMonitor: Any?
    private var globalKeyDownMonitor: Any?
    private var isPausedForRecorder = false
    private var escapeMonitorActive = false

    // Carbon HotKey state
    private var carbonHandlerRef: EventHandlerRef?
    private var carbonHotKeyRef: EventHotKeyRef?
    private var escapeLocalMonitor: Any?
    private var escapeGlobalMonitor: Any?

    private var preferencesObserver: NSObjectProtocol?
    private var accessObserver: NSObjectProtocol?

    init(preferences: PointePreferences = .shared, access: PointeShortcutAccess? = nil) {
        self.preferences = preferences
        self.access = access ?? .shared
    }

    func start() {
        guard !PointeEnvironment.isIsolatedRun else { return }
        access.startObserving()

        preferencesObserver = NotificationCenter.default.addObserver(
            forName: PointePreferences.changedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.reconfigure(force: false) }
        }
        accessObserver = NotificationCenter.default.addObserver(
            forName: PointeShortcutAccess.statusChangedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.reconfigure(force: true) }
        }

        reconfigure(force: true)
    }

    func stop() {
        teardownMonitors()
        unregisterCarbonHotKey()
        if let preferencesObserver {
            NotificationCenter.default.removeObserver(preferencesObserver)
            self.preferencesObserver = nil
        }
        if let accessObserver {
            NotificationCenter.default.removeObserver(accessObserver)
            self.accessObserver = nil
        }
    }

    func setPausedForRecorder(_ paused: Bool) {
        guard isPausedForRecorder != paused else { return }
        isPausedForRecorder = paused
        if paused {
            _ = detector.reset()
            holdTimer?.invalidate()
            holdTimer = nil
            unregisterCarbonHotKey()
            lastAppliedConfig = nil
        } else {
            reconfigure(force: true)
        }
    }

    func setEscapeCancellationActive(_ active: Bool) {
        escapeMonitorActive = active
        if active && localKeyDownMonitor == nil {
            if escapeLocalMonitor == nil {
                escapeLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                    if event.keyCode == 53 { self?.onEscapePressed?() }
                    return event
                }
            }
            if escapeGlobalMonitor == nil, access.canListenGlobalModifiers {
                escapeGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
                    if event.keyCode == 53 {
                        Task { @MainActor in self?.onEscapePressed?() }
                    }
                }
            }
        } else if !active {
            if let m = escapeLocalMonitor { NSEvent.removeMonitor(m); escapeLocalMonitor = nil }
            if let m = escapeGlobalMonitor { NSEvent.removeMonitor(m); escapeGlobalMonitor = nil }
        }
    }

    func reconfigure(force: Bool = false) {
        guard !PointeEnvironment.isIsolatedRun else { return }

        let snapshot = ConfigSnapshot(
            dictationEnabled: preferences.dictationEnabled,
            holdShortcut: preferences.dictationHoldShortcut,
            handsFreeShortcut: preferences.dictationHandsFreeShortcut,
            canListenGlobalModifiers: access.canListenGlobalModifiers,
            isPausedForRecorder: isPausedForRecorder
        )
        if !force, lastAppliedConfig == snapshot {
            return
        }
        lastAppliedConfig = snapshot

        teardownMonitors()
        unregisterCarbonHotKey()

        guard preferences.dictationEnabled, !isPausedForRecorder else {
            access.updateGlobalModifierStatus(.notInstalled)
            access.updateCarbonHotKeyStatus(registered: false)
            Self.log.info("Shortcuts paused (enabled=\(self.preferences.dictationEnabled, privacy: .public), recorder=\(self.isPausedForRecorder, privacy: .public))")
            return
        }

        let holdShortcut = preferences.resolvedHoldShortcut
        let handsFreeShortcut = preferences.resolvedHandsFreeShortcut

        var modifierActions: [PointeModifierGestureDetector.Action] = []
        if case .modifier(let mod) = holdShortcut {
            modifierActions.append(.init(id: Self.holdActionID, shortcut: PointeModifierShortcut(modifiers: mod.modifiers, doubleTap: false)))
        }
        if case .modifier(let mod) = handsFreeShortcut {
            modifierActions.append(.init(id: Self.handsFreeActionID, shortcut: PointeModifierShortcut(modifiers: mod.modifiers, doubleTap: mod.doubleTap)))
        }

        detector = PointeModifierGestureDetector(actions: modifierActions)

        if !modifierActions.isEmpty {
            installModifierMonitors()
        } else {
            access.updateGlobalModifierStatus(.notInstalled)
        }

        if case .keyCombo(let combo) = handsFreeShortcut {
            registerCarbonHotKey(combo)
        } else {
            access.updateCarbonHotKeyStatus(registered: false)
        }

        Self.log.info("Shortcuts configured: hold=\(holdShortcut.displayString, privacy: .public), handsFree=\(handsFreeShortcut.displayString, privacy: .public), globalModifiers=\(self.access.globalModifierStatus.rawValue, privacy: .public), carbon=\(self.access.carbonHotKeyRegistered, privacy: .public)")
    }

    // MARK: - NSEvent Modifier & Escape Monitoring

    private func installModifierMonitors() {
        localFlagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.handleFlagsChanged(event)
            return event
        }
        localKeyDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handleKeyDown(event)
            return event
        }

        if access.canListenGlobalModifiers {
            globalFlagsMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
                Task { @MainActor in self?.handleFlagsChanged(event) }
            }
            globalKeyDownMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
                Task { @MainActor in self?.handleKeyDown(event) }
            }
            if globalFlagsMonitor != nil {
                access.updateGlobalModifierStatus(.available)
            } else {
                access.updateGlobalModifierStatus(.failed)
            }
        } else {
            access.updateGlobalModifierStatus(.denied)
        }
    }

    private func teardownMonitors() {
        holdTimer?.invalidate()
        holdTimer = nil
        if let m = localFlagsMonitor { NSEvent.removeMonitor(m); localFlagsMonitor = nil }
        if let m = globalFlagsMonitor { NSEvent.removeMonitor(m); globalFlagsMonitor = nil }
        if let m = localKeyDownMonitor { NSEvent.removeMonitor(m); localKeyDownMonitor = nil }
        if let m = globalKeyDownMonitor { NSEvent.removeMonitor(m); globalKeyDownMonitor = nil }
        if let m = escapeLocalMonitor { NSEvent.removeMonitor(m); escapeLocalMonitor = nil }
        if let m = escapeGlobalMonitor { NSEvent.removeMonitor(m); escapeGlobalMonitor = nil }
    }

    private func handleFlagsChanged(_ event: NSEvent) {
        guard !isPausedForRecorder else { return }
        let flags = Self.convertModifiers(event.modifierFlags)
        let now = ProcessInfo.processInfo.systemUptime
        let events = detector.handleFlagsChanged(flags, at: now)
        dispatchDetectorEvents(events)
        scheduleHoldTimerIfNeeded(now: now)
    }

    private func handleKeyDown(_ event: NSEvent) {
        guard !isPausedForRecorder else { return }
        if escapeMonitorActive && event.keyCode == 53 {
            onEscapePressed?()
        }
        detector.handleOtherKeyDown()
        holdTimer?.invalidate()
        holdTimer = nil
    }

    private func scheduleHoldTimerIfNeeded(now: TimeInterval) {
        holdTimer?.invalidate()
        holdTimer = nil
        guard let deadline = detector.pendingHoldDeadline else { return }
        // Add a small margin so sub-millisecond early RunLoop wakeups never fail the `>= holdThreshold` check.
        let delay = max(0.01, (deadline - now) + 0.008)
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.isPausedForRecorder else { return }
                let tickNow = max(ProcessInfo.processInfo.systemUptime, deadline)
                let events = self.detector.tick(at: tickNow)
                self.dispatchDetectorEvents(events)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        holdTimer = timer
    }

    private func dispatchDetectorEvents(_ events: [PointeModifierGestureDetector.Event]) {
        for event in events {
            switch event {
            case .holdBegan(Self.holdActionID):
                Self.log.info("Hold dictation shortcut triggered")
                onHoldBegan?()
            case .holdEnded(Self.holdActionID):
                Self.log.info("Hold dictation shortcut released")
                onHoldEnded?()
            case .doubleTapTriggered(Self.handsFreeActionID):
                Self.log.info("Hands-free double-tap shortcut triggered")
                onHandsFreeToggled?()
            default:
                break
            }
        }
    }

    // MARK: - Carbon Global HotKey (works without Accessibility)

    private func registerCarbonHotKey(_ combo: PointeKeyCombo) {
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let userData = Unmanaged.passUnretained(self).toOpaque()
        var handlerRef: EventHandlerRef?
        let installStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, eventRef, userData -> OSStatus in
                guard let userData, let eventRef else { return noErr }
                var hotKeyID = EventHotKeyID()
                let status = GetEventParameter(
                    eventRef,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard status == noErr, hotKeyID.id == PointeShortcutRuntime.carbonHandsFreeID else {
                    return noErr
                }
                let runtime = Unmanaged<PointeShortcutRuntime>.fromOpaque(userData).takeUnretainedValue()
                Task { @MainActor in
                    guard !runtime.isPausedForRecorder else { return }
                    PointeShortcutRuntime.log.info("Carbon global hotkey triggered")
                    runtime.onHandsFreeToggled?()
                }
                return noErr
            },
            1,
            &eventType,
            userData,
            &handlerRef
        )
        guard installStatus == noErr, let handlerRef else {
            access.updateCarbonHotKeyStatus(registered: false, error: "InstallEventHandler failed (\(installStatus))")
            return
        }
        carbonHandlerRef = handlerRef

        let hotKeyID = EventHotKeyID(signature: Self.carbonSignature, id: Self.carbonHandsFreeID)
        var hotKeyRef: EventHotKeyRef?
        let registerStatus = RegisterEventHotKey(
            combo.keyCode,
            Self.carbonModifiers(from: combo.modifiers),
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        guard registerStatus == noErr, let hotKeyRef else {
            RemoveEventHandler(handlerRef)
            carbonHandlerRef = nil
            access.updateCarbonHotKeyStatus(registered: false, error: L("dictation.shortcut.conflict"))
            return
        }
        carbonHotKeyRef = hotKeyRef
        access.updateCarbonHotKeyStatus(registered: true, error: nil)
    }

    private func unregisterCarbonHotKey() {
        if let hotKeyRef = carbonHotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            carbonHotKeyRef = nil
        }
        if let handlerRef = carbonHandlerRef {
            RemoveEventHandler(handlerRef)
            carbonHandlerRef = nil
        }
    }

    static func convertModifiers(_ flags: NSEvent.ModifierFlags) -> PointeModifierFlags {
        let masked = flags.intersection(.deviceIndependentFlagsMask)
        var result: PointeModifierFlags = []
        if masked.contains(.control)  { result.insert(.control) }
        if masked.contains(.option)   { result.insert(.option) }
        if masked.contains(.command)  { result.insert(.command) }
        if masked.contains(.shift)    { result.insert(.shift) }
        if masked.contains(.function) { result.insert(.function) }
        return result
    }

    private static func carbonModifiers(from flags: PointeModifierFlags) -> UInt32 {
        var mask: UInt32 = 0
        if flags.contains(.command) { mask |= UInt32(cmdKey) }
        if flags.contains(.option)  { mask |= UInt32(optionKey) }
        if flags.contains(.control) { mask |= UInt32(controlKey) }
        if flags.contains(.shift)   { mask |= UInt32(shiftKey) }
        return mask
    }
}

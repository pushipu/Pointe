import AppKit
import ApplicationServices
import AVFoundation
import Combine
import Foundation
import PointeCore

/// Main-actor permission observer for local dictation (Microphone, Accessibility, Input Monitoring).
/// Reading/refreshing never triggers system permission dialogs; prompts only run on explicit user actions.
@MainActor
final class PointeShortcutAccess: ObservableObject {
    enum ModifierMonitorStatus: String, Equatable {
        case notInstalled
        case available
        case denied
        case failed
    }

    static let shared = PointeShortcutAccess()
    static let statusChangedNotification = Notification.Name("io.pointe.mac.shortcutAccessChanged")

    @Published private(set) var microphoneStatus: AVAuthorizationStatus = .notDetermined
    @Published private(set) var accessibilityTrusted: Bool = false
    @Published private(set) var inputMonitoringTrusted: Bool = false
    @Published private(set) var globalModifierStatus: ModifierMonitorStatus = .notInstalled
    @Published private(set) var carbonHotKeyRegistered: Bool = false
    @Published private(set) var carbonHotKeyError: String?

    var canListenGlobalModifiers: Bool {
        accessibilityTrusted || inputMonitoringTrusted
    }

    var canAutoPaste: Bool {
        accessibilityTrusted
    }

    var isMicrophoneAuthorized: Bool {
        microphoneStatus == .authorized
    }

    private var timer: Timer?
    private var activeObserver: NSObjectProtocol?

    private init() {
        if !PointeEnvironment.isIsolatedRun {
            refresh()
        }
    }

    func startObserving() {
        guard !PointeEnvironment.isIsolatedRun, timer == nil else { return }
        refresh()
        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        let timer = Timer(timeInterval: 2.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        timer.tolerance = 0.6
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func stopObserving() {
        timer?.invalidate()
        timer = nil
        if let activeObserver {
            NotificationCenter.default.removeObserver(activeObserver)
            self.activeObserver = nil
        }
    }

    func refresh() {
        guard !PointeEnvironment.isIsolatedRun else { return }
        let mic = AVCaptureDevice.authorizationStatus(for: .audio)
        let ax = AXIsProcessTrusted()
        let im = CGPreflightListenEventAccess()
        let changed = (mic != microphoneStatus) || (ax != accessibilityTrusted) || (im != inputMonitoringTrusted)
        if changed {
            microphoneStatus = mic
            accessibilityTrusted = ax
            inputMonitoringTrusted = im
            NotificationCenter.default.post(name: Self.statusChangedNotification, object: self)
        }
    }

    func updateGlobalModifierStatus(_ status: ModifierMonitorStatus) {
        guard globalModifierStatus != status else { return }
        globalModifierStatus = status
    }

    func updateCarbonHotKeyStatus(registered: Bool, error: String? = nil) {
        if carbonHotKeyRegistered != registered { carbonHotKeyRegistered = registered }
        if carbonHotKeyError != error { carbonHotKeyError = error }
    }

    func requestMicrophonePermission() {
        guard !PointeEnvironment.isIsolatedRun else { return }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
        case .denied, .restricted:
            openPrivacyPane("Privacy_Microphone")
        case .authorized:
            refresh()
        @unknown default:
            refresh()
        }
    }

    func requestAccessibilityPermission() {
        guard !PointeEnvironment.isIsolatedRun else { return }
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        openPrivacyPane("Privacy_Accessibility")
        refresh()
    }

    func requestInputMonitoringPermission() {
        guard !PointeEnvironment.isIsolatedRun else { return }
        _ = CGRequestListenEventAccess()
        openPrivacyPane("Privacy_ListenEvent")
        refresh()
    }

    func openPrivacyPane(_ anchor: String) {
        guard !PointeEnvironment.isIsolatedRun else { return }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }
}

import AppKit
import PointeCore
import SwiftUI

/// Hosts the normal, resizable frosted-glass Pointe Studio window and coordinates its lifecycle.
@MainActor
final class PointeStudioWindowController: NSObject, NSWindowDelegate {
    private let controller: MBOsCursorPackController
    private let preferences: PointePreferences
    private let dictation: PointeDictationController
    private let navigation = PointeStudioNavigation()
    private let onPreviewGesture: (NeonGestureKind, CGPoint) -> Void
    private let onOpenOnboarding: (PointeOnboardingStep) -> Void
    private let onVisibilityChanged: (Bool) -> Void

    private var window: NSWindow?
    private var preferencesObserver: NSObjectProtocol?

    var isVisible: Bool { window?.isVisible == true && window?.isMiniaturized == false }

    init(
        controller: MBOsCursorPackController,
        preferences: PointePreferences,
        dictation: PointeDictationController,
        onPreviewGesture: @escaping (NeonGestureKind, CGPoint) -> Void,
        onOpenOnboarding: @escaping (PointeOnboardingStep) -> Void,
        onVisibilityChanged: @escaping (Bool) -> Void
    ) {
        self.controller = controller
        self.preferences = preferences
        self.dictation = dictation
        self.onPreviewGesture = onPreviewGesture
        self.onOpenOnboarding = onOpenOnboarding
        self.onVisibilityChanged = onVisibilityChanged
        super.init()

        preferencesObserver = NotificationCenter.default.addObserver(
            forName: PointePreferences.changedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.applyWindowAppearance()
            }
        }
    }

    func show(tab: PointeStudioTab? = nil) {
        if let tab {
            navigation.selectedTab = tab
        }
        let win = ensureWindow()
        applyWindowAppearance()
        navigation.isWindowVisible = true
        onVisibilityChanged(true)
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
        if win.isMiniaturized {
            win.deminiaturize(nil)
        }
        controller.refreshAccessibilityConflictStatus()
    }

    func close() {
        window?.close()
    }

    private func ensureWindow() -> NSWindow {
        if let existing = window { return existing }

        let rootView = PointeStudioView(
            controller: controller,
            preferences: preferences,
            dictation: dictation,
            navigation: navigation,
            onPreviewGesture: onPreviewGesture,
            onOpenOnboarding: onOpenOnboarding
        )
        let hosting = NSHostingController(rootView: rootView)

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1060, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = L("app.name")
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.backgroundColor = .windowBackgroundColor
        win.isOpaque = true
        win.minSize = NSSize(width: 880, height: 560)
        win.collectionBehavior = [.fullScreenNone]
        win.contentViewController = hosting
        win.isReleasedWhenClosed = false
        win.delegate = self

        if !win.setFrameUsingName("PointeStudioWindowFrame") {
            win.center()
        }
        win.setFrameAutosaveName("PointeStudioWindowFrame")

        self.window = win
        return win
    }

    private func applyWindowAppearance() {
        guard let window else { return }
        let targetName: NSAppearance.Name?
        switch preferences.appearanceChoice {
        case .system:
            targetName = nil
        case .dark:
            targetName = .darkAqua
        case .light:
            targetName = .aqua
        }
        guard window.appearance?.name != targetName else { return }
        window.appearance = targetName.flatMap { NSAppearance(named: $0) }
    }

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        navigation.isWindowVisible = false
        CursorPreviewFrameCache.shared.cancelCatalogPrewarm()
        CursorPreviewFrameCache.shared.cancelHoverPrewarm()
        onVisibilityChanged(false)
    }

    func windowDidMiniaturize(_ notification: Notification) {
        navigation.isWindowVisible = false
        CursorPreviewFrameCache.shared.cancelCatalogPrewarm()
        CursorPreviewFrameCache.shared.cancelHoverPrewarm()
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        navigation.isWindowVisible = true
        controller.refreshAccessibilityConflictStatus()
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard let window else { return }
        navigation.isWindowVisible = window.occlusionState.contains(.visible) && !window.isMiniaturized
    }

    deinit {
        if let preferencesObserver {
            NotificationCenter.default.removeObserver(preferencesObserver)
        }
    }
}

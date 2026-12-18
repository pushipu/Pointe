import AppKit
import PointeCore
import SwiftUI

/// Menu-bar host and lifecycle coordinator for Pointe.
/// Keeps Pointe discreetly in the menu bar when closed and optionally elevates to a normal
/// Dock/Cmd+Tab application while Pointe Studio is open.
@MainActor
final class PointeAppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let preferences = PointePreferences.shared
    private let packController = MBOsCursorPackController.shared
    private lazy var overlay = PointeCursorOverlay(preferences: preferences, packController: packController)

    private var statusItem: NSStatusItem?
    private var lastStatusIconActive: Bool?
    private var popover: NSPopover?
    private let popoverState = PointePopoverState()
    private var studioController: PointeStudioWindowController?
    private var activePackObserver: NSObjectProtocol?
    private var preferencesObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppLocalization.shared.configure(preference: preferences.languageChoice)
        installMainMenu()
        setupStatusItem()

        studioController = PointeStudioWindowController(
            controller: packController,
            preferences: preferences,
            onPreviewGesture: { [weak self] kind, point in
                self?.overlay.previewGesture(kind, at: point)
            },
            onVisibilityChanged: { [weak self] _ in
                self?.syncActivationPolicy()
            }
        )

        activePackObserver = NotificationCenter.default.addObserver(
            forName: MBOsCursorPackController.activePackDidChangeNotification,
            object: packController,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updateStatusItemIcon()
            }
        }
        preferencesObserver = NotificationCenter.default.addObserver(
            forName: PointePreferences.changedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updateStatusItemIcon()
                self?.syncActivationPolicy()
            }
        }

        packController.start()
        overlay.applyPreferences()
        updateStatusItemIcon()

        // Open Pointe Studio when launched directly (skip when auto-launched silently as a hidden login item).
        let launchedAsHidden = UserDefaults.standard.bool(forKey: "ApplePersistenceIgnoreState")
            || CommandLine.arguments.contains("--background")
        if !launchedAsHidden {
            studioController?.show(tab: .gallery)
        } else {
            syncActivationPolicy()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            studioController?.show()
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        overlay.stop()
        packController.restoreSystemCursorsForTermination()
    }

    // MARK: - Status Item & Popover

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = PointeMenuBarIcon.makeImage(active: true)
            button.imagePosition = .imageOnly
            button.target = self
            button.action = #selector(handleStatusItemClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.toolTip = L("app.name")
        }
        self.statusItem = item
    }

    private func updateStatusItemIcon() {
        let active = packController.activeEffectivePack != nil || preferences.effectsEnabled
        guard lastStatusIconActive != active else { return }
        lastStatusIconActive = active
        statusItem?.button?.image = PointeMenuBarIcon.makeImage(active: active)
    }

    @objc private func handleStatusItemClick(_ sender: AnyObject?) {
        if let event = NSApp.currentEvent, event.type == .rightMouseUp {
            showContextMenu()
            return
        }
        togglePopover()
    }

    private func togglePopover() {
        if let popover, popover.isShown {
            popover.performClose(nil)
            return
        }
        guard let button = statusItem?.button else { return }
        CursorPreviewFrameCache.shared.prewarmCatalog(
            packs: packController.allPacks,
            activePack: packController.selectedPack,
            sizeTier: preferences.cursorSize
        )
        let pop = ensurePopover()
        popoverState.isShown = true
        pop.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        pop.contentViewController?.view.window?.makeKey()
    }

    func popoverDidClose(_ notification: Notification) {
        popoverState.isShown = false
    }

    private func ensurePopover() -> NSPopover {
        if let existing = popover { return existing }
        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = true
        pop.delegate = self
        pop.contentViewController = NSHostingController(
            rootView: PointePopoverView(
                controller: packController,
                preferences: preferences,
                popoverState: popoverState,
                onOpenStudio: { [weak self] in
                    self?.popover?.performClose(nil)
                    self?.studioController?.show(tab: .gallery)
                },
                onOpenSettings: { [weak self] in
                    self?.popover?.performClose(nil)
                    self?.studioController?.show(tab: .settings)
                },
                onQuit: { [weak self] in
                    self?.popover?.performClose(nil)
                    NSApp.terminate(nil)
                }
            )
        )
        self.popover = pop
        return pop
    }

    private func showContextMenu() {
        popover?.performClose(nil)
        let menu = NSMenu()
        menu.addItem(withTitle: L("action.openStudio"), action: #selector(openStudioAction), keyEquivalent: "o")
        menu.addItem(withTitle: L("nav.settings"), action: #selector(openSettingsAction), keyEquivalent: ",")
        menu.addItem(.separator())
        menu.addItem(withTitle: L("action.resetToMacOS"), action: #selector(resetCursorAction), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: L("action.quit"), action: #selector(quitAction), keyEquivalent: "q")
        for item in menu.items { item.target = self }
        statusItem?.menu = menu
        statusItem?.button?.performClick(nil)
        statusItem?.menu = nil
    }

    private func syncActivationPolicy() {
        let shouldShowInDock = preferences.showInDockWhenOpen && (studioController?.isVisible == true)
        let target: NSApplication.ActivationPolicy = shouldShowInDock ? .regular : .accessory
        if NSApp.activationPolicy() != target {
            NSApp.setActivationPolicy(target)
        }
    }

    // MARK: - Main Menu & Shortcuts

    private func installMainMenu() {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "Pointe")
        appMenu.addItem(withTitle: L("action.openStudio"), action: #selector(openStudioAction), keyEquivalent: "o").target = self
        appMenu.addItem(withTitle: L("nav.settings"), action: #selector(openSettingsAction), keyEquivalent: ",").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: L("action.resetToMacOS"), action: #selector(resetCursorAction), keyEquivalent: "").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: L("action.quit"), action: #selector(quitAction), keyEquivalent: "q").target = self
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)

        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = windowMenu
        mainMenu.addItem(windowItem)

        NSApp.mainMenu = mainMenu
    }

    @objc private func openStudioAction() {
        studioController?.show()
    }

    @objc private func openSettingsAction() {
        studioController?.show(tab: .settings)
    }

    @objc private func resetCursorAction() {
        packController.resetToSystem()
    }

    @objc private func quitAction() {
        NSApp.terminate(nil)
    }

    deinit {
        if let activePackObserver { NotificationCenter.default.removeObserver(activePackObserver) }
        if let preferencesObserver { NotificationCenter.default.removeObserver(preferencesObserver) }
    }
}

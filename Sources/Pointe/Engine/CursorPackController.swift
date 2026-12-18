import AppKit
import Combine
import Darwin
import Foundation
import PointeCore

/// Coordinates built-in and custom OS cursor packs, background multi-scale rendering,
/// external ZIP / 2×2 sprite import, crash-safe SkyLight application, and macOS lifecycle observers.
@MainActor
final class MBOsCursorPackController: ObservableObject {
    static let shared = MBOsCursorPackController()
    nonisolated static let activePackDidChangeNotification = Notification.Name("io.pointe.mac.osCursorPack.activeDidChange")

    private struct RenderCacheKey: Equatable {
        let pack: CursorPack
        let sizeTier: CursorSizeTier
        let reducedMotion: Bool
    }

    private enum ActivationState: Equatable {
        case systemDefault
        case paused(packID: String)
        case suspendedForScreenRecording
        case applying(packID: String)
        case active(packID: String)
        case unavailableOnCurrentOS(packID: String)
        case failed(packID: String)
    }

    private static let maxCachedPacks = 6

    private static var unavailableOSMessage: String { L("error.os.unavailable") }
    private static var applyFailedMessage: String { L("error.pack.applyFailed") }
    private static var renderFailedMessage: String { L("error.pack.renderFailed") }

    @Published var customPacks: [CursorPack] = []
    @Published private(set) var isImporting: Bool = false
    @Published var importError: String?
    @Published var importSuccessMessage: String?
    @Published var statusMessage: String?
    @Published var isSuspendedForRecordingPrivacy: Bool = false
    @Published private(set) var isPaused: Bool = false
    @Published private(set) var hasAccessibilityCursorColorConflict: Bool = false
    @Published private(set) var selectedPackID: String = ""

    private let preferences: PointePreferences
    private let store: CursorPackStore
    private let applier: MBOsCursorPackApplier

    private var started = false
    private var lastObservedPackID: String
    private var lastObservedCursorSize: CursorSizeTier
    private var lastObservedEnabled: Bool
    private var lastObservedShowInRecordings: Bool
    private var lastObservedReducedMotion: Bool

    private var renderGeneration: UInt64 = 0
    private var renderTask: Task<Void, Never>?
    private var appliedSignature: RenderCacheKey?
    private struct CachedPackRender {
        let key: RenderCacheKey
        let rendered: [CursorPackRole: MBRenderedCursor]
        let padded: [CursorPackRole: MBOsCursorPackApplier.PreparedPaddedPayload]
    }
    private var renderedCache: [CachedPackRender] = []

    private var importCounter: UInt64 = 0
    private var importTask: Task<Void, Never>?
    private var activationState: ActivationState = .systemDefault
    private var lastNotifiedEffectivePack: CursorPack?
    private var lastNotifiedSizeTier: CursorSizeTier?

    private var notificationObservers: [NSObjectProtocol] = []
    private var workspaceObservers: [NSObjectProtocol] = []
    private var driftReconcileWorkItem: DispatchWorkItem?
    private var termSignalSource: DispatchSourceSignal?
    private var previousTermHandler: sig_t?

    init(
        preferences: PointePreferences = .shared,
        store: CursorPackStore = CursorPackStore(directory: MBOsCursorPackApplier.defaultCursorPacksDirectory),
        applier: MBOsCursorPackApplier = MBOsCursorPackApplier(backupDirectory: MBOsCursorPackApplier.defaultBackupDirectory)
    ) {
        self.preferences = preferences
        self.store = store
        self.applier = applier

        let initialPackID = preferences.osCursorPackID
        let initialEnabled = preferences.isCursorEnabled
        self.lastObservedPackID = initialPackID
        self.lastObservedCursorSize = preferences.cursorSize
        self.lastObservedEnabled = initialEnabled
        self.lastObservedShowInRecordings = preferences.showInScreenRecordings
        self.lastObservedReducedMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        self.selectedPackID = initialPackID
        self.customPacks = store.loadAll()

        if !initialEnabled && !initialPackID.isEmpty {
            self.isPaused = true
            self.isSuspendedForRecordingPrivacy = false
            self.activationState = .paused(packID: initialPackID)
        } else {
            let initialMode = CursorPackBackupPolicy.activationMode(
                selectedPackID: initialPackID,
                showInScreenRecordings: self.lastObservedShowInRecordings
            )
            switch initialMode {
            case .systemDefault:
                self.isSuspendedForRecordingPrivacy = false
                self.activationState = .systemDefault
            case .suspendedForRecordingPrivacy:
                self.isSuspendedForRecordingPrivacy = true
                self.activationState = .suspendedForScreenRecording
            case .apply(let packID):
                self.isSuspendedForRecordingPrivacy = false
                self.activationState = .applying(packID: packID)
            }
        }
    }

    /// Currently selected pack (even when paused or suspended), or `nil` for system cursor.
    var selectedPack: CursorPack? {
        guard !selectedPackID.isEmpty else { return nil }
        return pack(id: selectedPackID)
    }

    /// Currently effective OS cursor pack whose visual look matches the visible pointer.
    var activeEffectivePack: CursorPack? {
        guard preferences.isCursorEnabled, !isPaused else { return nil }
        let mode = CursorPackBackupPolicy.activationMode(
            selectedPackID: selectedPackID,
            showInScreenRecordings: preferences.showInScreenRecordings
        )
        guard case .apply(let packID) = mode,
              !isSuspendedForRecordingPrivacy else {
            return nil
        }
        switch activationState {
        case .applying(let activeID), .active(let activeID):
            guard activeID == packID else { return nil }
            return pack(id: packID)
        case .systemDefault, .paused, .suspendedForScreenRecording, .unavailableOnCurrentOS, .failed:
            return nil
        }
    }

    var allPacks: [CursorPack] {
        BuiltinCursorPacks.all + customPacks
    }

    var isApplying: Bool {
        if case .applying = activationState { return true }
        return false
    }

    // MARK: - Lifecycle

    func start() {
        guard !started else { return }
        started = true

        reloadCustomPacks()
        selectedPackID = preferences.osCursorPackID
        lastObservedPackID = selectedPackID
        lastObservedCursorSize = preferences.cursorSize
        lastObservedEnabled = preferences.isCursorEnabled
        lastObservedShowInRecordings = preferences.showInScreenRecordings
        lastObservedReducedMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        guard applier.runtimeAllowed else {
            hasAccessibilityCursorColorConflict = false
            syncIsolatedActivationState()
            notifyActivePackIfNeeded()
            return
        }

        refreshAccessibilityConflictStatus()
        installObservers()
        installSigTermHandler()
        reconcileActivePack(forceReapply: true)
    }

    func restoreSystemCursorsForTermination() {
        cancelPendingRender()
        cancelDriftReconcile()
        importTask?.cancel()
        importTask = nil
        isImporting = false
        appliedSignature = nil
        activationState = .systemDefault

        guard applier.runtimeAllowed else {
            notifyActivePackIfNeeded()
            return
        }
        if applier.hasAppliedInProcess || applier.hasDirtyBackupOnDisk {
            _ = applier.restoreSystemCursors()
        }
        notifyActivePackIfNeeded()
    }

    // MARK: - Pack Selection & Management

    func pack(id: String) -> CursorPack? {
        if let builtin = BuiltinCursorPacks.pack(id: id) {
            return builtin
        }
        if let cachedCustom = customPacks.first(where: { $0.id == id }) {
            return cachedCustom
        }
        return store.pack(id: id)
    }

    func reloadCustomPacks() {
        customPacks = store.loadAll()
    }

    func selectPack(id: String) {
        let normalized = id.trimmingCharacters(in: .whitespacesAndNewlines)
        if normalized.isEmpty {
            resetToSystem()
            return
        }

        statusMessage = nil
        refreshAccessibilityConflictStatus()
        selectedPackID = normalized
        lastObservedPackID = normalized
        lastObservedEnabled = true
        lastObservedShowInRecordings = preferences.showInScreenRecordings
        isPaused = false
        if !preferences.isCursorEnabled {
            preferences.isCursorEnabled = true
        }
        if preferences.osCursorPackID != normalized {
            preferences.osCursorPackID = normalized
        }
        reconcileActivePack(forceReapply: true)
    }

    func setCursorEnabled(_ enabled: Bool) {
        if enabled, selectedPackID.isEmpty, let first = BuiltinCursorPacks.all.first {
            selectPack(id: first.id)
            return
        }
        lastObservedEnabled = enabled
        isPaused = !enabled && !selectedPackID.isEmpty
        if preferences.isCursorEnabled != enabled {
            preferences.isCursorEnabled = enabled
        }
        reconcileActivePack(forceReapply: true)
    }

    func resetToSystem() {
        cancelPendingRender()
        cancelDriftReconcile()
        statusMessage = nil
        isPaused = false
        isSuspendedForRecordingPrivacy = false
        appliedSignature = nil
        activationState = .systemDefault
        selectedPackID = ""
        lastObservedPackID = ""
        lastObservedShowInRecordings = preferences.showInScreenRecordings

        if preferences.osCursorPackID != "" {
            preferences.osCursorPackID = ""
        }
        if applier.runtimeAllowed {
            _ = applier.restoreSystemCursors()
        }
        notifyActivePackIfNeeded()
    }

    func forceRestoreSystemCursors() {
        resetToSystem()
    }

    func deleteCustomPack(id: String) {
        let wasSelected = preferences.osCursorPackID == id || selectedPackID == id
        do {
            try store.delete(id: id)
        } catch {
            statusMessage = Self.localizedError(error)
            return
        }

        preferences.removeFavorite(packID: id)
        renderedCache.removeAll { $0.key.pack.id == id }
        reloadCustomPacks()
        if wasSelected {
            resetToSystem()
        }
    }

    // MARK: - External AI / ZIP Import

    func importPack(from url: URL, fallbackName: String? = nil, defaultAnimated: Bool = true) {
        guard !PointeEnvironment.isIsolatedRun, !PointeEnvironment.isRenderingSnapshots else {
            return
        }

        importTask?.cancel()
        importCounter &+= 1
        let currentImport = importCounter
        isImporting = true
        importError = nil
        importSuccessMessage = nil
        statusMessage = nil

        importTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.importCounter == currentImport {
                    self.isImporting = false
                    self.importTask = nil
                }
            }

            do {
                let (imported, renderValid): (CursorPack, Bool) = try await Task.detached(priority: .userInitiated) {
                    let pack = try CursorPackExternalImporter.importPack(
                        from: url,
                        fallbackName: fallbackName,
                        defaultAnimated: defaultAnimated
                    )
                    try Task.checkCancellation()
                    let valid = Self.verifyRenderedGlyphs(for: pack)
                    return (pack, valid)
                }.value

                try Task.checkCancellation()
                guard self.importCounter == currentImport else { return }

                guard renderValid else {
                    self.importError = Self.renderFailedMessage
                    return
                }

                let saved = try self.store.save(imported)
                self.reloadCustomPacks()
                self.selectPack(id: saved.id)
                self.importSuccessMessage = L("create.import.success", saved.name)
            } catch is CancellationError {
                return
            } catch {
                guard self.importCounter == currentImport else { return }
                self.importError = Self.localizedError(error)
            }
        }
    }

    // MARK: - Observers & Signals

    private func installObservers() {
        guard notificationObservers.isEmpty, workspaceObservers.isEmpty else { return }

        notificationObservers.append(
            NotificationCenter.default.addObserver(
                forName: PointePreferences.changedNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handlePreferencesChanged()
                }
            }
        )

        notificationObservers.append(
            NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.reapplyIfActive()
                }
            }
        )

        notificationObservers.append(
            NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleWorkspaceOrAppActivation()
                }
            }
        )

        workspaceObservers.append(
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.reapplyIfActive()
                }
            }
        )

        workspaceObservers.append(
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleWorkspaceOrAppActivation()
                }
            }
        )

        workspaceObservers.append(
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleWorkspaceOrAppActivation()
                }
            }
        )

        workspaceObservers.append(
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleAccessibilityOptionsChanged()
                }
            }
        )
    }

    private func installSigTermHandler() {
        guard termSignalSource == nil else { return }
        previousTermHandler = signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.handleSigTerm()
            }
        }
        termSignalSource = source
        source.resume()
    }

    private func handleSigTerm() {
        restoreSystemCursorsForTermination()
        if let app = NSApp, app.isRunning {
            app.terminate(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                exit(0)
            }
        } else {
            exit(0)
        }
    }

    private func handlePreferencesChanged() {
        let newPackID = preferences.osCursorPackID
        let newSize = preferences.cursorSize
        let newEnabled = preferences.isCursorEnabled
        let newShowInRecordings = preferences.showInScreenRecordings
        guard newPackID != lastObservedPackID
                || newSize != lastObservedCursorSize
                || newEnabled != lastObservedEnabled
                || newShowInRecordings != lastObservedShowInRecordings else {
            return
        }
        lastObservedPackID = newPackID
        lastObservedCursorSize = newSize
        lastObservedEnabled = newEnabled
        lastObservedShowInRecordings = newShowInRecordings
        selectedPackID = newPackID
        reconcileActivePack(forceReapply: true)
    }

    private func handleAccessibilityOptionsChanged() {
        let hadConflict = hasAccessibilityCursorColorConflict
        refreshAccessibilityConflictStatus()
        let currentReducedMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if currentReducedMotion != lastObservedReducedMotion {
            lastObservedReducedMotion = currentReducedMotion
            reapplyIfActive()
            return
        }
        if hadConflict && !hasAccessibilityCursorColorConflict {
            reapplyIfActive()
            return
        }
        scheduleDriftReconcile()
    }

    private func handleWorkspaceOrAppActivation() {
        refreshAccessibilityConflictStatus()
        scheduleDriftReconcile()
    }

    func refreshAccessibilityConflictStatus() {
        let customized = applier.isAccessibilityPointerColorCustomized()
        if hasAccessibilityCursorColorConflict != customized {
            hasAccessibilityCursorColorConflict = customized
        }
    }

    private func scheduleDriftReconcile() {
        guard applier.runtimeAllowed,
              case .active = activationState,
              let targetSignature = appliedSignature
        else {
            return
        }

        driftReconcileWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self,
                      self.applier.runtimeAllowed,
                      case .active = self.activationState,
                      self.appliedSignature == targetSignature,
                      let cached = self.cachedRendered(for: targetSignature)
                else {
                    return
                }
                _ = self.applier.reapplyDriftedKeysIfNeeded(
                    rendered: cached.rendered,
                    reducedMotion: targetSignature.reducedMotion
                )
            }
        }
        driftReconcileWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: workItem)
    }

    private func cancelDriftReconcile() {
        driftReconcileWorkItem?.cancel()
        driftReconcileWorkItem = nil
    }

    private func reapplyIfActive() {
        guard preferences.isCursorEnabled else { return }
        let mode = CursorPackBackupPolicy.activationMode(
            selectedPackID: preferences.osCursorPackID,
            showInScreenRecordings: preferences.showInScreenRecordings
        )
        if case .apply = mode {
            reconcileActivePack(forceReapply: true)
        }
    }

    // MARK: - Reconciliation & Background Rendering

    private func reconcileActivePack(forceReapply: Bool) {
        if !preferences.isCursorEnabled {
            let currentID = preferences.osCursorPackID
            isPaused = !currentID.isEmpty
            isSuspendedForRecordingPrivacy = false
            activationState = currentID.isEmpty ? .systemDefault : .paused(packID: currentID)
            cancelPendingRender()
            cancelDriftReconcile()
            appliedSignature = nil
            if applier.runtimeAllowed {
                if applier.hasAppliedInProcess || applier.hasDirtyBackupOnDisk {
                    _ = applier.restoreSystemCursors()
                } else {
                    applier.restorePoisonedCursorsIfNeededOnStartup()
                }
            }
            notifyActivePackIfNeeded()
            return
        }

        isPaused = false
        let mode = CursorPackBackupPolicy.activationMode(
            selectedPackID: preferences.osCursorPackID,
            showInScreenRecordings: preferences.showInScreenRecordings
        )

        switch mode {
        case .systemDefault:
            isSuspendedForRecordingPrivacy = false
            activationState = .systemDefault
            cancelPendingRender()
            cancelDriftReconcile()
            appliedSignature = nil
            if applier.runtimeAllowed {
                if applier.hasAppliedInProcess || applier.hasDirtyBackupOnDisk {
                    _ = applier.restoreSystemCursors()
                } else {
                    applier.restorePoisonedCursorsIfNeededOnStartup()
                }
            }
            notifyActivePackIfNeeded()

        case .suspendedForRecordingPrivacy:
            isSuspendedForRecordingPrivacy = true
            activationState = .suspendedForScreenRecording
            cancelPendingRender()
            cancelDriftReconcile()
            appliedSignature = nil
            if applier.runtimeAllowed, applier.hasAppliedInProcess || applier.hasDirtyBackupOnDisk {
                _ = applier.restoreSystemCursors()
            }
            notifyActivePackIfNeeded()

        case .apply(let packID):
            isSuspendedForRecordingPrivacy = false
            guard let pack = pack(id: packID) else {
                cancelPendingRender()
                cancelDriftReconcile()
                appliedSignature = nil
                activationState = .systemDefault
                selectedPackID = ""
                lastObservedPackID = ""
                if preferences.osCursorPackID != "" {
                    preferences.osCursorPackID = ""
                }
                if applier.runtimeAllowed, applier.hasAppliedInProcess || applier.hasDirtyBackupOnDisk {
                    _ = applier.restoreSystemCursors()
                }
                notifyActivePackIfNeeded()
                return
            }

            guard applier.runtimeAllowed else {
                activationState = .applying(packID: pack.id)
                notifyActivePackIfNeeded()
                return
            }

            let reducedMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            let sizeTier = preferences.cursorSize
            let signature = RenderCacheKey(pack: pack, sizeTier: sizeTier, reducedMotion: reducedMotion)
            if !forceReapply, appliedSignature == signature, applier.hasAppliedInProcess {
                activationState = .active(packID: pack.id)
                notifyActivePackIfNeeded()
                return
            }

            if let cached = cachedRendered(for: signature) {
                cancelPendingRender()
                applyRendered(cached.rendered, padded: cached.padded, signature: signature)
                return
            }

            activationState = .applying(packID: pack.id)
            notifyActivePackIfNeeded()
            renderAndApplyInBackground(pack: pack, sizeTier: sizeTier, reducedMotion: reducedMotion, signature: signature)
        }
    }

    private func renderAndApplyInBackground(
        pack: CursorPack,
        sizeTier: CursorSizeTier,
        reducedMotion: Bool,
        signature: RenderCacheKey
    ) {
        renderTask?.cancel()
        renderGeneration &+= 1
        let targetGeneration = renderGeneration

        let worker = Task.detached(priority: .userInitiated) { () -> ([CursorPackRole: MBRenderedCursor], [CursorPackRole: MBOsCursorPackApplier.PreparedPaddedPayload]) in
            guard !Task.isCancelled else { return ([:], [:]) }
            let rendered = MBCursorPackRenderer.renderPack(pack, reducedMotion: reducedMotion, sizeTier: sizeTier)
            guard !Task.isCancelled, !rendered.isEmpty else { return (rendered, [:]) }
            let padded = MBOsCursorPackApplier.preparePaddedPayloads(for: rendered, reducedMotion: reducedMotion)
            return (rendered, padded)
        }

        renderTask = Task { @MainActor [weak self] in
            let (rendered, padded) = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }

            guard let self,
                  !Task.isCancelled,
                  self.renderGeneration == targetGeneration
            else {
                return
            }

            let currentMode = CursorPackBackupPolicy.activationMode(
                selectedPackID: self.preferences.osCursorPackID,
                showInScreenRecordings: self.preferences.showInScreenRecordings
            )
            guard self.preferences.isCursorEnabled,
                  self.preferences.cursorSize == sizeTier,
                  currentMode == .apply(packID: pack.id),
                  NSWorkspace.shared.accessibilityDisplayShouldReduceMotion == reducedMotion
            else {
                return
            }

            guard !rendered.isEmpty, rendered[.arrow] != nil else {
                self.appliedSignature = nil
                self.statusMessage = Self.renderFailedMessage
                self.activationState = .failed(packID: pack.id)
                self.notifyActivePackIfNeeded()
                return
            }

            self.storeInCache(key: signature, rendered: rendered, padded: padded)
            self.applyRendered(rendered, padded: padded, signature: signature)
        }
    }

    private func applyRendered(
        _ rendered: [CursorPackRole: MBRenderedCursor],
        padded: [CursorPackRole: MBOsCursorPackApplier.PreparedPaddedPayload],
        signature: RenderCacheKey
    ) {
        refreshAccessibilityConflictStatus()
        let result = applier.apply(
            rendered: rendered,
            reducedMotion: signature.reducedMotion,
            precomputedPadded: padded
        )
        switch result {
        case .applied:
            appliedSignature = signature
            statusMessage = nil
            activationState = .active(packID: signature.pack.id)
        case .isolatedNoOp:
            appliedSignature = nil
            activationState = .applying(packID: signature.pack.id)
        case .unavailableOnCurrentOS:
            appliedSignature = nil
            statusMessage = Self.unavailableOSMessage
            activationState = .unavailableOnCurrentOS(packID: signature.pack.id)
        case .failed:
            appliedSignature = nil
            statusMessage = Self.applyFailedMessage
            activationState = .failed(packID: signature.pack.id)
        }
        notifyActivePackIfNeeded()
    }

    private func syncIsolatedActivationState() {
        if !preferences.isCursorEnabled && !selectedPackID.isEmpty {
            isPaused = true
            isSuspendedForRecordingPrivacy = false
            activationState = .paused(packID: selectedPackID)
            return
        }
        isPaused = false
        let mode = CursorPackBackupPolicy.activationMode(
            selectedPackID: selectedPackID,
            showInScreenRecordings: preferences.showInScreenRecordings
        )
        switch mode {
        case .systemDefault:
            isSuspendedForRecordingPrivacy = false
            activationState = .systemDefault
        case .suspendedForRecordingPrivacy:
            isSuspendedForRecordingPrivacy = true
            activationState = .suspendedForScreenRecording
        case .apply(let packID):
            isSuspendedForRecordingPrivacy = false
            if pack(id: packID) != nil {
                activationState = .applying(packID: packID)
            } else {
                selectedPackID = ""
                lastObservedPackID = ""
                activationState = .systemDefault
            }
        }
    }

    private func notifyActivePackIfNeeded() {
        let current = activeEffectivePack
        let currentSizeTier = current != nil ? (appliedSignature?.sizeTier ?? preferences.cursorSize) : nil
        guard current != lastNotifiedEffectivePack || currentSizeTier != lastNotifiedSizeTier else { return }
        lastNotifiedEffectivePack = current
        lastNotifiedSizeTier = currentSizeTier
        NotificationCenter.default.post(
            name: Self.activePackDidChangeNotification,
            object: self
        )
    }

    private func cancelPendingRender() {
        renderGeneration &+= 1
        renderTask?.cancel()
        renderTask = nil
        cancelDriftReconcile()
    }

    private func cachedRendered(for key: RenderCacheKey) -> CachedPackRender? {
        guard let index = renderedCache.firstIndex(where: { $0.key == key }) else {
            return nil
        }
        let entry = renderedCache.remove(at: index)
        renderedCache.append(entry)
        return entry
    }

    private func storeInCache(
        key: RenderCacheKey,
        rendered: [CursorPackRole: MBRenderedCursor],
        padded: [CursorPackRole: MBOsCursorPackApplier.PreparedPaddedPayload]
    ) {
        renderedCache.removeAll { $0.key == key }
        renderedCache.append(CachedPackRender(key: key, rendered: rendered, padded: padded))
        if renderedCache.count > Self.maxCachedPacks {
            renderedCache.removeFirst(renderedCache.count - Self.maxCachedPacks)
        }
    }

    private static func localizedError(_ error: Error) -> String {
        if let storeError = error as? CursorPackStoreError {
            switch storeError {
            case .invalidPackID:
                return L("error.store.invalidID")
            case .capacityExceeded(let limit):
                return L("error.store.capacityExceeded", limit)
            case .ioFailure:
                return L("error.store.ioFailure")
            }
        }
        if let importError = error as? CursorPackImportError {
            return importError.errorDescription ?? L("error.import.invalidPack")
        }
        if error is CursorPackValidationError {
            return L("error.import.invalidPack")
        }
        return error.localizedDescription
    }

    /// Verifies that every required role is present and every normalized glyph in `pack`
    /// renders with visible pixels (`>= 25` for `.arrow`, `>= 15` for all other roles).
    nonisolated static func verifyRenderedGlyphs(for pack: CursorPack) -> Bool {
        for requiredRole in CursorPackRole.requiredRoles {
            guard pack.glyph(for: requiredRole) != nil else { return false }
        }
        for glyph in pack.glyphs {
            guard let rendered = MBCursorPackRenderer.renderStrip(
                glyph: glyph,
                palette: pack.palette,
                frameCount: 1,
                fps: pack.fps,
                reducedMotion: true,
                scales: [1]
            ),
            let image = rendered.images.first else {
                return false
            }
            let minimumPixels = glyph.role == .arrow ? 25 : 15
            guard MBCursorPackRenderer.hasVisiblePixels(image, minimumCount: minimumPixels) else {
                return false
            }
            if pack.animated, pack.frameCount > 1, glyph.role == .arrow {
                let midSize = max(24, Int(max(glyph.width, glyph.height).rounded()))
                guard let midFrame = MBCursorPackRenderer.renderPreviewFrame(
                    glyph: glyph,
                    palette: pack.palette,
                    phase: 0.5,
                    pixelSize: midSize
                ), MBCursorPackRenderer.hasVisiblePixels(midFrame, minimumCount: 20) else {
                    return false
                }
            }
        }
        return true
    }

    deinit {
        renderTask?.cancel()
        importTask?.cancel()
        driftReconcileWorkItem?.cancel()
        notificationObservers.forEach(NotificationCenter.default.removeObserver)
        workspaceObservers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        termSignalSource?.cancel()
        if let previousTermHandler {
            _ = signal(SIGTERM, previousTermHandler)
        }
    }
}

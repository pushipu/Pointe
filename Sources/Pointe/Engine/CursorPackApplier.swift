import AppKit
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import PointeCore
import OSLog
import UniformTypeIdentifiers

/// Dynamic `dlopen`/`dlsym` bridge to SkyLight/HIServices cursor registration with
/// atomic crash-safe original cursor backup on disk and strict headless isolation.
final class MBOsCursorPackApplier {
    enum ApplyResult: Equatable {
        case applied
        case isolatedNoOp
        case unavailableOnCurrentOS
        case failed
    }

    static let forbiddenCursorKeys: Set<String> = ["com.apple.cursor.9"]

    static var defaultCursorPacksDirectory: URL {
        if PointeEnvironment.isIsolatedRun {
            return PointeEnvironment.snapshotDataDirectory
                .appendingPathComponent("cursor-packs", isDirectory: true)
        }
        if let path = ProcessInfo.processInfo.environment["POINTE_DATA_DIR"], !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
                .appendingPathComponent("cursor-packs", isDirectory: true)
        }
        return FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Pointe/cursor-packs", isDirectory: true)
    }

    static var defaultBackupDirectory: URL {
        defaultCursorPacksDirectory.appendingPathComponent(".system-backup", isDirectory: true)
    }

    private typealias CGSMainConnectionIDFn = @convention(c) () -> UInt32
    private typealias CGSCopyRegisteredCursorImagesFn = @convention(c) (
        UInt32,
        UnsafePointer<CChar>,
        UnsafeMutablePointer<CGSize>,
        UnsafeMutablePointer<CGPoint>,
        UnsafeMutablePointer<UInt>,
        UnsafeMutablePointer<CGFloat>,
        UnsafeMutablePointer<Unmanaged<CFArray>?>
    ) -> CGError
    private typealias CGSRegisterCursorWithImagesFn = @convention(c) (
        UInt32,
        UnsafePointer<CChar>,
        Bool,
        Bool,
        CGSize,
        CGPoint,
        UInt,
        CGFloat,
        CFArray,
        UnsafeMutablePointer<Int32>?
    ) -> CGError
    private typealias CGSRemoveRegisteredCursorFn = @convention(c) (
        UInt32,
        UnsafePointer<CChar>,
        Bool
    ) -> CGError
    private typealias CoreCursorUnregisterAllFn = @convention(c) (UInt32) -> CGError
    private typealias CoreCursorSetFn = @convention(c) (UInt32, Int32) -> CGError
    private typealias CGSShowCursorFn = @convention(c) (UInt32) -> CGError
    private typealias CGCursorIsVisibleFn = @convention(c) () -> UInt8
    private typealias CGSSetDockCursorOverrideFn = @convention(c) (UInt32, Bool) -> CGError

    private struct DynamicAPI {
        let mainConnectionID: CGSMainConnectionIDFn
        let copyRegisteredCursorImages: CGSCopyRegisteredCursorImagesFn
        let registerCursorWithImages: CGSRegisterCursorWithImagesFn
        let removeRegisteredCursor: CGSRemoveRegisteredCursorFn
        let coreCursorUnregisterAll: CoreCursorUnregisterAllFn
        let coreCursorSet: CoreCursorSetFn?
        let showCursor: CGSShowCursorFn?
        let cursorIsVisible: CGCursorIsVisibleFn?
        let setDockCursorOverride: CGSSetDockCursorOverrideFn?
    }

    struct PreparedPaddedPayload: Sendable {
        let size: CGSize
        let images: [CGImage]
    }

    private struct AppliedCursorGeometry {
        let size: CGSize
        let frameCount: Int
    }

    static let primaryArrowKeys: Set<String> = [
        "com.apple.coregraphics.ArrowS",
        "com.apple.coregraphics.Arrow",
    ]

    static let driftMonitoredRoles: [CursorPackRole] = [.iBeam, .pointingHand, .arrow]

    /// `CGSRegisterCursorWithImages` registers pack cursors globally (`setGlobally: true`);
    /// on macOS 27 `CGSRemoveRegisteredCursor(..., false)` returns `.success` as a silent no-op.
    static let removeRegisteredCursorGlobally = true

    private struct CapturedCursor {
        let size: CGSize
        let hotSpot: CGPoint
        let frameCount: Int
        let frameDuration: Double
        let images: [CGImage]
    }

    private static let skyLightPath = "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight"
    private static let hiServicesPath = "/System/Library/Frameworks/ApplicationServices.framework/Frameworks/HIServices.framework/HIServices"
    private static let log = Logger(subsystem: "io.pointe.mac", category: "OsCursorPackApplier")

    let backupDirectory: URL
    private(set) var skyLightLoaded = false
    private(set) var skyLightCallCount = 0
    private(set) var hasAppliedInProcess = false

    private var apiLoadAttempted = false
    private var loadedAPI: DynamicAPI?
    private var skyLightHandle: UnsafeMutableRawPointer?
    private var hiServicesHandle: UnsafeMutableRawPointer?
    private var appliedGeometryByKey: [String: AppliedCursorGeometry] = [:]

    init(backupDirectory: URL = MBOsCursorPackApplier.defaultBackupDirectory) {
        self.backupDirectory = backupDirectory
    }

    var runtimeAllowed: Bool {
        !PointeEnvironment.isIsolatedRun
            && !PointeEnvironment.isRenderingSnapshots
            && !CommandLine.arguments.contains("--check-standalone")
            && NSApp != nil
            && NSApp.activationPolicy() != .prohibited
    }

    var hasDirtyBackupOnDisk: Bool {
        guard let manifest = readManifest() else { return false }
        let bootUUID = CursorPackBackupPolicy.currentBootSessionUUID()
        let osVersion = CursorPackBackupPolicy.currentOSVersionString()
        return !bootUUID.isEmpty
            && manifest.bootSessionUUID == bootUUID
            && manifest.osVersion == osVersion
            && manifest.dirty
    }

    /// Returns cursor roles ordered with `.arrow` last so bulk registration settles cleanly on the pointer.
    static func orderedRolesForApply() -> [CursorPackRole] {
        CursorPackRole.allCases.filter { $0 != .arrow } + [.arrow]
    }

    /// Read-only check of macOS Accessibility custom pointer colors (`com.apple.universalaccess` `cursorIsCustomized`).
    /// Never mutates system preferences and always returns `false` during isolated/headless runs.
    func isAccessibilityPointerColorCustomized() -> Bool {
        guard runtimeAllowed else { return false }
        let raw = CFPreferencesCopyAppValue(
            "cursorIsCustomized" as CFString,
            "com.apple.universalaccess" as CFString
        )
        return CursorPackBackupPolicy.parseAccessibilityCursorCustomizedFlag(raw)
    }

    /// Pre-computes Tahoe `96×96` padded sprite strips off the main thread so switching themes
    /// never blocks the UI thread with multi-megabyte bitmap blits during WindowServer registration.
    static func preparePaddedPayloads(
        for rendered: [CursorPackRole: MBRenderedCursor],
        reducedMotion: Bool,
        isTahoeOrLater: Bool = CursorPackBackupPolicy.isTahoeOrLater
    ) -> [CursorPackRole: PreparedPaddedPayload] {
        guard isTahoeOrLater else { return [:] }
        var result: [CursorPackRole: PreparedPaddedPayload] = [:]
        result.reserveCapacity(rendered.count)
        for (role, cursor) in rendered {
            guard let payload = effectiveCursorPayload(for: cursor, reducedMotion: reducedMotion),
                  !payload.images.isEmpty,
                  let padded = tahoePaddedPayload(for: cursor, payload: payload, isTahoeOrLater: true)
            else {
                continue
            }
            result[role] = PreparedPaddedPayload(size: padded.size, images: padded.images)
        }
        return result
    }

    /// Checks whether frame 0 of a vertical sprite-strip `CGImage` contains visible pixels.
    static func hasVisibleFrame0Pixels(_ image: CGImage, frameCount: Int, minimumCount: Int = 10) -> Bool {
        let effectiveFrames = max(1, frameCount)
        let bandHeight = max(1, image.height / effectiveFrames)
        let frame0: CGImage
        if effectiveFrames == 1 {
            frame0 = image
        } else if let cropped = image.cropping(to: CGRect(x: 0, y: 0, width: image.width, height: bandHeight)) {
            frame0 = cropped
        } else {
            return false
        }
        return MBCursorPackRenderer.hasVisiblePixels(frame0, minimumCount: minimumCount)
    }

    // MARK: - Public Apply / Restore API

    func apply(
        rendered: [CursorPackRole: MBRenderedCursor],
        reducedMotion: Bool,
        precomputedPadded: [CursorPackRole: PreparedPaddedPayload] = [:]
    ) -> ApplyResult {
        guard runtimeAllowed else { return .isolatedNoOp }
        guard rendered[.arrow] != nil else { return .failed }
        guard let api = ensureAPILoaded() else { return .unavailableOnCurrentOS }

        skyLightCallCount += 1
        let cid = api.mainConnectionID()
        guard cid != 0 else { return .unavailableOnCurrentOS }

        let bootUUID = CursorPackBackupPolicy.currentBootSessionUUID()
        let osVersion = CursorPackBackupPolicy.currentOSVersionString()
        guard !bootUUID.isEmpty, !osVersion.isEmpty else { return .failed }

        let existing = readManifest()
        let decision = CursorPackBackupPolicy.backupDecision(
            existing: existing,
            currentBootSessionUUID: bootUUID,
            currentOSVersion: osVersion
        )

        let isTahoeOrLater = CursorPackBackupPolicy.isTahoeOrLater
        var activeManifest: CursorBackupManifest
        switch decision {
        case .reuseExisting:
            guard var existing else { return .failed }
            if !backupFilesExistOnDisk(for: existing) {
                Self.log.warning("Existing cursor backup is missing PNG files on disk; performing stateless reset")
                performStatelessReset(cid: cid, api: api)
                guard let captured = captureAndPersistBackup(
                    cid: cid,
                    api: api,
                    bootUUID: bootUUID,
                    osVersion: osVersion
                ) else {
                    return .failed
                }
                activeManifest = captured
            } else {
                let wasClean = !existing.dirty
                var manifestChanged = wasClean
                existing.dirty = true

                var seenKeys = Set<String>()
                var materializedCoreCursor = false
                for role in CursorPackRole.allCases {
                    for key in role.systemCursorKeys {
                        guard !Self.forbiddenCursorKeys.contains(key),
                              seenKeys.insert(key).inserted
                        else {
                            continue
                        }
                        let existingEntry = existing.entries[key]
                        let isCoreCursor = CursorPackBackupPolicy.coreCursorID(for: key) != nil
                        let needsUpgradeFromEmpty = wasClean && existingEntry?.hadOriginal == false && isCoreCursor
                        guard existingEntry == nil || needsUpgradeFromEmpty else {
                            continue
                        }
                        if wasClean {
                            let isTahoeAlias = role.requiresTahoeAliasKeys.contains(key)
                            if needsUpgradeFromEmpty,
                               let existingLive = copyRegisteredCursor(cid: cid, api: api, key: key),
                               Self.isPoisonedCapturedCursor(existingLive, key: key) {
                                _ = removeCursor(cid: cid, api: api, key: key)
                            }
                            if let capturedEntry = captureBackupEntry(
                                key: key,
                                role: role,
                                cid: cid,
                                api: api,
                                isTahoeOrLater: isTahoeOrLater,
                                materializeIfMissing: isCoreCursor,
                                materializedCoreCursor: &materializedCoreCursor
                            ) {
                                if existingEntry != capturedEntry {
                                    existing.entries[key] = capturedEntry
                                    manifestChanged = true
                                }
                            } else if existingEntry == nil,
                                      (!isTahoeAlias || CursorPackBackupPolicy.shouldRegisterTahoeAliasKey(
                                          isTahoeOrLater: isTahoeOrLater,
                                          hadOriginal: false
                                      )) {
                                if materializedCoreCursor {
                                    setCoreCursorArrow(cid: cid, api: api)
                                }
                                return .failed
                            }
                        } else {
                            let isTahoeAlias = role.requiresTahoeAliasKeys.contains(key)
                            if !isTahoeAlias || CursorPackBackupPolicy.shouldRegisterTahoeAliasKey(
                                isTahoeOrLater: isTahoeOrLater,
                                hadOriginal: false
                            ) {
                                existing.entries[key] = Self.emptyBackupEntry(for: key)
                                manifestChanged = true
                            }
                        }
                    }
                }
                if materializedCoreCursor {
                    setCoreCursorArrow(cid: cid, api: api)
                }

                if manifestChanged {
                    guard writeManifest(existing) else { return .failed }
                }
                activeManifest = existing
            }

        case .fallbackStatelessReset:
            // Existing backup in this boot is empty, corrupt, or poisoned:
            // clear WindowServer back to Apple defaults BEFORE capturing a fresh clean backup.
            performStatelessReset(cid: cid, api: api)
            guard let captured = captureAndPersistBackup(
                cid: cid,
                api: api,
                bootUUID: bootUUID,
                osVersion: osVersion
            ) else {
                return .failed
            }
            activeManifest = captured

        case .captureFresh:
            guard let captured = captureAndPersistBackup(
                cid: cid,
                api: api,
                bootUUID: bootUUID,
                osVersion: osVersion
            ) else {
                return .failed
            }
            activeManifest = captured
        }

        var primaryArrowSucceeded = false
        var seenKeys = Set<String>()
        var appliedKeys = Set<String>()
        var nextGeometryByKey: [String: AppliedCursorGeometry] = [:]

        // Stage all cursor keys with `instantly: false` without calling `CGSHideCursor`:
        // hiding the global cursor around synchronous multi-megabyte SkyLight IPC can leave
        // `CGCursorIsVisible()` stuck at 0 if the show call is dropped or focus changes.
        for role in Self.orderedRolesForApply() {
            guard let cursor = rendered[role],
                  let payload = Self.effectiveCursorPayload(for: cursor, reducedMotion: reducedMotion),
                  !payload.images.isEmpty
            else {
                continue
            }

            let paddedPayload: (size: CGSize, images: [CGImage])?
            if let precomputed = precomputedPadded[role] {
                paddedPayload = (precomputed.size, precomputed.images)
            } else {
                paddedPayload = Self.tahoePaddedPayload(
                    for: cursor,
                    payload: payload,
                    isTahoeOrLater: isTahoeOrLater
                )
            }

            for key in role.systemCursorKeys {
                guard !Self.forbiddenCursorKeys.contains(key),
                      seenKeys.insert(key).inserted
                else {
                    continue
                }

                if role.requiresTahoeAliasKeys.contains(key) {
                    let hadOriginal = activeManifest.entries[key]?.hadOriginal == true
                    guard CursorPackBackupPolicy.shouldRegisterTahoeAliasKey(
                        isTahoeOrLater: isTahoeOrLater,
                        hadOriginal: hadOriginal
                    ) else {
                        continue
                    }
                }

                if let appliedSize = registerCursorWithTahoeFallback(
                    cid: cid,
                    api: api,
                    key: key,
                    logicalSize: cursor.logicalSize,
                    hotSpot: cursor.hotSpot,
                    payload: payload,
                    paddedPayload: paddedPayload
                ) {
                    appliedKeys.insert(key)
                    nextGeometryByKey[key] = AppliedCursorGeometry(
                        size: appliedSize,
                        frameCount: payload.frameCount
                    )
                    if role == .arrow && Self.primaryArrowKeys.contains(key) {
                        primaryArrowSucceeded = true
                    }
                }
            }
        }

        if primaryArrowSucceeded {
            var removedStaleCoreIDs: [Int32] = []
            for key in Self.staleKeysToRestore(manifestKeys: activeManifest.entries.keys, appliedKeys: appliedKeys) {
                guard let entry = activeManifest.entries[key] else { continue }
                let outcome = restoreEntry(
                    entry,
                    key: key,
                    cid: cid,
                    api: api,
                    removedCoreCursorIDs: &removedStaleCoreIDs
                )
                if case .missingBackupImage = outcome {
                    _ = removeCursor(cid: cid, api: api, key: key)
                    if let coreID = CursorPackBackupPolicy.coreCursorID(for: key) {
                        removedStaleCoreIDs.append(coreID)
                    }
                }
            }
            if !removedStaleCoreIDs.isEmpty {
                rematerializeCoreCursors(ids: removedStaleCoreIDs, cid: cid, api: api)
            }
        }

        guard primaryArrowSucceeded else {
            Self.log.error("Primary arrow cursor registration failed; restoring system cursors")
            _ = restoreSystemCursors()
            return .unavailableOnCurrentOS
        }

        appliedGeometryByKey = nextGeometryByKey
        clearDockCursorOverride(cid: cid, api: api)
        setCoreCursorArrow(cid: cid, api: api)
        NSCursor.arrow.set()
        ensureCursorVisibleIfActive(cid: cid, api: api)
        hasAppliedInProcess = true
        return .applied
    }

    /// Checks drift-prone cursor keys (`ArrowS`, `Arrow`, `IBeamS`, `IBeam`, `cursor.13`) via readback
    /// and quietly re-registers only the keys that macOS/AppKit overwrote back to stock.
    @discardableResult
    func reapplyDriftedKeysIfNeeded(
        rendered: [CursorPackRole: MBRenderedCursor],
        reducedMotion: Bool
    ) -> Int {
        guard runtimeAllowed, hasAppliedInProcess else { return 0 }
        guard let api = ensureAPILoaded() else { return 0 }

        skyLightCallCount += 1
        let cid = api.mainConnectionID()
        guard cid != 0 else { return 0 }

        let isTahoeOrLater = CursorPackBackupPolicy.isTahoeOrLater
        var reappliedCount = 0

        for role in Self.driftMonitoredRoles {
            guard let cursor = rendered[role],
                  let payload = Self.effectiveCursorPayload(for: cursor, reducedMotion: reducedMotion),
                  !payload.images.isEmpty
            else {
                continue
            }

            var paddedPayload: (size: CGSize, images: [CGImage])?
            var computedPadded = false

            for key in role.systemCursorKeys {
                guard !Self.forbiddenCursorKeys.contains(key),
                      let expected = appliedGeometryByKey[key]
                else {
                    continue
                }

                if verifyRegisteredCursor(
                    cid: cid,
                    api: api,
                    key: key,
                    expectedSize: expected.size,
                    expectedFrameCount: expected.frameCount
                ) {
                    continue
                }

                if !computedPadded {
                    paddedPayload = Self.tahoePaddedPayload(
                        for: cursor,
                        payload: payload,
                        isTahoeOrLater: isTahoeOrLater
                    )
                    computedPadded = true
                }

                if let appliedSize = registerCursorWithTahoeFallback(
                    cid: cid,
                    api: api,
                    key: key,
                    logicalSize: cursor.logicalSize,
                    hotSpot: cursor.hotSpot,
                    payload: payload,
                    paddedPayload: paddedPayload
                ) {
                    appliedGeometryByKey[key] = AppliedCursorGeometry(
                        size: appliedSize,
                        frameCount: payload.frameCount
                    )
                    reappliedCount += 1
                }
            }
        }

        if reappliedCount > 0 {
            clearDockCursorOverride(cid: cid, api: api)
        }
        return reappliedCount
    }

    /// Auto-heals stuck `com.apple.cursor.*` overrides left behind by older builds whose
    /// `CGSRemoveRegisteredCursor(..., false)` silently returned `.success` and marked `dirty = false`.
    /// Never loads SkyLight unless a same-boot manifest already exists with `hadOriginal == false` entries.
    func restorePoisonedCursorsIfNeededOnStartup() {
        guard runtimeAllowed,
              let manifest = readManifest(),
              !manifest.dirty
        else {
            return
        }
        let bootUUID = CursorPackBackupPolicy.currentBootSessionUUID()
        let osVersion = CursorPackBackupPolicy.currentOSVersionString()
        guard !bootUUID.isEmpty,
              manifest.bootSessionUUID == bootUUID,
              manifest.osVersion == osVersion
        else {
            return
        }
        let lazyKeys = manifest.entries.values
            .filter { !$0.hadOriginal && !Self.forbiddenCursorKeys.contains($0.cursorKey) }
            .map(\.cursorKey)
        guard !lazyKeys.isEmpty else { return }
        guard let api = ensureAPILoaded() else { return }
        skyLightCallCount += 1
        let cid = api.mainConnectionID()
        guard cid != 0 else { return }

        let hasStuckOverride = lazyKeys.contains { key in
            guard let captured = copyRegisteredCursor(cid: cid, api: api, key: key) else { return false }
            return Self.isPoisonedCapturedCursor(captured, key: key)
        }
        if hasStuckOverride {
            Self.log.warning("Detected leftover custom cursor override(s) in WindowServer on clean manifest; restoring")
            _ = restoreSystemCursors()
        }
    }

    @discardableResult
    func restoreSystemCursors() -> Bool {
        guard runtimeAllowed else { return false }
        guard let api = ensureAPILoaded() else { return false }

        skyLightCallCount += 1
        let cid = api.mainConnectionID()
        guard cid != 0 else { return false }

        let bootUUID = CursorPackBackupPolicy.currentBootSessionUUID()
        let osVersion = CursorPackBackupPolicy.currentOSVersionString()
        let manifest = readManifest()

        let decision = CursorPackBackupPolicy.backupDecision(
            existing: manifest,
            currentBootSessionUUID: bootUUID,
            currentOSVersion: osVersion
        )

        switch decision {
        case .reuseExisting:
            guard let existingManifest = manifest else {
                performStatelessReset(cid: cid, api: api)
                hasAppliedInProcess = false
                return true
            }
            let (restored, removedCoreIDs) = restoreFromManifest(existingManifest, cid: cid, api: api)
            var cleared = existingManifest
            if !restored {
                performStatelessReset(cid: cid, api: api)
                cleared.entries = [:]
            } else {
                if !removedCoreIDs.isEmpty {
                    rematerializeCoreCursors(ids: removedCoreIDs, cid: cid, api: api)
                }
                appliedGeometryByKey.removeAll()
                clearDockCursorOverride(cid: cid, api: api)
                setCoreCursorArrow(cid: cid, api: api)
                NSCursor.arrow.set()
            }
            ensureCursorVisibleIfActive(cid: cid, api: api)
            cleared.dirty = false
            _ = writeManifest(cleared)
            hasAppliedInProcess = false
            return true

        case .fallbackStatelessReset:
            performStatelessReset(cid: cid, api: api)
            if var cleared = manifest {
                cleared.dirty = false
                cleared.entries = [:]
                _ = writeManifest(cleared)
            }
            hasAppliedInProcess = false
            return true

        case .captureFresh:
            if let existingManifest = manifest {
                // Either an empty clean manifest, or this manifest belonged to an older boot/OS.
                if existingManifest.bootSessionUUID != bootUUID || existingManifest.osVersion != osVersion {
                    clearBackupDirectory()
                }
                if hasAppliedInProcess {
                    performStatelessReset(cid: cid, api: api)
                } else {
                    sweepPoisonedManagedCoreCursors(cid: cid, api: api)
                }
            } else {
                // Explicit reset when no manifest exists on disk falls back to stateless reset.
                performStatelessReset(cid: cid, api: api)
            }
            appliedGeometryByKey.removeAll()
            hasAppliedInProcess = false
            return true
        }
    }

    /// Returns sorted non-forbidden manifest keys that were not registered by the current pack
    /// so stale overrides from a previously applied pack are restored or removed.
    static func staleKeysToRestore<S: Sequence>(
        manifestKeys: S,
        appliedKeys: Set<String>
    ) -> [String] where S.Element == String {
        Set(manifestKeys)
            .filter { !forbiddenCursorKeys.contains($0) && !appliedKeys.contains($0) }
            .sorted()
    }

    // MARK: - Headless Isolation Verification

    static func verifyIsolation() {
        let isolatedRoot = PointeEnvironment.snapshotDataDirectory
            .appendingPathComponent("cursor-applier-isolation-\(UUID().uuidString)", isDirectory: true)
        let isolatedBackupDir = isolatedRoot.appendingPathComponent(".system-backup", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: isolatedRoot) }

        let applier = MBOsCursorPackApplier(backupDirectory: isolatedBackupDir)
        precondition(!applier.runtimeAllowed, "MBOsCursorPackApplier must disallow runtime in isolated checks")
        precondition(!applier.skyLightLoaded, "SkyLight must never load on init in isolated mode")
        precondition(applier.skyLightCallCount == 0)

        guard let samplePack = BuiltinCursorPacks.all.first else {
            preconditionFailure("BuiltinCursorPacks.all must not be empty")
        }
        let rendered = MBCursorPackRenderer.renderPack(samplePack, reducedMotion: false)
        let precomputed = preparePaddedPayloads(for: rendered, reducedMotion: false, isTahoeOrLater: true)
        precondition(precomputed.count == CursorPackRole.allCases.count, "preparePaddedPayloads must pad all rendered roles")
        if let arrowPadded = precomputed[.arrow], let first = arrowPadded.images.first, let arrowRaw = rendered[.arrow] {
            precondition(arrowPadded.size == CGSize(width: 96, height: 96), "Tahoe padded size must be 96x96")
            precondition(hasVisibleFrame0Pixels(first, frameCount: arrowRaw.frameCount, minimumCount: 10),
                         "Padded arrow frame 0 must contain visible pixels")
        } else {
            preconditionFailure("Missing padded arrow payload in isolation check")
        }
        if let blankCtx = CGContext(
            data: nil, width: 32, height: 64, bitsPerComponent: 8, bytesPerRow: 128,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let blankImg = blankCtx.makeImage() {
            precondition(!hasVisibleFrame0Pixels(blankImg, frameCount: 2, minimumCount: 1),
                         "Blank readback cursor frame 0 must be rejected")
        }
        precondition(applier.apply(rendered: rendered, reducedMotion: false, precomputedPadded: precomputed) == .isolatedNoOp)
        precondition(applier.reapplyDriftedKeysIfNeeded(rendered: rendered, reducedMotion: false) == 0)
        precondition(!applier.isAccessibilityPointerColorCustomized(),
                     "Accessibility customization query must stay inert in isolated mode")
        precondition(!applier.restoreSystemCursors())
        precondition(!applier.skyLightLoaded, "SkyLight must stay unloaded after isolated apply/restore")
        precondition(applier.skyLightCallCount == 0, "SkyLight call count must remain 0 in isolated mode")
        precondition(!applier.hasAppliedInProcess)
        precondition(orderedRolesForApply().last == .arrow && orderedRolesForApply().count == CursorPackRole.allCases.count,
                     "Bulk apply order must register .arrow last")
        precondition(!FileManager.default.fileExists(atPath: isolatedBackupDir.path),
                     "Isolated applier must not write backup files")
        precondition(forbiddenCursorKeys.contains("com.apple.cursor.9"),
                     "Screenshot selection cursor must always remain excluded")
        precondition(
            CursorPackBackupPolicy.shouldRegisterTahoeAliasKey(isTahoeOrLater: true, hadOriginal: false)
                && !CursorPackBackupPolicy.shouldRegisterTahoeAliasKey(isTahoeOrLater: false, hadOriginal: false)
                && CursorPackBackupPolicy.shouldRegisterTahoeAliasKey(isTahoeOrLater: false, hadOriginal: true),
            "Tahoe alias policy must register on macOS >= 26 or when original exists"
        )
        precondition(
            defaultCursorPacksDirectory.standardizedFileURL.path
                .hasPrefix(PointeEnvironment.snapshotDataDirectory.standardizedFileURL.path + "/"),
            "Default cursor packs directory must stay inside snapshotDataDirectory during isolated runs"
        )
        precondition(
            defaultBackupDirectory.standardizedFileURL.path
                .hasPrefix(PointeEnvironment.snapshotDataDirectory.standardizedFileURL.path + "/"),
            "Default backup directory must stay inside snapshotDataDirectory during isolated runs"
        )

        let manifestKeys = [
            "com.apple.coregraphics.Arrow",
            "com.apple.coregraphics.ArrowS",
            "com.apple.cursor.13",
            "com.apple.coregraphics.IBeam",
            "com.apple.cursor.9",
        ]
        precondition(
            staleKeysToRestore(
                manifestKeys: manifestKeys,
                appliedKeys: ["com.apple.coregraphics.Arrow", "com.apple.coregraphics.ArrowS"]
            ) == ["com.apple.coregraphics.IBeam", "com.apple.cursor.13"],
            "Switching to a pack without non-arrow roles must restore/remove stale manifest keys"
        )
        precondition(
            staleKeysToRestore(manifestKeys: manifestKeys, appliedKeys: Set(manifestKeys)).isEmpty,
            "Fully applied packs must have no stale manifest keys to restore"
        )

        precondition(
            BuiltinCursorPacks.all.allSatisfy { MBOsCursorPackController.verifyRenderedGlyphs(for: $0) },
            "Every built-in cursor pack must pass full role render visibility verification"
        )
        var brokenHandPack = samplePack
        brokenHandPack.glyphs = brokenHandPack.glyphs.map { glyph in
            guard glyph.role == .pointingHand else { return glyph }
            var modified = glyph
            modified.raster = nil
            modified.layers = [
                CursorVectorLayer(
                    shape: .roundedRect(x: 4, y: 4, width: 16, height: 16, radius: 3),
                    fill: .solid(samplePack.palette.primary),
                    opacity: 0
                )
            ]
            return modified
        }
        precondition(
            !MBOsCursorPackController.verifyRenderedGlyphs(for: brokenHandPack),
            "Generated pack with invisible pointingHand must fail render verification"
        )

        var offCanvasWaitPack = samplePack
        offCanvasWaitPack.glyphs = offCanvasWaitPack.glyphs.map { glyph in
            guard glyph.role == .wait else { return glyph }
            var modified = glyph
            modified.raster = nil
            modified.layers = [
                CursorVectorLayer(
                    shape: .roundedRect(x: 200, y: 200, width: 16, height: 16, radius: 3),
                    fill: .solid(samplePack.palette.accent),
                    opacity: 1
                )
            ]
            return modified
        }
        precondition(
            !MBOsCursorPackController.verifyRenderedGlyphs(for: offCanvasWaitPack),
            "Generated pack with off-canvas wait glyph must fail render verification"
        )

        var tinyIBeamPack = samplePack
        tinyIBeamPack.glyphs = tinyIBeamPack.glyphs.map { glyph in
            guard glyph.role == .iBeam else { return glyph }
            var modified = glyph
            modified.raster = nil
            modified.contrastRim = false
            modified.layers = [
                CursorVectorLayer(
                    shape: .roundedRect(x: 10, y: 10, width: 2, height: 2, radius: 0),
                    fill: .solid(samplePack.palette.primary),
                    opacity: 1
                )
            ]
            return modified
        }
        precondition(
            !MBOsCursorPackController.verifyRenderedGlyphs(for: tinyIBeamPack),
            "Generated pack with tiny (< 15px) iBeam glyph must fail render verification"
        )

        var missingRolePack = samplePack
        missingRolePack.glyphs = missingRolePack.glyphs.filter { $0.role != .iBeam }
        precondition(
            !MBOsCursorPackController.verifyRenderedGlyphs(for: missingRolePack),
            "Generated pack missing a required role must fail render verification"
        )

        var brokenAuxPack = samplePack
        brokenAuxPack.glyphs = brokenAuxPack.glyphs.map { glyph in
            guard glyph.role == .openHand else { return glyph }
            var modified = glyph
            modified.raster = nil
            modified.layers = [
                CursorVectorLayer(
                    shape: .roundedRect(x: 4, y: 4, width: 16, height: 16, radius: 3),
                    fill: .solid(samplePack.palette.primary),
                    opacity: 0
                )
            ]
            return modified
        }
        precondition(
            !MBOsCursorPackController.verifyRenderedGlyphs(for: brokenAuxPack),
            "Generated pack with invisible normalized auxiliary role must fail render verification"
        )

        if Thread.isMainThread {
            MainActor.assumeIsolated {
                let defaults = PointeMemoryDefaults()
                let prefs = PointePreferences(defaults: defaults)
                let packsDir = isolatedRoot.appendingPathComponent("cursor-packs", isDirectory: true)
                let store = CursorPackStore(directory: packsDir)
                let controller = MBOsCursorPackController(
                    preferences: prefs,
                    store: store,
                    applier: applier
                )
                controller.start()
                controller.selectPack(id: samplePack.id)
                precondition(prefs.osCursorPackID == samplePack.id)
                precondition(!controller.isSuspendedForRecordingPrivacy)

                prefs.showInScreenRecordings = false
                let suspendedController = MBOsCursorPackController(
                    preferences: prefs,
                    store: store,
                    applier: applier
                )
                suspendedController.selectPack(id: samplePack.id)
                precondition(suspendedController.isSuspendedForRecordingPrivacy,
                             "Disabling screen recordings must suspend custom OS cursor without clearing selection")
                precondition(prefs.osCursorPackID == samplePack.id)

                controller.resetToSystem()
                precondition(prefs.osCursorPackID.isEmpty)
                controller.restoreSystemCursorsForTermination()
                applier.restorePoisonedCursorsIfNeededOnStartup()
                precondition(!applier.skyLightLoaded && applier.skyLightCallCount == 0)
            }
        }
        verifyGlobalRemovalContract(using: applier)
    }

    private enum RemovalStubState {
        nonisolated(unsafe) static var lastRemovedKey: String = ""
        nonisolated(unsafe) static var lastRemoveGlobally: Bool = false
        nonisolated(unsafe) static var keepPoisonedAfterRemove: Bool = false
        nonisolated(unsafe) static var removedKeys = Set<String>()
        nonisolated(unsafe) static var dummyImage: CGImage? = {
            guard let ctx = CGContext(
                data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            ) else { return nil }
            return ctx.makeImage()
        }()
    }

    private static func verifyGlobalRemovalContract(using applier: MBOsCursorPackApplier) {
        precondition(Self.removeRegisteredCursorGlobally, "Global cursor overrides must be removed with removeGlobally = true")
        RemovalStubState.lastRemovedKey = ""
        RemovalStubState.lastRemoveGlobally = false
        RemovalStubState.keepPoisonedAfterRemove = false
        RemovalStubState.removedKeys.removeAll()

        let stubAPI = DynamicAPI(
            mainConnectionID: { 1 },
            copyRegisteredCursorImages: { _, cKey, sizePtr, hsPtr, fcPtr, fdPtr, arrPtr in
                let key = String(cString: cKey)
                let isPresent = RemovalStubState.keepPoisonedAfterRemove || !RemovalStubState.removedKeys.contains(key)
                guard isPresent, let img = RemovalStubState.dummyImage else {
                    arrPtr.pointee = nil
                    return .notImplemented
                }
                sizePtr.pointee = CGSize(width: 96, height: 96)
                hsPtr.pointee = CGPoint(x: 12, y: 4)
                fcPtr.pointee = 14
                fdPtr.pointee = 0.0625
                arrPtr.pointee = Unmanaged.passRetained([img] as CFArray)
                return .success
            },
            registerCursorWithImages: { _, _, _, _, _, _, _, _, _, _ in .success },
            removeRegisteredCursor: { _, cKey, globally in
                let key = String(cString: cKey)
                RemovalStubState.lastRemovedKey = key
                RemovalStubState.lastRemoveGlobally = globally
                if globally {
                    RemovalStubState.removedKeys.insert(key)
                }
                return .success
            },
            coreCursorUnregisterAll: { _ in .success },
            coreCursorSet: { _, _ in .success },
            showCursor: nil,
            cursorIsVisible: nil,
            setDockCursorOverride: nil
        )

        let lazyHand = emptyBackupEntry(for: "com.apple.cursor.13")
        var removedIDs: [Int32] = []
        let okOutcome = applier.restoreEntry(lazyHand, key: "com.apple.cursor.13", cid: 1, api: stubAPI, removedCoreCursorIDs: &removedIDs)
        precondition(okOutcome == .restored, "Expected global removal of com.apple.cursor.13 to restore cleanly")
        precondition(RemovalStubState.lastRemovedKey == "com.apple.cursor.13")
        precondition(RemovalStubState.lastRemoveGlobally, "CGSRemoveRegisteredCursor must receive removeGlobally = true")
        precondition(removedIDs == [13], "Expected removed core cursor ID 13 to be recorded for re-materialization")

        RemovalStubState.keepPoisonedAfterRemove = true
        var stuckIDs: [Int32] = []
        let stuckOutcome = applier.restoreEntry(lazyHand, key: "com.apple.cursor.13", cid: 1, api: stubAPI, removedCoreCursorIDs: &stuckIDs)
        precondition(stuckOutcome == .failedRegistration, "Stuck poisoned 96x96 cursor after remove must fail restore verification")
        precondition(stuckIDs.isEmpty)
        RemovalStubState.keepPoisonedAfterRemove = false
        RemovalStubState.removedKeys.removeAll()
        applier.skyLightCallCount = 0
    }

    // MARK: - Dynamic SkyLight / HIServices Loading

    private func ensureAPILoaded() -> DynamicAPI? {
        guard runtimeAllowed else { return nil }
        if apiLoadAttempted { return loadedAPI }
        apiLoadAttempted = true

        guard let skyLight = dlopen(Self.skyLightPath, RTLD_LAZY | RTLD_LOCAL),
              let hiServices = dlopen(Self.hiServicesPath, RTLD_LAZY | RTLD_LOCAL)
        else {
            Self.log.error("Failed to dlopen SkyLight or HIServices")
            return nil
        }
        skyLightHandle = skyLight
        hiServicesHandle = hiServices

        guard let mainConnPtr = dlsym(skyLight, "CGSMainConnectionID"),
              let copyImagesPtr = dlsym(skyLight, "CGSCopyRegisteredCursorImages"),
              let registerImagesPtr = dlsym(skyLight, "CGSRegisterCursorWithImages"),
              let removeCursorPtr = dlsym(skyLight, "CGSRemoveRegisteredCursor"),
              let unregisterAllPtr = dlsym(hiServices, "CoreCursorUnregisterAll")
        else {
            Self.log.error("Missing required SkyLight or HIServices cursor symbol")
            return nil
        }

        let coreSetPtr = dlsym(hiServices, "CoreCursorSet")
        let showCursorPtr = dlsym(skyLight, "CGSShowCursor")
        let cursorVisiblePtr = dlsym(skyLight, "CGCursorIsVisible")
        let setDockOverridePtr = dlsym(skyLight, "CGSSetDockCursorOverride")
        let api = DynamicAPI(
            mainConnectionID: unsafeBitCast(mainConnPtr, to: CGSMainConnectionIDFn.self),
            copyRegisteredCursorImages: unsafeBitCast(copyImagesPtr, to: CGSCopyRegisteredCursorImagesFn.self),
            registerCursorWithImages: unsafeBitCast(registerImagesPtr, to: CGSRegisterCursorWithImagesFn.self),
            removeRegisteredCursor: unsafeBitCast(removeCursorPtr, to: CGSRemoveRegisteredCursorFn.self),
            coreCursorUnregisterAll: unsafeBitCast(unregisterAllPtr, to: CoreCursorUnregisterAllFn.self),
            coreCursorSet: coreSetPtr.map { unsafeBitCast($0, to: CoreCursorSetFn.self) },
            showCursor: showCursorPtr.map { unsafeBitCast($0, to: CGSShowCursorFn.self) },
            cursorIsVisible: cursorVisiblePtr.map { unsafeBitCast($0, to: CGCursorIsVisibleFn.self) },
            setDockCursorOverride: setDockOverridePtr.map { unsafeBitCast($0, to: CGSSetDockCursorOverrideFn.self) }
        )

        loadedAPI = api
        skyLightLoaded = true
        return api
    }

    // MARK: - WindowServer Backup, Restore & Registration

    private static func emptyBackupEntry(for key: String) -> CursorBackupEntry {
        CursorBackupEntry(
            cursorKey: key,
            hadOriginal: false,
            width: 0,
            height: 0,
            hotSpotX: 0,
            hotSpotY: 0,
            frameCount: 0,
            frameDuration: 0,
            imageFiles: []
        )
    }

    private static func isPoisonedCapturedCursor(_ captured: CapturedCursor, key: String) -> Bool {
        let probeEntry = CursorBackupEntry(
            cursorKey: key,
            hadOriginal: true,
            width: Double(captured.size.width),
            height: Double(captured.size.height),
            hotSpotX: Double(captured.hotSpot.x),
            hotSpotY: Double(captured.hotSpot.y),
            frameCount: max(1, captured.frameCount),
            frameDuration: max(0, captured.frameDuration),
            imageFiles: ["probe.png"]
        )
        return CursorPackBackupPolicy.isPoisonedBackupEntry(probeEntry)
    }

    private func captureBackupEntry(
        key: String,
        role: CursorPackRole,
        cid: UInt32,
        api: DynamicAPI,
        isTahoeOrLater: Bool,
        materializeIfMissing: Bool = false,
        materializedCoreCursor: inout Bool
    ) -> CursorBackupEntry? {
        let isTahoeAlias = role.requiresTahoeAliasKeys.contains(key)
        var captured = copyRegisteredCursor(cid: cid, api: api, key: key)
        if captured == nil,
           materializeIfMissing,
           let coreID = CursorPackBackupPolicy.coreCursorID(for: key),
           let coreCursorSet = api.coreCursorSet {
            skyLightCallCount += 1
            _ = coreCursorSet(cid, coreID)
            materializedCoreCursor = true
            captured = copyRegisteredCursor(cid: cid, api: api, key: key)
        }
        if let captured {
            if Self.isPoisonedCapturedCursor(captured, key: key) {
                Self.log.warning("Skipping poisoned WindowServer cursor \(key, privacy: .public) during backup capture")
                return Self.emptyBackupEntry(for: key)
            }

            var imageFiles: [String] = []
            imageFiles.reserveCapacity(captured.images.count)

            for (index, image) in captured.images.enumerated() {
                let filename = Self.backupFilename(for: key, index: index)
                let fileURL = backupDirectory.appendingPathComponent(filename, isDirectory: false)
                guard let png = Self.pngData(for: image) else {
                    Self.log.error("Failed to encode backup PNG for cursor \(key, privacy: .public)")
                    return nil
                }
                do {
                    try png.write(to: fileURL, options: .atomic)
                } catch {
                    Self.log.error("Failed to write backup PNG for cursor \(key, privacy: .public)")
                    return nil
                }
                imageFiles.append(filename)
            }

            return CursorBackupEntry(
                cursorKey: key,
                hadOriginal: true,
                width: Double(captured.size.width),
                height: Double(captured.size.height),
                hotSpotX: Double(captured.hotSpot.x),
                hotSpotY: Double(captured.hotSpot.y),
                frameCount: max(1, captured.frameCount),
                frameDuration: max(0, captured.frameDuration),
                imageFiles: imageFiles
            )
        } else if !isTahoeAlias || CursorPackBackupPolicy.shouldRegisterTahoeAliasKey(
            isTahoeOrLater: isTahoeOrLater,
            hadOriginal: false
        ) {
            // Lazy HIServices key (or Tahoe alias key on macOS >= 26) not yet materialized:
            // record `hadOriginal = false` so restore removes our registration cleanly via `CGSRemoveRegisteredCursor`.
            return Self.emptyBackupEntry(for: key)
        }
        return nil
    }

    private func captureAndPersistBackup(
        cid: UInt32,
        api: DynamicAPI,
        bootUUID: String,
        osVersion: String
    ) -> CursorBackupManifest? {
        do {
            try FileManager.default.createDirectory(at: backupDirectory, withIntermediateDirectories: true)
        } catch {
            Self.log.error("Unable to create cursor backup directory: \(error.localizedDescription, privacy: .public)")
            return nil
        }

        clearStaleBackupImages()

        var entries: [String: CursorBackupEntry] = [:]
        var seenKeys = Set<String>()
        var materializedCoreCursor = false
        let isTahoeOrLater = CursorPackBackupPolicy.isTahoeOrLater

        for role in CursorPackRole.allCases {
            for key in role.systemCursorKeys {
                guard !Self.forbiddenCursorKeys.contains(key),
                      seenKeys.insert(key).inserted
                else {
                    continue
                }

                let isTahoeAlias = role.requiresTahoeAliasKeys.contains(key)
                let isCoreCursor = CursorPackBackupPolicy.coreCursorID(for: key) != nil
                if let entry = captureBackupEntry(
                    key: key,
                    role: role,
                    cid: cid,
                    api: api,
                    isTahoeOrLater: isTahoeOrLater,
                    materializeIfMissing: isCoreCursor,
                    materializedCoreCursor: &materializedCoreCursor
                ) {
                    entries[key] = entry
                } else if !isTahoeAlias || CursorPackBackupPolicy.shouldRegisterTahoeAliasKey(
                    isTahoeOrLater: isTahoeOrLater,
                    hadOriginal: false
                ) {
                    if materializedCoreCursor {
                        setCoreCursorArrow(cid: cid, api: api)
                    }
                    return nil
                }
            }
        }
        if materializedCoreCursor {
            setCoreCursorArrow(cid: cid, api: api)
        }

        let manifest = CursorBackupManifest(
            bootSessionUUID: bootUUID,
            osVersion: osVersion,
            dirty: true,
            entries: entries
        )
        guard writeManifest(manifest) else { return nil }
        return manifest
    }

    private enum RestoreEntryOutcome {
        case restored
        case failedRegistration
        case missingBackupImage
    }

    private func restoreEntry(
        _ entry: CursorBackupEntry,
        key: String,
        cid: UInt32,
        api: DynamicAPI,
        removedCoreCursorIDs: inout [Int32]
    ) -> RestoreEntryOutcome {
        guard !Self.forbiddenCursorKeys.contains(key),
              CursorPackBackupPolicy.isValidEntry(entry, expectedKey: key)
        else {
            return .failedRegistration
        }

        if entry.hadOriginal {
            var images: [CGImage] = []
            images.reserveCapacity(entry.imageFiles.count)
            for filename in entry.imageFiles {
                guard let fileURL = safeBackupFileURL(filename: filename),
                      let image = Self.loadCGImage(from: fileURL)
                else {
                    Self.log.error("Missing or corrupt backup PNG \(filename, privacy: .public)")
                    return .missingBackupImage
                }
                images.append(image)
            }

            let targetSize = CGSize(width: entry.width, height: entry.height)
            let targetFrames = max(1, entry.frameCount)
            var ok = registerCursor(
                cid: cid,
                api: api,
                key: key,
                size: targetSize,
                hotSpot: CGPoint(x: entry.hotSpotX, y: entry.hotSpotY),
                frameCount: targetFrames,
                frameDuration: CGFloat(max(0, entry.frameDuration)),
                images: images
            )
            if ok, let readback = copyRegisteredCursor(cid: cid, api: api, key: key) {
                let matched = CursorPackBackupPolicy.isRestoredGeometryMatch(
                    expectedWidth: entry.width,
                    expectedHeight: entry.height,
                    expectedFrameCount: targetFrames,
                    actualWidth: Double(readback.size.width),
                    actualHeight: Double(readback.size.height),
                    actualFrameCount: readback.frameCount
                )
                if !matched, CursorPackBackupPolicy.coreCursorID(for: key) != nil {
                    _ = removeCursor(cid: cid, api: api, key: key)
                    ok = registerCursor(
                        cid: cid,
                        api: api,
                        key: key,
                        size: targetSize,
                        hotSpot: CGPoint(x: entry.hotSpotX, y: entry.hotSpotY),
                        frameCount: targetFrames,
                        frameDuration: CGFloat(max(0, entry.frameDuration)),
                        images: images
                    )
                } else if !matched {
                    Self.log.error("Restored cursor readback mismatch for \(key, privacy: .public)")
                    ok = false
                }
            }
            return ok ? .restored : .failedRegistration
        } else {
            let removed = removeCursor(cid: cid, api: api, key: key)
            if let remaining = copyRegisteredCursor(cid: cid, api: api, key: key) {
                let applied = appliedGeometryByKey[key]
                let stuck = CursorPackBackupPolicy.isRemainingCursorStuckOverride(
                    key: key,
                    removedCallSucceeded: removed,
                    actualWidth: Double(remaining.size.width),
                    actualHeight: Double(remaining.size.height),
                    actualFrameCount: remaining.frameCount,
                    appliedWidth: applied.map { Double($0.size.width) },
                    appliedHeight: applied.map { Double($0.size.height) },
                    appliedFrameCount: applied?.frameCount
                )
                if stuck {
                    Self.log.error("Custom cursor override remained registered after global removal for \(key, privacy: .public)")
                    return .failedRegistration
                }
                return .restored
            }
            if let coreID = CursorPackBackupPolicy.coreCursorID(for: key) {
                removedCoreCursorIDs.append(coreID)
            }
            return .restored
        }
    }

    private func restoreFromManifest(
        _ manifest: CursorBackupManifest,
        cid: UInt32,
        api: DynamicAPI
    ) -> (allRestored: Bool, removedCoreCursorIDs: [Int32]) {
        var allRestored = true
        var removedCoreCursorIDs: [Int32] = []
        var handledKeys = Set<String>()

        for (key, entry) in manifest.entries.sorted(by: { $0.key < $1.key }) {
            handledKeys.insert(key)
            switch restoreEntry(entry, key: key, cid: cid, api: api, removedCoreCursorIDs: &removedCoreCursorIDs) {
            case .restored:
                break
            case .failedRegistration:
                allRestored = false
            case .missingBackupImage:
                return (false, removedCoreCursorIDs)
            }
        }

        // Also sweep any managed HIServices `com.apple.cursor.*` key omitted from the manifest
        // that still carries a poisoned/applied custom override.
        for key in Self.managedCoreCursorKeys() where !handledKeys.contains(key) {
            guard let remaining = copyRegisteredCursor(cid: cid, api: api, key: key) else { continue }
            let applied = appliedGeometryByKey[key]
            guard CursorPackBackupPolicy.isRemainingCursorStuckOverride(
                key: key,
                removedCallSucceeded: true,
                actualWidth: Double(remaining.size.width),
                actualHeight: Double(remaining.size.height),
                actualFrameCount: remaining.frameCount,
                appliedWidth: applied.map { Double($0.size.width) },
                appliedHeight: applied.map { Double($0.size.height) },
                appliedFrameCount: applied?.frameCount
            ) else {
                continue
            }
            let outcome = restoreEntry(
                Self.emptyBackupEntry(for: key),
                key: key,
                cid: cid,
                api: api,
                removedCoreCursorIDs: &removedCoreCursorIDs
            )
            if case .failedRegistration = outcome {
                allRestored = false
            }
        }

        return (allRestored, removedCoreCursorIDs)
    }

    private static func managedCoreCursorKeys() -> [String] {
        var keys = Set<String>()
        for role in CursorPackRole.allCases {
            for key in role.systemCursorKeys where !forbiddenCursorKeys.contains(key) {
                if CursorPackBackupPolicy.coreCursorID(for: key) != nil {
                    keys.insert(key)
                }
            }
        }
        return keys.sorted()
    }

    private func sweepPoisonedManagedCoreCursors(cid: UInt32, api: DynamicAPI) {
        var removedIDs: [Int32] = []
        for key in Self.managedCoreCursorKeys() {
            guard let captured = copyRegisteredCursor(cid: cid, api: api, key: key),
                  Self.isPoisonedCapturedCursor(captured, key: key)
            else {
                continue
            }
            _ = removeCursor(cid: cid, api: api, key: key)
            if copyRegisteredCursor(cid: cid, api: api, key: key) == nil,
               let coreID = CursorPackBackupPolicy.coreCursorID(for: key) {
                removedIDs.append(coreID)
            }
        }
        if !removedIDs.isEmpty {
            rematerializeCoreCursors(ids: removedIDs, cid: cid, api: api)
            setCoreCursorArrow(cid: cid, api: api)
            NSCursor.arrow.set()
        }
    }

    private func snapshotCleanCoreCursorIDs(cid: UInt32, api: DynamicAPI) -> Set<Int32> {
        var present = Set<Int32>()
        for rawID: Int32 in 0...45 where rawID != 9 {
            let key = "com.apple.cursor.\(rawID)"
            guard let captured = copyRegisteredCursor(cid: cid, api: api, key: key),
                  !Self.isPoisonedCapturedCursor(captured, key: key)
            else {
                continue
            }
            present.insert(rawID)
        }
        return present
    }

    /// Re-materializes stock Apple `com.apple.cursor.<N>` registrations after global removal
    /// so already-running apps whose per-process HIServices cache expects the key do not hit `kCGErrorNotImplemented`.
    private func rematerializeCoreCursors(ids: [Int32], cid: UInt32, api: DynamicAPI) {
        guard let coreCursorSet = api.coreCursorSet else { return }
        let uniqueIDs = Set(ids.filter { $0 != 9 }).sorted()
        guard !uniqueIDs.isEmpty else { return }

        var stillMissing: [Int32] = []
        for id in uniqueIDs {
            let key = "com.apple.cursor.\(id)"
            if copyRegisteredCursor(cid: cid, api: api, key: key) != nil { continue }
            skyLightCallCount += 1
            _ = coreCursorSet(cid, id)
            if copyRegisteredCursor(cid: cid, api: api, key: key) == nil {
                stillMissing.append(id)
            }
        }

        // If our own process's HIServices cache still marked an ID as registered, flush it via
        // `CoreCursorUnregisterAll` and restore every previously present clean cursor ID alongside it.
        if !stillMissing.isEmpty {
            let preservedUntouched = snapshotCleanCoreCursorIDs(cid: cid, api: api)
            skyLightCallCount += 1
            _ = api.coreCursorUnregisterAll(cid)
            for id in preservedUntouched.union(stillMissing).sorted() {
                skyLightCallCount += 1
                _ = coreCursorSet(cid, id)
            }
        }
    }

    private func performStatelessReset(cid: UInt32, api: DynamicAPI) {
        appliedGeometryByKey.removeAll()
        let preservedUntouched = snapshotCleanCoreCursorIDs(cid: cid, api: api)
        let managedKeys = Self.managedCoreCursorKeys()
        for key in managedKeys {
            _ = removeCursor(cid: cid, api: api, key: key)
        }
        skyLightCallCount += 1
        _ = api.coreCursorUnregisterAll(cid)
        if let coreCursorSet = api.coreCursorSet {
            let managedIDs = Set(managedKeys.compactMap(CursorPackBackupPolicy.coreCursorID))
            for id in preservedUntouched.union(managedIDs).sorted() {
                skyLightCallCount += 1
                _ = coreCursorSet(cid, id)
            }
        }
        clearDockCursorOverride(cid: cid, api: api)
        setCoreCursorArrow(cid: cid, api: api)
        NSCursor.arrow.set()
        ensureCursorVisibleIfActive(cid: cid, api: api)
    }

    /// Defensive recovery: if the global cursor is reported hidden right after our own active
    /// theme switch/restore (e.g. a stale WindowServer hide state), unhide it up to 4 times.
    /// Skipped when Pointe is inactive so normal typing auto-hide in other apps is never disturbed.
    private func ensureCursorVisibleIfActive(cid: UInt32, api: DynamicAPI) {
        guard Thread.isMainThread,
              NSApp?.isActive == true,
              let isVisible = api.cursorIsVisible,
              isVisible() == 0
        else {
            return
        }
        Self.log.warning("System cursor reported hidden right after cursor switch while active; forcing unhide")
        for _ in 0..<4 where isVisible() == 0 {
            if let show = api.showCursor {
                skyLightCallCount += 1
                _ = show(cid)
            }
            NSCursor.unhide()
        }
    }

    private func clearDockCursorOverride(cid: UInt32, api: DynamicAPI) {
        guard let setDockCursorOverride = api.setDockCursorOverride else { return }
        skyLightCallCount += 1
        _ = setDockCursorOverride(cid, false)
    }

    private func setCoreCursorArrow(cid: UInt32, api: DynamicAPI) {
        guard let coreCursorSet = api.coreCursorSet else { return }
        skyLightCallCount += 1
        _ = coreCursorSet(cid, 0)
    }

    private func verifyRegisteredCursor(
        cid: UInt32,
        api: DynamicAPI,
        key: String,
        expectedSize: CGSize,
        expectedFrameCount: Int
    ) -> Bool {
        guard let readback = copyRegisteredCursor(cid: cid, api: api, key: key),
              let firstImage = readback.images.first
        else {
            return false
        }
        let targetFrames = max(1, expectedFrameCount)
        return abs(readback.size.width - expectedSize.width) <= 1.0
            && abs(readback.size.height - expectedSize.height) <= 1.0
            && readback.frameCount == targetFrames
            && Self.hasVisibleFrame0Pixels(firstImage, frameCount: targetFrames, minimumCount: 10)
    }

    private func registerCursorWithTahoeFallback(
        cid: UInt32,
        api: DynamicAPI,
        key: String,
        logicalSize: CGSize,
        hotSpot: CGPoint,
        payload: (frameCount: Int, frameDuration: CGFloat, images: [CGImage]),
        paddedPayload: (size: CGSize, images: [CGImage])?
    ) -> CGSize? {
        if let paddedPayload {
            let paddedOK = registerCursor(
                cid: cid,
                api: api,
                key: key,
                size: paddedPayload.size,
                hotSpot: hotSpot,
                frameCount: payload.frameCount,
                frameDuration: payload.frameDuration,
                images: paddedPayload.images,
                instantly: false
            )
            if paddedOK,
               verifyRegisteredCursor(
                   cid: cid,
                   api: api,
                   key: key,
                   expectedSize: paddedPayload.size,
                   expectedFrameCount: payload.frameCount
               ) {
                return paddedPayload.size
            }
            Self.log.warning("Tahoe padded registration failed readback for \(key, privacy: .public); falling back to unpadded canvas")
        }

        let unpaddedOK = registerCursor(
            cid: cid,
            api: api,
            key: key,
            size: logicalSize,
            hotSpot: hotSpot,
            frameCount: payload.frameCount,
            frameDuration: payload.frameDuration,
            images: payload.images,
            instantly: false
        )
        guard unpaddedOK else { return nil }
        if !verifyRegisteredCursor(
            cid: cid,
            api: api,
            key: key,
            expectedSize: logicalSize,
            expectedFrameCount: payload.frameCount
        ) {
            Self.log.warning("Unpadded registration readback mismatch for \(key, privacy: .public)")
        }
        return logicalSize
    }

    private static func tahoePaddedPayload(
        for cursor: MBRenderedCursor,
        payload: (frameCount: Int, frameDuration: CGFloat, images: [CGImage]),
        isTahoeOrLater: Bool
    ) -> (size: CGSize, images: [CGImage])? {
        guard CursorPackBackupPolicy.shouldPadCanvasForTahoe(
            isTahoeOrLater: isTahoeOrLater,
            width: Double(cursor.logicalSize.width),
            height: Double(cursor.logicalSize.height)
        ) else {
            return nil
        }
        return MBCursorPackRenderer.padStripImages(
            logicalSize: cursor.logicalSize,
            frameCount: payload.frameCount,
            images: payload.images
        )
    }

    private func backupFilesExistOnDisk(for manifest: CursorBackupManifest) -> Bool {
        for entry in manifest.entries.values where entry.hadOriginal {
            for filename in entry.imageFiles {
                guard let url = safeBackupFileURL(filename: filename),
                      FileManager.default.fileExists(atPath: url.path)
                else {
                    return false
                }
            }
        }
        return true
    }

    private func copyRegisteredCursor(cid: UInt32, api: DynamicAPI, key: String) -> CapturedCursor? {
        guard !Self.forbiddenCursorKeys.contains(key) else { return nil }
        var size = CGSize.zero
        var hotSpot = CGPoint.zero
        var frameCount: UInt = 0
        var frameDuration: CGFloat = 0
        var rawImages: Unmanaged<CFArray>?

        skyLightCallCount += 1
        let err = key.withCString { cKey in
            api.copyRegisteredCursorImages(cid, cKey, &size, &hotSpot, &frameCount, &frameDuration, &rawImages)
        }
        guard err == .success, let rawImages else { return nil }

        let cfArray = rawImages.takeRetainedValue()
        let count = CFArrayGetCount(cfArray)
        var images: [CGImage] = []
        images.reserveCapacity(count)
        for index in 0..<count {
            guard let rawPtr = CFArrayGetValueAtIndex(cfArray, index) else { continue }
            let cfType = Unmanaged<CFTypeRef>.fromOpaque(rawPtr).takeUnretainedValue()
            guard CFGetTypeID(cfType) == CGImage.typeID else { continue }
            images.append(Unmanaged<CGImage>.fromOpaque(rawPtr).takeUnretainedValue())
        }

        guard !images.isEmpty,
              size.width.isFinite, size.width > 0,
              size.height.isFinite, size.height > 0,
              hotSpot.x.isFinite, hotSpot.y.isFinite,
              frameDuration.isFinite
        else {
            return nil
        }

        return CapturedCursor(
            size: size,
            hotSpot: hotSpot,
            frameCount: max(1, Int(frameCount)),
            frameDuration: max(0, Double(frameDuration)),
            images: images
        )
    }

    private func registerCursor(
        cid: UInt32,
        api: DynamicAPI,
        key: String,
        size: CGSize,
        hotSpot: CGPoint,
        frameCount: Int,
        frameDuration: CGFloat,
        images: [CGImage],
        instantly: Bool = false
    ) -> Bool {
        guard !Self.forbiddenCursorKeys.contains(key),
              !images.isEmpty,
              size.width > 0, size.height > 0
        else {
            return false
        }

        var seed: Int32 = 0
        skyLightCallCount += 1
        let err = key.withCString { cKey in
            api.registerCursorWithImages(
                cid,
                cKey,
                true,
                instantly,
                size,
                hotSpot,
                UInt(max(1, frameCount)),
                max(0, frameDuration),
                images as CFArray,
                &seed
            )
        }
        return err == .success
    }

    private func removeCursor(cid: UInt32, api: DynamicAPI, key: String) -> Bool {
        guard !Self.forbiddenCursorKeys.contains(key) else { return false }
        skyLightCallCount += 1
        let err = key.withCString { cKey in
            api.removeRegisteredCursor(cid, cKey, Self.removeRegisteredCursorGlobally)
        }
        return err == .success
    }

    // MARK: - Disk Manifest & Image Helpers

    private var manifestURL: URL {
        backupDirectory.appendingPathComponent("manifest.json", isDirectory: false)
    }

    private func readManifest() -> CursorBackupManifest? {
        guard let data = try? Data(contentsOf: manifestURL) else { return nil }
        return try? JSONDecoder().decode(CursorBackupManifest.self, from: data)
    }

    private func writeManifest(_ manifest: CursorBackupManifest) -> Bool {
        do {
            try FileManager.default.createDirectory(at: backupDirectory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(manifest)
            try data.write(to: manifestURL, options: .atomic)
            return true
        } catch {
            Self.log.error("Failed to persist cursor backup manifest: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    private func clearStaleBackupImages() {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: backupDirectory,
            includingPropertiesForKeys: nil
        ) else {
            return
        }
        for url in urls where url.pathExtension.lowercased() == "png" {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func clearBackupDirectory() {
        guard FileManager.default.fileExists(atPath: backupDirectory.path) else { return }
        try? FileManager.default.removeItem(at: backupDirectory)
    }

    private func safeBackupFileURL(filename: String) -> URL? {
        guard CursorPackBackupPolicy.isValidBackupFilename(filename) else { return nil }
        let candidate = backupDirectory.appendingPathComponent(filename, isDirectory: false).standardizedFileURL
        let base = backupDirectory.standardizedFileURL.path
        guard candidate.path.hasPrefix(base + "/") else { return nil }
        return candidate
    }

    private static func backupFilename(for key: String, index: Int) -> String {
        let sanitized = String(key.map { char -> Character in
            guard char.isASCII, char.isLetter || char.isNumber || char == "." || char == "_" || char == "-" else {
                return "_"
            }
            return char
        })
        return "\(sanitized)__\(index).png"
    }

    private static func pngData(for image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data as CFMutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            return nil
        }
        return data as Data
    }

    private static func loadCGImage(from url: URL) -> CGImage? {
        guard let data = try? Data(contentsOf: url),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0
        else {
            return nil
        }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    private static func effectiveCursorPayload(
        for cursor: MBRenderedCursor,
        reducedMotion: Bool
    ) -> (frameCount: Int, frameDuration: CGFloat, images: [CGImage])? {
        guard !cursor.images.isEmpty else { return nil }
        if !reducedMotion || cursor.frameCount <= 1 {
            return (max(1, cursor.frameCount), max(0, cursor.frameDuration), cursor.images)
        }
        var cropped: [CGImage] = []
        cropped.reserveCapacity(cursor.images.count)
        for image in cursor.images {
            let bandHeight = max(1, image.height / cursor.frameCount)
            let rect = CGRect(x: 0, y: 0, width: image.width, height: bandHeight)
            guard let slice = image.cropping(to: rect) else { return nil }
            cropped.append(slice)
        }
        return (1, 0, cropped)
    }
}

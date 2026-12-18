import Darwin
import Foundation

/// Persisted metadata for a single system cursor key backed up prior to OS cursor override.
public struct CursorBackupEntry: Codable, Equatable, Sendable {
    public var cursorKey: String
    public var hadOriginal: Bool
    public var width: Double
    public var height: Double
    public var hotSpotX: Double
    public var hotSpotY: Double
    public var frameCount: Int
    public var frameDuration: Double
    public var imageFiles: [String]

    public init(
        cursorKey: String,
        hadOriginal: Bool,
        width: Double,
        height: Double,
        hotSpotX: Double,
        hotSpotY: Double,
        frameCount: Int,
        frameDuration: Double,
        imageFiles: [String]
    ) {
        self.cursorKey = cursorKey
        self.hadOriginal = hadOriginal
        self.width = width
        self.height = height
        self.hotSpotX = hotSpotX
        self.hotSpotY = hotSpotY
        self.frameCount = frameCount
        self.frameDuration = frameDuration
        self.imageFiles = imageFiles
    }
}

/// Atomic on-disk manifest tracking whether WindowServer holds an active custom cursor override
/// in the current macOS boot session (`kern.bootsessionuuid`).
public struct CursorBackupManifest: Codable, Equatable, Sendable {
    public var bootSessionUUID: String
    public var osVersion: String
    public var dirty: Bool
    public var entries: [String: CursorBackupEntry]

    public init(
        bootSessionUUID: String,
        osVersion: String,
        dirty: Bool,
        entries: [String: CursorBackupEntry]
    ) {
        self.bootSessionUUID = bootSessionUUID
        self.osVersion = osVersion
        self.dirty = dirty
        self.entries = entries
    }
}

/// Pure crash-recovery backup state machine and screen-recording privacy activation rules
/// for hardware OS cursor packs.
public enum CursorPackBackupPolicy {
    /// Minimum logical canvas side (in points) required on macOS 26/27 (Tahoe) so WindowServer
    /// uses the composited cursor path instead of reverting small cursors on movement.
    public static let tahoeMinimumCanvasPoints: Double = 96.0

    /// System cursor keys whose genuine stock macOS originals are multi-frame animations.
    public static let animatedSystemCursorKeys: Set<String> = [
        "com.apple.coregraphics.Wait",
        "com.apple.cursor.4",
    ]

    public enum BackupCaptureDecision: Equatable, Sendable {
        /// A valid, non-poisoned backup from the current boot session and OS version is intact;
        /// reuse it without recapturing WindowServer (prevents mid-session or post-crash poisoning).
        case reuseExisting
        /// No intact backup exists yet for this boot session and OS version (or a prior clean
        /// stateless reset left an empty manifest); capture originals cleanly from WindowServer.
        case captureFresh
        /// Current boot session has a corrupt, poisoned, or dirty-empty manifest;
        /// reset WindowServer via `CoreCursorUnregisterAll` rather than trusting/overwriting backup.
        case fallbackStatelessReset
    }

    public enum ActivationMode: Equatable, Sendable {
        case systemDefault
        case suspendedForRecordingPrivacy
        case apply(packID: String)
    }

    /// Determines whether WindowServer cursor originals can be safely captured, reused, or reset statelessly.
    public static func backupDecision(
        existing: CursorBackupManifest?,
        currentBootSessionUUID: String,
        currentOSVersion: String
    ) -> BackupCaptureDecision {
        guard let existing,
              !currentBootSessionUUID.isEmpty,
              existing.bootSessionUUID == currentBootSessionUUID,
              existing.osVersion == currentOSVersion
        else {
            return .captureFresh
        }

        if existing.entries.isEmpty {
            return existing.dirty ? .fallbackStatelessReset : .captureFresh
        }

        guard existing.entries.allSatisfy({ isValidEntry($0.value, expectedKey: $0.key) }) else {
            return .fallbackStatelessReset
        }

        return .reuseExisting
    }

    /// Resolves whether a custom pack should be applied, kept dormant, or suspended for screen recording privacy.
    public static func activationMode(
        selectedPackID: String,
        showInScreenRecordings: Bool
    ) -> ActivationMode {
        let trimmed = selectedPackID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .systemDefault
        }
        guard showInScreenRecordings else {
            return .suspendedForRecordingPrivacy
        }
        return .apply(packID: trimmed)
    }

    /// Detects backup entries that clearly captured a custom override rather than a stock macOS cursor:
    /// multi-frame entries for stock-static roles, or Tahoe `>= 96 pt` padded logical canvases.
    public static func isPoisonedBackupEntry(_ entry: CursorBackupEntry) -> Bool {
        guard entry.hadOriginal else { return false }
        if entry.frameCount > 1 && !animatedSystemCursorKeys.contains(entry.cursorKey) {
            return true
        }
        if entry.width >= tahoeMinimumCanvasPoints || entry.height >= tahoeMinimumCanvasPoints {
            return true
        }
        return false
    }

    /// Validates a single backup entry and its relative image filenames against corruption, poisoning, or path traversal.
    public static func isValidEntry(_ entry: CursorBackupEntry, expectedKey: String) -> Bool {
        guard !entry.cursorKey.isEmpty,
              entry.cursorKey == expectedKey,
              entry.cursorKey != "com.apple.cursor.9"
        else {
            return false
        }

        guard entry.hadOriginal else {
            return entry.imageFiles.isEmpty
        }

        guard entry.width.isFinite, entry.width > 0,
              entry.height.isFinite, entry.height > 0,
              entry.hotSpotX.isFinite, entry.hotSpotY.isFinite,
              entry.frameCount >= 1,
              entry.frameDuration.isFinite, entry.frameDuration >= 0,
              !entry.imageFiles.isEmpty,
              entry.imageFiles.allSatisfy(isValidBackupFilename),
              !isPoisonedBackupEntry(entry)
        else {
            return false
        }

        return true
    }

    /// Ensures a backup PNG filename stays strictly inside `.system-backup/`.
    public static func isValidBackupFilename(_ filename: String) -> Bool {
        !filename.isEmpty
            && filename != "."
            && filename != ".."
            && !filename.contains("..")
            && !filename.contains("/")
            && !filename.contains("\\")
    }

    /// Returns `true` when running on macOS 26 (Tahoe) or newer where `ArrowS`/`IBeamS` aliases exist.
    public static var isTahoeOrLater: Bool {
        ProcessInfo.processInfo.isOperatingSystemAtLeast(
            OperatingSystemVersion(majorVersion: 26, minorVersion: 0, patchVersion: 0)
        )
    }

    /// Determines whether a Tahoe alias key (`ArrowS` / `IBeamS`) should be backed up (as `hadOriginal: false`
    /// if absent) and registered on the current macOS version.
    public static func shouldRegisterTahoeAliasKey(isTahoeOrLater: Bool, hadOriginal: Bool) -> Bool {
        isTahoeOrLater || hadOriginal
    }

    /// Determines whether a cursor logical canvas should be transparently padded to `>= 96×96 pt`
    /// on macOS 26/27 (Tahoe) to prevent WindowServer hardware-plane fallback during movement.
    public static func shouldPadCanvasForTahoe(
        isTahoeOrLater: Bool,
        width: Double,
        height: Double
    ) -> Bool {
        guard isTahoeOrLater,
              width.isFinite, height.isFinite,
              width > 0, height > 0
        else {
            return false
        }
        return width < tahoeMinimumCanvasPoints || height < tahoeMinimumCanvasPoints
    }

    /// Parses the integer HIServices `CoreCursor` identifier from a `com.apple.cursor.<N>` key.
    /// Returns `nil` for non-matching keys, out-of-range IDs, and the forbidden screenshot crosshair (`9`).
    public static func coreCursorID(for key: String) -> Int32? {
        let prefix = "com.apple.cursor."
        guard key.hasPrefix(prefix), key != "com.apple.cursor.9" else { return nil }
        let suffix = key.dropFirst(prefix.count)
        guard !suffix.isEmpty,
              suffix.unicodeScalars.allSatisfy({ ("0"..."9").contains($0) }),
              let value = Int32(suffix),
              (0...100).contains(value)
        else {
            return nil
        }
        return value
    }

    /// Returns `true` when WindowServer readback matches the backed-up logical dimensions and frame count.
    public static func isRestoredGeometryMatch(
        expectedWidth: Double,
        expectedHeight: Double,
        expectedFrameCount: Int,
        actualWidth: Double,
        actualHeight: Double,
        actualFrameCount: Int
    ) -> Bool {
        guard expectedWidth.isFinite, expectedHeight.isFinite,
              actualWidth.isFinite, actualHeight.isFinite
        else {
            return false
        }
        return abs(actualWidth - expectedWidth) <= 1.0
            && abs(actualHeight - expectedHeight) <= 1.0
            && max(1, actualFrameCount) == max(1, expectedFrameCount)
    }

    /// Returns `true` when a cursor that remained registered after `CGSRemoveRegisteredCursor`
    /// still appears to be a custom override rather than a newly re-materialized stock macOS cursor.
    public static func isRemainingCursorStuckOverride(
        key: String,
        removedCallSucceeded: Bool,
        actualWidth: Double,
        actualHeight: Double,
        actualFrameCount: Int,
        appliedWidth: Double?,
        appliedHeight: Double?,
        appliedFrameCount: Int?
    ) -> Bool {
        if !removedCallSucceeded {
            return true
        }
        let probeEntry = CursorBackupEntry(
            cursorKey: key,
            hadOriginal: true,
            width: actualWidth,
            height: actualHeight,
            hotSpotX: 0,
            hotSpotY: 0,
            frameCount: max(1, actualFrameCount),
            frameDuration: 0,
            imageFiles: ["probe.png"]
        )
        if isPoisonedBackupEntry(probeEntry) {
            return true
        }
        if let appliedWidth, let appliedHeight, let appliedFrameCount {
            return isRestoredGeometryMatch(
                expectedWidth: appliedWidth,
                expectedHeight: appliedHeight,
                expectedFrameCount: appliedFrameCount,
                actualWidth: actualWidth,
                actualHeight: actualHeight,
                actualFrameCount: actualFrameCount
            )
        }
        return false
    }

    /// Parses the `com.apple.universalaccess` `cursorIsCustomized` preference value read-only.
    public static func parseAccessibilityCursorCustomizedFlag(_ rawValue: Any?) -> Bool {
        switch rawValue {
        case let flag as Bool:
            return flag
        case let number as NSNumber:
            return number.boolValue
        case let intValue as Int:
            return intValue != 0
        case let string as String:
            let normalized = string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return normalized == "1" || normalized == "true" || normalized == "yes"
        default:
            return false
        }
    }

    /// Reads the current kernel boot session UUID (`kern.bootsessionuuid`) with trailing NUL bytes trimmed.
    public static func currentBootSessionUUID() -> String {
        var size: Int = 0
        guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 0 else {
            return ""
        }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("kern.bootsessionuuid", &buffer, &size, nil, 0) == 0 else {
            return ""
        }
        let bytes = buffer.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Returns a detailed OS version string (including build number) to invalidate backups across OS updates.
    public static func currentOSVersionString() -> String {
        ProcessInfo.processInfo.operatingSystemVersionString
    }
}

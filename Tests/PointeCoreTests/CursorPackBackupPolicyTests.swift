import Foundation
import PointeCore
import XCTest

final class CursorPackBackupPolicyTests: XCTestCase {
    private let sampleBootUUID = "A1B2C3D4-E5F6-4711-8899-AABBCCDDEEFF"
    private let sampleOSVersion = "Version 27.0.1 (Build 26A434)"

    func testDirtyBackupInSameBootSessionIsReusedToPreventPoisoningAfterCrash() {
        let validEntry = CursorBackupEntry(
            cursorKey: "com.apple.coregraphics.ArrowS",
            hadOriginal: true,
            width: 32,
            height: 36,
            hotSpotX: 5,
            hotSpotY: 4,
            frameCount: 1,
            frameDuration: 0,
            imageFiles: ["com.apple.coregraphics.ArrowS__0.png"]
        )
        let lazyEntry = CursorBackupEntry(
            cursorKey: "com.apple.cursor.13",
            hadOriginal: false,
            width: 0,
            height: 0,
            hotSpotX: 0,
            hotSpotY: 0,
            frameCount: 0,
            frameDuration: 0,
            imageFiles: []
        )
        let dirtyManifest = CursorBackupManifest(
            bootSessionUUID: sampleBootUUID,
            osVersion: sampleOSVersion,
            dirty: true,
            entries: [
                validEntry.cursorKey: validEntry,
                lazyEntry.cursorKey: lazyEntry,
            ]
        )

        XCTAssertEqual(
            CursorPackBackupPolicy.backupDecision(
                existing: dirtyManifest,
                currentBootSessionUUID: sampleBootUUID,
                currentOSVersion: sampleOSVersion
            ),
            .reuseExisting
        )

        // Intact clean backup from the same boot session is ALSO reused so WindowServer is never recaptured mid-session.
        let cleanManifest = CursorBackupManifest(
            bootSessionUUID: sampleBootUUID,
            osVersion: sampleOSVersion,
            dirty: false,
            entries: [validEntry.cursorKey: validEntry]
        )
        XCTAssertEqual(
            CursorPackBackupPolicy.backupDecision(
                existing: cleanManifest,
                currentBootSessionUUID: sampleBootUUID,
                currentOSVersion: sampleOSVersion
            ),
            .reuseExisting
        )

        // Empty clean manifest (e.g. after a previous stateless reset) captures fresh.
        let emptyCleanManifest = CursorBackupManifest(
            bootSessionUUID: sampleBootUUID,
            osVersion: sampleOSVersion,
            dirty: false,
            entries: [:]
        )
        XCTAssertEqual(
            CursorPackBackupPolicy.backupDecision(
                existing: emptyCleanManifest,
                currentBootSessionUUID: sampleBootUUID,
                currentOSVersion: sampleOSVersion
            ),
            .captureFresh
        )

        // Missing manifest captures fresh.
        XCTAssertEqual(
            CursorPackBackupPolicy.backupDecision(
                existing: nil,
                currentBootSessionUUID: sampleBootUUID,
                currentOSVersion: sampleOSVersion
            ),
            .captureFresh
        )
    }

    func testPoisonedMultiFrameOrTahoePaddedBackupTriggersStatelessReset() {
        let poisonedAnimatedHand = CursorBackupEntry(
            cursorKey: "com.apple.cursor.12",
            hadOriginal: true,
            width: 32,
            height: 32,
            hotSpotX: 16,
            hotSpotY: 16,
            frameCount: 18,
            frameDuration: 1.0 / 18.0,
            imageFiles: ["com.apple.cursor.12__0.png"]
        )
        for dirty in [true, false] {
            let manifest = CursorBackupManifest(
                bootSessionUUID: sampleBootUUID,
                osVersion: sampleOSVersion,
                dirty: dirty,
                entries: [poisonedAnimatedHand.cursorKey: poisonedAnimatedHand]
            )
            XCTAssertEqual(
                CursorPackBackupPolicy.backupDecision(
                    existing: manifest,
                    currentBootSessionUUID: sampleBootUUID,
                    currentOSVersion: sampleOSVersion
                ),
                .fallbackStatelessReset,
                "Poisoned animated backup must trigger stateless reset regardless of dirty=\(dirty)"
            )
        }

        let poisonedPaddedStaticArrow = CursorBackupEntry(
            cursorKey: "com.apple.coregraphics.ArrowS",
            hadOriginal: true,
            width: 96,
            height: 96,
            hotSpotX: 4,
            hotSpotY: 3,
            frameCount: 1,
            frameDuration: 0,
            imageFiles: ["com.apple.coregraphics.ArrowS__0.png"]
        )
        let paddedManifest = CursorBackupManifest(
            bootSessionUUID: sampleBootUUID,
            osVersion: sampleOSVersion,
            dirty: false,
            entries: [poisonedPaddedStaticArrow.cursorKey: poisonedPaddedStaticArrow]
        )
        XCTAssertEqual(
            CursorPackBackupPolicy.backupDecision(
                existing: paddedManifest,
                currentBootSessionUUID: sampleBootUUID,
                currentOSVersion: sampleOSVersion
            ),
            .fallbackStatelessReset
        )

        // Legitimate animated Wait / cursor.4 stock backups must NOT be flagged as poisoned.
        let validWait = CursorBackupEntry(
            cursorKey: "com.apple.coregraphics.Wait",
            hadOriginal: true,
            width: 32,
            height: 32,
            hotSpotX: 16,
            hotSpotY: 16,
            frameCount: 24,
            frameDuration: 1.0 / 24.0,
            imageFiles: ["com.apple.coregraphics.Wait__0.png"]
        )
        let validCursor4 = CursorBackupEntry(
            cursorKey: "com.apple.cursor.4",
            hadOriginal: true,
            width: 32,
            height: 32,
            hotSpotX: 16,
            hotSpotY: 16,
            frameCount: 12,
            frameDuration: 1.0 / 12.0,
            imageFiles: ["com.apple.cursor.4__0.png"]
        )
        let validAnimatedWaitManifest = CursorBackupManifest(
            bootSessionUUID: sampleBootUUID,
            osVersion: sampleOSVersion,
            dirty: true,
            entries: [
                validWait.cursorKey: validWait,
                validCursor4.cursorKey: validCursor4,
            ]
        )
        XCTAssertEqual(
            CursorPackBackupPolicy.backupDecision(
                existing: validAnimatedWaitManifest,
                currentBootSessionUUID: sampleBootUUID,
                currentOSVersion: sampleOSVersion
            ),
            .reuseExisting
        )
    }

    func testTahoePaddingAndAccessibilityFlagHelpers() {
        XCTAssertTrue(CursorPackBackupPolicy.shouldPadCanvasForTahoe(isTahoeOrLater: true, width: 32, height: 36))
        XCTAssertTrue(CursorPackBackupPolicy.shouldPadCanvasForTahoe(isTahoeOrLater: true, width: 96, height: 48))
        XCTAssertFalse(CursorPackBackupPolicy.shouldPadCanvasForTahoe(isTahoeOrLater: true, width: 96, height: 96))
        XCTAssertFalse(CursorPackBackupPolicy.shouldPadCanvasForTahoe(isTahoeOrLater: false, width: 32, height: 36))
        XCTAssertFalse(CursorPackBackupPolicy.shouldPadCanvasForTahoe(isTahoeOrLater: true, width: 0, height: 36))
        XCTAssertFalse(CursorPackBackupPolicy.shouldPadCanvasForTahoe(isTahoeOrLater: true, width: .nan, height: 36))

        XCTAssertTrue(CursorPackBackupPolicy.parseAccessibilityCursorCustomizedFlag(true))
        XCTAssertTrue(CursorPackBackupPolicy.parseAccessibilityCursorCustomizedFlag(NSNumber(value: 1)))
        XCTAssertTrue(CursorPackBackupPolicy.parseAccessibilityCursorCustomizedFlag(1))
        XCTAssertTrue(CursorPackBackupPolicy.parseAccessibilityCursorCustomizedFlag("true"))
        XCTAssertFalse(CursorPackBackupPolicy.parseAccessibilityCursorCustomizedFlag(false))
        XCTAssertFalse(CursorPackBackupPolicy.parseAccessibilityCursorCustomizedFlag(NSNumber(value: 0)))
        XCTAssertFalse(CursorPackBackupPolicy.parseAccessibilityCursorCustomizedFlag(0))
        XCTAssertFalse(CursorPackBackupPolicy.parseAccessibilityCursorCustomizedFlag("0"))
        XCTAssertFalse(CursorPackBackupPolicy.parseAccessibilityCursorCustomizedFlag(nil))
    }

    func testDirtyBackupWithCorruptOrEmptyEntriesTriggersStatelessResetFallback() {
        let emptyEntries = CursorBackupManifest(
            bootSessionUUID: sampleBootUUID,
            osVersion: sampleOSVersion,
            dirty: true,
            entries: [:]
        )
        XCTAssertEqual(
            CursorPackBackupPolicy.backupDecision(
                existing: emptyEntries,
                currentBootSessionUUID: sampleBootUUID,
                currentOSVersion: sampleOSVersion
            ),
            .fallbackStatelessReset
        )

        let missingImageFiles = CursorBackupManifest(
            bootSessionUUID: sampleBootUUID,
            osVersion: sampleOSVersion,
            dirty: true,
            entries: [
                "com.apple.coregraphics.Arrow": CursorBackupEntry(
                    cursorKey: "com.apple.coregraphics.Arrow",
                    hadOriginal: true,
                    width: 32,
                    height: 36,
                    hotSpotX: 4,
                    hotSpotY: 4,
                    frameCount: 1,
                    frameDuration: 0,
                    imageFiles: []
                )
            ]
        )
        XCTAssertEqual(
            CursorPackBackupPolicy.backupDecision(
                existing: missingImageFiles,
                currentBootSessionUUID: sampleBootUUID,
                currentOSVersion: sampleOSVersion
            ),
            .fallbackStatelessReset
        )

        let traversalImageFile = CursorBackupManifest(
            bootSessionUUID: sampleBootUUID,
            osVersion: sampleOSVersion,
            dirty: true,
            entries: [
                "com.apple.coregraphics.Arrow": CursorBackupEntry(
                    cursorKey: "com.apple.coregraphics.Arrow",
                    hadOriginal: true,
                    width: 32,
                    height: 36,
                    hotSpotX: 4,
                    hotSpotY: 4,
                    frameCount: 1,
                    frameDuration: 0,
                    imageFiles: ["../evil.png"]
                )
            ]
        )
        XCTAssertEqual(
            CursorPackBackupPolicy.backupDecision(
                existing: traversalImageFile,
                currentBootSessionUUID: sampleBootUUID,
                currentOSVersion: sampleOSVersion
            ),
            .fallbackStatelessReset
        )
    }

    func testNewBootSessionOrOSUpgradeInvalidatesOldBackup() {
        let validEntry = CursorBackupEntry(
            cursorKey: "com.apple.coregraphics.Arrow",
            hadOriginal: true,
            width: 32,
            height: 36,
            hotSpotX: 4,
            hotSpotY: 4,
            frameCount: 1,
            frameDuration: 0,
            imageFiles: ["com.apple.coregraphics.Arrow__0.png"]
        )
        let dirtyManifest = CursorBackupManifest(
            bootSessionUUID: sampleBootUUID,
            osVersion: sampleOSVersion,
            dirty: true,
            entries: [validEntry.cursorKey: validEntry]
        )

        XCTAssertEqual(
            CursorPackBackupPolicy.backupDecision(
                existing: dirtyManifest,
                currentBootSessionUUID: "11111111-2222-3333-4444-555555555555",
                currentOSVersion: sampleOSVersion
            ),
            .captureFresh
        )

        XCTAssertEqual(
            CursorPackBackupPolicy.backupDecision(
                existing: dirtyManifest,
                currentBootSessionUUID: sampleBootUUID,
                currentOSVersion: "Version 27.1.0 (Build 26B100)"
            ),
            .captureFresh
        )
    }

    func testActivationModeSuspendsCustomPackWhenScreenRecordingDisabledWithoutClearingSelection() {
        XCTAssertEqual(
            CursorPackBackupPolicy.activationMode(
                selectedPackID: "builtin.amanita",
                showInScreenRecordings: false
            ),
            .suspendedForRecordingPrivacy
        )
        XCTAssertEqual(
            CursorPackBackupPolicy.activationMode(
                selectedPackID: "builtin.amanita",
                showInScreenRecordings: true
            ),
            .apply(packID: "builtin.amanita")
        )
        XCTAssertEqual(
            CursorPackBackupPolicy.activationMode(
                selectedPackID: "",
                showInScreenRecordings: true
            ),
            .systemDefault
        )
        XCTAssertEqual(
            CursorPackBackupPolicy.activationMode(
                selectedPackID: "",
                showInScreenRecordings: false
            ),
            .systemDefault
        )
        XCTAssertEqual(
            CursorPackBackupPolicy.activationMode(
                selectedPackID: "   \n ",
                showInScreenRecordings: false
            ),
            .systemDefault
        )
    }

    func testManifestRoundTripAndBootSessionQuery() throws {
        let entry = CursorBackupEntry(
            cursorKey: "com.apple.cursor.13",
            hadOriginal: false,
            width: 0,
            height: 0,
            hotSpotX: 0,
            hotSpotY: 0,
            frameCount: 0,
            frameDuration: 0,
            imageFiles: []
        )
        let manifest = CursorBackupManifest(
            bootSessionUUID: sampleBootUUID,
            osVersion: sampleOSVersion,
            dirty: true,
            entries: [entry.cursorKey: entry]
        )

        let data = try JSONEncoder().encode(manifest)
        let decoded = try JSONDecoder().decode(CursorBackupManifest.self, from: data)
        XCTAssertEqual(decoded, manifest)

        let bootUUID = CursorPackBackupPolicy.currentBootSessionUUID()
        XCTAssertFalse(bootUUID.isEmpty)
        XCTAssertFalse(bootUUID.contains("\0"))

        let osVersion = CursorPackBackupPolicy.currentOSVersionString()
        XCTAssertFalse(osVersion.isEmpty)
    }

    func testTahoeAliasKeyRegistrationPolicy() {
        XCTAssertTrue(
            CursorPackBackupPolicy.shouldRegisterTahoeAliasKey(
                isTahoeOrLater: true,
                hadOriginal: false
            )
        )
        XCTAssertTrue(
            CursorPackBackupPolicy.shouldRegisterTahoeAliasKey(
                isTahoeOrLater: true,
                hadOriginal: true
            )
        )
        XCTAssertFalse(
            CursorPackBackupPolicy.shouldRegisterTahoeAliasKey(
                isTahoeOrLater: false,
                hadOriginal: false
            )
        )
        XCTAssertTrue(
            CursorPackBackupPolicy.shouldRegisterTahoeAliasKey(
                isTahoeOrLater: false,
                hadOriginal: true
            )
        )
        XCTAssertEqual(
            CursorPackBackupPolicy.isTahoeOrLater,
            ProcessInfo.processInfo.isOperatingSystemAtLeast(
                OperatingSystemVersion(majorVersion: 26, minorVersion: 0, patchVersion: 0)
            )
        )
    }

    func testCoreCursorIDAndRestoreVerificationHelpers() {
        XCTAssertEqual(CursorPackBackupPolicy.coreCursorID(for: "com.apple.cursor.13"), 13)
        XCTAssertEqual(CursorPackBackupPolicy.coreCursorID(for: "com.apple.cursor.4"), 4)
        XCTAssertNil(CursorPackBackupPolicy.coreCursorID(for: "com.apple.cursor.9"), "Screenshot crosshair must remain excluded")
        XCTAssertNil(CursorPackBackupPolicy.coreCursorID(for: "com.apple.coregraphics.Arrow"))
        XCTAssertNil(CursorPackBackupPolicy.coreCursorID(for: "com.apple.cursor.abc"))
        XCTAssertNil(CursorPackBackupPolicy.coreCursorID(for: "com.apple.cursor.-1"))

        XCTAssertTrue(
            CursorPackBackupPolicy.isRestoredGeometryMatch(
                expectedWidth: 23,
                expectedHeight: 22,
                expectedFrameCount: 1,
                actualWidth: 23,
                actualHeight: 22,
                actualFrameCount: 1
            )
        )
        XCTAssertFalse(
            CursorPackBackupPolicy.isRestoredGeometryMatch(
                expectedWidth: 23,
                expectedHeight: 22,
                expectedFrameCount: 1,
                actualWidth: 96,
                actualHeight: 96,
                actualFrameCount: 14
            )
        )

        // Stuck 96x96 multi-frame Tahoe override after CGSRemoveRegisteredCursor returning .success.
        XCTAssertTrue(
            CursorPackBackupPolicy.isRemainingCursorStuckOverride(
                key: "com.apple.cursor.13",
                removedCallSucceeded: true,
                actualWidth: 96,
                actualHeight: 96,
                actualFrameCount: 14,
                appliedWidth: nil,
                appliedHeight: nil,
                appliedFrameCount: nil
            )
        )
        // Freshly re-materialized stock Apple pointing hand (32x32, 1 frame) must not be flagged as stuck.
        XCTAssertFalse(
            CursorPackBackupPolicy.isRemainingCursorStuckOverride(
                key: "com.apple.cursor.13",
                removedCallSucceeded: true,
                actualWidth: 32,
                actualHeight: 32,
                actualFrameCount: 1,
                appliedWidth: 96,
                appliedHeight: 96,
                appliedFrameCount: 16
            )
        )
        // Static custom cursor matching applied geometry must still be flagged as stuck.
        XCTAssertTrue(
            CursorPackBackupPolicy.isRemainingCursorStuckOverride(
                key: "com.apple.cursor.13",
                removedCallSucceeded: true,
                actualWidth: 24,
                actualHeight: 24,
                actualFrameCount: 1,
                appliedWidth: 24,
                appliedHeight: 24,
                appliedFrameCount: 1
            )
        )
    }
}

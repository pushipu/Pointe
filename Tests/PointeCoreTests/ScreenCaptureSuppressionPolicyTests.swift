import CoreGraphics
import PointeCore
import XCTest

final class ScreenCaptureSuppressionPolicyTests: XCTestCase {
    private let ownPID: Int32 = 4242

    private func window(pid: Int32 = 9001,
                        owner: String = "screencaptureui",
                        bundleID: String? = "com.apple.screencaptureui",
                        exec: String? = "screencaptureui",
                        layer: Int = 1000,
                        frame: CGRect = CGRect(x: 0, y: 0, width: 1512, height: 982),
                        alpha: Double = 1.0,
                        ownerIsActive: Bool = true) -> ScreenCaptureSuppressionPolicy.WindowDescriptor {
        .init(ownerPID: pid, ownerName: owner, bundleIdentifier: bundleID,
              executableName: exec, layer: layer, frame: frame, alpha: alpha,
              ownerIsActive: ownerIsActive)
    }

    func testSuppressesForNativeScreencaptureUIFullscreenAndToolbar() {
        let fullscreen = window(owner: "Снимок экрана", bundleID: "com.apple.screencaptureui",
                                exec: "screencaptureui", layer: 1000,
                                frame: CGRect(x: 0, y: 0, width: 2560, height: 1440))
        XCTAssertTrue(ScreenCaptureSuppressionPolicy.shouldSuppress(
            windows: [fullscreen], ownPID: ownPID, launchGraceUntil: 0, now: 10))

        let toolbar = window(owner: "Снимок экрана", bundleID: "com.apple.screencaptureui",
                             exec: "screencaptureui", layer: 25,
                             frame: CGRect(x: 500, y: 80, width: 520, height: 68))
        XCTAssertTrue(ScreenCaptureSuppressionPolicy.shouldSuppress(
            windows: [toolbar], ownPID: ownPID, launchGraceUntil: 0, now: 10))

        let smallHighlight = window(owner: "screencaptureui", bundleID: "com.apple.screencaptureui",
                                    exec: "screencaptureui", layer: 20,
                                    frame: CGRect(x: 100, y: 100, width: 140, height: 120))
        XCTAssertTrue(ScreenCaptureSuppressionPolicy.shouldSuppress(
            windows: [smallHighlight], ownPID: ownPID, launchGraceUntil: 0, now: 10))
    }

    func testSuppressesForCLIScreencaptureWithoutBundleIdentifier() {
        let cliOverlay = window(owner: "screencapture", bundleID: nil, exec: nil, layer: 1000,
                                frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        XCTAssertTrue(ScreenCaptureSuppressionPolicy.shouldSuppress(
            windows: [cliOverlay], ownPID: ownPID, launchGraceUntil: 0, now: 10))
    }

    func testDoesNotSuppressForMarkupWindowOrNormalApps() {
        let markupEditor = window(owner: "Снимок экрана", bundleID: "com.apple.screencaptureui",
                                  exec: "screencaptureui", layer: 0,
                                  frame: CGRect(x: 100, y: 100, width: 900, height: 700))
        let dock = window(pid: 80, owner: "Dock", bundleID: "com.apple.dock", exec: "Dock",
                          layer: 20, frame: CGRect(x: 0, y: 0, width: 2560, height: 1440))
        let ownTrail = window(pid: ownPID, owner: "Pointe", bundleID: "io.pointe.mac",
                              exec: "Pointe", layer: 1000,
                              frame: CGRect(x: 300, y: 300, width: 760, height: 760))
        let finder = window(pid: 200, owner: "Finder", bundleID: "com.apple.finder", exec: "Finder",
                            layer: 0, frame: CGRect(x: 100, y: 100, width: 1000, height: 700))

        XCTAssertFalse(ScreenCaptureSuppressionPolicy.shouldSuppress(
            windows: [markupEditor, dock, ownTrail, finder],
            ownPID: ownPID, launchGraceUntil: 0, now: 10))
    }

    func testThirdPartyScreenshotToolsOnlySuppressDuringElevatedCaptureOverlay() {
        let shottrMenuIcon = window(owner: "Shottr", bundleID: "cc.ffitch.shottr", exec: "Shottr",
                                    layer: 25, frame: CGRect(x: 1400, y: 0, width: 28, height: 24))
        let cleanShotEditor = window(owner: "CleanShot X", bundleID: "pl.maketheweb.cleanshotx",
                                     exec: "CleanShot X", layer: 0,
                                     frame: CGRect(x: 100, y: 100, width: 1100, height: 700))
        let yandexDiskMenu = window(owner: "Yandex.Disk", bundleID: "ru.yandex.desktop.disk",
                                    exec: "Yandex.Disk", layer: 25,
                                    frame: CGRect(x: 1350, y: 0, width: 32, height: 24))
        XCTAssertFalse(ScreenCaptureSuppressionPolicy.shouldSuppress(
            windows: [shottrMenuIcon, cleanShotEditor, yandexDiskMenu],
            ownPID: ownPID, launchGraceUntil: 0, now: 10))

        let shottrOverlay = window(owner: "Shottr", bundleID: "cc.ffitch.shottr", exec: "Shottr",
                                   layer: 1000, frame: CGRect(x: 0, y: 0, width: 1512, height: 982))
        XCTAssertTrue(ScreenCaptureSuppressionPolicy.shouldSuppress(
            windows: [shottrOverlay], ownPID: ownPID, launchGraceUntil: 0, now: 10))

        let yandexCapture = window(owner: "Yandex.Disk", bundleID: "ru.yandex.desktop.disk",
                                   exec: "Yandex.Disk", layer: 1000,
                                   frame: CGRect(x: 0, y: 0, width: 1512, height: 982))
        XCTAssertTrue(ScreenCaptureSuppressionPolicy.shouldSuppress(
            windows: [yandexCapture], ownPID: ownPID, launchGraceUntil: 0, now: 10))
    }

    func testLaunchGraceOnlyArmsForSystemScreenshotDaemonAndExpiresCleanly() {
        XCTAssertTrue(ScreenCaptureSuppressionPolicy.shouldArmLaunchGrace(
            bundleIdentifier: "com.apple.screencaptureui", executableName: "screencaptureui"))
        XCTAssertTrue(ScreenCaptureSuppressionPolicy.shouldArmLaunchGrace(
            bundleIdentifier: "com.apple.screenshot.launcher", executableName: "Screenshot"))
        XCTAssertFalse(ScreenCaptureSuppressionPolicy.shouldArmLaunchGrace(
            bundleIdentifier: "cc.ffitch.shottr", executableName: "Shottr"))

        XCTAssertTrue(ScreenCaptureSuppressionPolicy.shouldSuppress(
            windows: [], ownPID: ownPID, launchGraceUntil: 10.65, now: 10.2))
        XCTAssertFalse(ScreenCaptureSuppressionPolicy.shouldSuppress(
            windows: [], ownPID: ownPID, launchGraceUntil: 10.65, now: 10.7))
        XCTAssertFalse(ScreenCaptureSuppressionPolicy.shouldSuppress(
            windows: [], ownPID: ownPID, launchGraceUntil: .nan, now: 10.0))
    }

    func testInvalidGeometryAndThirdPartyZeroAlphaAreIgnored() {
        let thirdPartyZeroAlpha = window(owner: "Shottr", bundleID: "cc.ffitch.shottr", exec: "Shottr",
                                         layer: 1000, alpha: 0.0)
        let nanFrame = window(frame: CGRect(x: CGFloat.nan, y: 0, width: 1512, height: 982))
        let tiny = window(frame: CGRect(x: 0, y: 0, width: 10, height: 10))
        XCTAssertFalse(ScreenCaptureSuppressionPolicy.shouldSuppress(
            windows: [thirdPartyZeroAlpha, nanFrame, tiny], ownPID: ownPID, launchGraceUntil: 0, now: 10))

        // Native screencaptureui event-catcher overlays still suppress even with zero alpha.
        let systemEventCatcher = window(alpha: 0.0)
        XCTAssertTrue(ScreenCaptureSuppressionPolicy.shouldSuppress(
            windows: [systemEventCatcher], ownPID: ownPID, launchGraceUntil: 0, now: 10))
    }

    func testDoesNotSuppressForIdleMacOS27ScreencaptureUILayer24ThumbnailContainer() {
        // Exact signature left resident on macOS 27 after dragging a screenshot thumbnail:
        // inactive com.apple.screencaptureui holding a fullscreen layer-24 (kCGMainMenuWindowLevel) container.
        let idleGhost = window(
            owner: "Снимок экрана",
            bundleID: "com.apple.screencaptureui",
            exec: "screencaptureui",
            layer: 24,
            frame: CGRect(x: 0, y: 0, width: 1496, height: 967),
            alpha: 1.0,
            ownerIsActive: false
        )
        XCTAssertFalse(
            ScreenCaptureSuppressionPolicy.shouldSuppress(
                windows: [idleGhost], ownPID: ownPID, launchGraceUntil: 0, now: 10
            ),
            "Idle background screencaptureui layer-24 fullscreen container must not lock overlays off"
        )

        // When Cmd+Shift+5 is actually active, either screencaptureui is frontmost OR it presents
        // a toolbar (layer 25) / capture overlay (layer 1000) alongside the container.
        let activeLayer24 = window(
            owner: "Снимок экрана",
            bundleID: "com.apple.screencaptureui",
            exec: "screencaptureui",
            layer: 24,
            frame: CGRect(x: 0, y: 0, width: 1496, height: 967),
            alpha: 1.0,
            ownerIsActive: true
        )
        XCTAssertTrue(ScreenCaptureSuppressionPolicy.shouldSuppress(
            windows: [activeLayer24], ownPID: ownPID, launchGraceUntil: 0, now: 10
        ))

        let inactiveHudBar = window(
            owner: "Снимок экрана",
            bundleID: "com.apple.screencaptureui",
            exec: "screencaptureui",
            layer: 25,
            frame: CGRect(x: 500, y: 80, width: 520, height: 68),
            alpha: 1.0,
            ownerIsActive: false
        )
        XCTAssertTrue(ScreenCaptureSuppressionPolicy.shouldSuppress(
            windows: [idleGhost, inactiveHudBar], ownPID: ownPID, launchGraceUntil: 0, now: 10
        ))

        let inactiveCaptureOverlay = window(
            owner: "Снимок экрана",
            bundleID: "com.apple.screencaptureui",
            exec: "screencaptureui",
            layer: 1000,
            frame: CGRect(x: 0, y: 0, width: 1496, height: 967),
            alpha: 0.0,
            ownerIsActive: false
        )
        XCTAssertTrue(ScreenCaptureSuppressionPolicy.shouldSuppress(
            windows: [idleGhost, inactiveCaptureOverlay], ownPID: ownPID, launchGraceUntil: 0, now: 10
        ))

        // Ephemeral CLI `/usr/sbin/screencapture` (Cmd+Shift+4) still suppresses even if not frontmost.
        let cliCapture = window(
            owner: "screencapture",
            bundleID: nil,
            exec: "screencapture",
            layer: 24,
            frame: CGRect(x: 0, y: 0, width: 1496, height: 967),
            alpha: 1.0,
            ownerIsActive: false
        )
        XCTAssertTrue(ScreenCaptureSuppressionPolicy.shouldSuppress(
            windows: [cliCapture], ownPID: ownPID, launchGraceUntil: 0, now: 10
        ))
    }
}

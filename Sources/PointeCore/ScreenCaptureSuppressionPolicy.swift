import CoreGraphics
import Foundation

/// Pure policy deciding when decorative cursor overlays must step out of the WindowServer
/// hierarchy so interactive macOS window-capture tools (`Cmd+Shift+4 -> Space`, `Cmd+Shift+5`,
/// `/usr/sbin/screencapture -i`, and third-party capture utilities) hit the real application
/// window underneath instead of selecting our transparent cursor/trail panels.
public enum ScreenCaptureSuppressionPolicy {
    public struct WindowDescriptor: Equatable, Sendable {
        public let ownerPID: Int32
        public let ownerName: String
        public let bundleIdentifier: String?
        public let executableName: String?
        public let layer: Int
        public let frame: CGRect
        public let alpha: Double
        public let ownerIsActive: Bool

        public init(ownerPID: Int32,
                    ownerName: String,
                    bundleIdentifier: String?,
                    executableName: String?,
                    layer: Int,
                    frame: CGRect,
                    alpha: Double,
                    ownerIsActive: Bool = true) {
            self.ownerPID = ownerPID
            self.ownerName = ownerName
            self.bundleIdentifier = bundleIdentifier
            self.executableName = executableName
            self.layer = layer
            self.frame = frame
            self.alpha = alpha
            self.ownerIsActive = ownerIsActive
        }
    }

    /// Brief pre-emptive suppression window immediately after `com.apple.screencaptureui`
    /// launches so panels are ordered out before the first Space/hover hit-test arrives.
    public static let launchGraceDuration: TimeInterval = 0.65

    private static let thirdPartyBundlePrefixes: [String] = [
        "pl.maketheweb.cleanshot",
        "cc.ffitch.shottr",
        "com.monosnap.",
        "com.prntscr.lightshot",
        "cc.skillbrains.lightshot",
        "com.joxi.",
        "ru.joxi.",
        "org.flameshot.",
        "com.xnipapp.",
        "com.techsmith.snagit",
        "com.skitch.",
        "com.evernote.skitch",
        "com.droplr.",
        "com.globaldelight.capto",
        "com.gyazo.",
        "com.snipaste.",
        "com.pixpin.",
        "com.eternalstorms.screenfloat",
        "ru.yandex.desktop.disk",
    ]

    private static let thirdPartyKeywords: [String] = [
        "cleanshot",
        "shottr",
        "monosnap",
        "lightshot",
        "joxi",
        "flameshot",
        "xnip",
        "snagit",
        "skitch",
        "droplr",
        "capto",
        "gyazo",
        "snipaste",
        "pixpin",
        "screenfloat",
        "screenshot",
        "screencapture",
    ]

    /// True for Apple's built-in interactive screenshot processes (`screencaptureui`, `screencapture`).
    public static func isSystemScreenshotApp(bundleIdentifier: String?,
                                             executableName: String?,
                                             ownerName: String? = nil) -> Bool {
        if let bid = bundleIdentifier?.lowercased() {
            if bid == "com.apple.screencaptureui"
                || bid == "com.apple.screenshot.launcher"
                || bid.hasPrefix("com.apple.screencapture.") {
                return true
            }
        }
        if let exec = executableName?.lowercased(),
           exec == "screencaptureui" || exec == "screencapture" {
            return true
        }
        if let owner = ownerName?.lowercased(),
           owner == "screencaptureui" || owner == "screencapture" {
            return true
        }
        return false
    }

    /// True for known third-party macOS screenshot utilities.
    /// These commonly live permanently in the menu bar, so they only suppress overlays while
    /// presenting a large elevated capture overlay (`layer > 0`).
    public static func isThirdPartyScreenshotApp(bundleIdentifier: String?,
                                                 executableName: String?,
                                                 ownerName: String? = nil) -> Bool {
        if isSystemScreenshotApp(bundleIdentifier: bundleIdentifier,
                                 executableName: executableName,
                                 ownerName: ownerName) {
            return false
        }
        if let bid = bundleIdentifier?.lowercased() {
            if thirdPartyBundlePrefixes.contains(where: { bid.hasPrefix($0) }) {
                return true
            }
            if thirdPartyKeywords.contains(where: { bid.contains($0) }) {
                return true
            }
        }
        if let exec = executableName?.lowercased() {
            if thirdPartyKeywords.contains(where: { exec.contains($0) }) {
                return true
            }
        }
        if let owner = ownerName?.lowercased() {
            if thirdPartyKeywords.contains(where: { owner.contains($0) }) {
                return true
            }
        }
        return false
    }

    /// Only arm the zero-latency launch grace period for Apple's on-demand screenshot daemon,
    /// never for background menu-bar utilities launched at login.
    public static func shouldArmLaunchGrace(bundleIdentifier: String?, executableName: String?) -> Bool {
        isSystemScreenshotApp(bundleIdentifier: bundleIdentifier, executableName: executableName)
    }

    /// Returns `true` when `window` represents an active interactive capture overlay.
    public static func isActiveCaptureWindow(_ window: WindowDescriptor, ownPID: Int32) -> Bool {
        guard window.ownerPID != ownPID,
              window.layer > 0,
              window.alpha.isFinite, window.alpha >= 0,
              window.frame.origin.x.isFinite, window.frame.origin.y.isFinite,
              window.frame.width.isFinite, window.frame.height.isFinite,
              window.frame.width >= 20, window.frame.height >= 20 else {
            return false
        }

        if isSystemScreenshotApp(bundleIdentifier: window.bundleIdentifier,
                                 executableName: window.executableName,
                                 ownerName: window.ownerName) {
            if isIdleScreenshotUIContainer(window) {
                return false
            }
            // Active elevated on-screen windows owned by Apple's screenshot tools
            // (CLI `screencapture`, active `screencaptureui`, `Cmd+Shift+5` HUD `layer >= 25`,
            // fullscreen capture/event-catcher `layer >= 1000`, or compact camera highlights)
            // suppress decorative cursor overlays; normal layer-0 markup windows and idle
            // background `layer <= 24` thumbnail containers do not.
            return true
        }

        guard window.alpha > 0.001 else { return false }

        if isThirdPartyScreenshotApp(bundleIdentifier: window.bundleIdentifier,
                                     executableName: window.executableName,
                                     ownerName: window.ownerName) {
            // Exclude menu bar status icons (<= ~120x45) and regular editor windows (layer 0).
            return window.frame.width >= 260 && window.frame.height >= 160
        }

        return false
    }

    /// True for Apple's persistent `screencaptureui` daemon (distinct from ephemeral CLI `/usr/sbin/screencapture`).
    private static func isScreenshotUIDaemon(bundleIdentifier: String?,
                                             executableName: String?) -> Bool {
        if let bid = bundleIdentifier?.lowercased(), bid == "com.apple.screencaptureui" {
            return true
        }
        if let exec = executableName?.lowercased(), exec == "screencaptureui" {
            return true
        }
        return false
    }

    /// On macOS 27 (Tahoe+), `com.apple.screencaptureui` can remain resident in the background
    /// (`ownerIsActive == false`) for hours after dragging or dismissing a screenshot thumbnail,
    /// leaving a fullscreen invisible thumbnail-container window on screen at `kCGMainMenuWindowLevel`
    /// (`layer <= 24`). Genuine interactive capture sessions run under CLI `screencapture`, activate
    /// `screencaptureui`, show `layer >= 25` overlays/HUD bars, or draw compact highlight boxes.
    private static func isIdleScreenshotUIContainer(_ window: WindowDescriptor) -> Bool {
        isScreenshotUIDaemon(bundleIdentifier: window.bundleIdentifier,
                             executableName: window.executableName)
            && !window.ownerIsActive
            && window.layer <= 24
            && window.frame.width >= 800
            && window.frame.height >= 500
    }

    public static func shouldSuppress(windows: [WindowDescriptor],
                                      ownPID: Int32,
                                      launchGraceUntil: TimeInterval,
                                      now: TimeInterval) -> Bool {
        if now.isFinite, launchGraceUntil.isFinite, now < launchGraceUntil {
            return true
        }
        return windows.contains { isActiveCaptureWindow($0, ownPID: ownPID) }
    }
}

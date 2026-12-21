import AppKit
import CoreGraphics
import PointeCore

/// Read-only main-thread observer detecting active interactive screenshot sessions
/// (native macOS `Cmd+Shift+4` / `Cmd+Shift+5` / `screencaptureui` / `/usr/sbin/screencapture`,
/// plus elevated capture overlays from third-party screenshot tools) without requiring
/// Screen Recording or Accessibility permissions.
final class MBScreenCaptureObserver {
    private var launchObserver: NSObjectProtocol?
    private var terminateObserver: NSObjectProtocol?
    private var onChange: (() -> Void)?
    private let probeQueue = DispatchQueue(label: "io.pointe.mac.captureProbe", qos: .utility)
    private var launchGraceUntil: TimeInterval = 0
    private var lastProbeAt: TimeInterval = 0
    private var cachedActive = false
    private var isProbeInFlight = false
    private var probeGeneration: UInt64 = 0
    private let probeInterval: TimeInterval = 0.25

    var isRunning: Bool { launchObserver != nil || terminateObserver != nil }

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func start(onChange: @escaping () -> Void) {
        self.onChange = onChange
        guard !isRunning else { return }
        let nc = NSWorkspace.shared.notificationCenter
        launchObserver = nc.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            self?.handleWorkspaceNotification(notification, launched: true)
        }
        terminateObserver = nc.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            self?.handleWorkspaceNotification(notification, launched: false)
        }
    }

    func stop() {
        let nc = NSWorkspace.shared.notificationCenter
        if let launchObserver { nc.removeObserver(launchObserver) }
        if let terminateObserver { nc.removeObserver(terminateObserver) }
        launchObserver = nil
        terminateObserver = nil
        onChange = nil
        launchGraceUntil = 0
        lastProbeAt = 0
        cachedActive = false
        isProbeInFlight = false
        probeGeneration &+= 1
    }

    func isCaptureActive(now: TimeInterval, forceRefresh: Bool = false) -> Bool {
        guard isRunning else { return false }
        if now.isFinite, launchGraceUntil.isFinite, now < launchGraceUntil {
            cachedActive = true
            return true
        }
        if !forceRefresh, lastProbeAt > 0, now - lastProbeAt < probeInterval {
            return cachedActive
        }
        if !isProbeInFlight || forceRefresh {
            lastProbeAt = now
            isProbeInFlight = true
            let generation = probeGeneration
            let ownPID = ProcessInfo.processInfo.processIdentifier
            let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1
            let grace = launchGraceUntil
            probeQueue.async { [weak self] in
                guard let self else { return }
                let descriptors = self.elevatedOnScreenWindows(excludingPID: ownPID, frontmostPID: frontmostPID)
                let probeNow = ProcessInfo.processInfo.systemUptime
                let active = ScreenCaptureSuppressionPolicy.shouldSuppress(
                    windows: descriptors,
                    ownPID: ownPID,
                    launchGraceUntil: grace,
                    now: probeNow
                )
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.isRunning, self.probeGeneration == generation else { return }
                    self.isProbeInFlight = false
                    let changed = self.cachedActive != active
                    self.cachedActive = active
                    if changed {
                        self.onChange?()
                    }
                }
            }
        }
        return cachedActive
    }

    private func handleWorkspaceNotification(_ notification: Notification, launched: Bool) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
            return
        }
        let bundleID = app.bundleIdentifier
        let execName = app.executableURL?.lastPathComponent
        guard ScreenCaptureSuppressionPolicy.isSystemScreenshotApp(
            bundleIdentifier: bundleID,
            executableName: execName
        ) else { return }

        if launched && ScreenCaptureSuppressionPolicy.shouldArmLaunchGrace(
            bundleIdentifier: bundleID,
            executableName: execName
        ) {
            launchGraceUntil = now + ScreenCaptureSuppressionPolicy.launchGraceDuration
            cachedActive = true
            lastProbeAt = 0
            probeGeneration &+= 1
            isProbeInFlight = false
            onChange?()
        } else if !launched {
            launchGraceUntil = 0
            lastProbeAt = 0
            probeGeneration &+= 1
            isProbeInFlight = false
            onChange?()
        }
    }

    private func elevatedOnScreenWindows(excludingPID ownPID: Int32,
                                         frontmostPID: Int32) -> [ScreenCaptureSuppressionPolicy.WindowDescriptor] {
        guard let records = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                       kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        var appMetaCache: [Int32: (bundleID: String?, execName: String?)] = [:]
        var results: [ScreenCaptureSuppressionPolicy.WindowDescriptor] = []
        results.reserveCapacity(8)

        for record in records {
            guard let layer = (record[kCGWindowLayer as String] as? NSNumber)?.intValue, layer > 0,
                  let pid = (record[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value, pid != ownPID,
                  let alpha = (record[kCGWindowAlpha as String] as? NSNumber)?.doubleValue, alpha >= 0,
                  let boundsDict = record[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: boundsDict as CFDictionary) else {
                continue
            }
            let ownerName = record[kCGWindowOwnerName as String] as? String ?? ""
            let meta: (bundleID: String?, execName: String?)
            if let cached = appMetaCache[pid] {
                meta = cached
            } else {
                let app = NSRunningApplication(processIdentifier: pid)
                let resolved = (app?.bundleIdentifier, app?.executableURL?.lastPathComponent)
                appMetaCache[pid] = resolved
                meta = resolved
            }
            results.append(.init(
                ownerPID: pid,
                ownerName: ownerName,
                bundleIdentifier: meta.bundleID,
                executableName: meta.execName,
                layer: layer,
                frame: frame,
                alpha: alpha,
                ownerIsActive: pid == frontmostPID
            ))
        }
        return results
    }

    deinit {
        stop()
    }
}

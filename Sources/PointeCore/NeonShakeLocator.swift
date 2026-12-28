import Foundation
import CoreGraphics

/// Detects rapid back-and-forth cursor shaking (matching macOS "Shake mouse pointer to locate")
/// and drives smooth giant-trail scaling, outline fade-out, and inward-converging neon beacon waves.
public struct NeonShakeLocator: Equatable {
    public struct Wave: Equatable, Sendable {
        public let id: Int
        public let progress: CGFloat
        public let radius: CGFloat
        public let alpha: CGFloat
        public let center: CGPoint

        public init(id: Int, progress: CGFloat, radius: CGFloat, alpha: CGFloat, center: CGPoint = .zero) {
            self.id = id
            self.progress = progress
            self.radius = radius
            self.alpha = alpha
            self.center = center
        }
    }

    private struct ScheduledWave: Equatable {
        let id: Int
        let startedAt: TimeInterval
        let duration: TimeInterval
        let anchor: CGPoint
    }

    private struct Sample: Equatable {
        let position: CGPoint
        let timestamp: TimeInterval
    }

    private struct Reversal: Equatable {
        let timestamp: TimeInterval
        let speed: CGFloat
        let distance: CGFloat
        let pivot: CGPoint
    }

    public static let maxScale: CGFloat = 4.0
    public static let maxWaveRadius: CGFloat = 195
    public static let waveDuration: TimeInterval = 0.46

    private static let reversalWindow: TimeInterval = 0.38
    private static let requiredReversals = 4
    private static let minStrokeLength: CGFloat = 34
    private static let maxLocalPivotDot: CGFloat = -0.60 // >= ~127 deg genuine hairpin turn
    private static let minStrokeStraightness: CGFloat = 0.82
    private static let minShakeSpeed: CGFloat = 1550
    private static let minAverageShakeSpeed: CGFloat = 1150
    private static let minReversalSpan: CGFloat = 170
    private static let holdDuration: TimeInterval = 0.55
    private static let tauRise: TimeInterval = 0.045
    private static let tauFall: TimeInterval = 0.16
    private static let maxPauseGap: TimeInterval = 0.30
    private static let maxJumpDistance: CGFloat = 600

    public private(set) var intensity: CGFloat = 0
    public var scale: CGFloat { 1.0 + (Self.maxScale - 1.0) * intensity }
    public var outlineOpacity: CGFloat { max(0, min(1, 1.0 - intensity * 2.4)) }
    public var isActive: Bool { intensity > 0.005 || !waves.isEmpty }

    private var displayFrame: CGRect?
    private var anchorPoint: CGPoint?
    private var anchorTime: TimeInterval?
    private var strokeDirection: CGPoint?
    private var extremePoint: CGPoint?
    private var extremeTime: TimeInterval?
    private var strokeArcLength: CGFloat = 0
    private var strokeSamples: [Sample] = []
    private var lastInputTime: TimeInterval?
    private var lastPhysicsTime: TimeInterval?
    private var holdUntil: TimeInterval = -.infinity
    private var reversals: [Reversal] = []
    private var waves: [ScheduledWave] = []
    private var lastWaveEmittedAt: TimeInterval = -.infinity
    private var nextWaveID = 1

    public init() {}

    public mutating func reset() {
        intensity = 0
        displayFrame = nil
        clearStrokeTracking()
        lastPhysicsTime = nil
        holdUntil = -.infinity
        waves.removeAll()
        lastWaveEmittedAt = -.infinity
    }

    public mutating func clearStrokeTracking() {
        anchorPoint = nil
        anchorTime = nil
        strokeDirection = nil
        extremePoint = nil
        extremeTime = nil
        strokeArcLength = 0
        strokeSamples.removeAll()
        lastInputTime = nil
        reversals.removeAll()
    }

    public mutating func record(position: CGPoint, visibleFrame: CGRect, now: TimeInterval,
                                buttonsPressed: Bool = false, reducedMotion: Bool = false,
                                enabled: Bool = true) {
        guard !reducedMotion, enabled,
              position.x.isFinite, position.y.isFinite, now.isFinite,
              [visibleFrame.minX, visibleFrame.minY, visibleFrame.width, visibleFrame.height].allSatisfy(\.isFinite),
              visibleFrame.width > 0, visibleFrame.height > 0 else {
            reset()
            return
        }

        if let existing = displayFrame, existing != visibleFrame {
            reset()
        }
        displayFrame = visibleFrame

        if buttonsPressed {
            clearStrokeTracking()
            advance(now: now)
            return
        }

        if let prevTime = lastInputTime {
            let gap = now - prevTime
            if gap < 0 || gap > Self.maxPauseGap {
                clearStrokeTracking()
            }
        }

        if let prev = strokeSamples.last?.position ?? extremePoint ?? anchorPoint {
            let jump = hypot(position.x - prev.x, position.y - prev.y)
            if jump > Self.maxJumpDistance {
                clearStrokeTracking()
            }
        }

        lastInputTime = now

        guard let anchor = anchorPoint, let aTime = anchorTime else {
            anchorPoint = position
            anchorTime = now
            extremePoint = position
            extremeTime = now
            strokeArcLength = 0
            strokeSamples = [Sample(position: position, timestamp: now)]
            advance(now: now)
            return
        }

        if let prevSample = strokeSamples.last {
            strokeArcLength += hypot(position.x - prevSample.position.x, position.y - prevSample.position.y)
        }
        strokeSamples.append(Sample(position: position, timestamp: now))
        if strokeSamples.count > 120 { strokeSamples.removeFirst(strokeSamples.count - 120) }

        if let dir = strokeDirection, let extreme = extremePoint, let eTime = extremeTime {
            let delta = CGPoint(x: position.x - extreme.x, y: position.y - extreme.y)
            let deltaLen = hypot(delta.x, delta.y)
            if deltaLen >= 0.5 {
                let forwardDot = delta.x * dir.x + delta.y * dir.y
                if forwardDot >= 0 {
                    // Continuing along current stroke direction.
                    extremePoint = position
                    extremeTime = now
                } else if deltaLen >= Self.minStrokeLength {
                    let newDir = CGPoint(x: delta.x / deltaLen, y: delta.y / deltaLen)
                    // Verify BOTH sharp local hairpin turn at the pivot AND straight stroke
                    // so smooth circles/figure-8s never masquerade as back-and-forth shaking.
                    let incoming = localIncomingVector(into: extreme, before: eTime) ?? dir
                    let pivotDot = newDir.x * incoming.x + newDir.y * incoming.y
                    let chordLen = hypot(extreme.x - anchor.x, extreme.y - anchor.y)
                    let arcBeforePivot = max(chordLen, strokeArcLength - deltaLen)
                    let straightness = chordLen / max(1, arcBeforePivot)

                    if pivotDot <= Self.maxLocalPivotDot && straightness >= Self.minStrokeStraightness {
                        let strokeDt = max(eTime - aTime, 0.008)
                        let speed = chordLen / CGFloat(strokeDt)
                        reversals.append(Reversal(timestamp: now, speed: speed, distance: chordLen, pivot: extreme))
                        reversals.removeAll { now - $0.timestamp > Self.reversalWindow }

                        // Flip stroke anchor to the reversal pivot.
                        anchorPoint = extreme
                        anchorTime = eTime
                        strokeDirection = newDir
                        extremePoint = position
                        extremeTime = now
                        strokeArcLength = deltaLen
                        strokeSamples = [Sample(position: extreme, timestamp: eTime),
                                         Sample(position: position, timestamp: now)]

                        if reversals.count >= Self.requiredReversals {
                            let peakSpeed = reversals.map(\.speed).max() ?? 0
                            let avgSpeed = reversals.reduce(CGFloat(0)) { $0 + $1.speed } / CGFloat(reversals.count)
                            let totalDistance = reversals.reduce(CGFloat(0)) { $0 + $1.distance }
                            if peakSpeed >= Self.minShakeSpeed
                                && avgSpeed >= Self.minAverageShakeSpeed
                                && totalDistance >= Self.minReversalSpan {
                                activateShake(at: now, fallbackPosition: position)
                            }
                        }
                    } else if strokeArcLength > 90 && straightness < 0.72 {
                        // Smooth curved trajectory (e.g. circles): re-anchor smoothly without counting a reversal.
                        anchorPoint = extreme
                        anchorTime = eTime
                        strokeDirection = newDir
                        extremePoint = position
                        extremeTime = now
                        strokeArcLength = deltaLen
                        strokeSamples = [Sample(position: extreme, timestamp: eTime),
                                         Sample(position: position, timestamp: now)]
                    }
                }
            }
        } else {
            let vec = CGPoint(x: position.x - anchor.x, y: position.y - anchor.y)
            let len = hypot(vec.x, vec.y)
            if len >= Self.minStrokeLength {
                strokeDirection = CGPoint(x: vec.x / len, y: vec.y / len)
                extremePoint = position
                extremeTime = now
            }
        }

        advance(now: now)
    }

    /// Computes unit vector of the ~16-30 pt approach segment immediately entering the reversal pivot.
    private func localIncomingVector(into pivot: CGPoint, before pivotTime: TimeInterval) -> CGPoint? {
        guard strokeSamples.count >= 2 else { return nil }
        for sample in strokeSamples.reversed() where sample.timestamp < pivotTime {
            let dx = pivot.x - sample.position.x
            let dy = pivot.y - sample.position.y
            let dist = hypot(dx, dy)
            if dist >= 16 {
                return CGPoint(x: dx / dist, y: dy / dist)
            }
        }
        return nil
    }

    public mutating func advance(now: TimeInterval, reducedMotion: Bool = false) {
        guard !reducedMotion, now.isFinite else {
            reset()
            return
        }
        let dt = lastPhysicsTime.map { max(0, now - $0) } ?? 0
        lastPhysicsTime = now

        if now <= holdUntil {
            let step = dt > 0 ? CGFloat(1 - exp(-dt / Self.tauRise)) : 0.35
            intensity = min(1, intensity + (1 - intensity) * step)
        } else if intensity > 0 {
            if dt > 0 {
                intensity *= CGFloat(exp(-dt / Self.tauFall))
            }
            if intensity < 0.005 {
                intensity = 0
            }
        }

        // Prune fully finished waves while retaining scheduled future staggered waves.
        waves.removeAll { now >= $0.startedAt + $0.duration }
    }

    public func activeWaves(at now: TimeInterval) -> [Wave] {
        activeWaves(relativeTo: .zero, at: now)
    }

    public func activeWaves(relativeTo origin: CGPoint, at now: TimeInterval) -> [Wave] {
        guard now.isFinite, origin.x.isFinite, origin.y.isFinite else { return [] }
        var result: [Wave] = []
        result.reserveCapacity(waves.count)
        for wave in waves {
            let elapsed = now - wave.startedAt
            guard elapsed > 0, elapsed < wave.duration else { continue }
            let p = CGFloat(elapsed / wave.duration)
            let eased = CGFloat(1 - pow(Double(1 - p), 2.35))
            let radius = Self.maxWaveRadius * (1 - eased) + 6 * eased
            let alpha: CGFloat
            if p < 0.14 {
                alpha = p / 0.14
            } else if p < 0.78 {
                alpha = 1.0
            } else {
                let u = (p - 0.78) / 0.22
                alpha = (1 - u) * (1 - u)
            }
            let localCenter = CGPoint(x: wave.anchor.x - origin.x, y: wave.anchor.y - origin.y)
            result.append(Wave(id: wave.id, progress: p, radius: radius, alpha: alpha, center: localCenter))
        }
        return result
    }

    private func shakeBurstAnchor(fallback position: CGPoint) -> CGPoint {
        let recent = reversals.suffix(4)
        guard let first = recent.first else { return position }
        var minX = first.pivot.x, maxX = first.pivot.x
        var minY = first.pivot.y, maxY = first.pivot.y
        for item in recent.dropFirst() {
            minX = min(minX, item.pivot.x)
            maxX = max(maxX, item.pivot.x)
            minY = min(minY, item.pivot.y)
            maxY = max(maxY, item.pivot.y)
        }
        let midX = (minX + maxX) * 0.5
        let midY = (minY + maxY) * 0.5
        // Blend lightly toward the latest sample so slow drift across a sustained shake nudges the next ping.
        return CGPoint(x: midX * 0.85 + position.x * 0.15, y: midY * 0.85 + position.y * 0.15)
    }

    private mutating func activateShake(at now: TimeInterval, fallbackPosition: CGPoint) {
        let wasActive = now <= holdUntil || intensity > 0.25
        holdUntil = max(holdUntil, now + Self.holdDuration)
        // Give immediate visual lift on the trigger event itself.
        intensity = max(intensity, 0.45)
        let anchor = shakeBurstAnchor(fallback: fallbackPosition)

        if !wasActive {
            // Triple rapid inward-converging radar burst locked to the shake center at trigger time.
            for offset in [0.0, 0.12, 0.24] {
                appendWave(startedAt: now + offset, anchor: anchor)
            }
            lastWaveEmittedAt = now + 0.24
        } else if now - lastWaveEmittedAt >= 0.20 {
            // Continued shaking emits follow-up pings anchored to the cursor's updated shake center.
            appendWave(startedAt: now, anchor: anchor)
            lastWaveEmittedAt = now
        }
    }

    private mutating func appendWave(startedAt: TimeInterval, anchor: CGPoint) {
        let wave = ScheduledWave(id: nextWaveID, startedAt: startedAt, duration: Self.waveDuration, anchor: anchor)
        nextWaveID += 1
        waves.append(wave)
        if waves.count > 6 {
            waves.removeFirst(waves.count - 6)
        }
    }
}

/// Pure screen-space layout math for stationary Shake-to-Locate wave panels.
/// Hosting anchored rings in immobile panels decoupled from the moving cursor trail panel
/// prevents vigorous horizontal/vertical shaking from slicing collapsing rings at a panel edge.
public enum NeonShakeWavePanelLayout {
    /// Maximum visible outer radius of a converging wave (`maxWaveRadius 195 + bandWidth 24 +
    /// wake/filament bloom + safety feather`).
    public static let maxWaveVisualRadius: CGFloat = 276

    /// Square stationary panel side (`680 pt`, half-extent `340 pt`), leaving `64 pt` of clear
    /// margin around `maxWaveVisualRadius` on every side so nearby follow-up pings can share
    /// the same stationary panel without ever moving or clipping.
    public static let panelSize: CGFloat = 680

    /// Computes a stationary integral-origin panel frame on `screenFrame` that covers the entire
    /// on-screen extent of a wave anchored at `anchor` without straddling display seams.
    public static func panelFrame(forAnchor anchor: CGPoint, in screenFrame: CGRect?) -> CGRect {
        NeonTrailPanelAnchor.panelFrame(forCenter: anchor, in: screenFrame, panelSize: panelSize)
    }

    /// Returns `true` when `frame` strictly covers the full visible extent of a wave anchored
    /// at `anchor` within `screenFrame`, allowing follow-up pings to share an immobile panel.
    public static func panelFrame(
        _ frame: CGRect,
        containsVisibleWaveAt anchor: CGPoint,
        in screenFrame: CGRect?
    ) -> Bool {
        guard anchor.x.isFinite, anchor.y.isFinite,
              !frame.isNull, !frame.isEmpty,
              [frame.minX, frame.minY, frame.width, frame.height].allSatisfy(\.isFinite) else {
            return false
        }
        let extent = maxWaveVisualRadius
        let fullBox = CGRect(
            x: anchor.x - extent,
            y: anchor.y - extent,
            width: extent * 2,
            height: extent * 2
        )
        let requiredBox: CGRect
        if let sf = screenFrame,
           [sf.minX, sf.minY, sf.width, sf.height].allSatisfy(\.isFinite),
           sf.width > 0, sf.height > 0 {
            let clipped = fullBox.intersection(sf)
            guard !clipped.isNull, clipped.width > 0, clipped.height > 0 else { return false }
            requiredBox = clipped
        } else {
            requiredBox = fullBox
        }
        return frame.contains(requiredBox)
    }
}

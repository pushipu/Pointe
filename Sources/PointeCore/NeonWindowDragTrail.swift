import Foundation
import CoreGraphics

/// Tracks live window drag gestures from WindowServer snapshots without Accessibility
/// or Screen Recording permissions, rejecting static clicks and resize drags while
/// keeping predicted window origin synchronized with mouse input.
public struct NeonWindowDragTracker: Equatable {
    public struct WindowSnapshot: Equatable {
        public let windowID: UInt32
        public let layer: Int
        public let frame: CGRect
        public let ownerPID: Int32
        public let alpha: Double
        public let ownerName: String?

        public init(windowID: UInt32, layer: Int, frame: CGRect, ownerPID: Int32, alpha: Double,
                    ownerName: String? = nil) {
            self.windowID = windowID
            self.layer = layer
            self.frame = frame
            self.ownerPID = ownerPID
            self.alpha = alpha
            self.ownerName = ownerName
        }
    }

    public struct DragEmission: Equatable {
        public let windowID: UInt32
        public let layer: Int
        public let seedFrame: CGRect?
        public let currentFrame: CGRect

        public init(windowID: UInt32, layer: Int, seedFrame: CGRect?, currentFrame: CGRect) {
            self.windowID = windowID
            self.layer = layer
            self.seedFrame = seedFrame
            self.currentFrame = currentFrame
        }
    }

    private enum State: Equatable {
        case idle
        case armed(snapshots: [WindowSnapshot], pressPointer: CGPoint, pressedAt: TimeInterval)
        case dragging(windowID: UInt32, layer: Int, size: CGSize, pointerOffset: CGPoint,
                      lastObservedOrigin: CGPoint, lastObservedMovedAt: TimeInterval)
        case rejected
    }

    public static let minWindowWidth: CGFloat = 120
    public static let minWindowHeight: CGFloat = 80
    /// Strictly below kCGDockWindowLevel (20), which hosts a full-screen alpha=1 Dock overlay
    /// above every normal application window; covers normal (0), floating (3), and modal (8) windows.
    public static let maxTrackedLayer: Int = 10
    public static let dragConfirmDistance: CGFloat = 2.5
    public static let sizeChangeTolerance: CGFloat = 1.5
    public static let clampedFreezeWindow: TimeInterval = 0.045

    private static let excludedOwnerNames: Set<String> = [
        "Dock",
        "Window Server",
        "Control Center",
        "Wallpaper",
        "Notification Center",
        "SystemUIServer",
        "Центр уведомлений",
        "Пункт управления",
    ]

    private var state: State = .idle

    public init() {}

    public var isDragging: Bool {
        if case .dragging = state { return true }
        return false
    }

    public var isArmed: Bool {
        if case .armed = state { return true }
        return false
    }

    public var armedWindowIDs: [UInt32] {
        if case .armed(let snapshots, _, _) = state { return snapshots.map(\.windowID) }
        return []
    }

    public var armedWindowID: UInt32? {
        armedWindowIDs.first
    }

    public var activeWindowID: UInt32? {
        if case .dragging(let windowID, _, _, _, _, _) = state { return windowID }
        return nil
    }

    public var activeWindowLayer: Int? {
        if case .dragging(_, let layer, _, _, _, _) = state { return layer }
        return nil
    }

    /// Converts a Quartz top-left window bounds rect (from CGWindowListCopyWindowInfo)
    /// into AppKit global screen coordinates (primary display bottom-left origin).
    public static func appKitRect(fromQuartz quartz: CGRect, primaryScreenMaxY: CGFloat) -> CGRect {
        CGRect(x: quartz.minX, y: primaryScreenMaxY - quartz.maxY,
               width: quartz.width, height: quartz.height)
    }

    public static func isEligible(_ snapshot: WindowSnapshot) -> Bool {
        let f = snapshot.frame
        if let ownerName = snapshot.ownerName, excludedOwnerNames.contains(ownerName) {
            return false
        }
        guard [f.minX, f.minY, f.width, f.height].allSatisfy(\.isFinite),
              f.width >= minWindowWidth, f.height >= minWindowHeight,
              snapshot.alpha.isFinite, snapshot.alpha > 0.05,
              snapshot.layer >= 0, snapshot.layer <= maxTrackedLayer else {
            return false
        }
        return true
    }

    public mutating func beginPress(pointer: CGPoint, candidate: WindowSnapshot?, now: TimeInterval) {
        beginPress(pointer: pointer, candidates: candidate.map { [$0] } ?? [], now: now)
    }

    public mutating func beginPress(pointer: CGPoint, candidates: [WindowSnapshot], now: TimeInterval) {
        guard pointer.x.isFinite, pointer.y.isFinite, now.isFinite else {
            state = .idle
            return
        }
        let eligible = candidates.filter(Self.isEligible)
        guard !eligible.isEmpty else {
            state = .idle
            return
        }
        state = .armed(snapshots: eligible, pressPointer: pointer, pressedAt: now)
    }

    /// Switches armed tracking to newly spawned windows under the cursor (such as a
    /// detached browser tab) if none of the originally pressed windows have started moving.
    public mutating func rearmIfUnmoved(pointer: CGPoint, candidate: WindowSnapshot?, now: TimeInterval) {
        rearmIfUnmoved(pointer: pointer, candidates: candidate.map { [$0] } ?? [], now: now)
    }

    public mutating func rearmIfUnmoved(pointer: CGPoint, candidates: [WindowSnapshot], now: TimeInterval) {
        guard pointer.x.isFinite, pointer.y.isFinite, now.isFinite else { return }
        let eligible = candidates.filter(Self.isEligible)
        guard !eligible.isEmpty else { return }
        switch state {
        case .idle:
            state = .armed(snapshots: eligible, pressPointer: pointer, pressedAt: now)
        case .armed(let existing, let pressPointer, let pressedAt):
            let existingIDs = Set(existing.map(\.windowID))
            let merged = existing + eligible.filter { !existingIDs.contains($0.windowID) }
            if merged.count != existing.count {
                // Keep newly discovered frontmost detached window first while retaining prior candidates.
                let newOnes = eligible.filter { !existingIDs.contains($0.windowID) }
                let ordered = Array((newOnes + existing).prefix(6))
                state = .armed(snapshots: ordered, pressPointer: pressPointer, pressedAt: pressedAt)
            }
        case .dragging, .rejected:
            break
        }
    }

    public mutating func updateDrag(pointer: CGPoint, observedFrame: CGRect?, now: TimeInterval) -> DragEmission? {
        var frames: [UInt32: CGRect] = [:]
        if let observedFrame {
            if let activeID = activeWindowID {
                frames[activeID] = observedFrame
            } else if let armedID = armedWindowID {
                frames[armedID] = observedFrame
            }
        }
        return updateDrag(pointer: pointer, observedFrames: frames, now: now)
    }

    public mutating func updateDrag(pointer: CGPoint, observedFrames: [UInt32: CGRect],
                                    now: TimeInterval) -> DragEmission? {
        guard pointer.x.isFinite, pointer.y.isFinite, now.isFinite else { return nil }

        switch state {
        case .idle, .rejected:
            return nil

        case .armed(let snapshots, let pressPointer, let pressedAt):
            guard !observedFrames.isEmpty else { return nil }
            var remaining: [WindowSnapshot] = []
            remaining.reserveCapacity(snapshots.count)
            var sawResize = false

            for snapshot in snapshots {
                guard let observed = observedFrames[snapshot.windowID], Self.isValidRect(observed) else {
                    continue
                }
                let widthDelta = abs(observed.width - snapshot.frame.width)
                let heightDelta = abs(observed.height - snapshot.frame.height)
                if widthDelta > Self.sizeChangeTolerance || heightDelta > Self.sizeChangeTolerance {
                    sawResize = true
                    continue
                }
                let moved = hypot(observed.minX - snapshot.frame.minX, observed.minY - snapshot.frame.minY)
                if moved >= Self.dragConfirmDistance {
                    let offset = CGPoint(x: observed.minX - pointer.x, y: observed.minY - pointer.y)
                    state = .dragging(
                        windowID: snapshot.windowID,
                        layer: snapshot.layer,
                        size: observed.size,
                        pointerOffset: offset,
                        lastObservedOrigin: observed.origin,
                        lastObservedMovedAt: now
                    )
                    return DragEmission(
                        windowID: snapshot.windowID,
                        layer: snapshot.layer,
                        seedFrame: snapshot.frame,
                        currentFrame: observed
                    )
                }
                remaining.append(snapshot)
            }

            if remaining.isEmpty {
                state = sawResize ? .rejected : .idle
            } else if remaining.count != snapshots.count {
                state = .armed(snapshots: remaining, pressPointer: pressPointer, pressedAt: pressedAt)
            }
            return nil

        case .dragging(let windowID, let layer, let size, var pointerOffset,
                       var lastObservedOrigin, var lastObservedMovedAt):
            if let observed = observedFrames[windowID] {
                guard Self.isValidRect(observed) else {
                    state = .idle
                    return nil
                }
                if abs(observed.width - size.width) > Self.sizeChangeTolerance
                    || abs(observed.height - size.height) > Self.sizeChangeTolerance {
                    state = .rejected
                    return nil
                }

                let dxObserved = observed.minX - lastObservedOrigin.x
                let dyObserved = observed.minY - lastObservedOrigin.y
                let observedMoved = hypot(dxObserved, dyObserved) > 0.25

                if observedMoved {
                    let predictedX = pointer.x + pointerOffset.x
                    let predictedY = pointer.y + pointerOffset.y
                    let actualOffsetX = observed.minX - pointer.x
                    let actualOffsetY = observed.minY - pointer.y

                    if abs(dxObserved) < 0.25 && abs(predictedX - observed.minX) > 2.0 {
                        pointerOffset.x = actualOffsetX
                    } else if abs(actualOffsetX - pointerOffset.x) > 1.5 {
                        pointerOffset.x += (actualOffsetX - pointerOffset.x) * 0.35
                    }

                    if abs(dyObserved) < 0.25 && abs(predictedY - observed.minY) > 2.0 {
                        pointerOffset.y = actualOffsetY
                    } else if abs(actualOffsetY - pointerOffset.y) > 1.5 {
                        pointerOffset.y += (actualOffsetY - pointerOffset.y) * 0.35
                    }

                    lastObservedOrigin = observed.origin
                    lastObservedMovedAt = now
                } else if now - lastObservedMovedAt >= Self.clampedFreezeWindow {
                    pointerOffset = CGPoint(x: observed.minX - pointer.x, y: observed.minY - pointer.y)
                    state = .dragging(
                        windowID: windowID,
                        layer: layer,
                        size: size,
                        pointerOffset: pointerOffset,
                        lastObservedOrigin: lastObservedOrigin,
                        lastObservedMovedAt: lastObservedMovedAt
                    )
                    return DragEmission(windowID: windowID, layer: layer, seedFrame: nil, currentFrame: observed)
                }
            }

            state = .dragging(
                windowID: windowID,
                layer: layer,
                size: size,
                pointerOffset: pointerOffset,
                lastObservedOrigin: lastObservedOrigin,
                lastObservedMovedAt: lastObservedMovedAt
            )
            let predictedOrigin = CGPoint(x: pointer.x + pointerOffset.x, y: pointer.y + pointerOffset.y)
            return DragEmission(
                windowID: windowID,
                layer: layer,
                seedFrame: nil,
                currentFrame: CGRect(origin: predictedOrigin, size: size)
            )
        }
    }

    public mutating func endPress() {
        state = .idle
    }

    public mutating func reset() {
        state = .idle
    }

    private static func isValidRect(_ rect: CGRect) -> Bool {
        [rect.minX, rect.minY, rect.width, rect.height].allSatisfy(\.isFinite)
            && rect.width > 1 && rect.height > 1
    }
}

/// Velocity- and acceleration-aware smooth window-silhouette trail history.
/// Preserves continuity across multi-monitor seams and computes exact swept
/// convex hulls plus smooth lateral corner-rail weights for neon rendering.
public struct NeonWindowDragTrail: Equatable {
    public struct Node: Equatable {
        public let frame: CGRect
        public let timestamp: TimeInterval
        public let lifetime: TimeInterval
        public let intensity: CGFloat

        public init(frame: CGRect, timestamp: TimeInterval, lifetime: TimeInterval, intensity: CGFloat) {
            self.frame = frame
            self.timestamp = timestamp
            self.lifetime = lifetime
            self.intensity = intensity
        }

        public func remainingFraction(at now: TimeInterval) -> Double {
            guard now.isFinite, lifetime > 0 else { return 0 }
            return max(0, min(1, 1 - (now - timestamp) / lifetime))
        }
    }

    public struct RenderSample: Equatable {
        public let frame: CGRect
        public let alpha: CGFloat
        public let arcFraction: CGFloat
        public let velocity: CGPoint

        public init(frame: CGRect, alpha: CGFloat, arcFraction: CGFloat, velocity: CGPoint) {
            self.frame = frame
            self.alpha = alpha
            self.arcFraction = arcFraction
            self.velocity = velocity
        }
    }

    private struct Anchor: Equatable {
        let origin: CGPoint
        let timestamp: TimeInterval
    }

    public static let maxJumpDistance: CGFloat = 1400
    public static let maxGap: TimeInterval = 0.28
    public static let minLength: CGFloat = 18
    public static let baseMaxLength: CGFloat = 260
    public static let boostExtraLength: CGFloat = 50
    public static let maxLength: CGFloat = baseMaxLength + boostExtraLength
    public static let nodeSpacing: CGFloat = 6.0

    private static let speedTauRise: TimeInterval = 0.045
    private static let speedTauFall: TimeInterval = 0.14
    private static let boostTauFall: TimeInterval = 0.18
    private static let accelerationThreshold: CGFloat = 2600
    private static let accelerationScale: CGFloat = 11000
    private static let minLifetime: TimeInterval = 0.16
    private static let maxLifetime: TimeInterval = 0.34
    private static let minIntensity: CGFloat = 0.42
    private static let maxIntensity: CGFloat = 0.88

    public private(set) var nodes: [Node] = []
    public private(set) var smoothedSpeed: CGFloat = 0
    public private(set) var accelerationBoost: CGFloat = 0
    public var targetLength: CGFloat {
        Self.computeTargetLength(speed: smoothedSpeed, boost: accelerationBoost)
    }
    public var isEmpty: Bool { nodes.isEmpty }
    public var latestFrame: CGRect? { nodes.last?.frame }

    private var anchors: [Anchor] = []
    private var trackedSize: CGSize?
    private var lastSampleTime: TimeInterval?
    private var lastPhysicsTime: TimeInterval?
    private var lastInstantSpeed: CGFloat = 0

    public init() {}

    public mutating func reset() {
        nodes.removeAll()
        anchors.removeAll()
        trackedSize = nil
        lastSampleTime = nil
        lastPhysicsTime = nil
        smoothedSpeed = 0
        accelerationBoost = 0
        lastInstantSpeed = 0
    }

    public mutating func record(frame: CGRect, now: TimeInterval, reducedMotion: Bool = false) {
        guard !reducedMotion, now.isFinite,
              [frame.minX, frame.minY, frame.width, frame.height].allSatisfy(\.isFinite),
              frame.width > 1, frame.height > 1 else {
            reset()
            return
        }

        if let existingSize = trackedSize,
           abs(existingSize.width - frame.width) > 1.5 || abs(existingSize.height - frame.height) > 1.5 {
            reset()
        }
        trackedSize = frame.size

        if let previousTime = lastSampleTime {
            let gap = now - previousTime
            if gap < 0 || gap >= Self.maxGap {
                nodes.removeAll()
                anchors = [Anchor(origin: frame.origin, timestamp: now)]
                lastSampleTime = now
                lastPhysicsTime = now
                smoothedSpeed = 0
                accelerationBoost = 0
                lastInstantSpeed = 0
                return
            }
        }

        guard let previousAnchor = anchors.last else {
            anchors = [Anchor(origin: frame.origin, timestamp: now)]
            lastSampleTime = now
            lastPhysicsTime = now
            return
        }

        let distance = hypot(frame.origin.x - previousAnchor.origin.x, frame.origin.y - previousAnchor.origin.y)
        if distance > Self.maxJumpDistance {
            nodes.removeAll()
            anchors = [Anchor(origin: frame.origin, timestamp: now)]
            lastSampleTime = now
            lastPhysicsTime = now
            smoothedSpeed = 0
            accelerationBoost = 0
            lastInstantSpeed = 0
            return
        }

        let dt = max(now - (lastPhysicsTime ?? previousAnchor.timestamp), 0)
        if distance < 0.5 {
            decayPhysics(dt: dt)
            lastPhysicsTime = now
            prune(now: now)
            return
        }

        let effectiveDt = max(now - previousAnchor.timestamp, 1.0 / 240.0)
        let instantSpeed = distance / CGFloat(effectiveDt)
        updatePhysics(instantSpeed: instantSpeed, dt: max(dt, 1.0 / 240.0))
        lastPhysicsTime = now
        lastSampleTime = now

        let p1 = previousAnchor.origin
        let p2 = frame.origin
        let p0: CGPoint
        if anchors.count >= 2 {
            p0 = anchors[anchors.count - 2].origin
        } else {
            p0 = CGPoint(x: p1.x - (p2.x - p1.x), y: p1.y - (p2.y - p1.y))
        }
        let p3 = CGPoint(x: p2.x + (p2.x - p1.x), y: p2.y + (p2.y - p1.y))

        let t1 = previousAnchor.timestamp
        let t2 = now
        let lifetime = currentLifetime()
        let intensity = currentIntensity()

        if nodes.isEmpty {
            nodes.append(Node(frame: CGRect(origin: p1, size: frame.size), timestamp: t1,
                              lifetime: lifetime, intensity: intensity))
        }

        let steps = max(1, min(36, Int(ceil(distance / Self.nodeSpacing))))
        let lastTimestamp = max(t1, nodes.last?.timestamp ?? t1)
        let spanTime = max(t2 - lastTimestamp, 1e-6)
        for step in 1...steps {
            let fraction = CGFloat(step) / CGFloat(steps)
            let origin = Self.centripetalCatmullRom(p0: p0, p1: p1, p2: p2, p3: p3, t: fraction)
            let sampleTime = lastTimestamp + spanTime * Double(fraction)
            nodes.append(Node(frame: CGRect(origin: origin, size: frame.size),
                              timestamp: sampleTime, lifetime: lifetime, intensity: intensity))
        }

        anchors.append(Anchor(origin: frame.origin, timestamp: now))
        if anchors.count > 4 { anchors.removeFirst(anchors.count - 4) }
        prune(now: now)
    }

    public mutating func advance(now: TimeInterval, reducedMotion: Bool = false) {
        guard !reducedMotion, now.isFinite else {
            reset()
            return
        }
        let dt = now - (lastPhysicsTime ?? now)
        if dt < 0 {
            reset()
            return
        }
        if dt > 0 {
            decayPhysics(dt: dt)
            lastPhysicsTime = now
        }
        prune(now: now)
        if nodes.isEmpty {
            anchors.removeAll()
            lastSampleTime = nil
            trackedSize = nil
        }
    }

    public func renderSamples(at now: TimeInterval) -> [RenderSample] {
        guard now.isFinite else { return [] }
        let alive = nodes.filter { $0.remainingFraction(at: now) > 0 }
        guard alive.count >= 2 else { return [] }

        var cumulativeArc: [CGFloat] = [0]
        cumulativeArc.reserveCapacity(alive.count)
        var totalArc: CGFloat = 0
        for index in 1..<alive.count {
            let a = alive[index - 1].frame.origin
            let b = alive[index].frame.origin
            totalArc += hypot(b.x - a.x, b.y - a.y)
            cumulativeArc.append(totalArc)
        }
        guard totalArc > 0.5 else { return [] }

        let latestIntensity = alive.last?.intensity ?? Self.minIntensity
        var result: [RenderSample] = []
        result.reserveCapacity(alive.count)
        for index in alive.indices {
            let node = alive[index]
            let arcFraction = cumulativeArc[index] / totalArc
            let remaining = node.remainingFraction(at: now)
            let ageFactor = CGFloat(pow(remaining, 2.1))
            let arcTaper = CGFloat(pow(Double(arcFraction), 1.35))
            let intensity = node.intensity * 0.4 + latestIntensity * 0.6
            let alpha = max(0, min(1, ageFactor * arcTaper * intensity))

            let prev = alive[max(0, index - 1)].frame.origin
            let next = alive[min(alive.count - 1, index + 1)].frame.origin
            let velocity = CGPoint(x: next.x - prev.x, y: next.y - prev.y)
            result.append(RenderSample(frame: node.frame, alpha: alpha,
                                       arcFraction: arcFraction, velocity: velocity))
        }
        return result
    }

    public func headIntensity(at now: TimeInterval) -> CGFloat {
        guard now.isFinite, let latest = nodes.last else { return 0 }
        let remaining = latest.remainingFraction(at: now)
        guard remaining > 0 else { return 0 }
        return max(0, min(1, CGFloat(pow(remaining, 1.8)) * latest.intensity))
    }

    public func worldBounds(at now: TimeInterval, padding: CGFloat = 24) -> CGRect? {
        guard now.isFinite else { return nil }
        let alive = nodes.filter { $0.remainingFraction(at: now) > 0 }
        guard alive.count >= 2 else { return nil }
        var rect = CGRect.null
        for node in alive {
            rect = rect.union(node.frame)
        }
        guard !rect.isNull else { return nil }
        return rect.insetBy(dx: -padding, dy: -padding)
    }

    /// Returns the exact 6-vertex CCW convex hull of two translated equal-size rectangles,
    /// covering all 4 quadrants and axis-aligned motion without branching discontinuities.
    public static func sweptHull(from a: CGRect, to b: CGRect) -> [CGPoint] {
        let dx = b.minX - a.minX
        let dy = b.minY - a.minY
        guard hypot(dx, dy) >= 0.15 else { return [] }

        let aBL = CGPoint(x: a.minX, y: a.minY)
        let aBR = CGPoint(x: a.maxX, y: a.minY)
        let aTR = CGPoint(x: a.maxX, y: a.maxY)
        let aTL = CGPoint(x: a.minX, y: a.maxY)

        let bBL = CGPoint(x: b.minX, y: b.minY)
        let bBR = CGPoint(x: b.maxX, y: b.minY)
        let bTR = CGPoint(x: b.maxX, y: b.maxY)
        let bTL = CGPoint(x: b.minX, y: b.maxY)

        if dx >= 0 && dy >= 0 {
            return [aBL, aBR, bBR, bTR, bTL, aTL]
        } else if dx < 0 && dy >= 0 {
            return [aBL, aBR, aTR, bTR, bTL, bBL]
        } else if dx < 0 && dy < 0 {
            return [bBL, bBR, aBR, aTR, aTL, bTL]
        } else {
            return [aBL, bBL, bBR, bTR, aTR, aTL]
        }
    }

    /// Exact left and right outer tangent points of a rounded rectangle moving in `direction`
    /// (Minkowski sum of the inner corner-center rectangle and a disk of radius `cornerRadius`).
    public static func roundedSilhouetteTangents(for rect: CGRect, direction: CGPoint,
                                                 cornerRadius: CGFloat) -> (left: CGPoint, right: CGPoint)? {
        let len = hypot(direction.x, direction.y)
        guard len > 1e-4, rect.width > 1, rect.height > 1 else { return nil }
        let ux = direction.x / len
        let uy = direction.y / len
        let nL = CGPoint(x: -uy, y: ux)
        let nR = CGPoint(x: uy, y: -ux)
        let r = max(0, min(cornerRadius, min(rect.width, rect.height) * 0.5))
        let centers: [CGPoint] = [
            CGPoint(x: rect.minX + r, y: rect.minY + r), // BL
            CGPoint(x: rect.maxX - r, y: rect.minY + r), // BR
            CGPoint(x: rect.maxX - r, y: rect.maxY - r), // TR
            CGPoint(x: rect.minX + r, y: rect.maxY - r), // TL
        ]
        func pickCenter(along normal: CGPoint) -> CGPoint {
            var best = centers[0]
            var bestScore = -CGFloat.greatestFiniteMagnitude
            for c in centers {
                // Slight trailing tie-breaker keeps axis-aligned tangents anchored on trailing corners.
                let score = c.x * normal.x + c.y * normal.y - 1e-3 * (c.x * ux + c.y * uy)
                if score > bestScore {
                    bestScore = score
                    best = c
                }
            }
            return best
        }
        let cL = pickCenter(along: nL)
        let cR = pickCenter(along: nR)
        return (
            left: CGPoint(x: cL.x + nL.x * r, y: cL.y + nL.y * r),
            right: CGPoint(x: cR.x + nR.x * r, y: cR.y + nR.y * r)
        )
    }

    /// Smooth C-infinity lateral silhouette weights for corners `[BL, BR, TR, TL]`.
    /// Outer corners perpendicular to velocity glow brightest; leading/trailing corners stay subdued.
    public static func cornerRailWeights(velocity: CGPoint) -> [CGFloat] {
        let len = hypot(velocity.x, velocity.y)
        guard len > 1e-4 else { return [0, 0, 0, 0] }
        let ux = velocity.x / len
        let uy = velocity.y / len
        let invSqrt2: CGFloat = 0.7071067811865475
        let normals: [CGPoint] = [
            CGPoint(x: -invSqrt2, y: -invSqrt2), // BL
            CGPoint(x:  invSqrt2, y: -invSqrt2), // BR
            CGPoint(x:  invSqrt2, y:  invSqrt2), // TR
            CGPoint(x: -invSqrt2, y:  invSqrt2), // TL
        ]
        return normals.map { n in
            let dot = n.x * ux + n.y * uy
            let lateral = max(0, 1 - dot * dot)
            return CGFloat(pow(Double(lateral), 1.35))
        }
    }

    // MARK: - Physics helpers

    private mutating func updatePhysics(instantSpeed: CGFloat, dt: TimeInterval) {
        let clampedSpeed = min(instantSpeed, 7000)
        let tau = clampedSpeed >= smoothedSpeed ? Self.speedTauRise : Self.speedTauFall
        let alpha = CGFloat(1 - exp(-dt / tau))
        smoothedSpeed += (clampedSpeed - smoothedSpeed) * alpha

        let positiveAccel = max(0, (clampedSpeed - lastInstantSpeed) / CGFloat(dt))
        lastInstantSpeed = clampedSpeed

        accelerationBoost *= CGFloat(exp(-dt / Self.boostTauFall))
        if positiveAccel > Self.accelerationThreshold {
            let impulse = min(1, (positiveAccel - Self.accelerationThreshold) / Self.accelerationScale)
            accelerationBoost = min(1, max(accelerationBoost, accelerationBoost * 0.5 + impulse))
        }
    }

    private mutating func decayPhysics(dt: TimeInterval) {
        guard dt > 0 else { return }
        smoothedSpeed *= CGFloat(exp(-dt / Self.speedTauFall))
        if smoothedSpeed < 0.5 { smoothedSpeed = 0 }
        accelerationBoost *= CGFloat(exp(-dt / Self.boostTauFall))
        if accelerationBoost < 0.002 { accelerationBoost = 0 }
        lastInstantSpeed *= CGFloat(exp(-dt / Self.speedTauRise))
        if lastInstantSpeed < 0.5 { lastInstantSpeed = 0 }
    }

    private static func computeTargetLength(speed: CGFloat, boost: CGFloat) -> CGFloat {
        let normalized = max(0, min(1, (speed - 50) / 2200))
        let curved = CGFloat(pow(Double(normalized), 0.85))
        let base = minLength + (baseMaxLength - minLength) * curved
        return min(maxLength, base + boost * boostExtraLength)
    }

    private func currentLifetime() -> TimeInterval {
        let normalized = Double(max(0, min(1, (smoothedSpeed - 50) / 2200)))
        let boosted = min(1, normalized + Double(accelerationBoost) * 0.25)
        return Self.minLifetime + (Self.maxLifetime - Self.minLifetime) * boosted
    }

    private func currentIntensity() -> CGFloat {
        let normalized = max(0, min(1, (smoothedSpeed - 30) / 1800))
        let boosted = min(1, normalized * 0.8 + accelerationBoost * 0.35)
        return Self.minIntensity + (Self.maxIntensity - Self.minIntensity) * boosted
    }

    private mutating func prune(now: TimeInterval) {
        nodes.removeAll { $0.remainingFraction(at: now) <= 0 }
        guard nodes.count >= 2 else {
            if nodes.count == 1, nodes[0].remainingFraction(at: now) <= 0 {
                nodes.removeAll()
            }
            return
        }

        let limit = max(Self.minLength, targetLength)
        var accumulated: CGFloat = 0
        var keepFromIndex = nodes.count - 1
        for index in stride(from: nodes.count - 1, through: 1, by: -1) {
            let a = nodes[index].frame.origin
            let b = nodes[index - 1].frame.origin
            accumulated += hypot(a.x - b.x, a.y - b.y)
            keepFromIndex = index - 1
            if accumulated >= limit {
                break
            }
        }
        if keepFromIndex > 0 {
            nodes.removeFirst(keepFromIndex)
        }
        let maxNodes = 96
        if nodes.count > maxNodes {
            nodes.removeFirst(nodes.count - maxNodes)
        }
    }

    private static func centripetalCatmullRom(p0: CGPoint, p1: CGPoint, p2: CGPoint, p3: CGPoint,
                                              t fraction: CGFloat) -> CGPoint {
        func knot(_ ti: CGFloat, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
            let dist = hypot(b.x - a.x, b.y - a.y)
            return ti + max(0.001, sqrt(dist))
        }
        let t0: CGFloat = 0
        let t1 = knot(t0, p0, p1)
        let t2 = knot(t1, p1, p2)
        let t3 = knot(t2, p2, p3)
        let t = t1 + (t2 - t1) * fraction

        func lerp(_ a: CGPoint, _ b: CGPoint, _ ta: CGFloat, _ tb: CGFloat) -> CGPoint {
            let denom = tb - ta
            guard abs(denom) > 1e-6 else { return a }
            let w1 = (tb - t) / denom
            let w2 = (t - ta) / denom
            return CGPoint(x: a.x * w1 + b.x * w2, y: a.y * w1 + b.y * w2)
        }

        let a1 = lerp(p0, p1, t0, t1)
        let a2 = lerp(p1, p2, t1, t2)
        let a3 = lerp(p2, p3, t2, t3)
        let b1 = lerp(a1, a2, t0, t2)
        let b2 = lerp(a2, a3, t1, t3)
        return lerp(b1, b2, t1, t2)
    }
}

import Foundation
import CoreGraphics

/// Keeps the dedicated neon trail panel stationary in screen space during local motion
/// (avoiding WindowServer frame-vs-buffer desync) and recenters cleanly before the
/// velocity-stretched ribbon could approach the panel border.
public struct NeonTrailPanelAnchor: Equatable {
    public static let recenterRadius: CGFloat = 85
    public static let panelSize: CGFloat = 960

    public private(set) var currentCenter: CGPoint?

    public init() {}

    public mutating func reset() {
        currentCenter = nil
    }

    public mutating func center(for origin: CGPoint) -> CGPoint {
        guard origin.x.isFinite, origin.y.isFinite else { return currentCenter ?? .zero }
        if let existing = currentCenter,
           hypot(origin.x - existing.x, origin.y - existing.y) <= Self.recenterRadius {
            return existing
        }
        // Snap to integral points so `NSPanel.setFrameOrigin` never silently rounds away
        // fractional emitter-centroid offsets and triggers redundant full-buffer redraws.
        let snapped = CGPoint(x: origin.x.rounded(), y: origin.y.rounded())
        currentCenter = snapped
        return snapped
    }

    /// Computes an integral-origin square panel frame around `center`, clamped to `screenFrame`
    /// along each axis that fits `panelSize` so the overlay never straddles multi-display seams.
    public static func panelFrame(
        forCenter center: CGPoint,
        in screenFrame: CGRect?,
        panelSize: CGFloat = NeonTrailPanelAnchor.panelSize
    ) -> CGRect {
        let size = max(1, panelSize.rounded())
        let safeX = center.x.isFinite ? center.x : 0
        let safeY = center.y.isFinite ? center.y : 0
        var originX = (safeX - size * 0.5).rounded()
        var originY = (safeY - size * 0.5).rounded()

        if let sf = screenFrame,
           [sf.minX, sf.minY, sf.width, sf.height].allSatisfy(\.isFinite),
           sf.width > 0, sf.height > 0 {
            if sf.width >= size {
                originX = min(max(originX, ceil(sf.minX)), floor(sf.maxX - size))
            }
            if sf.height >= size {
                originY = min(max(originY, ceil(sf.minY)), floor(sf.maxY - size))
            }
        }
        return CGRect(x: originX, y: originY, width: size, height: size)
    }
}

/// Velocity- and acceleration-aware neon cursor ribbon history.
/// Pure math living in PointeCore with refresh-rate-independent analytic damping.
public struct NeonCursorTrail: Equatable {
    public struct Node: Equatable {
        public let position: CGPoint
        public let edge: [CGPoint]
        public let timestamp: TimeInterval
        public let lifetime: TimeInterval
        public let intensity: CGFloat
        /// Monotonic cumulative path distance (points) from the start of the current stroke.
        /// Remains immutable as older tail nodes are pruned so world-space wave features stay anchored.
        public let distance: CGFloat
        /// Frozen lateral weave amplitude multiplier (`0...1`) captured at the moment this node was painted.
        public let weaveStrength: CGFloat

        public init(position: CGPoint, edge: [CGPoint], timestamp: TimeInterval,
                    lifetime: TimeInterval, intensity: CGFloat,
                    distance: CGFloat = 0, weaveStrength: CGFloat = 0) {
            self.position = position
            self.edge = edge
            self.timestamp = timestamp
            self.lifetime = lifetime
            self.intensity = intensity
            self.distance = distance
            self.weaveStrength = weaveStrength
        }

        public func remainingFraction(at now: TimeInterval) -> Double {
            guard now.isFinite, lifetime > 0 else { return 0 }
            return max(0, min(1, 1 - (now - timestamp) / lifetime))
        }
    }

    public struct RenderPoint: Equatable {
        public let offset: CGPoint
        public let edge: [CGPoint]
        public let alpha: CGFloat
        public let arcFraction: CGFloat
        /// Optional immutable world path distance from stroke start (used to anchor wave crests in space).
        public let distance: CGFloat?
        /// Optional frozen deposit-time weave strength (`0...1`) so painted waves fade in place without collapsing.
        public let weaveStrength: CGFloat?

        public init(offset: CGPoint, edge: [CGPoint], alpha: CGFloat, arcFraction: CGFloat,
                    distance: CGFloat? = nil, weaveStrength: CGFloat? = nil) {
            self.offset = offset
            self.edge = edge
            self.alpha = alpha
            self.arcFraction = arcFraction
            self.distance = distance
            self.weaveStrength = weaveStrength
        }
    }

    private struct Anchor: Equatable {
        let position: CGPoint
        let timestamp: TimeInterval
    }

    public static let maxJumpDistance: CGFloat = 600
    public static let maxGap: TimeInterval = 0.25
    public static let minLength: CGFloat = 10
    public static let baseMaxLength: CGFloat = 290
    public static let boostExtraLength: CGFloat = 70
    public static let maxLength: CGFloat = baseMaxLength + boostExtraLength
    public static let nodeSpacing: CGFloat = 2.5

    private static let speedTauRise: TimeInterval = 0.042
    private static let speedTauFall: TimeInterval = 0.14
    private static let boostTauFall: TimeInterval = 0.20
    private static let accelerationThreshold: CGFloat = 2800
    private static let accelerationScale: CGFloat = 12000
    private static let minLifetime: TimeInterval = 0.13
    private static let maxLifetime: TimeInterval = 0.42
    private static let minIntensity: CGFloat = 0.38
    private static let maxIntensity: CGFloat = 0.80

    public private(set) var nodes: [Node] = []
    public private(set) var smoothedSpeed: CGFloat = 0
    public private(set) var smoothedVelocity: CGPoint = .zero
    public private(set) var accelerationBoost: CGFloat = 0
    public var targetLength: CGFloat {
        Self.computeTargetLength(speed: smoothedSpeed, boost: accelerationBoost)
    }
    public var isEmpty: Bool { nodes.isEmpty }

    private var anchors: [Anchor] = []
    private var displayFrame: CGRect?
    private var lastSampleTime: TimeInterval?
    private var lastPhysicsTime: TimeInterval?
    private var lastInstantSpeed: CGFloat = 0
    private var lastEdge: [CGPoint] = []
    private var totalTravelDistance: CGFloat = 0

    public init() {}

    public mutating func reset() {
        nodes.removeAll()
        anchors.removeAll()
        displayFrame = nil
        lastSampleTime = nil
        lastPhysicsTime = nil
        smoothedSpeed = 0
        smoothedVelocity = .zero
        accelerationBoost = 0
        lastInstantSpeed = 0
        lastEdge.removeAll()
        totalTravelDistance = 0
    }

    public mutating func record(position: CGPoint, edge: [CGPoint], visibleFrame: CGRect,
                                now: TimeInterval, reducedMotion: Bool = false) {
        guard !reducedMotion,
              position.x.isFinite, position.y.isFinite, now.isFinite,
              [visibleFrame.minX, visibleFrame.minY, visibleFrame.width, visibleFrame.height].allSatisfy(\.isFinite),
              visibleFrame.width > 0, visibleFrame.height > 0 else {
            reset()
            return
        }

        if let existingFrame = displayFrame, existingFrame != visibleFrame {
            reset()
        }
        displayFrame = visibleFrame

        if !edge.isEmpty { lastEdge = edge }

        if let previousTime = lastSampleTime {
            let gap = now - previousTime
            if gap < 0 || gap >= Self.maxGap {
                nodes.removeAll()
                anchors = [Anchor(position: position, timestamp: now)]
                lastSampleTime = now
                lastPhysicsTime = now
                smoothedSpeed = 0
                smoothedVelocity = .zero
                accelerationBoost = 0
                lastInstantSpeed = 0
                totalTravelDistance = 0
                return
            }
        }

        guard let previousAnchor = anchors.last else {
            anchors = [Anchor(position: position, timestamp: now)]
            lastSampleTime = now
            lastPhysicsTime = now
            return
        }

        let distance = hypot(position.x - previousAnchor.position.x, position.y - previousAnchor.position.y)
        if distance > Self.maxJumpDistance {
            nodes.removeAll()
            anchors = [Anchor(position: position, timestamp: now)]
            lastSampleTime = now
            lastPhysicsTime = now
            smoothedSpeed = 0
            smoothedVelocity = .zero
            accelerationBoost = 0
            lastInstantSpeed = 0
            totalTravelDistance = 0
            return
        }

        let dt = max(now - (lastPhysicsTime ?? previousAnchor.timestamp), 0)
        if distance < 0.35 {
            decayPhysics(dt: dt)
            lastPhysicsTime = now
            prune(now: now)
            return
        }

        let effectiveDt = max(now - previousAnchor.timestamp, 1.0 / 240.0)
        let instantSpeed = distance / CGFloat(effectiveDt)
        let instantVelocity = CGPoint(
            x: (position.x - previousAnchor.position.x) / CGFloat(effectiveDt),
            y: (position.y - previousAnchor.position.y) / CGFloat(effectiveDt)
        )
        updatePhysics(instantSpeed: instantSpeed, instantVelocity: instantVelocity, dt: max(dt, 1.0 / 240.0))
        lastPhysicsTime = now
        lastSampleTime = now

        let activeEdge = edge.isEmpty ? lastEdge : edge
        guard !activeEdge.isEmpty else {
            anchors.append(Anchor(position: position, timestamp: now))
            if anchors.count > 4 { anchors.removeFirst(anchors.count - 4) }
            prune(now: now)
            return
        }

        let p1 = previousAnchor.position
        let p2 = position
        let p0: CGPoint
        if anchors.count >= 2 {
            p0 = anchors[anchors.count - 2].position
        } else {
            p0 = CGPoint(x: p1.x - (p2.x - p1.x), y: p1.y - (p2.y - p1.y))
        }
        let p3 = CGPoint(x: p2.x + (p2.x - p1.x), y: p2.y + (p2.y - p1.y))

        let t1 = previousAnchor.timestamp
        let t2 = now
        let lifetime = currentLifetime()
        let intensity = currentIntensity()
        let weaveStrength = currentWeaveStrength()

        if nodes.isEmpty {
            totalTravelDistance = 0
            nodes.append(Node(position: p1, edge: activeEdge, timestamp: t1,
                              lifetime: lifetime, intensity: intensity,
                              distance: 0, weaveStrength: weaveStrength))
        }

        let steps = max(1, Int(ceil(distance / Self.nodeSpacing)))
        let lastTimestamp = max(t1, nodes.last?.timestamp ?? t1)
        let startEdge = nodes.last?.edge ?? activeEdge
        let morphEdge = startEdge.count == activeEdge.count && startEdge != activeEdge
        let spanTime = max(t2 - lastTimestamp, 1e-6)
        for step in 1...steps {
            let fraction = CGFloat(step) / CGFloat(steps)
            let point = Self.centripetalCatmullRom(p0: p0, p1: p1, p2: p2, p3: p3, t: fraction)
            let sampleTime = lastTimestamp + spanTime * Double(fraction)
            let nodeEdge: [CGPoint]
            if morphEdge {
                // Smoothstep ease so cursor shape changes morph like liquid light instead of a sharp notch.
                let e = fraction * fraction * (3 - 2 * fraction)
                nodeEdge = zip(startEdge, activeEdge).map { a, b in
                    CGPoint(x: a.x + (b.x - a.x) * e, y: a.y + (b.y - a.y) * e)
                }
            } else {
                nodeEdge = activeEdge
            }
            let prevPoint = nodes.last?.position ?? p1
            totalTravelDistance += hypot(point.x - prevPoint.x, point.y - prevPoint.y)
            nodes.append(Node(position: point, edge: nodeEdge, timestamp: sampleTime,
                              lifetime: lifetime, intensity: intensity,
                              distance: totalTravelDistance, weaveStrength: weaveStrength))
        }

        anchors.append(Anchor(position: position, timestamp: now))
        if anchors.count > 4 { anchors.removeFirst(anchors.count - 4) }
        prune(now: now)
    }

    public mutating func advance(to position: CGPoint, edge: [CGPoint], visibleFrame: CGRect,
                                 now: TimeInterval, reducedMotion: Bool = false) {
        guard !reducedMotion,
              position.x.isFinite, position.y.isFinite, now.isFinite,
              [visibleFrame.minX, visibleFrame.minY, visibleFrame.width, visibleFrame.height].allSatisfy(\.isFinite),
              visibleFrame.width > 0, visibleFrame.height > 0 else {
            reset()
            return
        }

        if let existingFrame = displayFrame, existingFrame != visibleFrame {
            reset()
            displayFrame = visibleFrame
            anchors = [Anchor(position: position, timestamp: now)]
            lastSampleTime = now
            lastPhysicsTime = now
            if !edge.isEmpty { lastEdge = edge }
            return
        }
        displayFrame = visibleFrame

        if !edge.isEmpty { lastEdge = edge }

        if let previousAnchor = anchors.last {
            let moved = hypot(position.x - previousAnchor.position.x, position.y - previousAnchor.position.y)
            if moved >= 0.35 && !edge.isEmpty {
                record(position: position, edge: edge, visibleFrame: visibleFrame, now: now, reducedMotion: false)
                return
            }
            if moved > Self.maxJumpDistance {
                reset()
                displayFrame = visibleFrame
                anchors = [Anchor(position: position, timestamp: now)]
                lastSampleTime = now
                lastPhysicsTime = now
                return
            }
        } else {
            anchors = [Anchor(position: position, timestamp: now)]
            lastSampleTime = now
            lastPhysicsTime = now
            return
        }

        let dt = now - (lastPhysicsTime ?? now)
        if dt < 0 || dt >= Self.maxGap {
            nodes.removeAll()
            anchors = [Anchor(position: position, timestamp: now)]
            lastSampleTime = now
            lastPhysicsTime = now
            smoothedSpeed = 0
            smoothedVelocity = .zero
            accelerationBoost = 0
            lastInstantSpeed = 0
            totalTravelDistance = 0
            return
        }
        if dt > 0 {
            decayPhysics(dt: dt)
            lastPhysicsTime = now
        }
        // Keep the stationary anchor fresh during continuous idle observation so the first
        // fast flick out of rest never trips the stale-input gap guard.
        lastSampleTime = now
        anchors[anchors.count - 1] = Anchor(position: position, timestamp: now)
        prune(now: now)
    }

    public func renderPoints(relativeTo origin: CGPoint, now: TimeInterval) -> [RenderPoint] {
        guard origin.x.isFinite, origin.y.isFinite, now.isFinite else { return [] }
        let alive = nodes.filter { $0.remainingFraction(at: now) > 0 }
        guard alive.count >= 2 else { return [] }

        var cumulativeArc: [CGFloat] = [0]
        cumulativeArc.reserveCapacity(alive.count)
        var totalArc: CGFloat = 0
        for index in 1..<alive.count {
            let a = alive[index - 1].position
            let b = alive[index].position
            totalArc += hypot(b.x - a.x, b.y - a.y)
            cumulativeArc.append(totalArc)
        }
        guard totalArc > 0.01 else { return [] }

        let latestIntensity = alive.last?.intensity ?? Self.minIntensity
        let speedNorm = max(0, min(1, (smoothedSpeed - 400) / 2600 + accelerationBoost * 0.35))
        let agePower = 2.10 - 0.35 * Double(speedNorm)
        let taperPower = 1.32 - 0.34 * Double(speedNorm)
        var result: [RenderPoint] = []
        result.reserveCapacity(alive.count)
        for index in alive.indices {
            let node = alive[index]
            let arcFraction = cumulativeArc[index] / totalArc
            let remaining = node.remainingFraction(at: now)
            let ageFactor = CGFloat(pow(remaining, agePower))
            // Continuous spatial falloff across the entire ribbon length (0 at tail tip -> 1 at head),
            // relaxing slightly at high speed so stretched sweeps remain lushly readable to the tail.
            let arcTaper = CGFloat(pow(Double(arcFraction), taperPower))
            let intensity = node.intensity * 0.4 + latestIntensity * 0.6
            let alpha = max(0, min(1, ageFactor * arcTaper * intensity))
            let offset = CGPoint(x: node.position.x - origin.x, y: node.position.y - origin.y)
            result.append(RenderPoint(
                offset: offset,
                edge: node.edge,
                alpha: alpha,
                arcFraction: arcFraction,
                distance: node.distance,
                weaveStrength: node.weaveStrength
            ))
        }
        return result
    }

    // MARK: - Physics helpers

    private mutating func updatePhysics(instantSpeed: CGFloat, instantVelocity: CGPoint, dt: TimeInterval) {
        let clampedSpeed = min(instantSpeed, 6000)
        let velScale = instantSpeed > 1e-4 ? clampedSpeed / instantSpeed : 0
        let clampedVx = instantVelocity.x * velScale
        let clampedVy = instantVelocity.y * velScale
        let tau = clampedSpeed >= smoothedSpeed ? Self.speedTauRise : Self.speedTauFall
        let alpha = CGFloat(1 - exp(-dt / tau))
        smoothedSpeed += (clampedSpeed - smoothedSpeed) * alpha
        smoothedVelocity = CGPoint(
            x: smoothedVelocity.x + (clampedVx - smoothedVelocity.x) * alpha,
            y: smoothedVelocity.y + (clampedVy - smoothedVelocity.y) * alpha
        )

        let positiveAccel = max(0, (clampedSpeed - lastInstantSpeed) / CGFloat(dt))
        lastInstantSpeed = clampedSpeed

        // Decay existing boost analytically, then add any new acceleration impulse.
        accelerationBoost *= CGFloat(exp(-dt / Self.boostTauFall))
        if positiveAccel > Self.accelerationThreshold {
            let impulse = min(1, (positiveAccel - Self.accelerationThreshold) / Self.accelerationScale)
            accelerationBoost = min(1, max(accelerationBoost, accelerationBoost * 0.5 + impulse))
        }
    }

    private mutating func decayPhysics(dt: TimeInterval) {
        guard dt > 0 else { return }
        let speedDecay = CGFloat(exp(-dt / Self.speedTauFall))
        smoothedSpeed *= speedDecay
        if smoothedSpeed < 0.5 { smoothedSpeed = 0 }
        smoothedVelocity = CGPoint(x: smoothedVelocity.x * speedDecay, y: smoothedVelocity.y * speedDecay)
        if hypot(smoothedVelocity.x, smoothedVelocity.y) < 0.5 { smoothedVelocity = .zero }
        accelerationBoost *= CGFloat(exp(-dt / Self.boostTauFall))
        if accelerationBoost < 0.002 { accelerationBoost = 0 }
        lastInstantSpeed *= CGFloat(exp(-dt / Self.speedTauRise))
        if lastInstantSpeed < 0.5 { lastInstantSpeed = 0 }
    }

    private static func computeTargetLength(speed: CGFloat, boost: CGFloat) -> CGFloat {
        // Convex-to-linear velocity curve keeps slow precision aiming compact (~10-25 pt),
        // everyday glides silky (~50-95 pt), fast sweeps long (~220-290 pt), and whips surging to 360 pt.
        let normalized = max(0, min(1, (speed - 60) / 2940))
        let curved = CGFloat(pow(Double(normalized), 1.28))
        let base = minLength + (baseMaxLength - minLength) * curved
        return min(maxLength, base + boost * boostExtraLength)
    }

    private func currentLifetime() -> TimeInterval {
        let normalized = Double(max(0, min(1, (smoothedSpeed - 60) / 2940)))
        let boosted = min(1, normalized + Double(accelerationBoost) * 0.28)
        return Self.minLifetime + (Self.maxLifetime - Self.minLifetime) * boosted
    }

    private func currentIntensity() -> CGFloat {
        let normalized = max(0, min(1, (smoothedSpeed - 40) / 2000))
        let boosted = min(1, normalized * 0.8 + accelerationBoost * 0.35)
        return Self.minIntensity + (Self.maxIntensity - Self.minIntensity) * boosted
    }

    /// Smooth deposit-time weave intensity (`0` during calm/everyday motion, ramping softly to `1` on fast sweeps).
    private func currentWeaveStrength() -> CGFloat {
        let raw = max(0, min(1, (smoothedSpeed - 800) / 1450 + accelerationBoost * 0.45))
        return raw * raw * (3 - 2 * raw)
    }

    private mutating func prune(now: TimeInterval) {
        nodes.removeAll { $0.remainingFraction(at: now) <= 0 }
        guard nodes.count >= 2 else {
            if nodes.count == 1, nodes[0].remainingFraction(at: now) <= 0 {
                nodes.removeAll()
            }
            return
        }

        // Keep arc length within current velocity-driven envelope without hard-chopping
        // still-living nodes below a smooth floor; when moving steadily slow, keep the ribbon compact.
        let limit = max(Self.minLength, targetLength)
        var accumulated: CGFloat = 0
        var keepFromIndex = nodes.count - 1
        for index in stride(from: nodes.count - 1, through: 1, by: -1) {
            let a = nodes[index].position
            let b = nodes[index - 1].position
            accumulated += hypot(a.x - b.x, a.y - b.y)
            keepFromIndex = index - 1
            if accumulated >= limit {
                break
            }
        }
        if keepFromIndex > 0 {
            nodes.removeFirst(keepFromIndex)
        }
        // Hard safety cap so pathological tiny steps can never grow unbounded.
        let maxNodes = 240
        if nodes.count > maxNodes {
            nodes.removeFirst(nodes.count - maxNodes)
        }
    }

    /// Centripetal Catmull-Rom (alpha = 0.5) guarantees zero cusps or self-intersections
    /// even when mouse event intervals are irregular.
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

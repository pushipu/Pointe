import Foundation
import CoreGraphics

public enum NeonGestureKind: String, CaseIterable, Equatable, Sendable {
    case portal
    case infinity
    case lightning
    case star
}

public enum NeonRotationDirection: Int, Equatable, Sendable {
    case clockwise = -1
    case neutral = 0
    case counterClockwise = 1
}

public struct NeonGestureEvent: Equatable, Sendable {
    public let kind: NeonGestureKind
    public let center: CGPoint
    public let radius: CGFloat
    public let direction: NeonRotationDirection
    public let timestamp: TimeInterval
    /// Exit velocity of the stroke in points/second (AppKit `+Y` up).
    public let velocity: CGPoint
    /// Representative stroke speed in points/second.
    public let speed: CGFloat
    /// Primary orientation angle of the drawn gesture in radians.
    public let angle: CGFloat
    /// Normalized kinetic energy in `[0, 1]` derived from stroke speed.
    public let energy: CGFloat
    /// Signed rotational velocity in radians/second (for vortices, loops, and stars).
    public let angularVelocity: CGFloat
    /// Gentle shape aspect multiplier around `1.0`.
    public let aspect: CGFloat
    /// Deterministic per-trigger procedural seed so consecutive bursts never look identical.
    public let seed: UInt64
    /// Optional normalized anchor vertices relative to `center / radius` (used by lightning Z-bolts).
    public let anchorPoints: [CGPoint]

    public init(kind: NeonGestureKind, center: CGPoint, radius: CGFloat,
                direction: NeonRotationDirection, timestamp: TimeInterval,
                velocity: CGPoint = .zero, speed: CGFloat = 900, angle: CGFloat = 0,
                energy: CGFloat = 0.5, angularVelocity: CGFloat = 0, aspect: CGFloat = 1.0,
                seed: UInt64 = 0, anchorPoints: [CGPoint] = []) {
        self.kind = kind
        self.center = center
        self.radius = radius
        self.direction = direction
        self.timestamp = timestamp
        self.velocity = velocity
        self.speed = speed
        self.angle = angle
        self.energy = energy
        self.angularVelocity = angularVelocity
        self.aspect = aspect
        self.seed = seed
        self.anchorPoints = anchorPoints
    }
}

/// Pure streaming recognizer for hidden neon cursor gestures.
/// Strict guards prevent accidental firing during drags, scrolling, normal UI navigation, or Shake-to-Locate.
public struct NeonGestureRecognizer: Equatable {
    private struct Sample: Equatable {
        let position: CGPoint
        let timestamp: TimeInterval
    }

    private static let windowDuration: TimeInterval = 2.2
    private static let maxPauseGap: TimeInterval = 0.35
    private static let maxJumpDistance: CGFloat = 600
    private static let cooldownDuration: TimeInterval = 1.8
    private static let minSampleSpacing: CGFloat = 3.0

    private static let starTemplates: [[CGPoint]] = makeStarTemplates()

    private var samples: [Sample] = []
    private var displayFrame: CGRect?
    private var lastInputTime: TimeInterval?
    private var lastTriggerTime: TimeInterval = -.infinity
    private var eventSequence: UInt64 = 0

    public init() {}

    public mutating func reset() {
        samples.removeAll()
        displayFrame = nil
        lastInputTime = nil
        lastTriggerTime = -.infinity
    }

    /// Clears the in-flight motion stroke (e.g. on mouse click/scroll) without resetting cooldown.
    public mutating func clearMotionBuffer() {
        samples.removeAll()
        lastInputTime = nil
    }

    public mutating func record(position: CGPoint, visibleFrame: CGRect, now: TimeInterval,
                                buttonsPressed: Bool = false, enabled: Bool = true) -> NeonGestureEvent? {
        guard enabled, !buttonsPressed,
              position.x.isFinite, position.y.isFinite, now.isFinite,
              [visibleFrame.minX, visibleFrame.minY, visibleFrame.width, visibleFrame.height].allSatisfy(\.isFinite),
              visibleFrame.width > 0, visibleFrame.height > 0 else {
            samples.removeAll()
            lastInputTime = nil
            return nil
        }

        if let existingFrame = displayFrame, existingFrame != visibleFrame {
            samples.removeAll()
            lastInputTime = nil
        }
        displayFrame = visibleFrame

        if now - lastTriggerTime < Self.cooldownDuration {
            samples.removeAll()
            lastInputTime = now
            return nil
        }

        if let prevTime = lastInputTime {
            let dt = now - prevTime
            if dt < 0 || dt > Self.maxPauseGap {
                samples.removeAll()
            }
        }
        lastInputTime = now

        if let last = samples.last {
            let dist = hypot(position.x - last.position.x, position.y - last.position.y)
            if dist > Self.maxJumpDistance {
                samples.removeAll()
            } else if dist < Self.minSampleSpacing {
                return nil
            }
        }

        samples.append(Sample(position: position, timestamp: now))
        let cutoff = now - Self.windowDuration
        if let firstValid = samples.firstIndex(where: { $0.timestamp >= cutoff }), firstValid > 0 {
            samples.removeFirst(firstValid)
        }
        if samples.count > 1024 {
            samples.removeFirst(samples.count - 1024)
        }

        guard samples.count >= 8 else { return nil }

        // Priority order: portal -> infinity -> lightning -> star.
        let candidateSeed = NeonKineticPhysics.mixSeed(
            eventSequence &+ 1,
            UInt64(bitPattern: Int64(position.x.rounded())) ^ (UInt64(bitPattern: Int64(position.y.rounded())) &<< 17)
                ^ UInt64((now * 1000).rounded().magnitude)
        ) | 1
        if let event = detectPortal(now: now, seed: candidateSeed)
            ?? detectInfinity(now: now, seed: candidateSeed)
            ?? detectLightning(now: now, seed: candidateSeed)
            ?? detectStar(now: now, seed: candidateSeed) {
            eventSequence &+= 1
            lastTriggerTime = now
            samples.removeAll()
            return event
        }
        return nil
    }

    // MARK: - 1. Portal (3 fast circles)

    private func detectPortal(now: TimeInterval, seed: UInt64) -> NeonGestureEvent? {
        let minTimestamp = now - 1.8
        let recent = samples.filter { $0.timestamp >= minTimestamp }
        let chord = decimate(recent, minStep: 7)
        guard chord.count >= 18 else { return nil }

        var signedTurn: CGFloat = 0
        var positiveTurn: CGFloat = 0
        var negativeTurn: CGFloat = 0
        var startIdx: Int?

        // Walk backwards so we isolate just the spinning portion even if preceded by straight travel.
        for idx in stride(from: chord.count - 2, through: 1, by: -1) {
            let v1 = CGPoint(x: chord[idx].position.x - chord[idx - 1].position.x,
                             y: chord[idx].position.y - chord[idx - 1].position.y)
            let v2 = CGPoint(x: chord[idx + 1].position.x - chord[idx].position.x,
                             y: chord[idx + 1].position.y - chord[idx].position.y)
            let turn = Self.signedAngle(from: v1, to: v2)
            signedTurn += turn
            if turn > 0 { positiveTurn += turn } else { negativeTurn += -turn }

            if abs(signedTurn) >= 2.85 * 2 * .pi {
                startIdx = idx - 1
                break
            }
        }

        guard let start = startIdx else { return nil }
        let totalAbs = positiveTurn + negativeTurn
        guard totalAbs > 0, max(positiveTurn, negativeTurn) / totalAbs >= 0.85 else { return nil }

        let slice = Array(chord[start...])
        let duration = slice.last!.timestamp - slice.first!.timestamp
        guard duration > 0.15, duration <= 1.8 else { return nil }

        let box = boundingBox(slice.map(\.position))
        guard box.width >= 36, box.height >= 36, box.width <= 340, box.height <= 340 else { return nil }
        let aspect = max(box.width, box.height) / max(1, min(box.width, box.height))
        guard aspect <= 2.1 else { return nil }

        let center = centroid(slice.map(\.position))
        let radii = slice.map { hypot($0.position.x - center.x, $0.position.y - center.y) }
        let meanRadius = radii.reduce(0, +) / CGFloat(radii.count)
        guard meanRadius >= 18, meanRadius <= 170 else { return nil }

        // Ensure the spin stays around a compact center rather than drifting across the screen.
        let mid = slice.count / 2
        let firstCenter = centroid(slice[..<mid].map(\.position))
        let secondCenter = centroid(slice[mid...].map(\.position))
        let drift = hypot(secondCenter.x - firstCenter.x, secondCenter.y - firstCenter.y)
        guard drift <= meanRadius * 0.9 else { return nil }

        // Verify actual winding around the centroid (guards against non-enclosing oscillation).
        var polarAngle: CGFloat = 0
        for pair in zip(slice, slice.dropFirst()) {
            let a = CGPoint(x: pair.0.position.x - center.x, y: pair.0.position.y - center.y)
            let b = CGPoint(x: pair.1.position.x - center.x, y: pair.1.position.y - center.y)
            if hypot(a.x, a.y) > 4, hypot(b.x, b.y) > 4 {
                polarAngle += Self.signedAngle(from: a, to: b)
            }
        }
        guard abs(polarAngle) >= 2.6 * 2 * .pi else { return nil }

        let direction: NeonRotationDirection = polarAngle >= 0 ? .counterClockwise : .clockwise
        let totalLength = pathLength(slice.map(\.position))
        let kin = strokeKinematics(from: slice, fallbackDuration: duration, totalLength: totalLength)
        let angularVelocity = max(-28, min(28, polarAngle / CGFloat(duration)))
        let lastVec = CGPoint(x: slice.last!.position.x - center.x, y: slice.last!.position.y - center.y)
        let exitAngle = hypot(lastVec.x, lastVec.y) > 1 ? atan2(lastVec.y, lastVec.x) : 0
        let rawAspect = box.width / max(1, box.height)
        let clampedAspect = max(0.78, min(1.28, rawAspect))
        return NeonGestureEvent(kind: .portal, center: center, radius: meanRadius,
                                direction: direction, timestamp: now,
                                velocity: kin.velocity, speed: kin.speed, angle: exitAngle,
                                energy: kin.energy, angularVelocity: angularVelocity,
                                aspect: clampedAspect, seed: seed)
    }

    // MARK: - 2. Infinity (Figure-8)

    private func detectInfinity(now: TimeInterval, seed: UInt64) -> NeonGestureEvent? {
        let minTimestamp = now - 1.5
        let recent = samples.filter { $0.timestamp >= minTimestamp }
        let chord = decimate(recent, minStep: 7)
        guard chord.count >= 16 else { return nil }

        // Compute per-vertex signed turning angles.
        var turns: [CGFloat] = [0]
        turns.reserveCapacity(chord.count)
        for idx in 1..<(chord.count - 1) {
            let v1 = CGPoint(x: chord[idx].position.x - chord[idx - 1].position.x,
                             y: chord[idx].position.y - chord[idx - 1].position.y)
            let v2 = CGPoint(x: chord[idx + 1].position.x - chord[idx].position.x,
                             y: chord[idx + 1].position.y - chord[idx].position.y)
            turns.append(Self.signedAngle(from: v1, to: v2))
        }
        turns.append(0)

        // Walk backwards to find a second lobe (consistent sign, >= 235 deg) immediately preceded
        // by a first lobe of opposite sign (>= 235 deg).
        let minLobeTurn: CGFloat = 235 * .pi / 180
        let maxLobeTurn: CGFloat = 450 * .pi / 180

        var lobe2Turn: CGFloat = 0
        var lobe2Pos: CGFloat = 0
        var lobe2Neg: CGFloat = 0
        var inflectionIdx: Int?

        for idx in stride(from: chord.count - 2, through: 5, by: -1) {
            let t = turns[idx]
            lobe2Turn += t
            if t > 0 { lobe2Pos += t } else { lobe2Neg += -t }
            if abs(lobe2Turn) >= minLobeTurn {
                // Look for sign reversal in the next couple steps as we walk backward.
                let lobe2Sign: CGFloat = lobe2Turn > 0 ? 1 : -1
                if idx >= 2 && (turns[idx - 1] * lobe2Sign <= 0) {
                    inflectionIdx = idx - 1
                    break
                }
            }
            if abs(lobe2Turn) > maxLobeTurn { return nil }
        }

        guard let split = inflectionIdx, split >= 4 else { return nil }
        let lobe2Total = lobe2Pos + lobe2Neg
        guard lobe2Total > 0, max(lobe2Pos, lobe2Neg) / lobe2Total >= 0.80 else { return nil }
        let lobe2Sign: CGFloat = lobe2Turn > 0 ? 1 : -1

        var lobe1Turn: CGFloat = 0
        var lobe1Pos: CGFloat = 0
        var lobe1Neg: CGFloat = 0
        var startIdx: Int?
        for idx in stride(from: split, through: 1, by: -1) {
            let t = turns[idx]
            if t * lobe2Sign > 0.35 && abs(lobe1Turn) >= minLobeTurn {
                startIdx = idx + 1
                break
            }
            lobe1Turn += t
            if t > 0 { lobe1Pos += t } else { lobe1Neg += -t }
            if abs(lobe1Turn) >= minLobeTurn && lobe1Turn * lobe2Sign < 0 {
                startIdx = idx - 1
                // Keep accumulating a few remaining steps of the same lobe if they continue smoothly.
                if idx == 1 || turns[idx - 1] * lobe2Sign >= 0 {
                    break
                }
            }
            if abs(lobe1Turn) > maxLobeTurn { return nil }
        }

        guard let start = startIdx, start < split - 2 else { return nil }
        guard lobe1Turn * lobe2Turn < 0, abs(lobe1Turn) >= minLobeTurn, abs(lobe2Turn) >= minLobeTurn else {
            return nil
        }
        let lobe1Total = lobe1Pos + lobe1Neg
        guard lobe1Total > 0, max(lobe1Pos, lobe1Neg) / lobe1Total >= 0.80 else { return nil }

        let lobe1Points = chord[start...split].map(\.position)
        let lobe2Points = chord[split...].map(\.position)
        let allPoints = chord[start...].map(\.position)
        let duration = chord.last!.timestamp - chord[start].timestamp
        guard duration > 0.2, duration <= 1.5 else { return nil }

        let box = boundingBox(allPoints)
        let maxDim = max(box.width, box.height)
        let minDim = min(box.width, box.height)
        guard maxDim >= 45, maxDim <= 260, minDim >= 24 else { return nil }

        let c1 = centroid(lobe1Points)
        let c2 = centroid(lobe2Points)
        let r1 = lobe1Points.map { hypot($0.x - c1.x, $0.y - c1.y) }.reduce(0, +) / CGFloat(lobe1Points.count)
        let r2 = lobe2Points.map { hypot($0.x - c2.x, $0.y - c2.y) }.reduce(0, +) / CGFloat(lobe2Points.count)
        let meanR = (r1 + r2) / 2
        guard meanR >= 14, min(r1, r2) / max(1, max(r1, r2)) >= 0.4 else { return nil }

        // Two lobes must be spatially distinct (not spinning on top of the same center).
        let lobeSeparation = hypot(c2.x - c1.x, c2.y - c1.y)
        guard lobeSeparation >= meanR * 0.9 else { return nil }

        // Start and end must return reasonably close to the crossing area.
        let center = CGPoint(x: (c1.x + c2.x) / 2, y: (c1.y + c2.y) / 2)
        let crossing = chord[split].position
        let crossingOffset = hypot(crossing.x - center.x, crossing.y - center.y)
        guard crossingOffset <= maxDim * 0.35 else { return nil }
        let closure = hypot(allPoints.last!.x - allPoints.first!.x, allPoints.last!.y - allPoints.first!.y)
        guard closure <= maxDim * 0.45 else { return nil }

        let slice = Array(chord[start...])
        let totalLength = pathLength(allPoints)
        let kin = strokeKinematics(from: slice, fallbackDuration: duration, totalLength: totalLength)
        var axisAngle = atan2(c2.y - c1.y, c2.x - c1.x)
        if axisAngle > .pi / 2 { axisAngle -= .pi }
        if axisAngle < -.pi / 2 { axisAngle += .pi }
        let flowDirection: NeonRotationDirection = lobe2Turn >= 0 ? .counterClockwise : .clockwise
        let angVel = (lobe2Turn >= 0 ? CGFloat(1) : -1)
            * max(3, min(18, (abs(lobe1Turn) + abs(lobe2Turn)) / CGFloat(duration)))
        let shapeAspect = max(0.80, min(1.25, (maxDim / max(1, minDim)) / 1.75))
        return NeonGestureEvent(kind: .infinity, center: center, radius: maxDim * 0.48,
                                direction: flowDirection, timestamp: now,
                                velocity: kin.velocity, speed: kin.speed, angle: axisAngle,
                                energy: kin.energy, angularVelocity: angVel,
                                aspect: shapeAspect, seed: seed)
    }

    // MARK: - 3. Lightning (Sharp 3-segment Z-bolt, immune to macOS Shake-to-Locate)

    private func detectLightning(now: TimeInterval, seed: UInt64) -> NeonGestureEvent? {
        let minTimestamp = now - 0.65
        let recent = samples.filter { $0.timestamp >= minTimestamp }
        guard recent.count >= 8 else { return nil }

        let simplified = simplifyRDP(recent, epsilon: 10)
        guard simplified.count >= 4 else { return nil }

        let tail = Array(simplified.suffix(4))
        let v0 = tail[0], v1 = tail[1], v2 = tail[2], v3 = tail[3]
        let duration = v3.timestamp - v0.timestamp
        guard duration > 0.06, duration <= 0.65 else { return nil }

        let s1 = CGPoint(x: v1.position.x - v0.position.x, y: v1.position.y - v0.position.y)
        let s2 = CGPoint(x: v2.position.x - v1.position.x, y: v2.position.y - v1.position.y)
        let s3 = CGPoint(x: v3.position.x - v2.position.x, y: v3.position.y - v2.position.y)

        let l1 = hypot(s1.x, s1.y)
        let l2 = hypot(s2.x, s2.y)
        let l3 = hypot(s3.x, s3.y)
        let minLen = min(l1, min(l2, l3))
        let maxLen = max(l1, max(l2, l3))
        guard minLen >= 35, maxLen <= 220, minLen / max(1, maxLen) >= 0.35 else { return nil }

        // Require brisk intentional speed.
        let totalLength = l1 + l2 + l3
        guard totalLength / CGFloat(duration) >= 350 else { return nil }

        let turn1 = Self.signedAngle(from: s1, to: s2)
        let turn2 = Self.signedAngle(from: s2, to: s3)
        // Must alternate turn direction (Z shape, not C shape).
        guard turn1 * turn2 < 0 else { return nil }

        let minTurn: CGFloat = 105 * .pi / 180
        let maxTurn: CGFloat = 155 * .pi / 180
        guard abs(turn1) >= minTurn, abs(turn1) <= maxTurn,
              abs(turn2) >= minTurn, abs(turn2) <= maxTurn else { return nil }

        // First and third bars of a Z-bolt point in roughly the same direction.
        let parallelDiff = abs(Self.signedAngle(from: s1, to: s3))
        guard parallelDiff <= 35 * .pi / 180 else { return nil }

        // Require strong perpendicular progression across the stroke to reject Shake-to-Locate.
        let perp = CGPoint(x: -s1.y / l1, y: s1.x / l1)
        let net = CGPoint(x: v3.position.x - v0.position.x, y: v3.position.y - v0.position.y)
        let perpProgress = abs(net.x * perp.x + net.y * perp.y)
        guard perpProgress >= 40, perpProgress >= l2 * 0.35 else { return nil }

        let pts = [v0.position, v1.position, v2.position, v3.position]
        let box = boundingBox(pts)
        let center = CGPoint(x: box.midX, y: box.midY)
        let radius = max(box.width, box.height) * 0.52
        let rawSlice = recent.filter { $0.timestamp >= v0.timestamp }
        let kin = strokeKinematics(from: rawSlice.count >= 2 ? rawSlice : tail,
                                   fallbackDuration: duration, totalLength: totalLength)
        let boltAngle = atan2(s1.y, s1.x)
        let polarity: NeonRotationDirection = turn1 >= 0 ? .counterClockwise : .clockwise
        let invR = 1 / max(1, radius)
        let normalizedAnchors = pts.map { pt in
            CGPoint(
                x: max(-1.05, min(1.05, (pt.x - center.x) * invR)),
                y: max(-1.05, min(1.05, (pt.y - center.y) * invR))
            )
        }
        return NeonGestureEvent(kind: .lightning, center: center, radius: radius,
                                direction: polarity, timestamp: now,
                                velocity: kin.velocity, speed: kin.speed, angle: boltAngle,
                                energy: kin.energy, angularVelocity: 0,
                                aspect: 1.0, seed: seed, anchorPoints: normalizedAnchors)
    }

    // MARK: - 4. Star (One-stroke 5-point star via Protractor + corner/intersection validation)

    private func detectStar(now: TimeInterval, seed: UInt64) -> NeonGestureEvent? {
        let minTimestamp = now - 1.8
        let recent = samples.filter { $0.timestamp >= minTimestamp }
        guard recent.count >= 20 else { return nil }

        // Evaluate only suffix starts that actually close near the latest point (fast O(1) pre-filter).
        let endPoint = recent.last!.position
        let endTime = recent.last!.timestamp
        var candidateStarts: [Int] = []
        let step = max(1, recent.count / 64)
        for idx in stride(from: 0, to: recent.count - 16, by: step) {
            let dt = endTime - recent[idx].timestamp
            guard dt >= 0.25, dt <= 1.8 else { continue }
            if hypot(endPoint.x - recent[idx].position.x, endPoint.y - recent[idx].position.y) <= 115 {
                candidateStarts.append(idx)
            }
        }
        if !candidateStarts.contains(0),
           endTime - recent[0].timestamp >= 0.25,
           hypot(endPoint.x - recent[0].position.x, endPoint.y - recent[0].position.y) <= 115 {
            candidateStarts.insert(0, at: 0)
        }

        for startIdx in candidateStarts {
            let slice = Array(recent[startIdx...])
            let duration = slice.last!.timestamp - slice.first!.timestamp
            guard duration >= 0.25, duration <= 1.8 else { continue }

            let rawPoints = slice.map(\.position)
            let box = boundingBox(rawPoints)
            let maxDim = max(box.width, box.height)
            let minDim = min(box.width, box.height)
            guard maxDim >= 55, maxDim <= 260, minDim >= 40, maxDim / max(1, minDim) <= 1.85 else { continue }

            // Start and end must come reasonably close together (closed one-stroke star).
            let diag = hypot(box.width, box.height)
            let closure = hypot(endPoint.x - rawPoints[0].x, endPoint.y - rawPoints[0].y)
            guard closure <= diag * 0.32 else { continue }

            // Path length of a 5-point star is roughly 2.4-4.2x bounding diagonal.
            let length = pathLength(rawPoints)
            guard length >= diag * 2.1, length <= diag * 4.8 else { continue }

            let simplified = simplifyRDP(slice, epsilon: max(8, maxDim * 0.08))
            guard simplified.count >= 6, simplified.count <= 8 else { continue }

            // Verify 4+ sharp corners of consistent turn direction (star tips are ~144 deg turns).
            var sharpPos = 0
            var sharpNeg = 0
            for idx in 1..<(simplified.count - 1) {
                let v1 = CGPoint(x: simplified[idx].position.x - simplified[idx - 1].position.x,
                                 y: simplified[idx].position.y - simplified[idx - 1].position.y)
                let v2 = CGPoint(x: simplified[idx + 1].position.x - simplified[idx].position.x,
                                 y: simplified[idx + 1].position.y - simplified[idx].position.y)
                let turn = Self.signedAngle(from: v1, to: v2)
                if abs(turn) >= 110 * .pi / 180 && abs(turn) <= 165 * .pi / 180 {
                    if turn > 0 { sharpPos += 1 } else { sharpNeg += 1 }
                }
            }
            guard max(sharpPos, sharpNeg) >= 4 else { continue }

            // A 5-point star must have non-adjacent segment self-intersections.
            guard hasSelfIntersection(simplified.map(\.position)) else { continue }

            let vector = Self.normalizeVector(Self.resample(rawPoints, count: 32))
            var bestScore: CGFloat = 0
            for template in Self.starTemplates {
                bestScore = max(bestScore, Self.optimalCosineScore(vector, template))
            }
            if bestScore >= 0.84 {
                let center = CGPoint(x: box.midX, y: box.midY)
                let dir: NeonRotationDirection = sharpPos >= sharpNeg ? .counterClockwise : .clockwise
                let kin = strokeKinematics(from: slice, fallbackDuration: duration, totalLength: length)
                let topTip = simplified.max { $0.position.y < $1.position.y }?.position
                    ?? CGPoint(x: center.x, y: center.y + 1)
                var starAngle = atan2(topTip.y - center.y, topTip.x - center.x) - .pi / 2
                let sector = 2 * CGFloat.pi / 5
                starAngle = starAngle.truncatingRemainder(dividingBy: sector)
                if starAngle > sector / 2 { starAngle -= sector }
                if starAngle < -sector / 2 { starAngle += sector }
                let angVel = (dir == .counterClockwise ? CGFloat(1) : -1)
                    * max(4, min(20, (4 * .pi) / CGFloat(duration)))
                return NeonGestureEvent(kind: .star, center: center, radius: maxDim * 0.5,
                                        direction: dir, timestamp: now,
                                        velocity: kin.velocity, speed: kin.speed, angle: starAngle,
                                        energy: kin.energy, angularVelocity: angVel,
                                        aspect: 1.0, seed: seed)
            }
        }
        return nil
    }

    // MARK: - Kinematics & geometry helpers

    private func strokeKinematics(from slice: [Sample], fallbackDuration: TimeInterval,
                                  totalLength: CGFloat) -> (velocity: CGPoint, speed: CGFloat, energy: CGFloat) {
        let meanSpeed = totalLength / max(0.05, CGFloat(fallbackDuration))
        guard slice.count >= 2, let last = slice.last else {
            let clamped = max(0, min(4000, meanSpeed))
            return (.zero, clamped, max(0, min(1, (clamped - 500) / 2200)))
        }
        let tailCutoff = last.timestamp - 0.095
        var vxSum: CGFloat = 0
        var vySum: CGFloat = 0
        var weightSum: CGFloat = 0
        for idx in 1..<slice.count where slice[idx].timestamp >= tailCutoff {
            let a = slice[idx - 1]
            let b = slice[idx]
            let dt = b.timestamp - a.timestamp
            guard dt >= 0.002 else { continue }
            let recency = CGFloat(max(0.15, (b.timestamp - tailCutoff) / 0.095))
            vxSum += ((b.position.x - a.position.x) / CGFloat(dt)) * recency
            vySum += ((b.position.y - a.position.y) / CGFloat(dt)) * recency
            weightSum += recency
        }
        var velocity = weightSum > 0
            ? CGPoint(x: vxSum / weightSum, y: vySum / weightSum)
            : .zero
        let vMag = hypot(velocity.x, velocity.y)
        let maxExitSpeed: CGFloat = 2800
        if vMag > maxExitSpeed {
            let s = maxExitSpeed / vMag
            velocity = CGPoint(x: velocity.x * s, y: velocity.y * s)
        }
        let speed = max(meanSpeed, min(vMag, maxExitSpeed) * 0.78)
        let energy = max(0, min(1, (speed - 500) / 2200))
        return (velocity, speed, energy)
    }

    private func decimate(_ input: [Sample], minStep: CGFloat) -> [Sample] {
        guard let first = input.first else { return [] }
        var out: [Sample] = [first]
        for sample in input.dropFirst() {
            let prev = out.last!.position
            if hypot(sample.position.x - prev.x, sample.position.y - prev.y) >= minStep {
                out.append(sample)
            }
        }
        if let last = input.last, out.last != last {
            out.append(last)
        }
        return out
    }

    private func simplifyRDP(_ input: [Sample], epsilon: CGFloat) -> [Sample] {
        guard input.count > 2 else { return input }
        let first = input.first!.position
        let last = input.last!.position
        var maxDist: CGFloat = 0
        var maxIdx = 0
        for idx in 1..<(input.count - 1) {
            let d = pointToSegmentDistance(input[idx].position, first, last)
            if d > maxDist {
                maxDist = d
                maxIdx = idx
            }
        }
        if maxDist > epsilon {
            let left = simplifyRDP(Array(input[...maxIdx]), epsilon: epsilon)
            let right = simplifyRDP(Array(input[maxIdx...]), epsilon: epsilon)
            return Array(left.dropLast()) + right
        }
        return [input.first!, input.last!]
    }

    private func pointToSegmentDistance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let lenSq = dx * dx + dy * dy
        guard lenSq > 1e-6 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / lenSq))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    private func boundingBox(_ points: [CGPoint]) -> CGRect {
        guard let first = points.first else { return .zero }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for p in points.dropFirst() {
            if p.x < minX { minX = p.x }
            if p.x > maxX { maxX = p.x }
            if p.y < minY { minY = p.y }
            if p.y > maxY { maxY = p.y }
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private func centroid(_ points: [CGPoint]) -> CGPoint {
        guard !points.isEmpty else { return .zero }
        var sx: CGFloat = 0, sy: CGFloat = 0
        for p in points { sx += p.x; sy += p.y }
        return CGPoint(x: sx / CGFloat(points.count), y: sy / CGFloat(points.count))
    }

    private func pathLength(_ points: [CGPoint]) -> CGFloat {
        guard points.count >= 2 else { return 0 }
        var sum: CGFloat = 0
        for pair in zip(points, points.dropFirst()) {
            sum += hypot(pair.1.x - pair.0.x, pair.1.y - pair.0.y)
        }
        return sum
    }

    private func hasSelfIntersection(_ poly: [CGPoint]) -> Bool {
        let segCount = poly.count - 1
        guard segCount >= 4 else { return false }
        for i in 0..<(segCount - 2) {
            for j in (i + 2)..<segCount {
                if i == 0 && j == segCount - 1 { continue }
                if segmentsIntersect(poly[i], poly[i + 1], poly[j], poly[j + 1]) {
                    return true
                }
            }
        }
        return false
    }

    private func segmentsIntersect(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint) -> Bool {
        func cross(_ o: CGPoint, _ p: CGPoint, _ q: CGPoint) -> CGFloat {
            (p.x - o.x) * (q.y - o.y) - (p.y - o.y) * (q.x - o.x)
        }
        let d1 = cross(a, b, c)
        let d2 = cross(a, b, d)
        let d3 = cross(c, d, a)
        let d4 = cross(c, d, b)
        return ((d1 > 0 && d2 < 0) || (d1 < 0 && d2 > 0))
            && ((d3 > 0 && d4 < 0) || (d3 < 0 && d4 > 0))
    }

    private static func signedAngle(from a: CGPoint, to b: CGPoint) -> CGFloat {
        atan2(a.x * b.y - a.y * b.x, a.x * b.x + a.y * b.y)
    }

    private static func resample(_ points: [CGPoint], count: Int) -> [CGPoint] {
        guard points.count >= 2, count >= 2 else { return points }
        var total: CGFloat = 0
        for pair in zip(points, points.dropFirst()) {
            total += hypot(pair.1.x - pair.0.x, pair.1.y - pair.0.y)
        }
        guard total > 1e-6 else { return Array(repeating: points[0], count: count) }
        let interval = total / CGFloat(count - 1)
        var resampled: [CGPoint] = [points[0]]
        var accumulated: CGFloat = 0
        var src = points
        var idx = 1
        while idx < src.count && resampled.count < count {
            let p0 = src[idx - 1], p1 = src[idx]
            let d = hypot(p1.x - p0.x, p1.y - p0.y)
            if accumulated + d >= interval, d > 1e-6 {
                let t = (interval - accumulated) / d
                let q = CGPoint(x: p0.x + t * (p1.x - p0.x), y: p0.y + t * (p1.y - p0.y))
                resampled.append(q)
                src.insert(q, at: idx)
                accumulated = 0
                idx += 1
            } else {
                accumulated += d
                idx += 1
            }
        }
        while resampled.count < count {
            resampled.append(points.last!)
        }
        return resampled
    }

    private static func normalizeVector(_ points: [CGPoint]) -> [CGPoint] {
        guard !points.isEmpty else { return [] }
        var cx: CGFloat = 0, cy: CGFloat = 0
        for p in points { cx += p.x; cy += p.y }
        cx /= CGFloat(points.count)
        cy /= CGFloat(points.count)
        let centered = points.map { CGPoint(x: $0.x - cx, y: $0.y - cy) }
        var sumSq: CGFloat = 0
        for p in centered { sumSq += p.x * p.x + p.y * p.y }
        let norm = sqrt(sumSq)
        guard norm > 1e-6 else { return centered }
        return centered.map { CGPoint(x: $0.x / norm, y: $0.y / norm) }
    }

    /// Protractor optimal rotation-invariant cosine similarity in [0, 1].
    private static func optimalCosineScore(_ v1: [CGPoint], _ v2: [CGPoint]) -> CGFloat {
        guard v1.count == v2.count, !v1.isEmpty else { return 0 }
        var a: CGFloat = 0
        var b: CGFloat = 0
        for i in v1.indices {
            a += v1[i].x * v2[i].x + v1[i].y * v2[i].y
            b += v1[i].x * v2[i].y - v1[i].y * v2[i].x
        }
        let cosine = min(1, max(-1, hypot(a, b)))
        return max(0, cosine)
    }

    private static func makeStarTemplates() -> [[CGPoint]] {
        let pentagon: [CGPoint] = (0..<5).map { idx in
            let angle = CGFloat.pi / 2 - CGFloat(idx) * (2 * .pi / 5)
            return CGPoint(x: cos(angle), y: sin(angle))
        }
        let cwOrder = [0, 2, 4, 1, 3, 0]
        let ccwOrder = [0, 3, 1, 4, 2, 0]
        return [cwOrder, ccwOrder].map { order in
            normalizeVector(resample(order.map { pentagon[$0] }, count: 32))
        }
    }
}

import Foundation
import CoreGraphics

/// Pure deterministic emitter for optical motion flashes (anamorphic flares on sharp whips,
/// turns, and clicks) and velocity-streaked light sparks that fly off rapid cursor trajectories.
public struct NeonLightFlashEmitter: Equatable {
    public struct Flash: Equatable {
        public let position: CGPoint
        public let angle: CGFloat
        public let intensity: CGFloat
        public let radius: CGFloat
        public let hue: CGFloat
        public let progress: CGFloat
        public let alpha: CGFloat

        public init(position: CGPoint, angle: CGFloat, intensity: CGFloat,
                    radius: CGFloat, hue: CGFloat, progress: CGFloat, alpha: CGFloat) {
            self.position = position
            self.angle = angle
            self.intensity = intensity
            self.radius = radius
            self.hue = hue
            self.progress = progress
            self.alpha = alpha
        }
    }

    public struct Spark: Equatable {
        public let position: CGPoint
        public let previousPosition: CGPoint
        public let alpha: CGFloat
        public let hue: CGFloat
        public let size: CGFloat
        public let rotation: CGFloat

        public init(position: CGPoint, previousPosition: CGPoint,
                    alpha: CGFloat, hue: CGFloat, size: CGFloat,
                    rotation: CGFloat = 0) {
            self.position = position
            self.previousPosition = previousPosition
            self.alpha = alpha
            self.hue = hue
            self.size = size
            self.rotation = rotation
        }
    }

    private struct ActiveFlash: Equatable {
        let position: CGPoint
        let angle: CGFloat
        let intensity: CGFloat
        let radius: CGFloat
        let hue: CGFloat
        let startedAt: TimeInterval
        let duration: TimeInterval
    }

    private struct ActiveSpark: Equatable {
        var position: CGPoint
        var previousPosition: CGPoint
        var velocity: CGPoint
        let swirlSign: CGFloat
        let hue: CGFloat
        let size: CGFloat
        let startedAt: TimeInterval
        let lifetime: TimeInterval
    }

    public static let maxFlashes = 5
    public static let maxSparks = 24

    private static let flashCooldown: TimeInterval = 0.15
    private static let sweepSparkCooldown: TimeInterval = 0.050
    private static let turnAngleThreshold: CGFloat = 0.92 // ~53 degrees
    private static let minTurnSpeed: CGFloat = 1350
    private static let minWhipSpeed: CGFloat = 1550
    private static let minSweepSparkSpeed: CGFloat = 1120
    private static let sparkDragRate: Double = 3.8

    private var flashes: [ActiveFlash] = []
    private var sparks: [ActiveSpark] = []
    private var displayFrame: CGRect?
    private var lastPosition: CGPoint?
    private var lastDirection: CGPoint?
    private var lastPhysicsTime: TimeInterval?
    private var lastFlashAt: TimeInterval = -10
    private var lastSweepSparkAt: TimeInterval = -10
    private var sequence: Int = 0

    public var isEmpty: Bool { flashes.isEmpty && sparks.isEmpty }

    public init() {}

    public mutating func reset() {
        flashes.removeAll()
        sparks.removeAll()
        displayFrame = nil
        lastPosition = nil
        lastDirection = nil
        lastPhysicsTime = nil
        lastFlashAt = -10
        lastSweepSparkAt = -10
    }

    public mutating func recordMotion(position: CGPoint, visibleFrame: CGRect, now: TimeInterval,
                                      speed: CGFloat, accelerationBoost: CGFloat,
                                      reducedMotion: Bool = false) {
        guard !reducedMotion, position.x.isFinite, position.y.isFinite, now.isFinite,
              speed.isFinite, accelerationBoost.isFinite,
              visibleFrame.width > 0, visibleFrame.height > 0 else {
            reset()
            return
        }

        if let existing = displayFrame, existing != visibleFrame {
            reset()
        }
        displayFrame = visibleFrame
        stepSparks(now: now)

        defer { lastPosition = position }

        guard let prev = lastPosition else { return }
        let dx = position.x - prev.x
        let dy = position.y - prev.y
        let dist = hypot(dx, dy)
        guard dist >= 1.5 else { return }

        let dir = CGPoint(x: dx / dist, y: dy / dist)
        let incomingAngle = lastDirection.map { atan2($0.y, $0.x) }
        var turnAngle: CGFloat = 0
        if let prevDir = lastDirection {
            let dot = max(-1, min(1, prevDir.x * dir.x + prevDir.y * dir.y))
            turnAngle = acos(dot)
        }
        lastDirection = dir

        let isSharpTurn = turnAngle >= Self.turnAngleThreshold && speed >= Self.minTurnSpeed
        let isWhipBoost = accelerationBoost >= 0.32 && speed >= Self.minWhipSpeed

        if (isSharpTurn || isWhipBoost) && now - lastFlashAt >= Self.flashCooldown {
            lastFlashAt = now
            let motionAngle = atan2(dir.y, dir.x)
            let energy = min(1.0, max(accelerationBoost, (speed - Self.minTurnSpeed) / 1800) + (isSharpTurn ? 0.2 : 0))
            let radius: CGFloat = 44 + 48 * energy
            let hue = nextHue(bias: isSharpTurn ? 0.62 : 0.22)
            appendFlash(ActiveFlash(
                position: position,
                angle: motionAngle,
                intensity: 0.70 + 0.30 * energy,
                radius: radius,
                hue: hue,
                startedAt: now,
                duration: 0.28 + 0.09 * Double(energy)
            ))
            // On sharp turns, inertia flings sparks tangentially along the incoming momentum vector.
            let sparkBaseAngle = isSharpTurn ? (incomingAngle ?? (motionAngle + .pi)) : (motionAngle + .pi)
            let sparkCount = isSharpTurn ? (energy > 0.72 ? 6 : 5) : (energy > 0.75 ? 5 : 4)
            let sparkSpeed = isSharpTurn ? (230 + 270 * energy) : (210 + 260 * energy)
            emitBurstSparks(at: position, baseAngle: sparkBaseAngle, spread: isSharpTurn ? 1.25 : 1.05,
                            count: sparkCount, speedScale: sparkSpeed, now: now)
        } else if speed >= Self.minSweepSparkSpeed && now - lastSweepSparkAt >= Self.sweepSparkCooldown {
            lastSweepSparkAt = now
            let motionAngle = atan2(dir.y, dir.x)
            let energy = min(1, (speed - Self.minSweepSparkSpeed) / 1800)
            emitBurstSparks(at: position, baseAngle: motionAngle + .pi, spread: 0.65,
                            count: 1, speedScale: 165 + 170 * energy, now: now)
        }
    }

    public mutating func recordClick(position: CGPoint, visibleFrame: CGRect, now: TimeInterval,
                                     reducedMotion: Bool = false) {
        // Keep ordinary clicks clean and distraction-free; comet bursts reserve for fast motion.
        guard !reducedMotion, position.x.isFinite, position.y.isFinite, now.isFinite,
              visibleFrame.width > 0, visibleFrame.height > 0 else {
            reset()
            return
        }
        if let existing = displayFrame, existing != visibleFrame {
            reset()
        }
        displayFrame = visibleFrame
        stepSparks(now: now)
    }

    public mutating func advance(now: TimeInterval, reducedMotion: Bool = false) {
        guard !reducedMotion, now.isFinite else {
            reset()
            return
        }
        stepSparks(now: now)
        prune(now: now)
    }

    public func activeFlashes(relativeTo origin: CGPoint, now: TimeInterval) -> [Flash] {
        guard origin.x.isFinite, origin.y.isFinite, now.isFinite else { return [] }
        return flashes.compactMap { flash in
            let elapsed = now - flash.startedAt
            guard elapsed >= 0, elapsed < flash.duration, flash.duration > 0 else { return nil }
            let progress = CGFloat(elapsed / flash.duration)
            let alpha = Self.flashEnvelope(progress: progress) * flash.intensity
            guard alpha > 0.005 else { return nil }
            let expandedRadius = flash.radius * (0.45 + 0.72 * (1 - pow(1 - progress, 2.6)))
            return Flash(
                position: CGPoint(x: flash.position.x - origin.x, y: flash.position.y - origin.y),
                angle: flash.angle,
                intensity: flash.intensity,
                radius: expandedRadius,
                hue: flash.hue,
                progress: progress,
                alpha: alpha
            )
        }
    }

    public func activeSparks(relativeTo origin: CGPoint, now: TimeInterval) -> [Spark] {
        guard origin.x.isFinite, origin.y.isFinite, now.isFinite else { return [] }
        return sparks.compactMap { spark in
            let elapsed = now - spark.startedAt
            guard elapsed >= 0, elapsed < spark.lifetime, spark.lifetime > 0 else { return nil }
            let progress = CGFloat(elapsed / spark.lifetime)
            let fadeIn = min(1, progress / 0.12)
            let fadeOut = pow(1 - progress, 1.9)
            let alpha = fadeIn * fadeOut
            guard alpha > 0.008 else { return nil }
            let velocityAngle = atan2(spark.velocity.y, spark.velocity.x)
            let rotation = velocityAngle + spark.swirlSign * progress * 0.85
            return Spark(
                position: CGPoint(x: spark.position.x - origin.x, y: spark.position.y - origin.y),
                previousPosition: CGPoint(x: spark.previousPosition.x - origin.x,
                                          y: spark.previousPosition.y - origin.y),
                alpha: alpha,
                hue: spark.hue,
                size: spark.size * (0.55 + 0.45 * (1 - progress)),
                rotation: rotation
            )
        }
    }

    private mutating func stepSparks(now: TimeInterval) {
        defer { lastPhysicsTime = now }
        guard let last = lastPhysicsTime else { return }
        let dt = now - last
        guard dt > 0 else {
            if dt < 0 { reset() }
            return
        }
        let clampedDt = min(dt, 0.05)
        let drag = CGFloat(exp(-Self.sparkDragRate * clampedDt))
        let curlAngle = CGFloat(clampedDt) * 2.1

        for idx in sparks.indices {
            sparks[idx].previousPosition = sparks[idx].position
            let vx = sparks[idx].velocity.x
            let vy = sparks[idx].velocity.y
            let ca = cos(curlAngle * sparks[idx].swirlSign)
            let sa = sin(curlAngle * sparks[idx].swirlSign)
            let nvx = (vx * ca - vy * sa) * drag
            let nvy = (vx * sa + vy * ca) * drag
            sparks[idx].velocity = CGPoint(x: nvx, y: nvy)
            sparks[idx].position = CGPoint(
                x: sparks[idx].position.x + nvx * CGFloat(clampedDt),
                y: sparks[idx].position.y + nvy * CGFloat(clampedDt)
            )
        }
        prune(now: now)
    }

    private mutating func prune(now: TimeInterval) {
        flashes.removeAll { now < $0.startedAt || (now - $0.startedAt) >= $0.duration }
        sparks.removeAll { now < $0.startedAt || (now - $0.startedAt) >= $0.lifetime }
    }

    private mutating func appendFlash(_ flash: ActiveFlash) {
        flashes.append(flash)
        if flashes.count > Self.maxFlashes {
            flashes.removeFirst(flashes.count - Self.maxFlashes)
        }
    }

    private mutating func emitBurstSparks(at origin: CGPoint, baseAngle: CGFloat, spread: CGFloat,
                                          count: Int, speedScale: CGFloat, now: TimeInterval) {
        for idx in 0..<count {
            sequence &+= 1
            let u = count <= 1 ? 0.5 : (CGFloat(idx) + 0.5) / CGFloat(count)
            let jitter = CGFloat(((sequence * 37) % 19) - 9) / 38.0
            let angle = baseAngle + (u - 0.5) * spread + jitter * 0.45
            let speedFactor: CGFloat = 0.62 + 0.65 * CGFloat((sequence * 13) % 11) / 10.0
            let speed = speedScale * speedFactor
            let vel = CGPoint(x: cos(angle) * speed, y: sin(angle) * speed)
            let prev = CGPoint(x: origin.x - vel.x * 0.012, y: origin.y - vel.y * 0.012)
            let lifetime = 0.24 + 0.18 * Double((sequence * 7) % 10) / 10.0
            let size: CGFloat = 1.6 + 1.4 * CGFloat((sequence * 5) % 8) / 7.0
            let hue = CGFloat((sequence * 29) % 100) / 100.0
            let swirl: CGFloat = sequence.isMultiple(of: 2) ? 1 : -1
            sparks.append(ActiveSpark(
                position: origin,
                previousPosition: prev,
                velocity: vel,
                swirlSign: swirl,
                hue: hue,
                size: size,
                startedAt: now,
                lifetime: lifetime
            ))
        }
        if sparks.count > Self.maxSparks {
            sparks.removeFirst(sparks.count - Self.maxSparks)
        }
    }

    private mutating func nextHue(bias: CGFloat) -> CGFloat {
        sequence &+= 1
        let drift = CGFloat((sequence * 17) % 23) / 23.0 * 0.26 - 0.13
        return max(0, min(1, bias + drift))
    }

    private static func flashEnvelope(progress: CGFloat) -> CGFloat {
        let p = max(0, min(1, progress))
        if p < 0.14 {
            let u = p / 0.14
            return 1 - pow(1 - u, 3)
        }
        let u = (p - 0.14) / 0.86
        return pow(1 - u, 2.2)
    }
}

/// Computes counter-weaving, world-anchored silk light filaments painted along a cursor ribbon.
/// Wave crests lock to each node's immutable travel distance and deposit-time amplitude so the
/// drawn wave stays stationary in screen space and fades out naturally with the trail.
public enum NeonRibbonWeave {
    public struct FilamentPoint: Equatable {
        public let point: CGPoint
        public let alpha: CGFloat
        public let width: CGFloat
        public let arcFraction: CGFloat

        public init(point: CGPoint, alpha: CGFloat, width: CGFloat, arcFraction: CGFloat) {
            self.point = point
            self.alpha = alpha
            self.width = width
            self.arcFraction = arcFraction
        }
    }

    private static let leadInDistance: CGFloat = 24.0
    private static let waveFrequency: CGFloat = 0.058

    private static func smoothstep(_ x: CGFloat) -> CGFloat {
        let t = max(0, min(1, x))
        return t * t * (3 - 2 * t)
    }

    public static func braidedFilaments(along nodes: [NeonCursorTrail.RenderPoint],
                                        phase: TimeInterval,
                                        intensity: CGFloat = 1.0) -> [[FilamentPoint]] {
        guard nodes.count >= 3, phase.isFinite else { return [] }

        let hasPerNodeWeave = nodes.contains { $0.weaveStrength != nil }
        let fallbackRamp: CGFloat
        if hasPerNodeWeave {
            let maxWeave = nodes.reduce(CGFloat(0)) { max($0, $1.weaveStrength ?? 0) }
            guard maxWeave > 0.01 else { return [] }
            fallbackRamp = 0
        } else {
            guard intensity >= 0.42 else { return [] }
            fallbackRamp = max(0, min(1, (intensity - 0.42) / 0.58))
        }

        var centers: [CGPoint] = []
        var nodeSpans: [CGFloat] = []
        centers.reserveCapacity(nodes.count)
        nodeSpans.reserveCapacity(nodes.count)

        for node in nodes {
            if node.edge.isEmpty {
                centers.append(node.offset)
                nodeSpans.append(22.0)
            } else {
                var sx: CGFloat = 0
                var sy: CGFloat = 0
                var minX = CGFloat.greatestFiniteMagnitude
                var maxX = -CGFloat.greatestFiniteMagnitude
                var minY = CGFloat.greatestFiniteMagnitude
                var maxY = -CGFloat.greatestFiniteMagnitude
                for pt in node.edge {
                    let x = pt.x + node.offset.x
                    let y = pt.y + node.offset.y
                    sx += x; sy += y
                    minX = min(minX, x); maxX = max(maxX, x)
                    minY = min(minY, y); maxY = max(maxY, y)
                }
                let inv = 1 / CGFloat(node.edge.count)
                centers.append(CGPoint(x: sx * inv, y: sy * inv))
                nodeSpans.append(hypot(maxX - minX, maxY - minY))
            }
        }

        // Prefer immutable world travel distance recorded on each node so wave crests never slide
        // along the ribbon when older tail nodes are pruned or while the trail fades out at rest.
        let useWorldDistance = nodes.allSatisfy { $0.distance != nil }
        var distances: [CGFloat] = []
        distances.reserveCapacity(nodes.count)
        var totalArc: CGFloat = 0
        for idx in centers.indices {
            if idx > 0 {
                totalArc += hypot(centers[idx].x - centers[idx - 1].x,
                                  centers[idx].y - centers[idx - 1].y)
            }
            if useWorldDistance, let d = nodes[idx].distance {
                distances.append(d)
            } else {
                distances.append(totalArc)
            }
        }
        guard totalArc >= 8, let headDistance = distances.last else { return [] }

        return [CGFloat(1), CGFloat(-1)].enumerated().map { strandIdx, sign in
            var result: [FilamentPoint] = []
            result.reserveCapacity(centers.count)
            let strandScale: CGFloat = strandIdx == 0 ? 1.0 : 0.78
            let harmonicMix: CGFloat = strandIdx == 0 ? 0.22 : -0.18

            for idx in centers.indices {
                let prev = centers[max(0, idx - 1)]
                let next = centers[min(centers.count - 1, idx + 1)]
                let tx = next.x - prev.x
                let ty = next.y - prev.y
                let tLen = hypot(tx, ty)
                let nx = tLen > 1e-4 ? -ty / tLen : 0
                let ny = tLen > 1e-4 ?  tx / tLen : 1

                let s = distances[idx]
                let distFromHead = max(0, headDistance - s)
                // Pin smoothly only at stroke origin (`s < 24 pt`) and immediately behind the live cursor
                // (`distFromHead < 24 pt`); everywhere else `spatialPin == 1` so painted waves stay fixed.
                let startPin = smoothstep(s / Self.leadInDistance)
                let headPin = smoothstep(distFromHead / Self.leadInDistance)
                let spatialPin = startPin * headPin

                let nodeWeave = hasPerNodeWeave ? max(0, min(1, nodes[idx].weaveStrength ?? 0)) : fallbackRamp
                let scaleBoost = max(1.0, min(2.4, nodeSpans[idx] / 22.0))
                let amplitude = min(20, (4.0 + 5.8 * nodeWeave) * scaleBoost) * (hasPerNodeWeave ? nodeWeave : 1.0)
                let theta = s * Self.waveFrequency
                let wave = sin(theta) + harmonicMix * sin(theta * 2.0)
                let offset = sign * amplitude * strandScale * spatialPin * wave
                let pt = CGPoint(x: centers[idx].x + nx * offset, y: centers[idx].y + ny * offset)

                let arc = nodes[idx].arcFraction
                let tailTaper = smoothstep(arc / 0.30)
                let endTaper = min(tailTaper, headPin)
                let widthTaper = pow(Double(endTaper), 0.75)
                let width = CGFloat(widthTaper) * (1.05 + 0.85 * scaleBoost * 0.45) * strandScale * (0.50 + 0.50 * nodeWeave)
                let weaveAlpha = (hasPerNodeWeave ? nodeWeave : fallbackRamp) * 0.72
                let alpha = max(0, min(1, nodes[idx].alpha * weaveAlpha * (0.30 + 0.70 * headPin)))
                result.append(FilamentPoint(point: pt, alpha: alpha, width: width, arcFraction: arc))
            }
            return result
        }
    }
}

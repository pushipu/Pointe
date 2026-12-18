import Foundation
import CoreGraphics

/// Lightweight, deterministic 2D analytic physics helpers for gesture bursts and kinetic sparks.
/// Because every value is evaluated in closed form from `elapsed = progress * duration`, motion is
/// strictly identical at 60, 120, and 240 Hz and renders accurately in static snapshot audits.
public enum NeonKineticPhysics {
    public struct Pose: Equatable, Sendable {
        /// World-space inertial drift offset from `event.center` (points).
        public let drift: CGPoint
        /// Tailored opacity envelope in `[0, 1]`.
        public let alpha: CGFloat
        /// Underdamped spring-popped scale multiplier.
        public let scale: CGFloat
        /// Impact-aligned velocity stretch factor (`>= 1.0`).
        public let stretchX: CGFloat
        /// Area-preserving perpendicular squash factor (`<= 1.0`).
        public let stretchY: CGFloat
        /// Direction (radians) along which `stretchX` is applied.
        public let stretchAngle: CGFloat
        /// Cumulative damped rotational displacement (radians) integrated from `angularVelocity`.
        public let spin: CGFloat
        /// Extra transient peak flash intensity near impact (`[0, 1]`).
        public let flashBoost: CGFloat

        public init(drift: CGPoint, alpha: CGFloat, scale: CGFloat,
                    stretchX: CGFloat, stretchY: CGFloat, stretchAngle: CGFloat,
                    spin: CGFloat, flashBoost: CGFloat) {
            self.drift = drift
            self.alpha = alpha
            self.scale = scale
            self.stretchX = stretchX
            self.stretchY = stretchY
            self.stretchAngle = stretchAngle
            self.spin = spin
            self.flashBoost = flashBoost
        }
    }

    public struct BallisticSpark: Equatable, Sendable {
        public let position: CGPoint
        public let previousPosition: CGPoint
        public let angle: CGFloat
        public let speed: CGFloat
        public let alpha: CGFloat

        public init(position: CGPoint, previousPosition: CGPoint,
                    angle: CGFloat, speed: CGFloat, alpha: CGFloat) {
            self.position = position
            self.previousPosition = previousPosition
            self.angle = angle
            self.speed = speed
            self.alpha = alpha
        }
    }

    /// Evaluates the closed-form kinetic pose of a gesture burst at normalized `progress ∈ [0, 1]`.
    public static func evaluate(for event: NeonGestureEvent,
                                progress rawProgress: CGFloat,
                                duration: TimeInterval) -> Pose {
        let t = max(0, min(1, rawProgress.isFinite ? rawProgress : 0))
        let dur = max(0.05, duration.isFinite ? duration : 1.0)
        let elapsed = Double(t) * dur
        let energy = max(0, min(1, event.energy.isFinite ? event.energy : 0.5))

        let drag: Double
        let maxDrift: CGFloat
        let angDrag: Double
        let omega: Double
        let zeta: Double
        let attackFraction: CGFloat
        let releaseFraction: CGFloat

        switch event.kind {
        case .portal:
            drag = 4.2
            maxDrift = 62
            angDrag = 2.0
            omega = 18.0
            zeta = 0.56
            attackFraction = 0.16
            releaseFraction = 0.76
        case .infinity:
            drag = 4.6
            maxDrift = 56
            angDrag = 3.2
            omega = 15.5
            zeta = 0.64
            attackFraction = 0.18
            releaseFraction = 0.76
        case .lightning:
            // High-voltage discharge recoils tightly around the drawn Z-stroke and snaps in instantaneously.
            drag = 9.5
            maxDrift = 26
            angDrag = 6.0
            omega = 28.0
            zeta = 0.58
            attackFraction = 0.045
            releaseFraction = 0.74
        case .star:
            drag = 4.0
            maxDrift = 68
            angDrag = 2.4
            omega = 20.0
            zeta = 0.48
            attackFraction = 0.13
            releaseFraction = 0.76
        }

        // Exact damped linear displacement: x(t) = v0 * (1 - e^(-drag * t)) / drag, softly bounded by tanh.
        let vx = event.velocity.x.isFinite ? event.velocity.x : 0
        let vy = event.velocity.y.isFinite ? event.velocity.y : 0
        let speed = hypot(vx, vy)
        let drift: CGPoint
        if speed > 1 {
            let dragIntegral = (1 - exp(-drag * elapsed)) / drag
            let rawDist = Double(speed) * dragIntegral * 0.22
            let boundedDist = CGFloat(Double(maxDrift) * tanh(rawDist / Double(maxDrift)))
            let inv = 1 / speed
            drift = CGPoint(x: vx * inv * boundedDist, y: vy * inv * boundedDist)
        } else {
            drift = .zero
        }

        // Opacity envelope.
        let alpha: CGFloat
        if t < attackFraction {
            let u = t / attackFraction
            alpha = 1 - pow(1 - u, 3)
        } else if t < releaseFraction {
            alpha = 1.0
        } else {
            let u = (t - releaseFraction) / max(0.01, 1 - releaseFraction)
            let fade = 1 - u
            alpha = fade * fade
        }

        // Underdamped harmonic spring entry scaled by stroke energy.
        let dampingFactor = sqrt(max(0.01, 1 - zeta * zeta))
        let wd = omega * dampingFactor
        let springDecay = exp(-zeta * omega * elapsed)
        let response = 1 - springDecay * (cos(wd * elapsed) + (zeta / dampingFactor) * sin(wd * elapsed))
        let targetScale = 0.90 + 0.18 * energy
        let baseStart: CGFloat = event.kind == .lightning ? 0.78 : 0.56
        var scale = targetScale * (baseStart + (1 - baseStart) * CGFloat(response))
        if t > releaseFraction {
            let u = (t - releaseFraction) / max(0.01, 1 - releaseFraction)
            scale *= (1 + 0.08 * u)
        }
        scale = max(0.15, min(1.18, scale))

        // Subtle impact velocity squash/stretch that relaxes smoothly back to isotropic.
        let speedNorm = max(0, min(1, (speed - 300) / 2200))
        let stretchDecay = CGFloat(exp(-Double(t) * (event.kind == .lightning ? 13.0 : 8.5)))
        let maxStretch: CGFloat = event.kind == .lightning ? 0.10 : 0.13
        let stretchX = 1.0 + maxStretch * speedNorm * stretchDecay
        let stretchY = 1.0 / sqrt(stretchX)
        let stretchAngle = speed > 1 ? atan2(vy, vx) : event.angle

        // Cumulative damped angular displacement from the user's rotational momentum.
        let omega0 = event.angularVelocity.isFinite ? event.angularVelocity : 0
        let angIntegral = CGFloat((1 - exp(-angDrag * elapsed)) / angDrag)
        let spin = omega0 * angIntegral

        let flashBoost = CGFloat(exp(-Double(t) * (event.kind == .lightning ? 16.0 : 10.0))) * (0.4 + 0.6 * energy)

        return Pose(
            drift: drift,
            alpha: alpha,
            scale: scale,
            stretchX: stretchX,
            stretchY: stretchY,
            stretchAngle: stretchAngle,
            spin: spin,
            flashBoost: flashBoost
        )
    }

    /// Closed-form damped ballistic spark with optional gravity (AppKit `+Y` up) and tangential swirl.
    public static func ballisticSpark(origin: CGPoint,
                                      initialVelocity: CGPoint,
                                      elapsed: TimeInterval,
                                      drag: Double = 3.6,
                                      gravity: CGFloat = -95,
                                      swirl: CGFloat = 0,
                                      trailDt: TimeInterval = 0.022,
                                      lifetime: TimeInterval = 0.85) -> BallisticSpark? {
        guard elapsed >= 0, lifetime > 0, elapsed < lifetime, drag > 0.05 else { return nil }

        func sample(at s: TimeInterval) -> CGPoint {
            let k = CGFloat((1 - exp(-drag * s)) / drag)
            var dx = initialVelocity.x * k
            var dy = initialVelocity.y * k + (gravity / CGFloat(drag)) * (CGFloat(s) - k)
            if abs(swirl) > 1e-4 {
                let theta = swirl * k * 0.42
                let c = cos(theta)
                let sn = sin(theta)
                let rx = dx * c - dy * sn
                let ry = dx * sn + dy * c
                dx = rx
                dy = ry
            }
            return CGPoint(x: origin.x + dx, y: origin.y + dy)
        }

        let pos = sample(at: elapsed)
        let prevTime = max(0, elapsed - trailDt)
        let prev = sample(at: prevTime)
        let vx = pos.x - prev.x
        let vy = pos.y - prev.y
        let segLen = hypot(vx, vy)
        let angle = segLen > 1e-4 ? atan2(vy, vx) : atan2(initialVelocity.y, initialVelocity.x)
        let speed = elapsed - prevTime > 1e-5 ? segLen / CGFloat(elapsed - prevTime) : hypot(initialVelocity.x, initialVelocity.y)

        let p = CGFloat(elapsed / lifetime)
        let fadeIn = min(1, p / 0.10)
        let fadeOut = pow(1 - p, 1.75)
        let alpha = fadeIn * fadeOut
        guard alpha > 0.008 else { return nil }

        return BallisticSpark(position: pos, previousPosition: prev, angle: angle, speed: speed, alpha: alpha)
    }

    // MARK: - Deterministic splitmix64 procedural hashing

    public static func mixSeed(_ a: UInt64, _ b: UInt64) -> UInt64 {
        var z = a &+ b &* 0x9E3779B97F4A7C15 &+ 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }

    /// Deterministic value in `[0, 1]`.
    public static func unitFloat(seed: UInt64, slot: Int) -> CGFloat {
        let h = mixSeed(seed, UInt64(bitPattern: Int64(slot)))
        return CGFloat(h >> 40) / CGFloat((1 << 24) - 1)
    }

    /// Deterministic value in `[-1, 1]`.
    public static func signedFloat(seed: UInt64, slot: Int) -> CGFloat {
        unitFloat(seed: seed, slot: slot) * 2.0 - 1.0
    }
}

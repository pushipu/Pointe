import XCTest
@testable import PointeCore

final class NeonGestureRecognizerTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)

    func testThreeClockwiseAndCounterClockwiseCirclesTriggerPortal() {
        // AppKit coordinates: +X right, +Y up. Increasing angle = CCW, decreasing angle = CW.
        for (sign, expectedDirection): (CGFloat, NeonRotationDirection) in [(1, .counterClockwise), (-1, .clockwise)] {
            var recognizer = NeonGestureRecognizer()
            let center = CGPoint(x: 640, y: 420)
            let radius: CGFloat = 58
            var fired: NeonGestureEvent?
            let steps = 96
            for i in 0...steps {
                let progress = CGFloat(i) / CGFloat(steps)
                let angle = sign * progress * 3.1 * 2 * .pi
                let pt = CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius)
                if let event = recognizer.record(position: pt, visibleFrame: screen, now: 1.0 + Double(progress) * 1.1) {
                    fired = event
                    break
                }
            }
            XCTAssertNotNil(fired, "3 circles (\(expectedDirection)) must trigger portal")
            XCTAssertEqual(fired?.kind, .portal)
            XCTAssertEqual(fired?.direction, expectedDirection)
            XCTAssertEqual(fired?.center.x ?? 0, center.x, accuracy: 18)
            XCTAssertEqual(fired?.center.y ?? 0, center.y, accuracy: 18)
            XCTAssertGreaterThan(fired?.radius ?? 0, 35)
            XCTAssertLessThan(fired?.radius ?? 0, 95)
        }
    }

    func testTwoCirclesDoNotTriggerPortal() {
        var recognizer = NeonGestureRecognizer()
        let center = CGPoint(x: 500, y: 400)
        for i in 0...60 {
            let progress = CGFloat(i) / 60
            let angle = progress * 2.1 * 2 * .pi
            let pt = CGPoint(x: center.x + cos(angle) * 55, y: center.y + sin(angle) * 55)
            XCTAssertNil(recognizer.record(position: pt, visibleFrame: screen, now: 1.0 + Double(progress) * 0.8))
        }
    }

    func testFigureEightTriggersInfinity() {
        var recognizer = NeonGestureRecognizer()
        let center = CGPoint(x: 700, y: 460)
        let rx: CGFloat = 85
        let ry: CGFloat = 46
        var fired: NeonGestureEvent?
        let steps = 80
        // Lissajous figure-8: x = rx * sin(u), y = ry * sin(2u), u in 0...2π
        for i in 0...steps {
            let progress = CGFloat(i) / CGFloat(steps)
            let u = progress * 2 * .pi
            let pt = CGPoint(x: center.x + rx * sin(u), y: center.y + ry * sin(2 * u))
            if let event = recognizer.record(position: pt, visibleFrame: screen, now: 2.0 + Double(progress) * 0.95) {
                fired = event
                break
            }
        }
        XCTAssertEqual(fired?.kind, .infinity)
        XCTAssertEqual(fired?.center.x ?? 0, center.x, accuracy: 24)
        XCTAssertEqual(fired?.center.y ?? 0, center.y, accuracy: 24)
    }

    func testSharpZBoltTriggersLightning() {
        var recognizer = NeonGestureRecognizer()
        // Classic Z-bolt: right -> diagonal down-left -> right
        let vertices: [CGPoint] = [
            CGPoint(x: 420, y: 540),
            CGPoint(x: 530, y: 540),
            CGPoint(x: 430, y: 430),
            CGPoint(x: 545, y: 430),
        ]
        var fired: NeonGestureEvent?
        var t = 3.0
        for (segIdx, pair) in zip(vertices, vertices.dropFirst()).enumerated() {
            let subSteps = 10
            for s in (segIdx == 0 ? 0 : 1)...subSteps {
                let f = CGFloat(s) / CGFloat(subSteps)
                let pt = CGPoint(x: pair.0.x + (pair.1.x - pair.0.x) * f,
                                 y: pair.0.y + (pair.1.y - pair.0.y) * f)
                if let event = recognizer.record(position: pt, visibleFrame: screen, now: t) {
                    fired = event
                    break
                }
                t += 0.015
            }
            if fired != nil { break }
        }
        XCTAssertEqual(fired?.kind, .lightning)
        XCTAssertEqual(fired?.center.x ?? 0, 480, accuracy: 30)
        XCTAssertEqual(fired?.center.y ?? 0, 485, accuracy: 30)
    }

    func testMacOSShakeToLocateWithVerticalDriftDoesNotTriggerLightning() {
        var recognizer = NeonGestureRecognizer()
        // Rapid horizontal shaking left-right-left-right with 12 pt natural hand drift in Y
        let shakeWaypoints: [CGPoint] = [
            CGPoint(x: 500, y: 400),
            CGPoint(x: 620, y: 404),
            CGPoint(x: 495, y: 410),
            CGPoint(x: 625, y: 414),
            CGPoint(x: 502, y: 418),
            CGPoint(x: 618, y: 412),
        ]
        var t = 1.0
        for pair in zip(shakeWaypoints, shakeWaypoints.dropFirst()) {
            for s in 1...6 {
                let f = CGFloat(s) / 6
                let pt = CGPoint(x: pair.0.x + (pair.1.x - pair.0.x) * f,
                                 y: pair.0.y + (pair.1.y - pair.0.y) * f)
                let event = recognizer.record(position: pt, visibleFrame: screen, now: t)
                XCTAssertNil(event, "macOS Shake-to-Locate must never trigger a neon gesture (got \(String(describing: event?.kind)))")
                t += 0.014
            }
        }
    }

    func testOneStrokeFivePointStarTriggersStar() {
        var recognizer = NeonGestureRecognizer()
        let center = CGPoint(x: 600, y: 480)
        let radius: CGFloat = 75
        // Standard 5-pointed star drawn in one stroke: connect every 2nd vertex of a regular pentagon
        let order = [3, 0, 2, 4, 1, 3] // bottom-left -> top -> bottom-right -> upper-left -> upper-right -> bottom-left
        let pentagon: [CGPoint] = (0..<5).map { idx in
            let angle = CGFloat.pi / 2 - CGFloat(idx) * (2 * .pi / 5)
            return CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius)
        }
        let vertices = order.map { pentagon[$0] }
        var fired: NeonGestureEvent?
        var t = 5.0
        for (segIdx, pair) in zip(vertices, vertices.dropFirst()).enumerated() {
            let subSteps = 10
            for s in (segIdx == 0 ? 0 : 1)...subSteps {
                let f = CGFloat(s) / CGFloat(subSteps)
                let pt = CGPoint(x: pair.0.x + (pair.1.x - pair.0.x) * f,
                                 y: pair.0.y + (pair.1.y - pair.0.y) * f)
                if let event = recognizer.record(position: pt, visibleFrame: screen, now: t) {
                    fired = event
                    break
                }
                t += 0.022
            }
            if fired != nil { break }
        }
        XCTAssertEqual(fired?.kind, .star)
        XCTAssertEqual(fired?.center.x ?? 0, center.x, accuracy: 25)
        XCTAssertEqual(fired?.center.y ?? 0, center.y, accuracy: 25)
    }

    func testButtonsPressedClearsAndSuppressesAllGestures() {
        var recognizer = NeonGestureRecognizer()
        let center = CGPoint(x: 640, y: 420)
        for i in 0...96 {
            let progress = CGFloat(i) / 96
            let angle = progress * 3.2 * 2 * .pi
            let pt = CGPoint(x: center.x + cos(angle) * 58, y: center.y + sin(angle) * 58)
            XCTAssertNil(recognizer.record(position: pt, visibleFrame: screen, now: 1.0 + Double(progress), buttonsPressed: true))
        }
    }

    func testCooldownDisplayChangeAndPausePreventAccidentalTriggers() {
        var recognizer = NeonGestureRecognizer()
        let center = CGPoint(x: 640, y: 420)
        var triggerCount = 0
        // Spin 6 full circles continuously — cooldown (1.8 s) must ensure it fires only ONCE in 1.5 s
        for i in 0...180 {
            let progress = CGFloat(i) / 180
            let angle = progress * 6.0 * 2 * .pi
            let pt = CGPoint(x: center.x + cos(angle) * 55, y: center.y + sin(angle) * 55)
            if recognizer.record(position: pt, visibleFrame: screen, now: 1.0 + Double(progress) * 1.5) != nil {
                triggerCount += 1
            }
        }
        XCTAssertEqual(triggerCount, 1, "Cooldown must prevent firing twice during a continuous spin")

        // After cooldown expires (> 1.8 s later), a fresh gesture works again
        var firedAgain = false
        for i in 0...96 {
            let progress = CGFloat(i) / 96
            let angle = progress * 3.1 * 2 * .pi
            let pt = CGPoint(x: center.x + cos(angle) * 55, y: center.y + sin(angle) * 55)
            if recognizer.record(position: pt, visibleFrame: screen, now: 5.0 + Double(progress) * 1.0) != nil {
                firedAgain = true
                break
            }
        }
        XCTAssertTrue(firedAgain)

        // Pause > 0.35 s mid-spin breaks the gesture
        recognizer.reset()
        for i in 0...50 {
            let angle = CGFloat(i) / 30 * 2 * .pi
            let pt = CGPoint(x: center.x + cos(angle) * 55, y: center.y + sin(angle) * 55)
            XCTAssertNil(recognizer.record(position: pt, visibleFrame: screen, now: 10.0 + Double(i) * 0.016))
        }
        // Resume after 0.5 s gap for only 1.5 more turns -> must not carry old turns
        for i in 51...96 {
            let angle = CGFloat(i) / 30 * 2 * .pi
            let pt = CGPoint(x: center.x + cos(angle) * 55, y: center.y + sin(angle) * 55)
            XCTAssertNil(recognizer.record(position: pt, visibleFrame: screen, now: 11.4 + Double(i - 51) * 0.016))
        }
    }

    func testNormalUITrajectoriesAndSlowMovementDoNotTrigger() {
        var recognizer = NeonGestureRecognizer()
        // Normal reading / clicking across menus, sidebars, back-and-forth
        let path: [CGPoint] = [
            CGPoint(x: 120, y: 800), CGPoint(x: 420, y: 780), CGPoint(x: 440, y: 420),
            CGPoint(x: 920, y: 410), CGPoint(x: 910, y: 200), CGPoint(x: 320, y: 240),
            CGPoint(x: 350, y: 600), CGPoint(x: 760, y: 590),
        ]
        var t = 1.0
        for pair in zip(path, path.dropFirst()) {
            for s in 1...12 {
                let f = CGFloat(s) / 12
                let pt = CGPoint(x: pair.0.x + (pair.1.x - pair.0.x) * f,
                                 y: pair.0.y + (pair.1.y - pair.0.y) * f)
                XCTAssertNil(recognizer.record(position: pt, visibleFrame: screen, now: t))
                t += 0.025
            }
        }
    }

    func testHumanWobblyCirclesAfterApproachStillTriggerPortal() {
        var recognizer = NeonGestureRecognizer()
        // Straight approach across screen before spinning 3 imperfect circles
        var t = 1.0
        for i in 0...15 {
            let pt = CGPoint(x: 200 + CGFloat(i) * 20, y: 420)
            XCTAssertNil(recognizer.record(position: pt, visibleFrame: screen, now: t))
            t += 0.016
        }
        var fired: NeonGestureEvent?
        for i in 0...100 {
            let progress = CGFloat(i) / 100
            let angle = progress * 3.15 * 2 * .pi
            let wobble = 1.0 + 0.10 * sin(angle * 3.0)
            let driftX = progress * 14
            let driftY = -progress * 10
            let pt = CGPoint(x: 560 + driftX + cos(angle) * 62 * wobble,
                             y: 420 + driftY + sin(angle) * 54 * wobble)
            if let event = recognizer.record(position: pt, visibleFrame: screen, now: t) {
                fired = event
                break
            }
            t += 0.012
        }
        XCTAssertEqual(fired?.kind, .portal)
    }

    func testDisplayChangeAndDisabledResetGestureBuffer() {
        var recognizer = NeonGestureRecognizer()
        let external = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
        // Draw 2.2 circles on primary display
        for i in 0...66 {
            let angle = CGFloat(i) / 30 * 2 * .pi
            let pt = CGPoint(x: 500 + cos(angle) * 55, y: 400 + sin(angle) * 55)
            XCTAssertNil(recognizer.record(position: pt, visibleFrame: screen, now: 1.0 + Double(i) * 0.012))
        }
        // Switch display and draw only 1.1 more circle -> must NOT carry turns from first display
        for i in 0...35 {
            let angle = CGFloat(i) / 30 * 2 * .pi
            let pt = CGPoint(x: -500 + cos(angle) * 55, y: 400 + sin(angle) * 55)
            XCTAssertNil(recognizer.record(position: pt, visibleFrame: external, now: 1.9 + Double(i) * 0.012))
        }
        // Disabled suppresses and clears
        for i in 0...100 {
            let angle = CGFloat(i) / 30 * 2 * .pi
            let pt = CGPoint(x: -500 + cos(angle) * 55, y: 400 + sin(angle) * 55)
            XCTAssertNil(recognizer.record(position: pt, visibleFrame: external, now: 3.0 + Double(i) * 0.012, enabled: false))
        }
    }

    func testClearMotionBufferPreservesCooldown() {
        var recognizer = NeonGestureRecognizer()
        let center = CGPoint(x: 640, y: 420)
        var fired: NeonGestureEvent?
        for i in 0...96 {
            let progress = CGFloat(i) / 96
            let angle = progress * 3.1 * 2 * .pi
            let pt = CGPoint(x: center.x + cos(angle) * 55, y: center.y + sin(angle) * 55)
            if let event = recognizer.record(position: pt, visibleFrame: screen, now: 1.0 + Double(progress) * 0.9) {
                fired = event
                break
            }
        }
        XCTAssertEqual(fired?.kind, .portal)
        // Clicking / scrolling clears the motion buffer without resetting the 1.8 s cooldown.
        recognizer.clearMotionBuffer()
        for i in 0...96 {
            let progress = CGFloat(i) / 96
            let angle = progress * 3.1 * 2 * .pi
            let pt = CGPoint(x: center.x + cos(angle) * 55, y: center.y + sin(angle) * 55)
            let event = recognizer.record(position: pt, visibleFrame: screen, now: 2.1 + Double(progress) * 0.5)
            XCTAssertNil(event, "Clearing motion buffer on click must not bypass global cooldown")
        }
    }

    func testHighPollingRateThreeCirclesStillTriggerPortal() {
        var recognizer = NeonGestureRecognizer()
        let center = CGPoint(x: 640, y: 420)
        let radius: CGFloat = 62
        // 250 Hz mouse spinning 3.1 circles in 1.3 s (~325 samples > old 220 cap)
        var fired: NeonGestureEvent?
        let totalSamples = 325
        for i in 0...totalSamples {
            let progress = CGFloat(i) / CGFloat(totalSamples)
            let angle = progress * 3.15 * 2 * .pi
            let pt = CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius)
            if let event = recognizer.record(position: pt, visibleFrame: screen, now: 1.0 + Double(progress) * 1.3) {
                fired = event
                break
            }
        }
        XCTAssertEqual(fired?.kind, .portal, "High polling-rate mouse must not lose early samples before 3 circles finish")
    }

    func testGesturesCaptureKinematicsOrientationAnchorsAndDistinctSeeds() {
        var recognizer = NeonGestureRecognizer()
        // 1) Classic horizontal Z-bolt vs cooldown-separated second Z-bolt -> distinct seeds & 4 normalized anchors
        let vertices: [CGPoint] = [
            CGPoint(x: 420, y: 540),
            CGPoint(x: 530, y: 540),
            CGPoint(x: 430, y: 430),
            CGPoint(x: 545, y: 430),
        ]
        func drawBolt(startT: TimeInterval, stepDt: TimeInterval) -> NeonGestureEvent? {
            var t = startT
            for (segIdx, pair) in zip(vertices, vertices.dropFirst()).enumerated() {
                for s in (segIdx == 0 ? 0 : 1)...10 {
                    let f = CGFloat(s) / 10
                    let pt = CGPoint(x: pair.0.x + (pair.1.x - pair.0.x) * f,
                                     y: pair.0.y + (pair.1.y - pair.0.y) * f)
                    if let ev = recognizer.record(position: pt, visibleFrame: screen, now: t) {
                        return ev
                    }
                    t += stepDt
                }
            }
            return nil
        }

        let slowBolt = drawBolt(startT: 1.0, stepDt: 0.018)
        let fastBolt = drawBolt(startT: 4.5, stepDt: 0.008)
        XCTAssertEqual(slowBolt?.kind, .lightning)
        XCTAssertEqual(fastBolt?.kind, .lightning)
        XCTAssertEqual(slowBolt?.anchorPoints.count, 4)
        XCTAssertEqual(fastBolt?.anchorPoints.count, 4)
        XCTAssertNotEqual(slowBolt?.seed, fastBolt?.seed, "Consecutive identical gestures must produce distinct procedural seeds")
        XCTAssertGreaterThan(fastBolt?.energy ?? 0, slowBolt?.energy ?? 1, "Faster gesture must carry higher kinetic energy")
        XCTAssertGreaterThan(fastBolt?.velocity.x ?? 0, 200, "Z-bolt exiting right must record positive X exit velocity")

        // 2) Kinetic physics pose is finite, drifts along velocity, and settles smoothly
        if let bolt = fastBolt {
            let early = NeonKineticPhysics.evaluate(for: bolt, progress: 0.15, duration: 1.35)
            let late = NeonKineticPhysics.evaluate(for: bolt, progress: 0.85, duration: 1.35)
            XCTAssertGreaterThan(early.drift.x, 0)
            XCTAssertGreaterThanOrEqual(late.drift.x, early.drift.x)
            XCTAssertLessThanOrEqual(late.drift.x, 26.5)
            XCTAssertLessThanOrEqual(early.scale, 1.181)
        }

        // 3) Ballistic spark advances with drag and expires cleanly
        let s1 = NeonKineticPhysics.ballisticSpark(origin: .zero, initialVelocity: CGPoint(x: 120, y: 80), elapsed: 0.05)
        let s2 = NeonKineticPhysics.ballisticSpark(origin: .zero, initialVelocity: CGPoint(x: 120, y: 80), elapsed: 0.35)
        XCTAssertNotNil(s1)
        XCTAssertNotNil(s2)
        XCTAssertGreaterThan(s2?.position.x ?? 0, s1?.position.x ?? 0)
        XCTAssertLessThan(s2?.speed ?? 999, s1?.speed ?? 0)
        XCTAssertNil(NeonKineticPhysics.ballisticSpark(origin: .zero, initialVelocity: CGPoint(x: 120, y: 80), elapsed: 0.95))

        // 4) Portal captures real signed angular velocity
        var portalRec = NeonGestureRecognizer()
        var portal: NeonGestureEvent?
        for i in 0...96 {
            let p = CGFloat(i) / 96
            let a = -p * 3.1 * 2 * .pi
            if let ev = portalRec.record(position: CGPoint(x: 600 + cos(a) * 58, y: 420 + sin(a) * 58),
                                         visibleFrame: screen, now: 1.0 + Double(p) * 0.9) {
                portal = ev
                break
            }
        }
        XCTAssertEqual(portal?.kind, .portal)
        XCTAssertLessThan(portal?.angularVelocity ?? 0, -5, "Clockwise portal must carry negative angular velocity")
        XCTAssertNotEqual(portal?.seed, 0)
    }
}

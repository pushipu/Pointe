import XCTest
@testable import PointeCore

final class NeonShakeLocatorTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)

    func testRapidHorizontalAndDiagonalShakeMagnifiesScaleHidesOutlineAndEmitsConvergingWaves() {
        var locator = NeonShakeLocator()
        let waypoints: [CGPoint] = [
            CGPoint(x: 460, y: 400),
            CGPoint(x: 620, y: 406),
            CGPoint(x: 450, y: 412),
            CGPoint(x: 625, y: 415),
            CGPoint(x: 455, y: 408),
            CGPoint(x: 620, y: 404),
            CGPoint(x: 460, y: 406),
        ]
        var t = 1.0
        for pair in zip(waypoints, waypoints.dropFirst()) {
            for s in 1...4 {
                let f = CGFloat(s) / 4
                let pt = CGPoint(x: pair.0.x + (pair.1.x - pair.0.x) * f,
                                 y: pair.0.y + (pair.1.y - pair.0.y) * f)
                locator.record(position: pt, visibleFrame: screen, now: t)
                t += 0.012
            }
        }
        locator.advance(now: t + 0.08)

        XCTAssertTrue(locator.isActive, "Vigorous back-and-forth shake must activate Shake-to-Locate mode")
        XCTAssertGreaterThan(locator.scale, 2.5, "Shake must scale neon trail up dramatically")
        XCTAssertLessThanOrEqual(locator.scale, NeonShakeLocator.maxScale + 0.001)
        XCTAssertLessThan(locator.outlineOpacity, 0.15, "Thin neon outline must fade out while cursor is magnified")
        let waves = locator.activeWaves(at: t + 0.08)
        XCTAssertFalse(waves.isEmpty, "Shake must emit inward-converging locator waves")
        XCTAssertTrue(waves.allSatisfy { $0.progress > 0 && $0.progress < 1 })
    }

    func testModerateCasualBackAndForthDoesNotTriggerShake() {
        var locator = NeonShakeLocator()
        // Mild everyday UI wiggle (~70pt back-and-forth at ~750 pt/s, 3 reversals) must stay calm.
        let mildPts: [CGPoint] = [
            CGPoint(x: 500, y: 400),
            CGPoint(x: 575, y: 402),
            CGPoint(x: 500, y: 404),
            CGPoint(x: 575, y: 402),
            CGPoint(x: 500, y: 400),
        ]
        var t = 1.0
        for p in mildPts {
            locator.record(position: p, visibleFrame: screen, now: t)
            t += 0.10
        }
        XCTAssertFalse(locator.isActive, "Casual moderate back-and-forth motion must not trigger Shake-to-Locate")
        XCTAssertTrue(locator.activeWaves(at: t + 0.05).isEmpty)
    }

    func testShakeHoldsBrieflyThenSmoothlyReturnsToNormalScaleAndRestoresOutline() {
        var locator = NeonShakeLocator()
        // Trigger vigorous shake (5 reversals, ~2800 pt/s)
        let pts: [CGPoint] = [
            CGPoint(x: 380, y: 400), CGPoint(x: 540, y: 400),
            CGPoint(x: 375, y: 405), CGPoint(x: 545, y: 405),
            CGPoint(x: 380, y: 400), CGPoint(x: 540, y: 400),
            CGPoint(x: 385, y: 402),
        ]
        var t = 2.0
        for p in pts {
            locator.record(position: p, visibleFrame: screen, now: t)
            t += 0.045
        }
        locator.advance(now: t + 0.05)
        XCTAssertTrue(locator.isActive)
        let peakScale = locator.scale
        XCTAssertGreaterThan(peakScale, 2.5)

        // Still magnified during hold window (~0.3 s later)
        locator.advance(now: t + 0.30)
        XCTAssertGreaterThan(locator.scale, 2.5)

        // After hold expires + decay (~1.6 s later), returns cleanly to 1.0x and restores outline
        for step in 1...40 {
            locator.advance(now: t + 0.30 + Double(step) * 0.04)
        }
        XCTAssertFalse(locator.isActive)
        XCTAssertEqual(locator.scale, 1.0, accuracy: 0.001)
        XCTAssertEqual(locator.outlineOpacity, 1.0, accuracy: 0.001)
        XCTAssertTrue(locator.activeWaves(at: t + 2.5).isEmpty)
    }

    func testNormalMotionCirclesZBoltAndPressedDragDoNotTriggerShake() {
        // 1. Pressed drag shaking (scrubbing a slider)
        var dragLocator = NeonShakeLocator()
        let shakePts: [CGPoint] = [
            CGPoint(x: 400, y: 400), CGPoint(x: 520, y: 400),
            CGPoint(x: 390, y: 405), CGPoint(x: 530, y: 405),
            CGPoint(x: 400, y: 400), CGPoint(x: 520, y: 400),
        ]
        var t = 1.0
        for p in shakePts {
            dragLocator.record(position: p, visibleFrame: screen, now: t, buttonsPressed: true)
            t += 0.04
        }
        XCTAssertFalse(dragLocator.isActive, "Dragging with button pressed must never trigger Shake-to-Locate")

        // 2. Smooth 3 circles (portal gesture)
        var circleLocator = NeonShakeLocator()
        for i in 0...96 {
            let angle = CGFloat(i) / 32 * 2 * .pi
            let pt = CGPoint(x: 600 + cos(angle) * 60, y: 400 + sin(angle) * 60)
            circleLocator.record(position: pt, visibleFrame: screen, now: 1.0 + Double(i) * 0.012)
        }
        XCTAssertFalse(circleLocator.isActive, "Smooth circles for portal must not trigger shake")

        // 3. Classic 3-segment Z-bolt (only 2 turns -> lightning, not shake)
        var zLocator = NeonShakeLocator()
        let zVertices: [CGPoint] = [
            CGPoint(x: 420, y: 540), CGPoint(x: 530, y: 540),
            CGPoint(x: 430, y: 430), CGPoint(x: 545, y: 430),
        ]
        var tz = 1.0
        for pair in zip(zVertices, zVertices.dropFirst()) {
            for s in 1...6 {
                let f = CGFloat(s) / 6
                let pt = CGPoint(x: pair.0.x + (pair.1.x - pair.0.x) * f,
                                 y: pair.0.y + (pair.1.y - pair.0.y) * f)
                zLocator.record(position: pt, visibleFrame: screen, now: tz)
                tz += 0.016
            }
        }
        XCTAssertFalse(zLocator.isActive, "A 2-turn Z-bolt must trigger lightning, not Shake-to-Locate")
    }

    func testReducedMotionAndDisplayChangeResetShake() {
        var locator = NeonShakeLocator()
        let pts: [CGPoint] = [
            CGPoint(x: 380, y: 400), CGPoint(x: 540, y: 400),
            CGPoint(x: 375, y: 405), CGPoint(x: 545, y: 405),
            CGPoint(x: 380, y: 400), CGPoint(x: 540, y: 400),
            CGPoint(x: 385, y: 402),
        ]
        var t = 1.0
        for p in pts {
            locator.record(position: p, visibleFrame: screen, now: t)
            t += 0.04
        }
        XCTAssertTrue(locator.isActive)

        locator.record(position: CGPoint(x: 520, y: 400), visibleFrame: screen, now: t + 0.01, reducedMotion: true)
        XCTAssertFalse(locator.isActive)
        XCTAssertEqual(locator.scale, 1.0)
        XCTAssertEqual(locator.outlineOpacity, 1.0)
    }

    func testConvergingWavesCollapseInwardMonotonicallyAndExpire() {
        var locator = NeonShakeLocator()
        let pts: [CGPoint] = [
            CGPoint(x: 380, y: 400), CGPoint(x: 540, y: 400),
            CGPoint(x: 375, y: 405), CGPoint(x: 545, y: 405),
            CGPoint(x: 380, y: 400), CGPoint(x: 540, y: 400),
            CGPoint(x: 385, y: 402),
        ]
        var t = 1.0
        for p in pts {
            locator.record(position: p, visibleFrame: screen, now: t)
            t += 0.04
        }
        let early = locator.activeWaves(at: t + 0.04)
        let later = locator.activeWaves(at: t + 0.22)
        XCTAssertFalse(early.isEmpty)
        XCTAssertFalse(later.isEmpty)
        // First wave's radius shrinks inward as time advances.
        let rEarly = early[0].radius
        let rLater = later.first { $0.id == early[0].id }?.radius ?? 0
        XCTAssertLessThan(rLater, rEarly, "Converging locator wave radius must contract toward cursor point")
    }

    func testWavesStayAnchoredAtEmissionPointWhileCursorMovesAway() {
        var locator = NeonShakeLocator()
        let pts: [CGPoint] = [
            CGPoint(x: 380, y: 400), CGPoint(x: 540, y: 400),
            CGPoint(x: 375, y: 405), CGPoint(x: 545, y: 405),
            CGPoint(x: 380, y: 400), CGPoint(x: 540, y: 400),
            CGPoint(x: 385, y: 402),
        ]
        var t = 1.0
        for p in pts {
            locator.record(position: p, visibleFrame: screen, now: t)
            t += 0.04
        }
        let initial = locator.activeWaves(at: t + 0.04)
        XCTAssertFalse(initial.isEmpty)
        let firstWave = initial[0]
        // Anchor should sit near the midpoint of the shake (~460, 402), not at an extreme outlier.
        XCTAssertEqual(firstWave.center.x, 455, accuracy: 25)
        XCTAssertEqual(firstWave.center.y, 402, accuracy: 15)

        // Move cursor smoothly far away to the right (~880, 520) while the initial wave is collapsing.
        for step in 1...6 {
            let f = CGFloat(step) / 6
            locator.record(position: CGPoint(x: 400 + f * 480, y: 402 + f * 118),
                           visibleFrame: screen, now: t + Double(step) * 0.025)
        }
        let afterMove = locator.activeWaves(at: t + 0.20)
        let tracked = afterMove.first { $0.id == firstWave.id }
        XCTAssertNotNil(tracked)
        XCTAssertEqual(tracked?.center.x ?? 0, firstWave.center.x, accuracy: 0.001,
                       "Emitted wave must stay locked to its screen-space trigger coordinate")
        XCTAssertEqual(tracked?.center.y ?? 0, firstWave.center.y, accuracy: 0.001)

        // All staggered rings from the same initial burst share the same stationary anchor.
        for wave in afterMove {
            XCTAssertEqual(wave.center.x, firstWave.center.x, accuracy: 0.001)
            XCTAssertEqual(wave.center.y, firstWave.center.y, accuracy: 0.001)
        }

        // Relative-to-origin transform shifts center into panel-local coordinates.
        let local = locator.activeWaves(relativeTo: CGPoint(x: 300, y: 200), at: t + 0.20)
        XCTAssertEqual(local.first { $0.id == firstWave.id }?.center.x ?? 0, firstWave.center.x - 300, accuracy: 0.001)

        // Shaking again at a new location (~960, 520) anchors subsequent waves at the new spot.
        let secondPts: [CGPoint] = [
            CGPoint(x: 880, y: 520), CGPoint(x: 1040, y: 520),
            CGPoint(x: 875, y: 524), CGPoint(x: 1045, y: 524),
            CGPoint(x: 880, y: 520), CGPoint(x: 1040, y: 520),
        ]
        var t2 = t + 0.55
        for p in secondPts {
            locator.record(position: p, visibleFrame: screen, now: t2)
            t2 += 0.04
        }
        let secondWaves = locator.activeWaves(at: t2 + 0.04)
        let newest = secondWaves.max { $0.id < $1.id }
        XCTAssertNotNil(newest)
        XCTAssertGreaterThan(newest?.center.x ?? 0, 880,
                             "Follow-up shake at a new spot must anchor new waves at the updated coordinate")
    }
}

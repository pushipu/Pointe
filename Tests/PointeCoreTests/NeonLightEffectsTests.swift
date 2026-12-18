import XCTest
@testable import PointeCore

final class NeonLightEffectsTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)

    func testOnlyHighSpeedWhipsEmitCometBurstsAndFlyingCometStreaksThenDecayCleanly() {
        var emitter = NeonLightFlashEmitter()

        // High-speed fling right (~2200 pt/s), then sharp fast whip upward
        let pts: [CGPoint] = [
            CGPoint(x: 200, y: 400),
            CGPoint(x: 245, y: 400),
            CGPoint(x: 295, y: 400),
            CGPoint(x: 350, y: 400),
            CGPoint(x: 354, y: 460),
            CGPoint(x: 358, y: 525),
        ]
        var t = 1.0
        for (idx, p) in pts.enumerated() {
            let boost: CGFloat = idx >= 4 ? 0.65 : 0.15
            emitter.recordMotion(position: p, visibleFrame: screen, now: t,
                                 speed: 2200, accelerationBoost: boost)
            t += 0.016
        }

        let flashes = emitter.activeFlashes(relativeTo: .zero, now: t + 0.02)
        let sparks = emitter.activeSparks(relativeTo: .zero, now: t + 0.02)
        XCTAssertFalse(flashes.isEmpty, "Fast whip must trigger a comet surge flash")
        XCTAssertGreaterThanOrEqual(sparks.count, 3, "Fast whip must shed flying comet streaks")
        XCTAssertTrue(flashes.allSatisfy { $0.alpha > 0 && $0.radius > 10 })

        // Flying comets advance with elongated directional comet tails
        emitter.advance(now: t + 0.08)
        let movedSparks = emitter.activeSparks(relativeTo: .zero, now: t + 0.08)
        XCTAssertFalse(movedSparks.isEmpty)
        XCTAssertTrue(movedSparks.allSatisfy {
            hypot($0.position.x - $0.previousPosition.x, $0.position.y - $0.previousPosition.y) > 0.2
        })

        // After ~0.75s, all comet bursts dissolve cleanly to empty
        for step in 1...25 {
            emitter.advance(now: t + 0.08 + Double(step) * 0.03)
        }
        XCTAssertTrue(emitter.isEmpty, "Emitter must return to idle empty state once comets fade")
    }

    func testModerateMotionAndOrdinaryClicksStayCalmWithoutStarSpam() {
        var emitter = NeonLightFlashEmitter()

        // Everyday clicks must NOT fire star flares
        emitter.recordClick(position: CGPoint(x: 500, y: 500), visibleFrame: screen, now: 1.0)
        XCTAssertTrue(emitter.isEmpty, "Ordinary clicks must not spawn star flares")

        // Moderate speed sharp turn (~850 pt/s) must stay clean without comet flashes
        let moderatePts: [CGPoint] = [
            CGPoint(x: 300, y: 400), CGPoint(x: 325, y: 400),
            CGPoint(x: 350, y: 400), CGPoint(x: 350, y: 430),
            CGPoint(x: 350, y: 460),
        ]
        var t = 2.0
        for p in moderatePts {
            emitter.recordMotion(position: p, visibleFrame: screen, now: t,
                                 speed: 850, accelerationBoost: 0.25)
            t += 0.02
        }
        XCTAssertTrue(emitter.isEmpty, "Moderate UI cursor speeds must not trigger fast-motion comets")
    }

    func testDisplayChangeReducedMotionAndCapsKeepEmitterBounded() {
        var emitter = NeonLightFlashEmitter()
        for i in 0..<40 {
            let x = 200 + CGFloat(i % 2 == 0 ? 0 : 120)
            let y = 300 + CGFloat(i) * 14
            emitter.recordMotion(position: CGPoint(x: x, y: y), visibleFrame: screen,
                                 now: 1.0 + Double(i) * 0.02, speed: 2400, accelerationBoost: 0.7)
        }
        XCTAssertFalse(emitter.isEmpty)
        XCTAssertLessThanOrEqual(emitter.activeFlashes(relativeTo: .zero, now: 1.82).count,
                                 NeonLightFlashEmitter.maxFlashes)
        XCTAssertLessThanOrEqual(emitter.activeSparks(relativeTo: .zero, now: 1.82).count,
                                 NeonLightFlashEmitter.maxSparks)

        // Switching display resets cleanly
        let external = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
        emitter.recordMotion(position: CGPoint(x: -500, y: 400), visibleFrame: external,
                             now: 1.85, speed: 2200, accelerationBoost: 0.7)
        XCTAssertTrue(emitter.isEmpty)

        // Reduced motion suppresses all effects
        emitter.recordMotion(position: CGPoint(x: -400, y: 400), visibleFrame: external,
                             now: 1.90, speed: 2600, accelerationBoost: 0.9, reducedMotion: true)
        XCTAssertTrue(emitter.isEmpty)
    }

    func testBraidedFilamentsWeaveCounterPhaseAndPinToZeroAtHeadAndTail() {
        let edge = [CGPoint(x: 14, y: 14), CGPoint(x: 18, y: 6)]
        var nodes: [NeonCursorTrail.RenderPoint] = []
        for i in 0...20 {
            let u = CGFloat(i) / 20
            nodes.append(NeonCursorTrail.RenderPoint(
                offset: CGPoint(x: u * 180, y: 0),
                edge: edge,
                alpha: u * 0.85,
                arcFraction: u
            ))
        }

        let strands = NeonRibbonWeave.braidedFilaments(along: nodes, phase: 1.25, intensity: 1.0)
        XCTAssertEqual(strands.count, 2, "Must generate two counter-weaving flying silk strands")
        XCTAssertEqual(strands[0].count, nodes.count)
        XCTAssertEqual(strands[1].count, nodes.count)

        let centerY = (edge[0].y + edge[1].y) * 0.5
        XCTAssertEqual(strands[0].first!.point.y, centerY, accuracy: 0.05)
        XCTAssertEqual(strands[0].last!.point.y, centerY, accuracy: 0.05)

        let maxOffset0 = strands[0].map { abs($0.point.y - centerY) }.max() ?? 0
        XCTAssertGreaterThan(maxOffset0, 3.0, "Braided strands must visibly weave across the trail")
        let midIdx = nodes.count / 2
        let dy0 = strands[0][midIdx].point.y - centerY
        let dy1 = strands[1][midIdx].point.y - centerY
        XCTAssertLessThan(dy0 * dy1, 0.01, "Paired strands must oppose/counter-weave across centerline")

        // Low-intensity slow motion stays clean without weaving filaments
        XCTAssertTrue(NeonRibbonWeave.braidedFilaments(along: nodes, phase: 1.25, intensity: 0.2).isEmpty,
                      "Slow everyday cursor movement must not spawn weaving strands")
    }

    func testBriskSweepEmitsRotatedMiniCursorSparks() {
        var emitter = NeonLightFlashEmitter()

        // Straight brisk sweep (~1220 pt/s, above minSweepSparkSpeed=1120 and below old 1450 / whip thresholds)
        var t = 1.0
        for step in 0..<12 {
            let p = CGPoint(x: 200 + CGFloat(step) * 20, y: 420)
            emitter.recordMotion(position: p, visibleFrame: screen, now: t,
                                 speed: 1220, accelerationBoost: 0.15)
            t += 0.016
        }

        let initialSparks = emitter.activeSparks(relativeTo: .zero, now: t)
        XCTAssertGreaterThanOrEqual(initialSparks.count, 2,
                                    "Brisk sweeps above 1120 pt/s must emit periodic mini-cursor sparks")
        XCTAssertTrue(initialSparks.allSatisfy { $0.rotation.isFinite })
        XCTAssertTrue(emitter.activeFlashes(relativeTo: .zero, now: t).isEmpty,
                      "Straight brisk sweeps below whip speed must not spam anamorphic flashes")

        // Advance time and verify spark rotation evolves via velocity curl + spin
        emitter.advance(now: t + 0.045)
        let spunSparks = emitter.activeSparks(relativeTo: .zero, now: t + 0.045)
        XCTAssertFalse(spunSparks.isEmpty)
        XCTAssertTrue(zip(initialSparks, spunSparks).contains { abs($0.rotation - $1.rotation) > 0.01 },
                      "Mini-cursor sparks must rotate smoothly over their lifetime")

        // Backwards-compatible Spark initializer defaults rotation to 0
        let defaultSpark = NeonLightFlashEmitter.Spark(
            position: .zero, previousPosition: .zero, alpha: 1, hue: 0.5, size: 1.5
        )
        XCTAssertEqual(defaultSpark.rotation, 0)
    }
}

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

    func testWorldAnchoredBraidedFilamentsStayStationaryWhileCursorMovesAndFades() {
        var trail = NeonCursorTrail()
        let edge = [CGPoint(x: -10, y: 0), CGPoint(x: 10, y: 0)]
        let dt = 1.0 / 60.0

        // Fast horizontal sweep from x=100 to x=460 (~2400 pt/s, 9 steps of 40 pt)
        var t = 1.0
        for step in 0...9 {
            trail.record(position: CGPoint(x: 100 + CGFloat(step) * 40, y: 400),
                         edge: edge, visibleFrame: screen, now: t)
            t += dt
        }
        let tInitial = t - dt

        func worldFilamentPoint(nearWorldX targetX: CGFloat, origin: CGPoint, at now: TimeInterval, phase: TimeInterval) -> (point: CGPoint, alpha: CGFloat)? {
            let rendered = trail.renderPoints(relativeTo: origin, now: now)
            let strands = NeonRibbonWeave.braidedFilaments(along: rendered, phase: phase, intensity: 1.0)
            guard let strand0 = strands.first, strand0.count == rendered.count else { return nil }
            var bestIdx: Int?
            var bestErr = CGFloat.greatestFiniteMagnitude
            for i in rendered.indices {
                let wx = rendered[i].offset.x + origin.x
                let err = abs(wx - targetX)
                if err < bestErr {
                    bestErr = err
                    bestIdx = i
                }
            }
            guard let idx = bestIdx, bestErr < 3.0 else { return nil }
            let fp = strand0[idx]
            return (CGPoint(x: fp.point.x + origin.x, y: fp.point.y + origin.y), fp.alpha)
        }

        // Pick a wave crest well away from both stroke start and live head (x ≈ 400 -> s ≈ 300 pt, |sin(300*0.058)| ≈ 0.99)
        let originA = CGPoint(x: 420, y: 400)
        guard let initial = worldFilamentPoint(nearWorldX: 400, origin: originA, at: tInitial, phase: 1.0) else {
            return XCTFail("Expected braided filament near x=400")
        }
        XCTAssertGreaterThan(abs(initial.point.y - 400), 2.5,
                             "Fast sweep must paint a clearly displaced wave crest at x=400")

        // 1) Keep sweeping further right to x=540 (pruning old tail nodes, shifting panel origin, advancing phase)
        for step in 10...11 {
            trail.record(position: CGPoint(x: 100 + CGFloat(step) * 40, y: 400),
                         edge: edge, visibleFrame: screen, now: 1.0 + Double(step) * dt)
        }
        let tMoved = 1.0 + 11 * dt
        let originB = CGPoint(x: 520, y: 400)
        guard let afterMove = worldFilamentPoint(nearWorldX: 400, origin: originB, at: tMoved, phase: 3.7) else {
            return XCTFail("Expected braided filament to remain alive at x=400 after continued motion")
        }
        XCTAssertEqual(afterMove.point.x, initial.point.x, accuracy: 0.05,
                       "Painted wave X coordinate must stay anchored in screen space as cursor moves ahead")
        XCTAssertEqual(afterMove.point.y, initial.point.y, accuracy: 0.05,
                       "Painted wave Y crest must NOT slide along behind the cursor or oscillate with phase")

        // 2) Stop cursor and let trail fade in place -> world position stays frozen while alpha decays
        let stopPos = CGPoint(x: 540, y: 400)
        for step in 1...2 {
            trail.advance(to: stopPos, edge: edge, visibleFrame: screen, now: tMoved + Double(step) * dt)
        }
        let tFade = tMoved + 2 * dt
        guard let whileFading = worldFilamentPoint(nearWorldX: 400, origin: originB, at: tFade, phase: 9.4) else {
            return XCTFail("Expected braided filament to remain visible while fading at rest")
        }
        XCTAssertEqual(whileFading.point.x, initial.point.x, accuracy: 0.05,
                       "Wave must stay fixed in place while fading after cursor stops")
        XCTAssertEqual(whileFading.point.y, initial.point.y, accuracy: 0.05,
                       "Wave amplitude must NOT collapse flat while fading after cursor stops")
        XCTAssertLessThan(whileFading.alpha, afterMove.alpha,
                          "Wave alpha must fade smoothly alongside the rest of the trail")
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

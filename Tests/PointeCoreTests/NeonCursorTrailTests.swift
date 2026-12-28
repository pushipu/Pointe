import XCTest
@testable import PointeCore

final class NeonCursorTrailTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
    private let arrowEdge: [CGPoint] = [
        CGPoint(x: 1, y: -1), CGPoint(x: 3, y: -3), CGPoint(x: 5, y: -5),
        CGPoint(x: 7, y: -7), CGPoint(x: 9, y: -9), CGPoint(x: 9, y: -11),
        CGPoint(x: 6, y: -12), CGPoint(x: 7, y: -14), CGPoint(x: 8, y: -16),
    ]
    private let iBeamEdge: [CGPoint] = [
        CGPoint(x: 2, y: 6), CGPoint(x: 1, y: 5), CGPoint(x: 1, y: 3),
        CGPoint(x: 1, y: 1), CGPoint(x: 1, y: 0), CGPoint(x: 1, y: -1),
        CGPoint(x: 1, y: -3), CGPoint(x: 1, y: -5), CGPoint(x: 2, y: -6),
    ]

    func testFastFlickDoesNotResetWhileTeleportAndDisplayChangeDo() {
        var trail = NeonCursorTrail()
        trail.record(position: CGPoint(x: 100, y: 300), edge: arrowEdge, visibleFrame: screen, now: 1.0)
        // 250 pt in one frame (well above the old 96 pt cutoff, below 600 pt teleport guard)
        trail.record(position: CGPoint(x: 350, y: 300), edge: arrowEdge, visibleFrame: screen, now: 1.016)
        XCTAssertFalse(trail.isEmpty, "A 250 pt flick must produce a continuous trail instead of resetting")
        let points = trail.renderPoints(relativeTo: CGPoint(x: 350, y: 300), now: 1.016)
        XCTAssertGreaterThan(points.count, 10)

        // True teleport > 600 pt resets cleanly
        trail.record(position: CGPoint(x: 1050, y: 300), edge: arrowEdge, visibleFrame: screen, now: 1.032)
        XCTAssertTrue(trail.isEmpty, "A > 600 pt jump must reset the trail")

        // Resume, then display change resets
        trail.record(position: CGPoint(x: 1070, y: 300), edge: arrowEdge, visibleFrame: screen, now: 1.048)
        XCTAssertFalse(trail.isEmpty)
        let external = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
        trail.record(position: CGPoint(x: -100, y: 300), edge: arrowEdge, visibleFrame: external, now: 1.064)
        XCTAssertTrue(trail.isEmpty, "Changing display must clear the trail")

        // Time gap >= 0.25 s resets
        trail.record(position: CGPoint(x: -80, y: 300), edge: arrowEdge, visibleFrame: external, now: 1.080)
        XCTAssertFalse(trail.isEmpty)
        trail.record(position: CGPoint(x: -60, y: 300), edge: arrowEdge, visibleFrame: external, now: 1.40)
        XCTAssertTrue(trail.isEmpty, "A >= 0.25 s input gap must reset instead of bridging stale motion")

        // Reduced motion and NaN reset
        trail.record(position: CGPoint(x: -40, y: 300), edge: arrowEdge, visibleFrame: external, now: 1.416)
        XCTAssertFalse(trail.isEmpty)
        trail.record(position: CGPoint(x: -20, y: 300), edge: arrowEdge, visibleFrame: external, now: 1.432, reducedMotion: true)
        XCTAssertTrue(trail.isEmpty)
        trail.record(position: CGPoint(x: CGFloat.nan, y: 300), edge: arrowEdge, visibleFrame: external, now: 1.448)
        XCTAssertTrue(trail.isEmpty)
    }

    func testSpeedAndAccelerationStretchTargetLength() {
        var slow = NeonCursorTrail()
        var fast = NeonCursorTrail()
        let dt = 1.0 / 60.0
        for step in 0...15 {
            let t = Double(step) * dt
            // Slow precision aiming: ~60 pt/s (1 pt per 60Hz frame)
            slow.record(position: CGPoint(x: 100 + CGFloat(step) * 1.0, y: 300), edge: arrowEdge, visibleFrame: screen, now: t)
            // Fast sweep: ~2400 pt/s (40 pt per 60Hz frame)
            fast.record(position: CGPoint(x: 100 + CGFloat(step) * 40.0, y: 300), edge: arrowEdge, visibleFrame: screen, now: t)
        }
        let endTime = 15.0 * dt
        slow.advance(to: CGPoint(x: 115, y: 300), edge: arrowEdge, visibleFrame: screen, now: endTime)
        fast.advance(to: CGPoint(x: 700, y: 300), edge: arrowEdge, visibleFrame: screen, now: endTime)

        XCTAssertLessThan(slow.targetLength, 30, "Slow precision aiming should keep a short unobtrusive trail")
        XCTAssertGreaterThan(fast.targetLength, 200, "Fast sweep should stretch the trail dramatically")
        XCTAssertLessThanOrEqual(fast.targetLength, NeonCursorTrail.maxLength + 0.5,
                                 "Trail length must remain bounded inside the anchored panel")

        let slowSpan = spanLength(slow.renderPoints(relativeTo: CGPoint(x: 115, y: 300), now: endTime))
        let fastSpan = spanLength(fast.renderPoints(relativeTo: CGPoint(x: 700, y: 300), now: endTime))
        XCTAssertLessThan(slowSpan, 30)
        XCTAssertGreaterThan(fastSpan, slowSpan * 6, "Fast sweep should visibly outstretch slow aiming")

        // Verify strong progressive contrast across medium everyday (~780 pt/s) and whip (~3600 pt/s) tiers.
        var medium = NeonCursorTrail()
        var whip = NeonCursorTrail()
        for step in 0...15 {
            let t = Double(step) * dt
            medium.record(position: CGPoint(x: 100 + CGFloat(step) * 13.0, y: 300), edge: arrowEdge, visibleFrame: screen, now: t)
            whip.record(position: CGPoint(x: 100 + CGFloat(step) * 60.0, y: 300), edge: arrowEdge, visibleFrame: screen, now: t)
        }
        XCTAssertGreaterThan(medium.targetLength, slow.targetLength * 2.5)
        XCTAssertGreaterThan(fast.targetLength, medium.targetLength * 2.5)
        XCTAssertGreaterThan(whip.targetLength, fast.targetLength + 50,
                             "Whip-speed motion should keep stretching well beyond a fast sweep")
        XCTAssertLessThanOrEqual(whip.targetLength, NeonCursorTrail.maxLength + 0.5)

        // Sharp acceleration spike produces a measurable boost above steady low speed
        var burst = NeonCursorTrail()
        for step in 0...6 {
            let t = Double(step) * dt
            burst.record(position: CGPoint(x: 100 + CGFloat(step) * 2, y: 300), edge: arrowEdge, visibleFrame: screen, now: t)
        }
        let beforeBoost = burst.accelerationBoost
        burst.record(position: CGPoint(x: 112 + 45, y: 300), edge: arrowEdge, visibleFrame: screen, now: 7 * dt)
        XCTAssertGreaterThan(burst.accelerationBoost, beforeBoost + 0.1, "Sudden acceleration must build acceleration boost")
    }

    func testVelocityDecayIsIndependentOfRefreshRate() {
        var sixty = NeonCursorTrail()
        var oneTwenty = NeonCursorTrail()
        // Prime both identically with one fast movement
        sixty.record(position: CGPoint(x: 100, y: 300), edge: arrowEdge, visibleFrame: screen, now: 0)
        oneTwenty.record(position: CGPoint(x: 100, y: 300), edge: arrowEdge, visibleFrame: screen, now: 0)
        sixty.record(position: CGPoint(x: 140, y: 300), edge: arrowEdge, visibleFrame: screen, now: 1.0 / 60.0)
        oneTwenty.record(position: CGPoint(x: 140, y: 300), edge: arrowEdge, visibleFrame: screen, now: 1.0 / 60.0)

        let rest = CGPoint(x: 140, y: 300)
        for i in 1...6 {
            sixty.advance(to: rest, edge: arrowEdge, visibleFrame: screen, now: Double(1 + i) / 60.0)
        }
        for i in 1...12 {
            oneTwenty.advance(to: rest, edge: arrowEdge, visibleFrame: screen, now: 1.0 / 60.0 + Double(i) / 120.0)
        }
        XCTAssertEqual(sixty.smoothedSpeed, oneTwenty.smoothedSpeed, accuracy: 2.0)
        XCTAssertEqual(sixty.accelerationBoost, oneTwenty.accelerationBoost, accuracy: 0.02)
        XCTAssertEqual(sixty.targetLength, oneTwenty.targetLength, accuracy: 2.0)
    }

    func testInterpolatedTimestampsPeelTailSmoothlyAfterStop() {
        var trail = NeonCursorTrail()
        let start = CGPoint(x: 100, y: 300)
        let end = CGPoint(x: 220, y: 300)
        trail.record(position: start, edge: arrowEdge, visibleFrame: screen, now: 1.0)
        trail.record(position: end, edge: arrowEdge, visibleFrame: screen, now: 1.05)

        let timestamps = trail.nodes.map(\.timestamp)
        XCTAssertGreaterThan(timestamps.count, 10)
        for pair in zip(timestamps, timestamps.dropFirst()) {
            XCTAssertGreaterThan(pair.1, pair.0, "Sub-stepped nodes must have strictly increasing interpolated timestamps")
        }

        // Advancing time after stopping monotonically shrinks the visible span until fully settled
        var previousSpan = spanLength(trail.renderPoints(relativeTo: end, now: 1.05))
        var shrunkSteps = 0
        for step in 1...30 {
            let t = 1.05 + Double(step) * 0.02
            trail.advance(to: end, edge: arrowEdge, visibleFrame: screen, now: t)
            let span = spanLength(trail.renderPoints(relativeTo: end, now: t))
            XCTAssertLessThanOrEqual(span, previousSpan + 0.01)
            if span < previousSpan - 1 { shrunkSteps += 1 }
            previousSpan = span
        }
        XCTAssertGreaterThanOrEqual(shrunkSteps, 2, "Tail should peel away gradually instead of expiring in one lump")
        XCTAssertTrue(trail.isEmpty, "Trail must settle cleanly to empty so CADisplayLink can pause")
    }

    func testCursorEdgeChangePreservesExistingNodesWithOriginalEdge() {
        var trail = NeonCursorTrail()
        trail.record(position: CGPoint(x: 100, y: 300), edge: arrowEdge, visibleFrame: screen, now: 1.0)
        trail.record(position: CGPoint(x: 150, y: 300), edge: arrowEdge, visibleFrame: screen, now: 1.016)
        let arrowCount = trail.nodes.count
        XCTAssertGreaterThan(arrowCount, 5)

        // System cursor changes to I-beam mid-flick
        trail.record(position: CGPoint(x: 200, y: 300), edge: iBeamEdge, visibleFrame: screen, now: 1.032)
        let rendered = trail.renderPoints(relativeTo: CGPoint(x: 200, y: 300), now: 1.032)
        XCTAssertTrue(rendered.contains { $0.edge == arrowEdge }, "Earlier segments must keep their original arrow edge")
        XCTAssertTrue(rendered.contains { $0.edge == iBeamEdge }, "Newer segments must carry the new I-beam edge")

        // Empty edge (e.g., transient nil while idle) decays existing nodes without crashing or wiping instantly
        trail.advance(to: CGPoint(x: 200, y: 300), edge: [], visibleFrame: screen, now: 1.048)
        XCTAssertFalse(trail.isEmpty)
    }

    func testCurvedMotionFadesSmoothlyFromZeroAtTailTipToHead() {
        var trail = NeonCursorTrail()
        let dt = 1.0 / 60.0
        // Draw a 90-degree curve
        let waypoints: [CGPoint] = [
            CGPoint(x: 100, y: 300),
            CGPoint(x: 145, y: 300),
            CGPoint(x: 185, y: 315),
            CGPoint(x: 205, y: 355),
            CGPoint(x: 205, y: 405),
        ]
        for (i, pt) in waypoints.enumerated() {
            trail.record(position: pt, edge: arrowEdge, visibleFrame: screen, now: Double(i) * dt)
        }
        let endTime = Double(waypoints.count - 1) * dt
        let head = waypoints.last!
        let points = trail.renderPoints(relativeTo: head, now: endTime)
        XCTAssertGreaterThan(points.count, 20)
        XCTAssertEqual(points.first?.arcFraction ?? 1, 0, accuracy: 0.001)
        XCTAssertEqual(points.first?.alpha ?? 1, 0, accuracy: 0.001, "Tail tip must dissolve cleanly to zero alpha")
        XCTAssertEqual(points.last?.arcFraction ?? 0, 1, accuracy: 0.001)
        XCTAssertGreaterThan(points.last?.alpha ?? 0, 0.35)
        // Alpha should rise monotonically along the freshly drawn curve
        for pair in zip(points, points.dropFirst()) {
            XCTAssertGreaterThanOrEqual(pair.1.alpha + 0.001, pair.0.alpha)
        }
    }

    func testFirstFastFlickAfterRestingWithAdvanceProducesTrailImmediately() {
        var trail = NeonCursorTrail()
        let rest = CGPoint(x: 300, y: 300)
        trail.record(position: rest, edge: arrowEdge, visibleFrame: screen, now: 1.0)
        // Simulate idle 15 Hz timer calling advance() for 0.6 seconds while pointer stays at rest
        for step in 1...9 {
            trail.advance(to: rest, edge: arrowEdge, visibleFrame: screen, now: 1.0 + Double(step) * (1.0 / 15.0))
        }
        // First fast flick right out of rest (180 pt in 16 ms) must NOT be discarded as a stale >0.25s gap
        let flickTime = 1.6 + 1.0 / 60.0
        let flickEnd = CGPoint(x: 480, y: 300)
        trail.record(position: flickEnd, edge: arrowEdge, visibleFrame: screen, now: flickTime)
        XCTAssertFalse(trail.isEmpty, "First fast flick out of continuous idle must immediately produce trail nodes")
        let rendered = trail.renderPoints(relativeTo: flickEnd, now: flickTime)
        XCTAssertGreaterThan(rendered.count, 10)
        XCTAssertGreaterThan(rendered.last?.alpha ?? 0, 0.35)
    }

    func testTrailPanelAnchorStaysStationaryForLocalMotionAndRecentersBeforeClipping() {
        var anchor = NeonTrailPanelAnchor()
        let start = CGPoint(x: 500, y: 400)
        let firstCenter = anchor.center(for: start)
        XCTAssertEqual(firstCenter, start)

        // Spinning a 65 pt circle around start must NOT move the trail panel at all.
        for i in 0...36 {
            let angle = CGFloat(i) / 36 * 2 * .pi
            let pt = CGPoint(x: start.x + cos(angle) * 65, y: start.y + sin(angle) * 65)
            XCTAssertEqual(anchor.center(for: pt), firstCenter,
                           "Local circular motion must keep the trail panel stationary")
        }

        // Sweeping beyond the recenter radius recenters on the cursor so a stretched trail never clips.
        let far = CGPoint(x: start.x + 140, y: start.y)
        let recentered = anchor.center(for: far)
        XCTAssertEqual(recentered, far)

        // Panel size must accommodate safeRadius + maxTrailLength + cursor margin on both sides.
        let halfSize = NeonTrailPanelAnchor.panelSize / 2
        XCTAssertGreaterThanOrEqual(halfSize, NeonTrailPanelAnchor.recenterRadius + NeonCursorTrail.maxLength + 20)

        anchor.reset()
        XCTAssertEqual(anchor.center(for: CGPoint(x: -400, y: 200)), CGPoint(x: -400, y: 200))
    }

    func testTrailPanelAnchorSnapsFractionalCoordinatesAndClampsInsideMultiDisplayFrames() {
        var anchor = NeonTrailPanelAnchor()
        let snapped = anchor.center(for: CGPoint(x: 1234.73, y: 602.18))
        XCTAssertEqual(snapped, CGPoint(x: 1235, y: 602),
                       "Fractional emitter offsets must snap to integral centers so setFrameOrigin never churns")
        // Small motion inside recenterRadius keeps the exact integral center.
        XCTAssertEqual(anchor.center(for: CGPoint(x: 1270.4, y: 630.9)), snapped)

        // Primary 4K display (0..2560 x 0..1440): near left/right seams clamps strictly inside display.
        let primary = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        let leftFrame = NeonTrailPanelAnchor.panelFrame(forCenter: CGPoint(x: 120, y: 720), in: primary)
        XCTAssertTrue(primary.contains(leftFrame), "Left-edge trail panel must stay on primary display: \(leftFrame)")
        XCTAssertEqual(leftFrame.minX, 0)
        XCTAssertEqual(leftFrame.minX.rounded(), leftFrame.minX)
        XCTAssertEqual(leftFrame.minY.rounded(), leftFrame.minY)

        let rightFrame = NeonTrailPanelAnchor.panelFrame(forCenter: CGPoint(x: 2490, y: 720), in: primary)
        XCTAssertTrue(primary.contains(rightFrame), "Right-edge trail panel must not straddle adjacent display: \(rightFrame)")
        XCTAssertEqual(rightFrame.maxX, 2560)

        // Negative-origin portrait external monitor (-1440..-0 x -460..2100).
        let externalLeft = CGRect(x: -1440, y: -460, width: 1440, height: 2560)
        let extFrame = NeonTrailPanelAnchor.panelFrame(forCenter: CGPoint(x: -30, y: 500), in: externalLeft)
        XCTAssertTrue(externalLeft.contains(extFrame), "External portrait panel must clamp inside negative-origin screen: \(extFrame)")
        XCTAssertEqual(extFrame.maxX, 0)

        // Compact 13" display (1280x800, height < 960): clamps X cleanly without invalidating Y.
        let compact = CGRect(x: 0, y: 0, width: 1280, height: 800)
        let compactFrame = NeonTrailPanelAnchor.panelFrame(forCenter: CGPoint(x: 100, y: 400), in: compact)
        XCTAssertEqual(compactFrame.minX, 0)
        XCTAssertEqual(compactFrame.width, NeonTrailPanelAnchor.panelSize)
        XCTAssertEqual(compactFrame.height, NeonTrailPanelAnchor.panelSize)
    }

    private func spanLength(_ points: [NeonCursorTrail.RenderPoint]) -> CGFloat {
        guard points.count >= 2 else { return 0 }
        var total: CGFloat = 0
        for pair in zip(points, points.dropFirst()) {
            total += hypot(pair.1.offset.x - pair.0.offset.x, pair.1.offset.y - pair.0.offset.y)
        }
        return total
    }
}

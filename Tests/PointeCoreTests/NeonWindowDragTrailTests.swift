import XCTest
@testable import PointeCore

final class NeonWindowDragTrailTests: XCTestCase {
    func testQuartzToAppKitRectConversionAcrossPrimaryAndExternalMonitors() {
        let primaryMaxY: CGFloat = 982

        // Window 38pt below top of primary display in Quartz (top-left origin).
        let primaryQuartz = CGRect(x: 100, y: 38, width: 600, height: 400)
        let primaryAppKit = NeonWindowDragTracker.appKitRect(fromQuartz: primaryQuartz, primaryScreenMaxY: primaryMaxY)
        XCTAssertEqual(primaryAppKit, CGRect(x: 100, y: 544, width: 600, height: 400))

        // External display stacked above primary (Quartz y = -1080 at top).
        let aboveQuartz = CGRect(x: 120, y: -1080, width: 500, height: 300)
        let aboveAppKit = NeonWindowDragTracker.appKitRect(fromQuartz: aboveQuartz, primaryScreenMaxY: primaryMaxY)
        XCTAssertEqual(aboveAppKit, CGRect(x: 120, y: 1762, width: 500, height: 300))

        // External display to the left with negative AppKit Y offset (-120..960 -> Quartz top y = 22).
        let leftQuartz = CGRect(x: -1800, y: 22, width: 700, height: 450)
        let leftAppKit = NeonWindowDragTracker.appKitRect(fromQuartz: leftQuartz, primaryScreenMaxY: primaryMaxY)
        XCTAssertEqual(leftAppKit, CGRect(x: -1800, y: 510, width: 700, height: 450))
    }

    func testTrackerDetectsWindowDragRejectsResizeAndIgnoresStaticClicks() {
        let window = NeonWindowDragTracker.WindowSnapshot(
            windowID: 42, layer: 0, frame: CGRect(x: 200, y: 300, width: 640, height: 480),
            ownerPID: 1234, alpha: 1.0
        )

        // 1. Selecting text inside a stationary window must never activate a drag.
        var staticTracker = NeonWindowDragTracker()
        staticTracker.beginPress(pointer: CGPoint(x: 350, y: 500), candidate: window, now: 1.0)
        XCTAssertFalse(staticTracker.isDragging)
        let staticUpdate = staticTracker.updateDrag(pointer: CGPoint(x: 450, y: 505),
                                                    observedFrame: window.frame, now: 1.05)
        XCTAssertNil(staticUpdate)
        XCTAssertFalse(staticTracker.isDragging)

        // 2. Resizing the window (size changes) must reject cleanly and never emit trail frames.
        var resizeTracker = NeonWindowDragTracker()
        resizeTracker.beginPress(pointer: CGPoint(x: 840, y: 300), candidate: window, now: 1.0)
        let resizedFrame = CGRect(x: 200, y: 260, width: 680, height: 520)
        XCTAssertNil(resizeTracker.updateDrag(pointer: CGPoint(x: 880, y: 260),
                                              observedFrame: resizedFrame, now: 1.04))
        XCTAssertFalse(resizeTracker.isDragging)
        // Subsequent moves stay rejected for this press.
        XCTAssertNil(resizeTracker.updateDrag(pointer: CGPoint(x: 900, y: 250),
                                              observedFrame: resizedFrame.offsetBy(dx: 10, dy: 0), now: 1.08))
        XCTAssertFalse(resizeTracker.isDragging)

        // 3. Moving the window with constant size confirms drag and tracks pointer synchronously.
        var dragTracker = NeonWindowDragTracker()
        dragTracker.beginPress(pointer: CGPoint(x: 420, y: 760), candidate: window, now: 2.0)
        let movedFirst = window.frame.offsetBy(dx: 14, dy: -8)
        let firstEmission = dragTracker.updateDrag(pointer: CGPoint(x: 434, y: 752),
                                                   observedFrame: movedFirst, now: 2.02)
        XCTAssertTrue(dragTracker.isDragging)
        XCTAssertEqual(dragTracker.activeWindowID, 42)
        XCTAssertEqual(firstEmission?.seedFrame, window.frame)
        XCTAssertEqual(firstEmission?.currentFrame, movedFirst)

        // When WindowServer lags 1 frame behind the pointer, predicted frame still matches pointer immediately.
        let predicted = dragTracker.updateDrag(pointer: CGPoint(x: 474, y: 732),
                                               observedFrame: movedFirst, now: 2.032)
        XCTAssertEqual(predicted?.currentFrame.origin.x ?? 0, 254, accuracy: 0.5)
        XCTAssertEqual(predicted?.currentFrame.origin.y ?? 0, 272, accuracy: 0.5)

        // If observed frame stays genuinely clamped (e.g. menu bar stops Y) for >= 45ms, tracker reconciles.
        let clamped = CGRect(x: 254, y: 470, width: 640, height: 480)
        _ = dragTracker.updateDrag(pointer: CGPoint(x: 474, y: 950), observedFrame: clamped, now: 2.05)
        let reconciled = dragTracker.updateDrag(pointer: CGPoint(x: 474, y: 990), observedFrame: clamped, now: 2.11)
        XCTAssertEqual(reconciled?.currentFrame.origin.y ?? 0, 470, accuracy: 1.0,
                       "Clamped window must not drift above the menu bar when pointer keeps moving")

        dragTracker.endPress()
        XCTAssertFalse(dragTracker.isDragging)
    }

    func testTrackerIgnoresTinyInvisibleAndHighLayerWindows() {
        var tracker = NeonWindowDragTracker()
        let tiny = NeonWindowDragTracker.WindowSnapshot(
            windowID: 1, layer: 0, frame: CGRect(x: 100, y: 100, width: 40, height: 40), ownerPID: 1, alpha: 1
        )
        tracker.beginPress(pointer: CGPoint(x: 120, y: 120), candidate: tiny, now: 1.0)
        XCTAssertNil(tracker.armedWindowID)

        let invisible = NeonWindowDragTracker.WindowSnapshot(
            windowID: 2, layer: 0, frame: CGRect(x: 100, y: 100, width: 400, height: 300), ownerPID: 1, alpha: 0.01
        )
        tracker.beginPress(pointer: CGPoint(x: 200, y: 200), candidate: invisible, now: 1.0)
        XCTAssertNil(tracker.armedWindowID)

        let menuBar = NeonWindowDragTracker.WindowSnapshot(
            windowID: 3, layer: 1000, frame: CGRect(x: 0, y: 950, width: 1512, height: 32), ownerPID: 1, alpha: 1
        )
        tracker.beginPress(pointer: CGPoint(x: 300, y: 960), candidate: menuBar, now: 1.0)
        XCTAssertNil(tracker.armedWindowID)
    }

    func testTrailStretchesWithVelocityInterpolatesSmoothlyAndFadesAfterRelease() {
        let size = CGSize(width: 600, height: 400)

        // Slow drag -> compact trail
        var slowTrail = NeonWindowDragTrail()
        for step in 0...15 {
            let frame = CGRect(origin: CGPoint(x: 100 + CGFloat(step) * 3, y: 200), size: size)
            slowTrail.record(frame: frame, now: 1.0 + Double(step) * 0.016)
        }
        let slowLength = slowTrail.targetLength

        // Fast curved drag -> long luminous trail
        var fastTrail = NeonWindowDragTrail()
        for step in 0...15 {
            let x = 100 + CGFloat(step) * 34
            let y = 200 + sin(CGFloat(step) * 0.35) * 45
            fastTrail.record(frame: CGRect(origin: CGPoint(x: x, y: y), size: size),
                             now: 1.0 + Double(step) * 0.016)
        }
        XCTAssertGreaterThan(fastTrail.targetLength, slowLength * 2.0,
                             "Fast window drag must produce a substantially longer neon wake than slow drag")

        let render = fastTrail.renderSamples(at: 1.24)
        XCTAssertGreaterThan(render.count, 10, "Catmull-Rom interpolation must generate smooth dense samples")
        XCTAssertLessThan(render.first!.alpha, render.last!.alpha,
                          "Trail alpha must fade smoothly toward tail")
        XCTAssertGreaterThan(render.last!.alpha, 0.25)

        // After releasing mouse, trail fades smoothly to empty within ~0.45s
        fastTrail.advance(now: 1.38)
        XCTAssertFalse(fastTrail.isEmpty)
        fastTrail.advance(now: 1.75)
        XCTAssertTrue(fastTrail.isEmpty, "Window trail must dissolve cleanly after drag ends")

        // Reduced motion disables trail completely
        var reducedTrail = NeonWindowDragTrail()
        reducedTrail.record(frame: CGRect(x: 100, y: 100, width: 500, height: 300), now: 1.0, reducedMotion: true)
        reducedTrail.record(frame: CGRect(x: 200, y: 100, width: 500, height: 300), now: 1.02, reducedMotion: true)
        XCTAssertTrue(reducedTrail.isEmpty)
    }

    func testSweptHullCoversAllFourMovementQuadrantsWithPositiveCCWArea() {
        let base = CGRect(x: 100, y: 100, width: 300, height: 200)
        let offsets: [CGPoint] = [
            CGPoint(x: 40, y: 30),    // up-right
            CGPoint(x: -40, y: 30),   // up-left
            CGPoint(x: -40, y: -30),  // down-left
            CGPoint(x: 40, y: -30),   // down-right
            CGPoint(x: 50, y: 0),     // horizontal right
            CGPoint(x: 0, y: -50),    // vertical down
        ]

        for delta in offsets {
            let next = base.offsetBy(dx: delta.x, dy: delta.y)
            let hull = NeonWindowDragTrail.sweptHull(from: base, to: next)
            XCTAssertEqual(hull.count, 6, "Swept hull for offset \(delta) must have 6 CCW vertices")

            // Verify positive CCW signed area via shoelace formula
            var area2: CGFloat = 0
            for idx in hull.indices {
                let p0 = hull[idx]
                let p1 = hull[(idx + 1) % hull.count]
                area2 += p0.x * p1.y - p1.x * p0.y
            }
            XCTAssertGreaterThan(area2, base.width * base.height * 2,
                                 "Swept hull must strictly exceed single window area with CCW winding for \(delta)")

            // Bounding box of hull must match union of both frames
            let expectedUnion = base.union(next)
            let xs = hull.map(\.x)
            let ys = hull.map(\.y)
            XCTAssertEqual(xs.min(), expectedUnion.minX)
            XCTAssertEqual(xs.max(), expectedUnion.maxX)
            XCTAssertEqual(ys.min(), expectedUnion.minY)
            XCTAssertEqual(ys.max(), expectedUnion.maxY)
        }

        XCTAssertTrue(NeonWindowDragTrail.sweptHull(from: base, to: base).isEmpty,
                      "Zero-motion hull must be empty")
    }

    func testSilhouetteCornerWeightsHighlightLateralCornersSmoothly() {
        // Moving strictly up-right (+1, +1): BR and TL are outer lateral corners; TR is leading, BL is trailing.
        let diagWeights = NeonWindowDragTrail.cornerRailWeights(velocity: CGPoint(x: 100, y: 100))
        // Order: BL, BR, TR, TL
        XCTAssertGreaterThan(diagWeights[1], 0.85, "BR must be a strong outer silhouette rail on up-right motion")
        XCTAssertGreaterThan(diagWeights[3], 0.85, "TL must be a strong outer silhouette rail on up-right motion")
        XCTAssertLessThan(diagWeights[0], 0.2, "Trailing BL corner must stay subdued")
        XCTAssertLessThan(diagWeights[2], 0.2, "Leading TR corner must stay subdued")

        // Moving horizontally right (+1, 0): top & bottom corners share moderate balanced rail weight
        let horizWeights = NeonWindowDragTrail.cornerRailWeights(velocity: CGPoint(x: 100, y: 0))
        XCTAssertTrue(horizWeights.allSatisfy { $0 > 0.15 && $0 < 0.75 })
    }

    func testTrailSpansAcrossMultipleDisplaysWithoutResetting() {
        var trail = NeonWindowDragTrail()
        let size = CGSize(width: 500, height: 360)
        // Drag continuously from left external display (x = -350) onto primary display (x = +150)
        for step in 0...10 {
            let x = -350 + CGFloat(step) * 50
            trail.record(frame: CGRect(origin: CGPoint(x: x, y: 200), size: size),
                         now: 5.0 + Double(step) * 0.016)
        }
        let samples = trail.renderSamples(at: 5.16)
        XCTAssertGreaterThanOrEqual(samples.count, 10)
        let bounds = trail.worldBounds(at: 5.16)
        XCTAssertNotNil(bounds)
        XCTAssertLessThan(bounds!.minX, 0, "Multi-monitor drag wake must preserve tail on left screen")
        XCTAssertGreaterThan(bounds!.maxX, 500, "Multi-monitor drag wake must cover head on primary screen")
    }

    func testTrackerRearmsOntoDetachedTabWindowDuringPress() {
        let hostWindow = NeonWindowDragTracker.WindowSnapshot(
            windowID: 100, layer: 0, frame: CGRect(x: 100, y: 200, width: 900, height: 650),
            ownerPID: 55, alpha: 1.0
        )
        let detachedTab = NeonWindowDragTracker.WindowSnapshot(
            windowID: 205, layer: 0, frame: CGRect(x: 320, y: 240, width: 820, height: 600),
            ownerPID: 55, alpha: 1.0
        )

        var tracker = NeonWindowDragTracker()
        tracker.beginPress(pointer: CGPoint(x: 420, y: 820), candidate: hostWindow, now: 1.0)
        // Host window stays still while tearing tab off
        XCTAssertNil(tracker.updateDrag(pointer: CGPoint(x: 440, y: 780),
                                        observedFrame: hostWindow.frame, now: 1.03))
        XCTAssertFalse(tracker.isDragging)

        // Browser spawns detached tab window under pointer -> tracker rearms to new window
        tracker.rearmIfUnmoved(pointer: CGPoint(x: 440, y: 780), candidate: detachedTab, now: 1.04)
        XCTAssertEqual(tracker.armedWindowID, 205)

        // Next drag step moves detached tab -> confirms drag immediately
        let movedTab = detachedTab.frame.offsetBy(dx: 24, dy: -16)
        let emission = tracker.updateDrag(pointer: CGPoint(x: 464, y: 764),
                                          observedFrame: movedTab, now: 1.06)
        XCTAssertTrue(tracker.isDragging)
        XCTAssertEqual(emission?.windowID, 205)
        XCTAssertEqual(emission?.seedFrame, detachedTab.frame)
    }

    func testRoundedSilhouetteTangentsKissExactRoundedCornersAcrossAngles() {
        let rect = CGRect(x: 100, y: 200, width: 300, height: 200)
        let r: CGFloat = 12

        // Horizontal right (1, 0): tangents lie flush on top (maxY = 400) and bottom (minY = 200).
        let horiz = NeonWindowDragTrail.roundedSilhouetteTangents(for: rect, direction: CGPoint(x: 1, y: 0), cornerRadius: r)
        XCTAssertNotNil(horiz)
        XCTAssertEqual(horiz!.left.y, rect.maxY, accuracy: 0.001)
        XCTAssertEqual(horiz!.right.y, rect.minY, accuracy: 0.001)

        // Vertical up (0, 1): tangents lie flush on left (minX = 100) and right (maxX = 400).
        let vert = NeonWindowDragTrail.roundedSilhouetteTangents(for: rect, direction: CGPoint(x: 0, y: 1), cornerRadius: r)
        XCTAssertNotNil(vert)
        XCTAssertEqual(vert!.left.x, rect.minX, accuracy: 0.001)
        XCTAssertEqual(vert!.right.x, rect.maxX, accuracy: 0.001)

        // Diagonal up-right (1, 1): left tangent sits on TL rounded arc, right tangent on BR rounded arc.
        let diag = NeonWindowDragTrail.roundedSilhouetteTangents(for: rect, direction: CGPoint(x: 1, y: 1), cornerRadius: r)
        XCTAssertNotNil(diag)
        let tlCenter = CGPoint(x: rect.minX + r, y: rect.maxY - r)
        let brCenter = CGPoint(x: rect.maxX - r, y: rect.minY + r)
        XCTAssertEqual(hypot(diag!.left.x - tlCenter.x, diag!.left.y - tlCenter.y), r, accuracy: 0.01)
        XCTAssertEqual(hypot(diag!.right.x - brCenter.x, diag!.right.y - brCenter.y), r, accuracy: 0.01)
        // Must sit strictly inside the sharp box corner (no overhang beyond the rounded arc).
        XCTAssertGreaterThan(diag!.left.x, rect.minX + 3.0)
        XCTAssertLessThan(diag!.left.y, rect.maxY - 3.0)
        XCTAssertLessThan(diag!.right.x, rect.maxX - 3.0)
        XCTAssertGreaterThan(diag!.right.y, rect.minY + 3.0)
    }

    func testTrackerRejectsDockLayer20AndLocksOntoMovingWindowBeneathStationaryOverlay() {
        // Real macOS WindowServer always keeps a full-screen Dock window at layer 20 (alpha 1.0)
        // above every normal application window. It must never be eligible for window drag tracking.
        let dockFullScreen = NeonWindowDragTracker.WindowSnapshot(
            windowID: 22602, layer: 20, frame: CGRect(x: 0, y: 0, width: 1728, height: 1117),
            ownerPID: 25497, alpha: 1.0, ownerName: "Dock"
        )
        XCTAssertFalse(NeonWindowDragTracker.isEligible(dockFullScreen),
                       "Full-screen Dock layer-20 window must never intercept window drags")

        let dockAtNormalLayer = NeonWindowDragTracker.WindowSnapshot(
            windowID: 22603, layer: 0, frame: CGRect(x: 0, y: 0, width: 1728, height: 1117),
            ownerPID: 25497, alpha: 1.0, ownerName: "Dock"
        )
        XCTAssertFalse(NeonWindowDragTracker.isEligible(dockAtNormalLayer),
                       "System Dock windows must be excluded regardless of layer")

        // Even if a third-party stationary floating utility window (layer 3) covers Finder (layer 0),
        // multi-candidate arming must lock onto Finder the moment Finder moves.
        let stationaryUtility = NeonWindowDragTracker.WindowSnapshot(
            windowID: 9001, layer: 3, frame: CGRect(x: 0, y: 0, width: 1728, height: 1117),
            ownerPID: 999, alpha: 1.0, ownerName: "ScreenDimmer"
        )
        let finder = NeonWindowDragTracker.WindowSnapshot(
            windowID: 36975, layer: 0, frame: CGRect(x: 439, y: 340, width: 920, height: 492),
            ownerPID: 25503, alpha: 1.0, ownerName: "Finder"
        )

        var tracker = NeonWindowDragTracker()
        tracker.beginPress(pointer: CGPoint(x: 650, y: 810),
                           candidates: [dockFullScreen, stationaryUtility, finder],
                           now: 1.0)
        XCTAssertEqual(tracker.armedWindowIDs, [9001, 36975])

        let movedFinder = finder.frame.offsetBy(dx: 18, dy: -12)
        let emission = tracker.updateDrag(
            pointer: CGPoint(x: 668, y: 798),
            observedFrames: [9001: stationaryUtility.frame, 36975: movedFinder],
            now: 1.02
        )
        XCTAssertTrue(tracker.isDragging)
        XCTAssertEqual(emission?.windowID, 36975, "Tracker must lock onto moving Finder beneath stationary utility window")
        XCTAssertEqual(emission?.seedFrame, finder.frame)
        XCTAssertEqual(emission?.currentFrame, movedFinder)
    }
}

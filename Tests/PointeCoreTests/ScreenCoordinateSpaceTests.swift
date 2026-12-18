import XCTest
@testable import PointeCore

final class ScreenCoordinateSpaceTests: XCTestCase {
    func testRetinaAndDownsampledImageUseActualDimensions() {
        let frame = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        for size in [CGSize(width: 3456, height: 2234), CGSize(width: 1600, height: 1034)] {
            let space = ScreenCoordinateSpace(imageWidth: Int(size.width), imageHeight: Int(size.height), quartzFrame: frame)
            XCTAssertEqual(space.quartzPoint(forImagePoint: CGPoint(x: size.width / 2, y: size.height / 2)),
                           CGPoint(x: 864, y: 558.5))
            XCTAssertEqual(space.quartzPoint(forImagePoint: .zero), .zero)
        }
    }

    func testExternalDisplayWithNegativeOriginDoesNotFlipY() {
        let space = ScreenCoordinateSpace(imageWidth: 800, imageHeight: 1200,
                                         quartzFrame: CGRect(x: -1600, y: -400, width: 1600, height: 2400))
        XCTAssertEqual(space.quartzPoint(forImagePoint: .zero), CGPoint(x: -1600, y: -400))
        XCTAssertEqual(space.quartzPoint(forImagePoint: CGPoint(x: 400, y: 600)), CGPoint(x: -800, y: 800))
        XCTAssertEqual(space.quartzPoint(forImagePoint: CGPoint(x: 799, y: 1199)), CGPoint(x: -2, y: 1998))
    }

    func testOutsideAndNonFinitePointsFailClosed() {
        let space = ScreenCoordinateSpace(imageWidth: 100, imageHeight: 50,
                                         quartzFrame: CGRect(x: 0, y: 0, width: 200, height: 100))
        for point in [CGPoint(x: -1, y: 0), CGPoint(x: 100, y: 0), CGPoint(x: 0, y: 50),
                      CGPoint(x: CGFloat.nan, y: 0), CGPoint(x: 0, y: CGFloat.infinity)] {
            XCTAssertNil(space.quartzPoint(forImagePoint: point))
        }
    }

    func testInvalidGeometryFailsClosed() {
        for frame in [CGRect.zero, CGRect(x: 0, y: 0, width: -1, height: 100),
                      CGRect(x: CGFloat.infinity, y: 0, width: 100, height: 100)] {
            XCTAssertNil(ScreenCoordinateSpace(imageWidth: 100, imageHeight: 50, quartzFrame: frame)
                .quartzPoint(forImagePoint: .zero))
        }
        XCTAssertNil(ScreenCoordinateSpace(imageWidth: 0, imageHeight: 50,
                                           quartzFrame: CGRect(x: 0, y: 0, width: 100, height: 50))
            .quartzPoint(forImagePoint: .zero))
    }
}

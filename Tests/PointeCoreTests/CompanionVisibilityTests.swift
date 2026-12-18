import AppKit
import XCTest
@testable import PointeCore

final class CompanionVisibilityTests: XCTestCase {
    func testActualHiddenSignalWinsOverVisibleImage() {
        XCTAssertFalse(CompanionVisibility.shouldShow(systemVisible: false, imageVisible: true))
        XCTAssertFalse(CompanionVisibility.shouldShow(systemVisible: false, imageVisible: nil))
    }

    func testTransparentCursorIsHiddenEvenIfNativeFlagSaysVisible() {
        XCTAssertFalse(CompanionVisibility.shouldShow(systemVisible: true, imageVisible: false))
        XCTAssertFalse(CompanionVisibility.shouldShow(systemVisible: nil, imageVisible: false))
    }

    func testUnknownIsNotEvidenceOfHiddenCursor() {
        for native: Bool? in [nil, true] {
            for image: Bool? in [nil, true] {
                XCTAssertTrue(CompanionVisibility.shouldShow(systemVisible: native, imageVisible: image))
            }
        }
    }

    func testVisibleSamplesNeverExpireAndRestorationNeedsNoMovement() {
        for _ in 0..<1000 {
            XCTAssertTrue(CompanionVisibility.shouldShow(systemVisible: true, imageVisible: true))
        }
        XCTAssertFalse(CompanionVisibility.shouldShow(systemVisible: false, imageVisible: true))
        XCTAssertTrue(CompanionVisibility.shouldShow(systemVisible: true, imageVisible: true))
        XCTAssertFalse(CompanionVisibility.shouldShow(systemVisible: true, imageVisible: false))
        XCTAssertTrue(CompanionVisibility.shouldShow(systemVisible: true, imageVisible: true))
    }

    func testEmptyBrowserImageIsHiddenButUnavailableCursorIsUnknown() {
        XCTAssertEqual(CompanionVisibility.cursorImageIsVisible(NSImage(size: NSSize(width: 1, height: 1))), false)
        XCTAssertNil(CompanionVisibility.cursorImageIsVisible(nil))
    }

    func testAlphaDistinguishesTransparentImageFromTinyVisibleCursor() throws {
        func image(width: Int, height: Int, visiblePixel: Bool) throws -> CGImage {
            let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            if visiblePixel {
                context.setFillColor(CGColor(gray: 0, alpha: 1))
                context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
            }
            return try XCTUnwrap(context.makeImage())
        }
        for size in [1, 32] {
            XCTAssertEqual(CompanionVisibility.imageIsVisible(try image(width: size, height: size, visiblePixel: false)), false)
            let visible = try image(width: size, height: size, visiblePixel: true)
            XCTAssertEqual(CompanionVisibility.imageIsVisible(visible), true)
            XCTAssertEqual(CompanionVisibility.cursorImageIsVisible(NSImage(cgImage: visible, size: .zero)), true)
        }
        XCTAssertNil(CompanionVisibility.imageIsVisible(nil))
    }
}

import Foundation
import CoreGraphics

/// Screenshot pixels and Quartz global display points both start at the top left.
/// Keep the captured dimensions: Retina scale and model downsampling are independent.
public struct ScreenCoordinateSpace {
    public let imageWidth: Int
    public let imageHeight: Int
    public let quartzFrame: CGRect

    public init(imageWidth: Int, imageHeight: Int, quartzFrame: CGRect) {
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.quartzFrame = quartzFrame
    }

    public func quartzPoint(forImagePoint point: CGPoint) -> CGPoint? {
        guard imageWidth > 0, imageHeight > 0,
              quartzFrame.origin.x.isFinite, quartzFrame.origin.y.isFinite,
              quartzFrame.width.isFinite, quartzFrame.height.isFinite,
              quartzFrame.size.width > 0, quartzFrame.size.height > 0,
              quartzFrame.maxX.isFinite, quartzFrame.maxY.isFinite,
              point.x.isFinite, point.y.isFinite,
              point.x >= 0, point.y >= 0,
              point.x < CGFloat(imageWidth), point.y < CGFloat(imageHeight) else { return nil }
        return CGPoint(x: quartzFrame.origin.x + point.x / CGFloat(imageWidth) * quartzFrame.width,
                       y: quartzFrame.origin.y + point.y / CGFloat(imageHeight) * quartzFrame.height)
    }
}

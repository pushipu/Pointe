import AppKit

/// Actual cursor signals only; inactivity and window geometry do not imply hidden.
public enum CompanionVisibility {
    public static func shouldShow(systemVisible: Bool?, imageVisible: Bool?) -> Bool {
        systemVisible != false && imageVisible != false
    }

    public static func cursorImageIsVisible(_ image: NSImage?) -> Bool? {
        guard let image else { return nil }
        // An empty NSImage is how WebKit/Chromium implement cursor:none.
        if image.representations.isEmpty { return false }
        return imageIsVisible(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
    }

    public static func imageIsVisible(_ image: CGImage?) -> Bool? {
        guard let image, image.width > 0, image.height > 0,
              image.width <= 512, image.height <= 512 else { return nil }
        var alpha = [UInt8](repeating: 0, count: image.width * image.height * 4)
        return alpha.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: image.width, height: image.height,
                bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return nil }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return stride(from: 3, to: bytes.count, by: 4).contains { bytes[$0] != 0 }
        }
    }
}

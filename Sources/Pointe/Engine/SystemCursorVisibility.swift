import AppKit
import PointeCore

/// Read-only: never changes the system cursor, captures the screen or requests permissions.
enum MBSystemCursorVisibility {
    private typealias NativeVisibility = @convention(c) () -> boolean_t
    // shortcut: Apple deprecated these observations without a replacement; revalidate on OS upgrades.
    private static let nativeVisibility: NativeVisibility? = {
        guard let handle = dlopen(nil, RTLD_LAZY), let symbol = dlsym(handle, "CGCursorIsVisible") else { return nil }
        return unsafeBitCast(symbol, to: NativeVisibility.self)
    }()

    /// Fast visibility + logical role sample without scraping cursor pixel contours.
    /// Uses `CGCursorIsVisible`, cached alpha-visibility checks, and hotspot matching so
    /// switching cursor sizes (`1× / 2× / 4×`) can never leave stale contour offsets behind.
    static func sampleVisibilityAndRole(pack: CursorPack?, sizeTier: CursorSizeTier) -> (shown: Bool, role: CursorPackRole) {
        let native = nativeVisibility.map { $0() != 0 }
        if native == false { return (false, .arrow) }
        guard let cursor = NSCursor.currentSystem else {
            return (CompanionVisibility.shouldShow(systemVisible: native, imageVisible: nil), .arrow)
        }
        let image = cursor.image
        let size = image.size
        let hotSpot = cursor.hotSpot
        let pixels = cachedVisibility(for: cursor, image: image, size: size, hotSpot: hotSpot)
        let shown = CompanionVisibility.shouldShow(systemVisible: native, imageVisible: pixels)
        let role = inferRole(hotSpot: hotSpot, imageSize: size, pack: pack, sizeTier: sizeTier)
        return (shown, role)
    }

    /// Infers the active cursor role strictly from `hotSpot` and `imageSize` (never raw bitmap extents).
    static func inferRole(
        hotSpot: CGPoint,
        imageSize: CGSize,
        pack: CursorPack?,
        sizeTier: CursorSizeTier
    ) -> CursorPackRole {
        guard hotSpot.x.isFinite, hotSpot.y.isFinite,
              imageSize.width.isFinite, imageSize.height.isFinite,
              imageSize.width > 0, imageSize.height > 0 else {
            return .arrow
        }

        if let pack {
            let scale = CGFloat(sizeTier.scaleMultiplier)
            let tolerance = max(2.2, 2.0 * scale)
            var bestRole: CursorPackRole?
            var bestDist = tolerance + 0.001
            for glyph in pack.glyphs {
                let expected = glyph.hotSpot(for: sizeTier)
                let dist = hypot(hotSpot.x - CGFloat(expected.x) * scale,
                                 hotSpot.y - CGFloat(expected.y) * scale)
                if dist <= tolerance, dist < bestDist {
                    bestDist = dist
                    bestRole = glyph.role
                }
            }
            if let bestRole {
                return bestRole
            }
        }

        // Standard unpadded macOS/third-party cursors (`<= 40 pt`) when pack is inactive or overridden locally.
        if pack == nil || (imageSize.width <= 40 && imageSize.height <= 40) {
            let iBeamHS = NSCursor.iBeam.hotSpot
            let crosshairHS = NSCursor.crosshair.hotSpot
            let handHS = NSCursor.pointingHand.hotSpot
            if hypot(hotSpot.x - iBeamHS.x, hotSpot.y - iBeamHS.y) <= 2.5
                || hypot(hotSpot.x - crosshairHS.x, hotSpot.y - crosshairHS.y) <= 2.5
                || (abs(hotSpot.x - imageSize.width * 0.5) <= 2.5 && abs(hotSpot.y - imageSize.height * 0.5) <= 2.5) {
                return .iBeam
            }
            if hypot(hotSpot.x - handHS.x, hotSpot.y - handHS.y) <= 2.5 {
                return .pointingHand
            }
        }

        return .arrow
    }

    static func sample(inspectNeon: Bool) -> (shown: Bool, native: Bool?, pixels: Bool?, edge: [CGPoint]?) {
        let native = nativeVisibility.map { $0() != 0 }
        if native == false { return (false, native, nil, nil) }
        let cursor = NSCursor.currentSystem
        let pixels: Bool?
        let edge: [CGPoint]?
        if inspectNeon, let cursor {
            (pixels, edge) = inspect(cursor)
        } else {
            pixels = CompanionVisibility.cursorImageIsVisible(cursor?.image)
            edge = inspectNeon ? arrowEdge(hotSpot: NSCursor.arrow.hotSpot) : nil
        }
        return (CompanionVisibility.shouldShow(systemVisible: native, imageVisible: pixels), native, pixels, edge)
    }

    static let edgePointCount = 9

    static func arrowEdge(hotSpot: CGPoint) -> [CGPoint] {
        // Leave the bright core outside the right outline so the system cursor cannot cover it.
        let imageEdge: [CGPoint] = [
            .init(x: 5.8, y: 3.8), .init(x: 8, y: 5.9), .init(x: 10.1, y: 8),
            .init(x: 12.2, y: 10.1), .init(x: 14.4, y: 12.3), .init(x: 14.5, y: 14.4),
            .init(x: 11.4, y: 15), .init(x: 12.2, y: 16.9), .init(x: 13, y: 18.7),
        ]
        return imageEdge.map { CGPoint(x: $0.x - hotSpot.x, y: hotSpot.y - $0.y) }
    }

    private struct IdentityKey: Hashable {
        let cursorID: ObjectIdentifier
        let repID: ObjectIdentifier?
        let width: Int
        let height: Int
        let hotSpotX: Int
        let hotSpotY: Int
    }

    private struct PixelKey: Hashable {
        let width: Int
        let height: Int
        let hotSpotX: Int
        let hotSpotY: Int
        let bitmapWidth: Int
        let bitmapHeight: Int
        let digest: UInt64
    }

    private struct CachedInspection {
        let cursor: NSCursor?
        let rep: NSImageRep?
        let visible: Bool?
        let edge: [CGPoint]?
    }

    private static var identityCache: [IdentityKey: CachedInspection] = [:]
    private static var pixelCache: [PixelKey: CachedInspection] = [:]
    private static var cacheHits = 0

    static var cacheHitsForTesting: Int { cacheHits }

    static func resetCache() {
        identityCache.removeAll()
        pixelCache.removeAll()
    }

    static func resetCacheForTesting() {
        resetCache()
        cacheHits = 0
    }

    private static func cachedVisibility(for cursor: NSCursor, image: NSImage, size: CGSize, hotSpot: CGPoint) -> Bool? {
        if image.representations.isEmpty { return false }
        guard size.width.isFinite, size.height.isFinite, hotSpot.x.isFinite, hotSpot.y.isFinite,
              size.width > 0, size.height > 0, size.width <= 512, size.height <= 512 else { return nil }
        let firstRep = image.representations.first
        let idKey = IdentityKey(
            cursorID: ObjectIdentifier(cursor),
            repID: firstRep.map(ObjectIdentifier.init),
            width: Int((size.width * 100).rounded()),
            height: Int((size.height * 100).rounded()),
            hotSpotX: Int((hotSpot.x * 100).rounded()),
            hotSpotY: Int((hotSpot.y * 100).rounded())
        )
        if let hit = identityCache[idKey], hit.cursor === cursor, hit.rep === firstRep {
            cacheHits += 1
            return hit.visible
        }
        let visible = CompanionVisibility.cursorImageIsVisible(image)
        if identityCache.count >= 6 { identityCache.removeAll() }
        identityCache[idKey] = CachedInspection(cursor: cursor, rep: firstRep, visible: visible, edge: nil)
        return visible
    }

    private static func fingerprint(_ bitmap: CGImage) -> UInt64? {
        guard let data = bitmap.dataProvider?.data else { return nil }
        let length = CFDataGetLength(data)
        guard length > 0, length <= 256 * 256 * 4, let ptr = CFDataGetBytePtr(data) else { return nil }
        var hash: UInt64 = 14695981039346656037
        if length <= 32 * 1024 {
            // Hash every byte (all RGBA channels) so solid black and transparent cursors never collide.
            for index in 0..<length {
                hash ^= UInt64(ptr[index])
                hash &*= 1099511628211
            }
        } else {
            let pixelCount = length / 4
            let pixelStride = max(1, pixelCount / 512) * 4
            var index = 0
            while index + 3 < length {
                hash ^= UInt64(ptr[index])
                hash &*= 1099511628211
                hash ^= UInt64(ptr[index + 1])
                hash &*= 1099511628211
                hash ^= UInt64(ptr[index + 2])
                hash &*= 1099511628211
                hash ^= UInt64(ptr[index + 3])
                hash &*= 1099511628211
                index += pixelStride
            }
        }
        hash ^= UInt64(length)
        hash &*= 1099511628211
        return hash
    }

    static func inspect(_ cursor: NSCursor) -> (visible: Bool?, edge: [CGPoint]?) {
        let image = cursor.image
        let size = image.size
        let hotSpot = cursor.hotSpot
        // Transparent cursor images are also used to hide the pointer over websites and games.
        if image.representations.isEmpty { return (false, nil) }
        guard size.width.isFinite, size.height.isFinite, hotSpot.x.isFinite, hotSpot.y.isFinite,
              size.width > 0, size.height > 0, size.width <= 512, size.height <= 512 else { return (nil, nil) }

        let firstRep = image.representations.first
        let idKey = IdentityKey(
            cursorID: ObjectIdentifier(cursor),
            repID: firstRep.map(ObjectIdentifier.init),
            width: Int((size.width * 100).rounded()),
            height: Int((size.height * 100).rounded()),
            hotSpotX: Int((hotSpot.x * 100).rounded()),
            hotSpotY: Int((hotSpot.y * 100).rounded())
        )
        if let hit = identityCache[idKey], hit.cursor === cursor, hit.rep === firstRep {
            cacheHits += 1
            return (hit.visible, hit.edge)
        }

        guard let bitmap = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return (nil, nil) }

        let pxKey: PixelKey? = fingerprint(bitmap).map {
            PixelKey(width: idKey.width, height: idKey.height,
                     hotSpotX: idKey.hotSpotX, hotSpotY: idKey.hotSpotY,
                     bitmapWidth: bitmap.width, bitmapHeight: bitmap.height, digest: $0)
        }
        if let pxKey, let hit = pixelCache[pxKey] {
            cacheHits += 1
            if identityCache.count >= 6 { identityCache.removeAll() }
            identityCache[idKey] = CachedInspection(cursor: cursor, rep: firstRep,
                                                    visible: hit.visible, edge: hit.edge)
            return (hit.visible, hit.edge)
        }

        let width = min(64, max(1, Int(ceil(size.width * 2))))
        let height = min(64, max(1, Int(ceil(size.height * 2))))
        var buffer = [UInt8](repeating: 0, count: width * height * 4)
        let result: (visible: Bool?, edge: [CGPoint]?) = buffer.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return (nil, nil) }
            context.draw(bitmap, in: CGRect(x: 0, y: 0, width: width, height: height))
            var solidEdge: [CGPoint] = []
            var faintEdge: [CGPoint] = []
            for row in 0..<height {
                var rightmostVisible: Int?
                for column in (0..<width).reversed() {
                    let alpha = bytes[(row * width + column) * 4 + 3]
                    if alpha > 0, rightmostVisible == nil { rightmostVisible = column }
                    if alpha >= 192 {
                        solidEdge.append(CGPoint(x: column + 1, y: row))
                        break
                    }
                }
                if let rightmostVisible { faintEdge.append(CGPoint(x: rightmostVisible + 1, y: row)) }
            }
            guard !faintEdge.isEmpty else { return (false, nil) }
            let standard = NSCursor.arrow
            let distance = hypot(hotSpot.x - standard.hotSpot.x, hotSpot.y - standard.hotSpot.y)
            if size == standard.image.size, distance <= 3 { return (true, arrowEdge(hotSpot: hotSpot)) }
            let rows = solidEdge.count >= 2 ? solidEdge : faintEdge
            let pointsPerRow = size.height / CGFloat(height)
            // Inset the rounded stroke ends from the first and last visible rows.
            let trim = Int(min(CGFloat((rows.count - 1) / 2), max(1, ceil(0.8 / pointsPerRow))))
            let edge = thin(Array(rows.dropFirst(trim).dropLast(trim))).map {
                CGPoint(x: $0.x * size.width / CGFloat(width) - hotSpot.x + 0.55,
                        y: hotSpot.y - ($0.y + 0.5) * pointsPerRow)
            }
            return (true, edge)
        }
        let cached = CachedInspection(cursor: cursor, rep: firstRep, visible: result.visible, edge: result.edge)
        if identityCache.count >= 6 { identityCache.removeAll() }
        identityCache[idKey] = cached
        if let pxKey {
            if pixelCache.count >= 24 { pixelCache.removeAll() }
            pixelCache[pxKey] = CachedInspection(cursor: nil, rep: nil, visible: result.visible, edge: result.edge)
        }
        return result
    }

    private static func thin(_ rows: [CGPoint]) -> [CGPoint] {
        guard rows.count >= edgePointCount else {
            return (0..<edgePointCount).map { rows[$0 * (rows.count - 1) / (edgePointCount - 1)] }
        }
        // Retain corners such as the ends of an I-beam before sampling the straight portions.
        var retained = [0, rows.count - 1]
        while retained.count < edgePointCount {
            var bestError: CGFloat = -1
            var bestIndex = 0
            for (first, last) in zip(retained, retained.dropFirst()) {
                let start = rows[first], end = rows[last]
                for index in (first + 1)..<last {
                    let fraction = (rows[index].y - start.y) / (end.y - start.y)
                    let error = abs(rows[index].x - (start.x + (end.x - start.x) * fraction))
                    if error > bestError { bestError = error; bestIndex = index }
                }
            }
            retained.append(bestIndex)
            retained.sort()
        }
        return retained.map { rows[$0] }
    }
}

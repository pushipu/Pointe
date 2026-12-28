import AppKit
import CoreGraphics
import PointeCore

/// Pure static volumetric renderer for cursor-projected ribbon trails, shake-to-locate waves,
/// and dynamic motion flashes/sparks.
enum CursorView {
    static let padding: CGFloat = 56
    private static let maskWhite = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
    private static let maxRibbonSpineSamples = 40
    private static let maxFilamentSamples = 52
    private static let hullSliceFractions: [CGFloat] = [0.05, 0.275, 0.50, 0.725, 0.95]
    private static let baseScaleEncodingRadius: CGFloat = 10.0

    /// Cached 2D convex hull of a cursor sprite in AppKit coordinates (`+X` right, `-Y` down),
    /// normalized to `1×` logical points (`24 pt` arrow) relative to the sprite's click `hotSpot`.
    /// Computed strictly from Pointe's own rendered artwork (never stale `NSCursor.currentSystem` pixels).
    final class SilhouetteHull: @unchecked Sendable {
        /// Hull vertices relative to `centroid` (CCW order).
        let points: [CGPoint]
        /// Optical centroid relative to `hotSpot` at `1×` logical size.
        let centroid: CGPoint

        init(points: [CGPoint], centroid: CGPoint) {
            self.points = points
            self.centroid = centroid
        }
    }

    private static let hullCache: NSCache<NSString, SilhouetteHull> = {
        let cache = NSCache<NSString, SilhouetteHull>()
        cache.countLimit = 192
        return cache
    }()

    private static let fallbackCircleHull: SilhouetteHull = {
        let r: CGFloat = 8.0
        let pts = (0..<12).map { i -> CGPoint in
            let a = CGFloat(i) * (2 * .pi / 12)
            return CGPoint(x: cos(a) * r, y: sin(a) * r)
        }
        return SilhouetteHull(points: pts, centroid: .zero)
    }()

    private static func systemHull(for role: CursorPackRole) -> SilhouetteHull {
        switch role {
        case .arrow:
            let raw: [CGPoint] = [
                CGPoint(x: 0.0, y: 0.0),
                CGPoint(x: 0.2, y: -15.2),
                CGPoint(x: 7.4, y: -17.6),
                CGPoint(x: 11.4, y: -11.6),
            ]
            return makeHull(fromRelativeToHotSpot: raw, centroid: CGPoint(x: 4.8, y: -9.4))
        case .pointingHand:
            let raw: [CGPoint] = [
                CGPoint(x: -0.6, y: 0.0),
                CGPoint(x: -5.5, y: -8.5),
                CGPoint(x: -3.5, y: -16.2),
                CGPoint(x: 4.8, y: -16.2),
                CGPoint(x: 6.2, y: -8.2),
            ]
            return makeHull(fromRelativeToHotSpot: raw, centroid: CGPoint(x: 0.8, y: -9.5))
        case .iBeam:
            let raw: [CGPoint] = [
                CGPoint(x: -2.2, y: 8.5),
                CGPoint(x: -2.2, y: -8.5),
                CGPoint(x: 2.2, y: -8.5),
                CGPoint(x: 2.2, y: 8.5),
            ]
            return makeHull(fromRelativeToHotSpot: raw, centroid: .zero)
        default:
            return fallbackCircleHull
        }
    }

    private static func makeHull(fromRelativeToHotSpot raw: [CGPoint], centroid: CGPoint) -> SilhouetteHull {
        let hull = convexHull(raw)
        let centered = hull.map { CGPoint(x: $0.x - centroid.x, y: $0.y - centroid.y) }
        return SilhouetteHull(points: centered.count >= 3 ? centered : fallbackCircleHull.points, centroid: centroid)
    }

    /// Andrew's monotone chain 2D convex hull returning vertices in CCW order.
    private static func convexHull(_ pts: [CGPoint]) -> [CGPoint] {
        guard pts.count >= 3 else { return pts }
        let sorted = pts.sorted { $0.x == $1.x ? $0.y < $1.y : $0.x < $1.x }
        func cross(_ o: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
            (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x)
        }
        var lower: [CGPoint] = []
        for p in sorted {
            while lower.count >= 2 && cross(lower[lower.count - 2], lower[lower.count - 1], p) <= 0 {
                lower.removeLast()
            }
            lower.append(p)
        }
        var upper: [CGPoint] = []
        for p in sorted.reversed() {
            while upper.count >= 2 && cross(upper[upper.count - 2], upper[upper.count - 1], p) <= 0 {
                upper.removeLast()
            }
            upper.append(p)
        }
        lower.removeLast()
        upper.removeLast()
        return lower + upper
    }

    /// Returns the cached `1×` convex silhouette hull for `(pack, role, sizeTier)` derived from
    /// Pointe's rendered cursor frame (never from `NSCursor.currentSystem`).
    static func silhouetteHull(for role: CursorPackRole, pack: CursorPack?, sizeTier: CursorSizeTier) -> SilhouetteHull {
        guard let pack, let glyph = pack.glyph(for: role) else {
            return systemHull(for: role)
        }
        let stamp: String
        if case .generated(_, let date) = pack.source {
            stamp = String(date.timeIntervalSinceReferenceDate.bitPattern)
        } else {
            stamp = "b"
        }
        let hasOptical = glyph.raster?.hasOpticalVariants == true || glyph.hotSpot1x != nil || glyph.hotSpot4x != nil
        let tierKey = hasOptical ? sizeTier.rawValue : CursorSizeTier.standard.rawValue
        let key = "\(pack.id)|\(stamp)|\(role.rawValue)|\(tierKey)" as NSString
        if let cached = hullCache.object(forKey: key) {
            return cached
        }

        let side = 48
        let resolvedTier = hasOptical ? sizeTier : .standard
        guard let cg = MBCursorPackRenderer.renderPreviewFrame(
            glyph: glyph,
            palette: pack.palette,
            phase: 0,
            pixelSize: side,
            sizeTier: resolvedTier
        ) else {
            return systemHull(for: role)
        }

        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        let built: SilhouetteHull = bytes.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(
                data: buf.baseAddress,
                width: side,
                height: side,
                bitsPerComponent: 8,
                bytesPerRow: side * 4,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                return systemHull(for: role)
            }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
            let ptr = buf.assumingMemoryBound(to: UInt8.self)
            let w = CGFloat(glyph.width)
            let h = CGFloat(glyph.height)
            let hs = glyph.hotSpot(for: resolvedTier)
            let maxDim = max(w, h)
            let fitScale = CGFloat(side) / max(1, maxDim)
            let ox = (CGFloat(side) - w * fitScale) * 0.5
            let oy = (CGFloat(side) - h * fitScale) * 0.5

            var boundary: [CGPoint] = []
            boundary.reserveCapacity(side * 2)
            var sumX: CGFloat = 0
            var sumY: CGFloat = 0
            var weightSum: CGFloat = 0

            // CGContext buffer row 0 is the TOP row of the image (matching top-left hotSpot coordinates).
            for y in 0..<side {
                let rowBase = y * side * 4
                var leftX: Int?
                var rightX: Int?
                for x in 0..<side {
                    let a = ptr[rowBase + x * 4 + 3]
                    if a >= 110 {
                        if leftX == nil { leftX = x }
                        rightX = x
                        let weight = CGFloat(a) / 255.0
                        let lx = (CGFloat(x) + 0.5 - ox) / fitScale - CGFloat(hs.x)
                        let ly = CGFloat(hs.y) - (CGFloat(y) + 0.5 - oy) / fitScale
                        sumX += lx * weight
                        sumY += ly * weight
                        weightSum += weight
                    }
                }
                if let leftX, let rightX {
                    let ly = CGFloat(hs.y) - (CGFloat(y) + 0.5 - oy) / fitScale
                    boundary.append(CGPoint(x: (CGFloat(leftX) + 0.5 - ox) / fitScale - CGFloat(hs.x), y: ly))
                    if rightX != leftX {
                        boundary.append(CGPoint(x: (CGFloat(rightX) + 0.5 - ox) / fitScale - CGFloat(hs.x), y: ly))
                    }
                }
            }
            guard weightSum > 0, boundary.count >= 3 else {
                return systemHull(for: role)
            }
            let rawCentroid = CGPoint(x: sumX / weightSum, y: sumY / weightSum)
            let centroid = (role == .arrow || role == .pointingHand) ? rawCentroid : .zero
            return makeHull(fromRelativeToHotSpot: boundary, centroid: centroid)
        }
        hullCache.setObject(built, forKey: key)
        return built
    }

    /// Computes a 5-point curved cross-section across `hull` perpendicular to motion direction `dir`,
    /// placed strictly inside the rear half (`38%` from trailing edge) of each silhouette slice so
    /// the ribbon spans the exact full cursor width perpendicular to flight without poking out in front.
    private static func projectedCrossSection(
        of hull: SilhouetteHull,
        direction dir: CGPoint,
        normal: CGPoint,
        scale: CGFloat
    ) -> [CGPoint] {
        let pts = hull.points
        guard pts.count >= 3 else { return [] }
        var minN = CGFloat.greatestFiniteMagnitude
        var maxN = -CGFloat.greatestFiniteMagnitude
        for p in pts {
            let pn = p.x * normal.x + p.y * normal.y
            if pn < minN { minN = pn }
            if pn > maxN { maxN = pn }
        }
        let span = maxN - minN
        guard span > 0.25 else { return [] }

        var result: [CGPoint] = []
        result.reserveCapacity(hullSliceFractions.count)
        let nCount = pts.count
        for frac in hullSliceFractions {
            let targetN = minN + span * frac
            var minD = CGFloat.greatestFiniteMagnitude
            var maxD = -CGFloat.greatestFiniteMagnitude
            for i in 0..<nCount {
                let a = pts[i]
                let b = pts[(i + 1) % nCount]
                let na = a.x * normal.x + a.y * normal.y
                let nb = b.x * normal.x + b.y * normal.y
                if (na <= targetN && nb >= targetN) || (nb <= targetN && na >= targetN) {
                    let da = a.x * dir.x + a.y * dir.y
                    let db = b.x * dir.x + b.y * dir.y
                    let denom = nb - na
                    if abs(denom) < 1e-5 {
                        minD = min(minD, min(da, db))
                        maxD = max(maxD, max(da, db))
                    } else {
                        let t = (targetN - na) / denom
                        let dVal = da + (db - da) * t
                        if dVal < minD { minD = dVal }
                        if dVal > maxD { maxD = dVal }
                    }
                }
            }
            let sliceD = minD <= maxD ? (minD * 0.62 + maxD * 0.38) : 0
            result.append(CGPoint(
                x: (normal.x * targetN + dir.x * sliceD) * scale,
                y: (normal.y * targetN + dir.y * sliceD) * scale
            ))
        }
        return result
    }

    static func neonOrigin(at pointer: CGPoint) -> CGPoint {
        pointer
    }

    /// Computes the cursor's optical body offset relative to its click hotspot in AppKit
    /// screen coordinates (`+X` right, `-Y` down), derived strictly from the active pack's
    /// rendered silhouette hull and configured `CursorSizeTier`.
    static func emitterOffset(for role: CursorPackRole, pack: CursorPack?, sizeTier: CursorSizeTier) -> CGPoint {
        let hull = silhouetteHull(for: role, pack: pack, sizeTier: sizeTier)
        let scale = pack != nil ? CGFloat(sizeTier.scaleMultiplier) : 1.0
        return CGPoint(x: hull.centroid.x * scale, y: hull.centroid.y * scale)
    }

    /// Encoded emitter span radius (`baseScaleEncodingRadius * effectiveScale`) stored inside
    /// `NeonCursorTrail.Node.edge` so the silhouette hull and braided silk filaments scale smoothly
    /// across `1× / 2× / 4×` cursor sizes and Shake-to-Locate magnification.
    static func emitterRadius(
        for sizeTier: CursorSizeTier,
        hasCustomPack: Bool,
        shakeScale: CGFloat,
        role: CursorPackRole = .arrow
    ) -> CGFloat {
        _ = role
        let sizeMult = hasCustomPack ? CGFloat(sizeTier.scaleMultiplier) : 1.0
        let clampedShake = max(1.0, min(4.0, shakeScale))
        return min(52.0, baseScaleEncodingRadius * sizeMult * pow(clampedShake, 0.78))
    }

    /// Symmetric 2-point span encoding an abstract circular emitter radius inside `NeonCursorTrail`.
    static func emitterEdge(radius: CGFloat) -> [CGPoint] {
        let r = max(1.5, radius)
        return [CGPoint(x: 0, y: -r), CGPoint(x: 0, y: r)]
    }

    private struct SpineSample {
        let center: CGPoint
        let radius: CGFloat
        let alpha: CGFloat
        let arcFraction: CGFloat
    }

    private static func centroidAndRadius(offset: CGPoint, edge: [CGPoint]) -> (CGPoint, CGFloat) {
        guard !edge.isEmpty else { return (offset, 6.5) }
        var sx: CGFloat = 0
        var sy: CGFloat = 0
        for pt in edge {
            sx += pt.x
            sy += pt.y
        }
        let inv = 1.0 / CGFloat(edge.count)
        let cx = sx * inv
        let cy = sy * inv
        var maxDist: CGFloat = 0
        for pt in edge {
            let d = hypot(pt.x - cx, pt.y - cy)
            if d > maxDist { maxDist = d }
        }
        return (CGPoint(x: offset.x + cx, y: offset.y + cy), max(2.0, min(54.0, maxDist)))
    }

    static func neonRibbonBounds(nodes: [NeonCursorTrail.RenderPoint], headOffset: CGPoint,
                                 currentEdge: [CGPoint]) -> CGRect {
        guard nodes.count >= 2 else { return .null }
        var rect = CGRect.null
        var maxRadius: CGFloat = 7.2
        for node in nodes {
            let (center, r) = centroidAndRadius(offset: node.offset, edge: node.edge)
            if r > maxRadius { maxRadius = r }
            rect = rect.union(CGRect(x: center.x, y: center.y, width: 0, height: 0))
        }
        if !currentEdge.isEmpty {
            let (headCenter, hr) = centroidAndRadius(offset: headOffset, edge: currentEdge)
            if hr > maxRadius { maxRadius = hr }
            rect = rect.union(CGRect(x: headCenter.x, y: headCenter.y, width: 0, height: 0))
        }
        // Account for the full projected cursor width, volumetric bloom, and braided silk filaments.
        let pad = max(40, maxRadius * 1.65 + 32)
        return rect.isNull ? .null : rect.insetBy(dx: -pad, dy: -pad)
    }

    static func drawNeonRibbon(nodes: [NeonCursorTrail.RenderPoint], headOffset: CGPoint,
                               currentEdge: [CGPoint], phase: TimeInterval = 0,
                               hueShift: CGFloat, opacity: CGFloat,
                               trailAppearance: MBCursorTrailAppearance = .defaultSystem,
                               silhouetteHull: SilhouetteHull? = nil,
                               alphaMaskOnly: Bool = false,
                               in context: CGContext) {
        guard nodes.count >= 2, opacity > 0.004 else { return }
        let theme = trailAppearance.theme
        let hull = silhouetteHull ?? fallbackCircleHull

        var points = nodes
        if let last = points.last,
           hypot(headOffset.x - last.offset.x, headOffset.y - last.offset.y) > 0.25,
           !currentEdge.isEmpty {
            points.append(NeonCursorTrail.RenderPoint(offset: headOffset, edge: currentEdge,
                                                      alpha: last.alpha, arcFraction: 1))
        }

        // Subsample dense Catmull-Rom histories into a compact smooth spine for crisp 120 Hz draws.
        var spine: [SpineSample] = []
        let targetCount = min(points.count, Self.maxRibbonSpineSamples)
        spine.reserveCapacity(targetCount)
        var peakAlpha: CGFloat = 0

        for i in 0..<targetCount {
            let srcIdx: Int
            if targetCount == points.count {
                srcIdx = i
            } else if i == targetCount - 1 {
                srcIdx = points.count - 1
            } else {
                srcIdx = Int((Double(i) * Double(points.count - 1) / Double(targetCount - 1)).rounded())
            }
            let node = points[srcIdx]
            let (center, r) = centroidAndRadius(offset: node.offset, edge: node.edge)
            let a = max(0, min(1, node.alpha * opacity))
            if a > peakAlpha { peakAlpha = a }
            spine.append(SpineSample(center: center, radius: r, alpha: a, arcFraction: node.arcFraction))
        }
        guard spine.count >= 2, peakAlpha > 0.004 else { return }

        // Compute smoothed forward tangent vectors along the spine so cursor cross-sections rotate
        // fluidly around curves without folding or jittering on sub-pixel steps.
        let count = spine.count
        var directions: [CGPoint] = []
        directions.reserveCapacity(count)
        var lastDir: CGPoint = {
            for i in 0..<count {
                let lo = max(0, i - 2)
                let hi = min(count - 1, i + 2)
                let tx = spine[hi].center.x - spine[lo].center.x
                let ty = spine[hi].center.y - spine[lo].center.y
                let len = hypot(tx, ty)
                if len > 0.5 { return CGPoint(x: tx / len, y: ty / len) }
            }
            let tx = spine[count - 1].center.x - spine[0].center.x
            let ty = spine[count - 1].center.y - spine[0].center.y
            let len = hypot(tx, ty)
            return len > 1e-4 ? CGPoint(x: tx / len, y: ty / len) : CGPoint(x: 1, y: 0)
        }()
        for i in 0..<count {
            let lo = max(0, i - 2)
            let hi = min(count - 1, i + 2)
            let tx = spine[hi].center.x - spine[lo].center.x
            let ty = spine[hi].center.y - spine[lo].center.y
            let len = hypot(tx, ty)
            if len > 0.5 {
                lastDir = CGPoint(x: tx / len, y: ty / len)
            }
            directions.append(lastDir)
        }

        // Build projected rear-half silhouette cross-sections perpendicular to each point's flight direction.
        var slices: [[CGPoint]] = []
        slices.reserveCapacity(count)
        for i in 0..<count {
            let s = spine[i]
            let dir = directions[i]
            let normal = CGPoint(x: -dir.y, y: dir.x)
            let nodeScale = max(0.35, s.radius / Self.baseScaleEncodingRadius)
            // Keep nearly full cursor width along the flight direction with a gentle taper at the very tail tip.
            let tailTaper: CGFloat = 0.78 + 0.22 * CGFloat(pow(Double(max(0, min(1, s.arcFraction))), 0.60))
            slices.append(projectedCrossSection(of: hull, direction: dir, normal: normal, scale: nodeScale * tailTaper))
        }

        struct RibbonStrip {
            let path: CGPath
            let color: CGColor
        }
        let trailClip = CGMutablePath()
        var strips: [RibbonStrip] = []
        strips.reserveCapacity(count * 4)
        let coreColor = theme.nsColor(theme.coreTint)

        var prevSlice = slices[0]
        for i in 1..<count {
            let a = spine[i - 1]
            let b = spine[i]
            let e0 = prevSlice
            var e1 = slices[i]
            let segCount = min(e0.count, e1.count)
            guard segCount >= 2 else {
                prevSlice = e1
                continue
            }
            // Keep consecutive cross-section spans consistently oriented on sharp >90° reversals.
            let prevDx = e0[segCount - 1].x - e0[0].x
            let prevDy = e0[segCount - 1].y - e0[0].y
            let currDx = e1[segCount - 1].x - e1[0].x
            let currDy = e1[segCount - 1].y - e1[0].y
            if prevDx * currDx + prevDy * currDy < 0 {
                e1.reverse()
            }
            prevSlice = e1
            let stripAlpha = max(0, min(1, (a.alpha + b.alpha) * 0.5))
            guard stripAlpha > 0.002 else { continue }

            let strip = CGMutablePath()
            for k in 0..<(segCount - 1) {
                let q0 = CGPoint(x: e0[k].x + a.center.x, y: e0[k].y + a.center.y)
                let q1 = CGPoint(x: e0[k + 1].x + a.center.x, y: e0[k + 1].y + a.center.y)
                let q2 = CGPoint(x: e1[k + 1].x + b.center.x, y: e1[k + 1].y + b.center.y)
                let q3 = CGPoint(x: e1[k].x + b.center.x, y: e1[k].y + b.center.y)
                let area2 = (q0.x * q1.y - q1.x * q0.y)
                    + (q1.x * q2.y - q2.x * q1.y)
                    + (q2.x * q3.y - q3.x * q2.y)
                    + (q3.x * q0.y - q0.x * q3.y)
                guard abs(area2) > 0.0005 else { continue }
                let quad = [q0, q1, q2, q3]
                strip.addLines(between: area2 > 0 ? quad : Array(quad.reversed()))
                strip.closeSubpath()
            }
            guard !strip.isEmpty else { continue }
            trailClip.addPath(strip)

            let arc = (a.arcFraction + b.arcFraction) * 0.5
            let litColor: NSColor
            if alphaMaskOnly {
                litColor = Self.maskWhite
            } else {
                let spectrum = max(0, min(1, hueShift * 0.25 + (1 - arc) * 0.72))
                let baseColor = MBVolumetricLight.spectralColor(spectrum, theme: theme)
                let headHeat = CGFloat(pow(Double(arc), 2.3)) * 0.34
                litColor = baseColor.blended(withFraction: headHeat, of: coreColor) ?? baseColor
            }
            let volumeAlpha = max(0, min(0.80, stripAlpha * 0.76))
            strips.append(RibbonStrip(path: strip, color: litColor.withAlphaComponent(volumeAlpha).cgColor))
        }
        guard !trailClip.isEmpty, !strips.isEmpty else { return }

        let rawBounds = trailClip.boundingBox.insetBy(dx: -2, dy: -2)
        guard !rawBounds.isNull, rawBounds.width > 0, rawBounds.height > 0 else { return }
        let head = spine[count - 1]
        let headScale = max(0.35, head.radius / Self.baseScaleEncodingRadius)
        let isMagnifiedPlume = headScale > 2.2
        let bloomRadius: CGFloat = min(18, 9.5 + headScale * 2.4)
        let haloBounds = rawBounds.insetBy(dx: -(bloomRadius + 4), dy: -(bloomRadius + 4))

        // 1) Volumetric atmospheric bloom around the seam-free copy-blended full-width light ribbon.
        let bloomColor = alphaMaskOnly
            ? Self.maskWhite
            : MBVolumetricLight.spectralColor(hueShift * 0.3 + 0.24, theme: theme)
        context.saveGState()
        context.setShadow(offset: .zero, blur: bloomRadius,
                          color: bloomColor.withAlphaComponent(min(0.64, peakAlpha * 0.64)).cgColor)
        if isMagnifiedPlume {
            context.setAlpha(0.68)
        }
        context.beginTransparencyLayer(in: haloBounds, auxiliaryInfo: nil)

        context.saveGState()
        context.setShouldAntialias(true)
        context.addPath(trailClip)
        context.clip()
        context.beginTransparencyLayer(in: rawBounds, auxiliaryInfo: nil)
        context.setShouldAntialias(false)
        context.setBlendMode(.copy)
        for strip in strips {
            context.setFillColor(strip.color)
            context.addPath(strip.path)
            context.fillPath()
        }
        context.endTransparencyLayer()
        context.restoreGState()

        context.endTransparencyLayer()
        context.restoreGState()

        // 2) Full-expression counter-weaving flying silk light filaments crossing along the trajectory.
        //    Subsampled before drawing so they keep the exact lush additive silk look at low CPU cost.
        let filamentInput: [NeonCursorTrail.RenderPoint] = {
            let fCount = min(points.count, Self.maxFilamentSamples)
            if fCount == points.count { return points }
            return (0..<fCount).map { i in
                if i == fCount - 1 { return points[points.count - 1] }
                let idx = Int((Double(i) * Double(points.count - 1) / Double(fCount - 1)).rounded())
                return points[idx]
            }
        }()
        let strands = NeonRibbonWeave.braidedFilaments(along: filamentInput, phase: phase,
                                                       intensity: min(1, peakAlpha * 1.4))
        if !strands.isEmpty {
            var strandBounds = haloBounds
            for strand in strands {
                for fp in strand {
                    strandBounds = strandBounds.union(CGRect(x: fp.point.x - 14, y: fp.point.y - 14, width: 28, height: 28))
                }
            }
            context.saveGState()
            context.beginTransparencyLayer(in: strandBounds, auxiliaryInfo: nil)
            context.setBlendMode(.plusLighter)
            for (idx, strand) in strands.enumerated() {
                let pts = strand.map(\.point)
                let widths = strand.map { $0.width * 0.72 }
                let strandOpacity: CGFloat = idx == 0 ? 0.42 : 0.30
                let alphas = strand.map { $0.alpha * opacity * strandOpacity }
                MBVolumetricLight.drawTaperedSilkRibbon(
                    points: pts, widths: widths, alphas: alphas,
                    colorForFraction: { u in
                        let hue: CGFloat = idx == 0
                            ? max(0, min(1, 0.06 + (1 - u) * 0.45))
                            : max(0, min(1, 0.92 - u * 0.46))
                        return MBVolumetricLight.spectralColor(hue, theme: theme)
                    },
                    coreMix: 0.28, glowBlur: 4,
                    theme: theme, alphaMaskOnly: alphaMaskOnly, in: context
                )
            }
            context.endTransparencyLayer()
            context.restoreGState()
        }

        // 3) Subtle soft radiance tucked at the head's rear-half midpoint (no wide puddle peeking in front).
        if let headSlice = slices.last, !headSlice.isEmpty, peakAlpha > 0.08 {
            let mid = headSlice[headSlice.count / 2]
            let center = CGPoint(x: head.center.x + mid.x, y: head.center.y + mid.y)
            let span = hypot(headSlice.last!.x - headSlice.first!.x, headSlice.last!.y - headSlice.first!.y)
            MBVolumetricLight.drawVolumetricBloom(
                at: center,
                radius: max(8, span * 0.52),
                color: MBVolumetricLight.spectralColor(hueShift * 0.25, theme: theme),
                alpha: min(0.46, peakAlpha * 0.48 * opacity),
                coreBoost: 0.72,
                theme: theme,
                alphaMaskOnly: alphaMaskOnly,
                in: context
            )
        }
    }

    static func drawConvergingWaves(_ waves: [NeonShakeLocator.Wave],
                                    phase: TimeInterval = 0,
                                    hueShift: CGFloat, opacity: CGFloat,
                                    trailAppearance: MBCursorTrailAppearance = .defaultSystem,
                                    alphaMaskOnly: Bool = false,
                                    in context: CGContext) {
        guard !waves.isEmpty, opacity > 0.004 else { return }
        let theme = trailAppearance.theme

        var rawLayerBounds = CGRect.null
        for wave in waves {
            let pad = wave.radius + 124
            let rect = CGRect(x: wave.center.x - pad, y: wave.center.y - pad, width: pad * 2, height: pad * 2)
            rawLayerBounds = rawLayerBounds.isNull ? rect : rawLayerBounds.union(rect)
        }
        let clipBounds = context.boundingBoxOfClipPath
        let layerBounds = clipBounds.isNull ? rawLayerBounds : rawLayerBounds.intersection(clipBounds.insetBy(dx: -24, dy: -24))
        guard !layerBounds.isNull, layerBounds.width > 0.5, layerBounds.height > 0.5 else { return }

        context.saveGState()
        defer { context.restoreGState() }

        // Group waves emitted onto the same radar ping anchor so each stationary spot gets its own convergence bloom.
        var clusters: [(center: CGPoint, strongestFocus: CGFloat, arrivalPulse: CGFloat)] = []
        for wave in waves {
            let alpha = wave.alpha * opacity
            guard alpha > 0.004, wave.radius > 1 else { continue }
            let spectrum = max(0, min(1, 0.72 * (1 - wave.progress) + hueShift * 0.12))
            let waveColor = MBVolumetricLight.spectralColor(spectrum, theme: theme)
            let bandThickness: CGFloat = 13 + 11 * (1 - wave.progress)
            let wakeLength: CGFloat = 42 + 44 * sin(min(1, wave.progress * 1.15) * .pi * 0.85)
            MBVolumetricLight.drawVolumetricRingWave(
                center: wave.center, radius: wave.radius,
                bandWidth: bandThickness, wakeLength: wakeLength,
                color: waveColor, alpha: alpha * 0.86,
                theme: theme, alphaMaskOnly: alphaMaskOnly, in: context
            )
            let focus = wave.progress * alpha
            // Crisp radar lock-on pulse peaking as the contracting ring hits its anchor (p ≈ 0.86).
            let arrival: CGFloat
            if wave.progress >= 0.72 && wave.progress <= 1.0 {
                let u = (wave.progress - 0.72) / 0.28
                arrival = sin(u * .pi) * opacity
            } else {
                arrival = 0
            }
            if let existingIdx = clusters.firstIndex(where: {
                hypot($0.center.x - wave.center.x, $0.center.y - wave.center.y) <= 4
            }) {
                clusters[existingIdx].strongestFocus = max(clusters[existingIdx].strongestFocus, focus)
                clusters[existingIdx].arrivalPulse = max(clusters[existingIdx].arrivalPulse, arrival)
            } else {
                clusters.append((center: wave.center, strongestFocus: focus, arrivalPulse: arrival))
            }
        }

        // Subtle inward-gliding light filaments accenting each collapsing ring around its own fixed anchor.
        context.beginTransparencyLayer(in: layerBounds, auxiliaryInfo: nil)
        context.setBlendMode(.plusLighter)

        let phaseSpin = CGFloat(phase.truncatingRemainder(dividingBy: 30.0)) * 2.2
        for wave in waves {
            let alpha = wave.alpha * opacity
            guard alpha > 0.01, wave.radius > 8 else { continue }
            let waveCenter = wave.center
            let spinSign: CGFloat = wave.id.isMultiple(of: 2) ? 1 : -1
            let trailCount = 2
            let baseSpin = CGFloat(wave.id) * 1.3 + spinSign * (phaseSpin + wave.progress * 2.6)

            for idx in 0..<trailCount {
                let startAngle = baseSpin + CGFloat(idx) * .pi
                let steps = 16
                var pts: [CGPoint] = []
                var widths: [CGFloat] = []
                var alphas: [CGFloat] = []
                let outerR = wave.radius + 46 * (1 - wave.progress * 0.35)
                let innerR = max(4, wave.radius - 4)
                for s in 0...steps {
                    let u = CGFloat(s) / CGFloat(steps)
                    let r = outerR + (innerR - outerR) * pow(u, 0.85)
                    let a = startAngle + spinSign * (1 - u) * 0.62
                    pts.append(CGPoint(x: waveCenter.x + cos(a) * r, y: waveCenter.y + sin(a) * r))
                    let profile = sin(u * .pi) * pow(u, 0.45)
                    widths.append(max(0.25, 2.4 * profile))
                    alphas.append(alpha * 0.65 * pow(u, 1.1) * sin(min(1, u * 1.05) * .pi * 0.92))
                }
                let hueBias: CGFloat = (wave.id + idx).isMultiple(of: 2) ? 0.12 : 0.78
                MBVolumetricLight.drawTaperedSilkRibbon(
                    points: pts, widths: widths, alphas: alphas,
                    colorForFraction: { u in
                        MBVolumetricLight.spectralColor(max(0, min(1, hueBias + (1 - u) * 0.22)), theme: theme)
                    },
                    coreMix: 0.68, glowBlur: 6,
                    theme: theme, alphaMaskOnly: alphaMaskOnly, in: context
                )
            }
        }

        // Focused convergence bloom + crisp arrival ping at each anchored radar target.
        for cluster in clusters {
            let centerFlareAlpha = min(0.95, max(0.22 * opacity, cluster.strongestFocus * 0.95 + cluster.arrivalPulse * 0.45))
            MBVolumetricLight.drawVolumetricBloom(
                at: cluster.center,
                radius: 24 + 22 * min(1, cluster.strongestFocus) + 14 * cluster.arrivalPulse,
                color: MBVolumetricLight.spectralColor(0.0, theme: theme),
                alpha: centerFlareAlpha,
                coreBoost: 0.90,
                theme: theme,
                alphaMaskOnly: alphaMaskOnly,
                in: context
            )
            if cluster.arrivalPulse > 0.04 {
                MBVolumetricLight.drawExpandingLightWave(
                    center: cluster.center,
                    outerRadius: 10 + 26 * (1 - cluster.arrivalPulse * 0.5),
                    bandWidth: 6 + 4 * cluster.arrivalPulse,
                    wakeLength: 16,
                    color: MBVolumetricLight.spectralColor(0.08 + hueShift * 0.12, theme: theme),
                    alpha: cluster.arrivalPulse * 0.52,
                    theme: theme,
                    alphaMaskOnly: alphaMaskOnly,
                    in: context
                )
            }
        }

        context.endTransparencyLayer()
    }

    static func drawDynamicFlashes(_ flashes: [NeonLightFlashEmitter.Flash],
                                   sparks: [NeonLightFlashEmitter.Spark],
                                   opacity: CGFloat,
                                   trailAppearance: MBCursorTrailAppearance = .defaultSystem,
                                   alphaMaskOnly: Bool = false,
                                   in context: CGContext) {
        guard opacity > 0.004, (!flashes.isEmpty || !sparks.isEmpty) else { return }
        let theme = trailAppearance.theme
        context.saveGState()
        defer { context.restoreGState() }

        for spark in sparks {
            let color = MBVolumetricLight.spectralColor(spark.hue, theme: theme)
            MBVolumetricLight.drawSparkStreak(
                from: spark.previousPosition, to: spark.position,
                size: spark.size, color: color, alpha: spark.alpha * opacity,
                rotation: spark.rotation,
                spriteMask: trailAppearance.spriteMask,
                tintedSprite: trailAppearance.tintedSprite(forSpectrum: spark.hue),
                theme: theme,
                alphaMaskOnly: alphaMaskOnly,
                in: context
            )
        }
        for flash in flashes {
            let color = MBVolumetricLight.spectralColor(flash.hue, theme: theme)
            // Glide the comet surge forward along its motion angle with inertial ease-out drag.
            let easedGlide = CGFloat(1 - pow(Double(1 - flash.progress), 2.2))
            let travel = flash.radius * 0.48 * easedGlide
            let head = CGPoint(x: flash.position.x + cos(flash.angle) * travel,
                               y: flash.position.y + sin(flash.angle) * travel)
            let cometLength = flash.radius * (1.25 + 0.55 * (1 - flash.progress))
            let cometWidth = max(2.2, flash.radius * 0.095 * (1 - flash.progress * 0.35))
            MBVolumetricLight.drawCometSurge(
                at: head, angle: flash.angle,
                length: cometLength, width: cometWidth,
                color: color, alpha: flash.alpha * opacity,
                theme: theme, alphaMaskOnly: alphaMaskOnly, in: context
            )
        }
    }

    /// Draws subtle accent-pop glints (such as *Swiss Mono* `#FA4616`) on high-energy flashes and
    /// leading sparks above the monochrome adaptive contrast layer without muddying the ribbon.
    static func drawAdaptiveAccentGlints(flashes: [NeonLightFlashEmitter.Flash],
                                         sparks: [NeonLightFlashEmitter.Spark],
                                         opacity: CGFloat,
                                         trailAppearance: MBCursorTrailAppearance,
                                         in context: CGContext) {
        let theme = trailAppearance.theme
        guard let accentRGBA = theme.accentPop,
              opacity > 0.004,
              (!flashes.isEmpty || !sparks.isEmpty) else {
            return
        }
        let accent = theme.nsColor(accentRGBA)
        context.saveGState()
        defer { context.restoreGState() }

        for flash in flashes {
            let easedGlide = CGFloat(1 - pow(Double(1 - flash.progress), 2.2))
            let travel = flash.radius * 0.48 * easedGlide
            let head = CGPoint(x: flash.position.x + cos(flash.angle) * travel,
                               y: flash.position.y + sin(flash.angle) * travel)
            MBVolumetricLight.drawVolumetricBloom(
                at: head,
                radius: max(6.5, flash.radius * 0.28),
                color: accent,
                alpha: min(0.75, flash.alpha * opacity * 0.78),
                coreBoost: 0.24,
                theme: theme,
                in: context
            )
        }
        for (idx, spark) in sparks.enumerated() where spark.alpha > 0.32 && idx.isMultiple(of: 2) {
            MBVolumetricLight.drawVolumetricBloom(
                at: spark.position,
                radius: 4.5 + spark.size * 1.4,
                color: accent,
                alpha: min(0.70, spark.alpha * opacity * 0.66),
                coreBoost: 0.18,
                theme: theme,
                in: context
            )
        }
    }

}

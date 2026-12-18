import AppKit
import CoreGraphics
import Foundation
import PointeCore
import QuartzCore

/// Manages a per-pixel WindowServer-aware `CABackdropLayer` + 4-stage `CAFilter` pipeline
/// (`gaussianBlur → colorMatrix → luminanceCurveMap → colorMatrix`) and reusable offscreen RGBA
/// mask / accent canvases for `.adaptiveContrast` cursor trails, window drags, and gesture effects.
///
/// Remains strictly inactive during isolated tests, `--check-standalone`, `--render-snapshots`,
/// when `NSApp.activationPolicy() == .prohibited`, or when `.vivid` themes are active.
@MainActor
final class MBAdaptiveBackdropController {
    private static let sRGBColorSpace: CGColorSpace = {
        CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    }()

    private static let backdropClass: CALayer.Type? = {
        NSClassFromString("CABackdropLayer") as? CALayer.Type
    }()

    private static let filterClass: NSObject.Type? = {
        NSClassFromString("CAFilter") as? NSObject.Type
    }()

    private static let filterWithTypeSelector = NSSelectorFromString("filterWithType:")

    private static let disabledLayerActions: [String: CAAction] = [
        "bounds": NSNull(),
        "position": NSNull(),
        "frame": NSNull(),
        "contents": NSNull(),
        "hidden": NSNull(),
        "mask": NSNull(),
        "filters": NSNull(),
        "contentsScale": NSNull(),
        "zPosition": NSNull(),
    ]

    /// `true` only in interactive GUI runs when macOS `CABackdropLayer` and `CAFilter` exist.
    static var isRuntimeBackdropSupported: Bool {
        guard !PointeEnvironment.isIsolatedRun,
              !PointeEnvironment.isRenderingSnapshots,
              NSApp != nil,
              NSApp.activationPolicy() != .prohibited else {
            return false
        }
        return backdropClass != nil && filterClass != nil
    }

    private(set) var isActive = false
    /// Test-only hook forcing `configure(...)` to fail cleanly so views verify CoreGraphics fallback.
    var forceConfigureFailureForTesting = false

    private weak var hostLayer: CALayer?
    private var backdropLayer: CALayer?
    private let maskLayer: CALayer = {
        let layer = CALayer()
        layer.isOpaque = false
        layer.contentsGravity = .resize
        layer.actions = MBAdaptiveBackdropController.disabledLayerActions
        return layer
    }()
    private var accentOverlayLayer: CALayer?

    private var maskCanvas = ReusableCanvas()
    private var accentCanvas = ReusableCanvas()

    private var configuredLightOnDark: CursorRGBA?
    private var configuredDarkOnLight: CursorRGBA?
    private var lastBounds: CGRect = .zero
    private var lastScale: CGFloat = 0

    init() {}

    /// Attaches the controller's backdrop and accent overlay sublayers to `hostLayer` when runtime
    /// backdrop compositing is allowed. Safe no-op in headless/isolated runs.
    func attach(to hostLayer: CALayer) {
        if self.hostLayer !== hostLayer {
            backdropLayer?.removeFromSuperlayer()
            accentOverlayLayer?.removeFromSuperlayer()
            self.hostLayer = hostLayer
        }
        guard Self.isRuntimeBackdropSupported else { return }
        ensureLayersAttached(to: hostLayer)
    }

    /// Configures the 4-stage GPU `CAFilter` chain and geometry for `theme`, or immediately disables
    /// and clears the backdrop when `enabled == false`, `theme.mode != .adaptiveContrast`, or isolated.
    func configure(theme: CursorTrailTheme, enabled: Bool, bounds: CGRect, scale: CGFloat) {
        guard enabled,
              !forceConfigureFailureForTesting,
              theme.mode == .adaptiveContrast,
              Self.isRuntimeBackdropSupported,
              bounds.width > 0, bounds.height > 0,
              bounds.width.isFinite, bounds.height.isFinite,
              let hostLayer else {
            deactivate(releaseCanvases: forceConfigureFailureForTesting || theme.mode != .adaptiveContrast)
            return
        }

        let effectiveScale = Self.clampedScale(scale)
        ensureLayersAttached(to: hostLayer)
        guard let backdropLayer else {
            deactivate(releaseCanvases: true)
            return
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let needsFilterUpdate = backdropLayer.filters == nil
            || configuredLightOnDark != theme.lightOnDark
            || configuredDarkOnLight != theme.darkOnLight
        if needsFilterUpdate {
            guard let chain = Self.makeFilterChain(darkOnLight: theme.darkOnLight, lightOnDark: theme.lightOnDark) else {
                deactivate(releaseCanvases: true)
                return
            }
            backdropLayer.filters = chain
            configuredLightOnDark = theme.lightOnDark
            configuredDarkOnLight = theme.darkOnLight
        }

        if lastBounds != bounds || abs(lastScale - effectiveScale) > 0.001 {
            let localRect = CGRect(origin: .zero, size: bounds.size)
            backdropLayer.frame = bounds
            backdropLayer.bounds = localRect
            backdropLayer.contentsScale = effectiveScale
            maskLayer.frame = localRect
            maskLayer.contentsScale = effectiveScale
            accentOverlayLayer?.frame = bounds
            accentOverlayLayer?.bounds = localRect
            accentOverlayLayer?.contentsScale = effectiveScale
            lastBounds = bounds
            lastScale = effectiveScale
        }

        backdropLayer.setValue(true as NSNumber, forKey: "enabled")
        backdropLayer.setValue(true as NSNumber, forKey: "windowServerAware")
        backdropLayer.setValue(0.5 as NSNumber, forKey: "scale")
        backdropLayer.mask = maskLayer
        isActive = true
    }

    /// Uploads a new alpha mask texture onto `maskLayer` inside an action-disabled `CATransaction`.
    func updateMask(cgImage: CGImage?, bounds: CGRect, scale: CGFloat) {
        guard isActive,
              Self.isRuntimeBackdropSupported,
              let backdropLayer else {
            maskLayer.contents = nil
            return
        }

        let effectiveScale = Self.clampedScale(scale)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        if lastBounds != bounds || abs(lastScale - effectiveScale) > 0.001 {
            let localRect = CGRect(origin: .zero, size: bounds.size)
            backdropLayer.frame = bounds
            backdropLayer.bounds = localRect
            backdropLayer.contentsScale = effectiveScale
            maskLayer.frame = localRect
            maskLayer.contentsScale = effectiveScale
            accentOverlayLayer?.frame = bounds
            accentOverlayLayer?.bounds = localRect
            accentOverlayLayer?.contentsScale = effectiveScale
            lastBounds = bounds
            lastScale = effectiveScale
        }

        if let cgImage {
            maskLayer.contents = cgImage
            backdropLayer.mask = maskLayer
            backdropLayer.isHidden = false
        } else {
            maskLayer.contents = nil
            backdropLayer.isHidden = true
        }
    }

    /// Renders `draw` into a persistent dirty-rect-cleared RGBA mask bitmap and updates `maskLayer`.
    func renderMask(
        bounds: CGRect,
        scale: CGFloat,
        dirtyRect: CGRect?,
        draw: (CGContext) -> Void
    ) {
        guard isActive, Self.isRuntimeBackdropSupported else { return }
        let image = maskCanvas.render(bounds: bounds, scale: scale, dirtyRect: dirtyRect, draw: draw)
        updateMask(cgImage: image, bounds: bounds, scale: scale)
    }

    /// Renders optional accent-pop glints (e.g. *Swiss Mono* `#FA4616`) into the sibling overlay layer
    /// stacked above `backdropLayer`, or hides the overlay layer when `enabled == false`.
    func renderAccentOverlay(
        enabled: Bool,
        bounds: CGRect,
        scale: CGFloat,
        dirtyRect: CGRect?,
        draw: (CGContext) -> Void
    ) {
        guard enabled,
              isActive,
              Self.isRuntimeBackdropSupported,
              let accentOverlayLayer else {
            if let accentOverlayLayer {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                accentOverlayLayer.isHidden = true
                accentOverlayLayer.contents = nil
                CATransaction.commit()
            }
            accentCanvas.markDirtyFullClear()
            return
        }

        let effectiveScale = Self.clampedScale(scale)
        let image = accentCanvas.render(bounds: bounds, scale: effectiveScale, dirtyRect: dirtyRect, draw: draw)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let localRect = CGRect(origin: .zero, size: bounds.size)
        if accentOverlayLayer.frame != bounds {
            accentOverlayLayer.frame = bounds
            accentOverlayLayer.bounds = localRect
        }
        accentOverlayLayer.contentsScale = effectiveScale
        if let image {
            accentOverlayLayer.contents = image
            accentOverlayLayer.isHidden = false
        } else {
            accentOverlayLayer.contents = nil
            accentOverlayLayer.isHidden = true
        }
    }

    /// Attempts to attach to `view.layer`, configure the GPU backdrop pipeline, and upload the
    /// alpha mask + optional accent overlay. Returns `true` only when `isActive == true` and a valid
    /// mask image was uploaded; returns `false` without clearing `dirtyRect` if backdrop setup fails
    /// so the caller can fall through directly to CoreGraphics `renderOfflineAdaptive(...)`.
    func renderLiveIfActive(
        on view: NSView,
        dirtyRect: NSRect,
        theme: CursorTrailTheme,
        bounds: CGRect,
        scale: CGFloat,
        maskDirtyRect: CGRect?,
        hasAccent: Bool,
        drawMask: (CGContext) -> Void,
        drawAccent: (CGContext) -> Void
    ) -> Bool {
        if let layer = view.layer {
            attach(to: layer)
        }
        configure(theme: theme, enabled: true, bounds: bounds, scale: scale)
        guard isActive,
              let image = maskCanvas.render(bounds: bounds, scale: scale, dirtyRect: maskDirtyRect, draw: drawMask) else {
            deactivate(releaseCanvases: forceConfigureFailureForTesting)
            return false
        }

        if let context = NSGraphicsContext.current?.cgContext {
            context.clear(dirtyRect)
        }
        updateMask(cgImage: image, bounds: bounds, scale: scale)
        renderAccentOverlay(
            enabled: hasAccent,
            bounds: bounds,
            scale: scale,
            dirtyRect: maskDirtyRect,
            draw: drawAccent
        )
        return true
    }

    /// Disables backdrop sampling, hides layers, and clears mask contents immediately.
    func deactivate() {
        deactivate(releaseCanvases: false)
    }

    /// Disables backdrop sampling and releases offscreen mask/accent RGBA buffers (used when switching
    /// away from `.adaptiveContrast` or tearing down transient window/effect overlays).
    func deactivateAndReleaseBuffers() {
        deactivate(releaseCanvases: true)
    }

    private func deactivate(releaseCanvases: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        if let backdropLayer {
            backdropLayer.setValue(false as NSNumber, forKey: "enabled")
            backdropLayer.setValue(false as NSNumber, forKey: "windowServerAware")
            backdropLayer.isHidden = true
            backdropLayer.mask = nil
        }
        maskLayer.contents = nil
        if let accentOverlayLayer {
            accentOverlayLayer.isHidden = true
            accentOverlayLayer.contents = nil
        }
        if releaseCanvases {
            maskCanvas.release()
            accentCanvas.release()
        } else {
            maskCanvas.markDirtyFullClear()
            accentCanvas.markDirtyFullClear()
        }
        isActive = false
    }

    /// Builds the 20-element `CAColorMatrix` pairs (`cm1` Rec.709 luminance stretch and `cm2` tint map)
    /// empirically verified around `luminanceCurveMap([1, 1, 0, 0])` on macOS 27.0.1.
    nonisolated static func makeColorMatrixValues(
        darkOnLight: CursorRGBA,
        lightOnDark: CursorRGBA
    ) -> (threshold: [Float], tint: [Float]) {
        let k = Float(CursorTrailTheme.contrastSlope)
        let l0 = Float(CursorTrailTheme.contrastThreshold)
        let c0 = 0.5 - k * l0

        var threshold = [Float](repeating: 0, count: 20)
        for r in 0..<3 {
            threshold[r * 5 + 0] = k * 0.2126
            threshold[r * 5 + 1] = k * 0.7152
            threshold[r * 5 + 2] = k * 0.0722
            threshold[r * 5 + 4] = c0
        }
        threshold[18] = 1.0

        var tint = [Float](repeating: 0, count: 20)
        tint[0] = Float(lightOnDark.red - darkOnLight.red)
        tint[4] = Float(darkOnLight.red)
        tint[6] = Float(lightOnDark.green - darkOnLight.green)
        tint[9] = Float(darkOnLight.green)
        tint[12] = Float(lightOnDark.blue - darkOnLight.blue)
        tint[14] = Float(darkOnLight.blue)
        tint[18] = 1.0

        return (threshold: threshold, tint: tint)
    }

    /// Computes capped backing scale (`1...2`) from `context`'s user-to-device transform.
    nonisolated static func targetScale(for context: CGContext) -> CGFloat {
        let t = context.userSpaceToDeviceSpaceTransform
        let scale = max(hypot(t.a, t.b), hypot(t.c, t.d))
        return clampedScale(scale)
    }

    /// Caps full-screen window-trail mask buffers so 4K/5K displays stay memory-bounded at 120 Hz.
    nonisolated static func cappedWindowTrailScale(for bounds: CGRect, backingScale: CGFloat) -> CGFloat {
        let windowScale = clampedScale(backingScale)
        let logicalArea = max(1, bounds.width * bounds.height)
        let pixelAreaBudget: CGFloat = 4_500_000
        return max(1.0, min(windowScale, sqrt(pixelAreaBudget / logicalArea)))
    }

    /// Renders an `.adaptiveContrast` mask offline into an sRGB bitmap, tints every non-zero pixel using
    /// `theme.adaptiveColor(forBackgroundLuminance:)` (defaulting background luminance to `0.08`),
    /// composites into `context`, and optionally draws accent glints above it.
    static func renderOfflineAdaptive(
        bounds: CGRect,
        scale: CGFloat,
        theme: CursorTrailTheme,
        simulatedBackgroundLuminanceAt: ((CGPoint) -> CGFloat)?,
        in context: CGContext,
        drawMask: (CGContext) -> Void,
        drawAccent: ((CGContext) -> Void)? = nil
    ) {
        guard bounds.width > 0, bounds.height > 0,
              bounds.width.isFinite, bounds.height.isFinite else {
            return
        }
        let effectiveScale = clampedScale(scale)
        let pixelW = max(1, Int(ceil(bounds.width * effectiveScale)))
        let pixelH = max(1, Int(ceil(bounds.height * effectiveScale)))

        guard let offscreen = CGContext(
            data: nil,
            width: pixelW,
            height: pixelH,
            bitsPerComponent: 8,
            bytesPerRow: pixelW * 4,
            space: sRGBColorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let ptr = offscreen.data else {
            return
        }

        let scaleX = CGFloat(pixelW) / bounds.width
        let scaleY = CGFloat(pixelH) / bounds.height

        offscreen.saveGState()
        offscreen.scaleBy(x: scaleX, y: scaleY)
        offscreen.translateBy(x: -bounds.origin.x, y: -bounds.origin.y)
        drawMask(offscreen)
        offscreen.restoreGState()

        let bytes = ptr.assumingMemoryBound(to: UInt8.self)
        var cachedBgL: Double?
        var cachedColor = theme.lightOnDark

        for row in 0..<pixelH {
            let viewY = bounds.origin.y + (CGFloat(pixelH - 1 - row) + 0.5) / scaleY
            let rowOffset = row * pixelW * 4
            for col in 0..<pixelW {
                let offset = rowOffset + col * 4
                let alphaByte = bytes[offset + 3]
                guard alphaByte > 0 else { continue }

                let bgL: Double
                if let simulatedBackgroundLuminanceAt {
                    let viewX = bounds.origin.x + (CGFloat(col) + 0.5) / scaleX
                    bgL = Double(simulatedBackgroundLuminanceAt(CGPoint(x: viewX, y: viewY)))
                } else {
                    bgL = 0.08
                }

                let rgba: CursorRGBA
                if let prev = cachedBgL, prev == bgL {
                    rgba = cachedColor
                } else {
                    rgba = theme.adaptiveColor(forBackgroundLuminance: bgL)
                    cachedBgL = bgL
                    cachedColor = rgba
                }

                let a = Double(alphaByte)
                bytes[offset + 0] = UInt8(min(255, max(0, (rgba.red * a).rounded())))
                bytes[offset + 1] = UInt8(min(255, max(0, (rgba.green * a).rounded())))
                bytes[offset + 2] = UInt8(min(255, max(0, (rgba.blue * a).rounded())))
            }
        }

        if let tintedImage = offscreen.makeImage() {
            context.saveGState()
            context.draw(tintedImage, in: bounds)
            context.restoreGState()
        }

        if let drawAccent {
            context.saveGState()
            drawAccent(context)
            context.restoreGState()
        }
    }

    // MARK: - Headless Isolation Verification

    static func verifyIsolation() {
        precondition(!isRuntimeBackdropSupported, "CABackdropLayer must remain disabled in isolated/snapshot runs")

        let host = CALayer()
        host.frame = CGRect(x: 0, y: 0, width: 200, height: 200)
        let controller = MBAdaptiveBackdropController()
        controller.attach(to: host)

        let swissPack = BuiltinCursorPacks.pack(id: "builtin.swiss_mono")
        let swissTheme = swissPack.map { CursorTrailTheme.extract(from: $0) }
            ?? CursorTrailTheme(
                id: "test.swiss",
                mode: .adaptiveContrast,
                stops: [CursorTrailTheme.defaultNeon.lightOnDark, CursorTrailTheme.defaultNeon.darkOnLight],
                atmosphere: CursorTrailTheme.defaultNeon.darkOnLight,
                coreTint: CursorTrailTheme.defaultNeon.lightOnDark,
                lightOnDark: CursorRGBA(red: 0.953, green: 0.961, blue: 0.976, alpha: 1),
                darkOnLight: CursorRGBA(red: 0.086, green: 0.098, blue: 0.125, alpha: 1),
                accentPop: CursorRGBA(red: 0.98, green: 0.275, blue: 0.086, alpha: 1)
            )
        precondition(swissTheme.mode == .adaptiveContrast, "Swiss Mono must resolve to .adaptiveContrast")

        controller.configure(theme: swissTheme, enabled: true, bounds: host.bounds, scale: 2.0)
        controller.renderMask(bounds: host.bounds, scale: 2.0, dirtyRect: nil) { ctx in
            ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 20, y: 20, width: 80, height: 80))
        }
        precondition(!controller.isActive, "Isolated controller must remain inactive even after configure + renderMask")
        precondition((host.sublayers ?? []).isEmpty, "Isolated attach must leave zero backdrop sublayers on host")

        controller.deactivate()
        precondition(!controller.isActive && (host.sublayers ?? []).isEmpty,
                     "deactivate() must leave zero active backdrop layers")

        // Verify filter-chain failure cleanly returns nil on missing CAFilter types and forces fallback.
        precondition(
            makeFilterChain(darkOnLight: swissTheme.darkOnLight, lightOnDark: swissTheme.lightOnDark, makeFilter: { _ in nil }) == nil,
            "makeFilterChain must return nil when CAFilter instantiation fails"
        )
        let partialChain = makeFilterChain(
            darkOnLight: swissTheme.darkOnLight,
            lightOnDark: swissTheme.lightOnDark,
            makeFilter: { type in type == "luminanceCurveMap" ? nil : NSObject() }
        )
        precondition(partialChain == nil, "makeFilterChain must return nil if any stage in the 4-filter chain fails")

        // Verify renderLiveIfActive returns false without clearing existing context contents when configure fails.
        controller.forceConfigureFailureForTesting = true
        defer { controller.forceConfigureFailureForTesting = false }
        let probeView = NSView(frame: CGRect(x: 0, y: 0, width: 64, height: 64))
        guard let probeBitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 64, pixelsHigh: 64,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ), let probeCtx = NSGraphicsContext(bitmapImageRep: probeBitmap) else {
            preconditionFailure("Probe bitmap unavailable")
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = probeCtx
        probeCtx.cgContext.setFillColor(CGColor(srgbRed: 0.2, green: 0.4, blue: 0.8, alpha: 1))
        probeCtx.cgContext.fill(probeView.bounds)
        let liveSucceeded = controller.renderLiveIfActive(
            on: probeView,
            dirtyRect: probeView.bounds,
            theme: swissTheme,
            bounds: probeView.bounds,
            scale: 1.0,
            maskDirtyRect: nil,
            hasAccent: false,
            drawMask: { _ in },
            drawAccent: { _ in }
        )
        probeCtx.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        precondition(!liveSucceeded && !controller.isActive,
                     "renderLiveIfActive must return false and stay inactive when configure fails")
        let preservedAlpha = probeBitmap.colorAt(x: 32, y: 32)?.alphaComponent ?? 0
        precondition(preservedAlpha > 0.95,
                     "Failed renderLiveIfActive must not clear dirtyRect before CoreGraphics fallback runs: alpha=\(preservedAlpha)")

        // Verify 4-stage color matrix math matches CursorTrailTheme.adaptiveColor at black, mid-gray, and white.
        let matrices = makeColorMatrixValues(
            darkOnLight: swissTheme.darkOnLight,
            lightOnDark: swissTheme.lightOnDark
        )
        precondition(matrices.threshold.count == 20 && matrices.tint.count == 20,
                     "CAColorMatrix arrays must contain exactly 20 Floats")
        precondition(matrices.threshold[18] == 1.0 && matrices.tint[18] == 1.0,
                     "CAColorMatrix alpha diagonal must remain 1.0")

        func simulateGPU(r: Float, g: Float, b: Float) -> (red: Double, green: Double, blue: Double) {
            let m1 = matrices.threshold
            let m2 = matrices.tint
            let xR = min(1.0, max(0.0, m1[0] * r + m1[1] * g + m1[2] * b + m1[4]))
            let xG = min(1.0, max(0.0, m1[5] * r + m1[6] * g + m1[7] * b + m1[9]))
            let xB = min(1.0, max(0.0, m1[10] * r + m1[11] * g + m1[12] * b + m1[14]))
            func bezier(_ x: Float) -> Float {
                1.0 - 3.0 * x * x + 2.0 * x * x * x
            }
            let yR = min(1.0, max(0.0, bezier(xR)))
            let yG = min(1.0, max(0.0, bezier(xG)))
            let yB = min(1.0, max(0.0, bezier(xB)))
            let outR = Double(m2[0] * yR + m2[4])
            let outG = Double(m2[6] * yG + m2[9])
            let outB = Double(m2[12] * yB + m2[14])
            return (outR, outG, outB)
        }

        for lum in [0.0, 0.5, 1.0] {
            let gpu = simulateGPU(r: Float(lum), g: Float(lum), b: Float(lum))
            let expected = swissTheme.adaptiveColor(forBackgroundLuminance: lum)
            precondition(
                abs(gpu.red - expected.red) < 1e-4
                    && abs(gpu.green - expected.green) < 1e-4
                    && abs(gpu.blue - expected.blue) < 1e-4,
                "GPU matrix pipeline diverged from adaptiveColor at L=\(lum): gpu=\(gpu) expected=\(expected)"
            )
        }

        let blackGPU = simulateGPU(r: 0, g: 0, b: 0)
        let whiteGPU = simulateGPU(r: 1, g: 1, b: 1)
        precondition(blackGPU.red > 0.85 && whiteGPU.red < 0.20,
                     "Contrast endpoints inverted: black=\(blackGPU) white=\(whiteGPU)")

        // Verify offline adaptive pixel orientation across both horizontal and vertical dark/light splits.
        let side = 100
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: side, pixelsHigh: side,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ), let nsCtx = NSGraphicsContext(bitmapImageRep: bitmap) else {
            preconditionFailure("Adaptive verification bitmap unavailable")
        }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = nsCtx

        let bounds = CGRect(x: 0, y: 0, width: side, height: side)
        nsCtx.cgContext.clear(bounds)
        renderOfflineAdaptive(
            bounds: bounds,
            scale: 1.0,
            theme: swissTheme,
            simulatedBackgroundLuminanceAt: { pt in pt.x < 50 ? 0.08 : 0.95 },
            in: nsCtx.cgContext,
            drawMask: { ctx in
                ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
                ctx.fill(CGRect(x: 10, y: 40, width: 80, height: 20))
            }
        )
        nsCtx.flushGraphics()

        let darkSidePixel = bitmap.colorAt(x: 25, y: side - 1 - 50)!.usingColorSpace(.deviceRGB)!
        let lightSidePixel = bitmap.colorAt(x: 75, y: side - 1 - 50)!.usingColorSpace(.deviceRGB)!
        let outsideMask = bitmap.colorAt(x: 25, y: side - 1 - 15)!.usingColorSpace(.deviceRGB)!
        precondition(darkSidePixel.alphaComponent > 0.95 && darkSidePixel.redComponent > 0.80,
                     "Horizontal split dark half must stay bright: \(darkSidePixel)")
        precondition(lightSidePixel.alphaComponent > 0.95 && lightSidePixel.redComponent < 0.22,
                     "Horizontal split light half must stay dark: \(lightSidePixel)")
        precondition(outsideMask.alphaComponent < 0.02, "Pixels outside mask must stay transparent")

        // Verify vertical Y orientation (AppKit bottom y < 50 dark, top y >= 50 light).
        nsCtx.cgContext.clear(bounds)
        renderOfflineAdaptive(
            bounds: bounds,
            scale: 1.0,
            theme: swissTheme,
            simulatedBackgroundLuminanceAt: { pt in pt.y < 50 ? 0.08 : 0.95 },
            in: nsCtx.cgContext,
            drawMask: { ctx in
                ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
                ctx.fill(CGRect(x: 40, y: 10, width: 20, height: 80))
            }
        )
        nsCtx.flushGraphics()

        // In NSBitmapImageRep, y=0 is TOP of image (AppKit y=99), y=side-1 is BOTTOM (AppKit y=0).
        let bottomDarkPixel = bitmap.colorAt(x: 50, y: side - 1 - 25)!.usingColorSpace(.deviceRGB)!
        let topLightPixel = bitmap.colorAt(x: 50, y: side - 1 - 75)!.usingColorSpace(.deviceRGB)!
        precondition(bottomDarkPixel.alphaComponent > 0.95 && bottomDarkPixel.redComponent > 0.80,
                     "Vertical split bottom dark half must stay bright: \(bottomDarkPixel)")
        precondition(topLightPixel.alphaComponent > 0.95 && topLightPixel.redComponent < 0.22,
                     "Vertical split top light half must stay dark: \(topLightPixel)")
    }

    // MARK: - Private Helpers

    private func ensureLayersAttached(to hostLayer: CALayer) {
        if backdropLayer == nil, let cls = Self.backdropClass {
            let layer = cls.init()
            layer.isOpaque = false
            layer.isHidden = true
            layer.zPosition = 0
            layer.actions = Self.disabledLayerActions
            layer.setValue(false as NSNumber, forKey: "enabled")
            layer.setValue(false as NSNumber, forKey: "windowServerAware")
            layer.setValue(0.5 as NSNumber, forKey: "scale")
            backdropLayer = layer
        }
        if accentOverlayLayer == nil {
            let layer = CALayer()
            layer.isOpaque = false
            layer.isHidden = true
            layer.zPosition = 1
            layer.contentsGravity = .resize
            layer.actions = Self.disabledLayerActions
            accentOverlayLayer = layer
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        if let backdropLayer, backdropLayer.superlayer !== hostLayer {
            hostLayer.addSublayer(backdropLayer)
        }
        if let accentOverlayLayer, accentOverlayLayer.superlayer !== hostLayer {
            hostLayer.addSublayer(accentOverlayLayer)
        }
    }

    static func makeFilterChain(
        darkOnLight: CursorRGBA,
        lightOnDark: CursorRGBA,
        makeFilter: @MainActor (String) -> NSObject? = MBAdaptiveBackdropController.makeFilter(type:)
    ) -> [NSObject]? {
        guard let blur = makeFilter("gaussianBlur"),
              let cm1 = makeFilter("colorMatrix"),
              let lcm = makeFilter("luminanceCurveMap"),
              let cm2 = makeFilter("colorMatrix") else {
            return nil
        }

        blur.setValue(2.5 as NSNumber, forKey: "inputRadius")
        blur.setValue(true as NSNumber, forKey: "inputNormalizeEdges")

        let matrices = makeColorMatrixValues(darkOnLight: darkOnLight, lightOnDark: lightOnDark)
        let thresholdValue = matrices.threshold.withUnsafeBufferPointer { buf in
            NSValue(bytes: buf.baseAddress!, objCType: "{CAColorMatrix=ffffffffffffffffffff}")
        }
        cm1.setValue(thresholdValue, forKey: "inputColorMatrix")

        lcm.setValue([1.0, 1.0, 0.0, 0.0] as [NSNumber], forKey: "inputValues")
        lcm.setValue(1.0 as NSNumber, forKey: "inputAmount")

        let tintValue = matrices.tint.withUnsafeBufferPointer { buf in
            NSValue(bytes: buf.baseAddress!, objCType: "{CAColorMatrix=ffffffffffffffffffff}")
        }
        cm2.setValue(tintValue, forKey: "inputColorMatrix")

        return [blur, cm1, lcm, cm2]
    }

    private static func makeFilter(type: String) -> NSObject? {
        guard let cls = filterClass,
              (cls as AnyObject).responds(to: filterWithTypeSelector),
              let result = (cls as AnyObject).perform(filterWithTypeSelector, with: type) else {
            return nil
        }
        return result.takeUnretainedValue() as? NSObject
    }

    private nonisolated static func clampedScale(_ scale: CGFloat) -> CGFloat {
        guard scale.isFinite else { return 1.0 }
        return min(2.0, max(1.0, scale))
    }

    // MARK: - Reusable Dirty-Rect Clearing RGBA Canvas

    @MainActor
    private struct ReusableCanvas {
        private var context: CGContext?
        private var pixelWidth = 0
        private var pixelHeight = 0
        private var configuredBounds: CGRect = .zero
        private var configuredScale: CGFloat = 0
        private var lastDirtyRect: CGRect = .null
        private var needsFullClear = true

        mutating func markDirtyFullClear() {
            lastDirtyRect = .null
            needsFullClear = true
        }

        mutating func release() {
            context = nil
            pixelWidth = 0
            pixelHeight = 0
            configuredBounds = .zero
            configuredScale = 0
            lastDirtyRect = .null
            needsFullClear = true
        }

        mutating func render(
            bounds: CGRect,
            scale: CGFloat,
            dirtyRect: CGRect?,
            draw: (CGContext) -> Void
        ) -> CGImage? {
            guard bounds.width > 0, bounds.height > 0,
                  bounds.width.isFinite, bounds.height.isFinite else {
                return nil
            }
            let effectiveScale = MBAdaptiveBackdropController.clampedScale(scale)
            let targetW = max(1, Int(ceil(bounds.width * effectiveScale)))
            let targetH = max(1, Int(ceil(bounds.height * effectiveScale)))

            if context == nil || pixelWidth != targetW || pixelHeight != targetH
                || configuredBounds != bounds || abs(configuredScale - effectiveScale) > 0.001 {
                guard let newCtx = CGContext(
                    data: nil,
                    width: targetW,
                    height: targetH,
                    bitsPerComponent: 8,
                    bytesPerRow: targetW * 4,
                    space: MBAdaptiveBackdropController.sRGBColorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ) else {
                    return nil
                }
                context = newCtx
                pixelWidth = targetW
                pixelHeight = targetH
                configuredBounds = bounds
                configuredScale = effectiveScale
                lastDirtyRect = .null
                needsFullClear = true
            }

            guard let ctx = context else { return nil }

            let scaleX = CGFloat(targetW) / bounds.width
            let scaleY = CGFloat(targetH) / bounds.height

            ctx.saveGState()
            ctx.scaleBy(x: scaleX, y: scaleY)
            ctx.translateBy(x: -bounds.origin.x, y: -bounds.origin.y)

            let currentRect: CGRect
            if let dirtyRect, !dirtyRect.isNull {
                currentRect = dirtyRect.insetBy(dx: -4, dy: -4).integral.intersection(bounds)
            } else {
                currentRect = bounds
            }

            if needsFullClear || dirtyRect == nil || dirtyRect?.isNull == true || lastDirtyRect.isNull {
                ctx.clear(bounds)
                needsFullClear = false
            } else {
                let clearRect = lastDirtyRect.union(currentRect).insetBy(dx: -2, dy: -2).integral.intersection(bounds)
                if !clearRect.isNull && clearRect.width > 0 && clearRect.height > 0 {
                    ctx.clear(clearRect)
                }
            }

            if dirtyRect == nil || dirtyRect?.isNull == true {
                lastDirtyRect = bounds
            } else {
                lastDirtyRect = (currentRect.isNull || currentRect.isEmpty) ? .null : currentRect
            }
            draw(ctx)
            ctx.restoreGState()

            return ctx.makeImage()
        }
    }
}

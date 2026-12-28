import AppKit
import Metal
import PointeCore
import QuartzCore
import SwiftUI

enum PointeDictationHUDVariant: Int32, Equatable, Sendable {
    case fullCard = 0, inlinePill = 1, toast = 2
}

/// All coordinates are in points from the top left. A zero rect disables the corresponding instrument.
enum PointeDictationHUDMetrics {
    struct Layout {
        let size: CGSize
        let cornerRadius: CGFloat
        var seams: CGPoint = .zero
        var wheelCenter: CGPoint = .zero
        var wheelRadius: CGFloat = 0, wellRadius: CGFloat = 0
        var ledCenter: CGPoint = .zero
        var ledRadius: CGFloat = 0
        var vuRect: CGRect = .zero, oledRect: CGRect = .zero
        var oledRadius: CGFloat = 0
        var textRect: CGRect = .zero, ruleRect: CGRect = .zero, waveRect: CGRect = .zero
        var bracketArm: CGFloat = 0, bracketStroke: CGFloat = 0, bracketInset: CGFloat = 0
        var stringBaseline: CGRect = .zero
    }

    static func layout(style: DictationHUDStyle, variant: PointeDictationHUDVariant) -> Layout {
        switch (style, variant) {
        case (.pocketRecorder, .fullCard):
            return Layout(size: .init(width: 736, height: 148), cornerRadius: 14, seams: .init(x: 120, y: 114),
                wheelCenter: .init(x: 46, y: 57), wheelRadius: 32, wellRadius: 35.5,
                ledCenter: .init(x: 79, y: 25), ledRadius: 3.2, vuRect: .init(x: 92, y: 18, width: 16, height: 78),
                oledRect: .init(x: 132, y: 14, width: 590, height: 88), oledRadius: 8)
        case (.pocketRecorder, .inlinePill):
            return Layout(size: .init(width: 384, height: 52), cornerRadius: 12,
                wheelCenter: .init(x: 28, y: 26), wheelRadius: 16, wellRadius: 18.5,
                ledCenter: .init(x: 48, y: 13), ledRadius: 2.4,
                oledRect: .init(x: 58, y: 9, width: 278, height: 34), oledRadius: 6)
        case (.pocketRecorder, .toast):
            return Layout(size: .init(width: 384, height: 54), cornerRadius: 12,
                ledCenter: .init(x: 24, y: 27), ledRadius: 2.4,
                oledRect: .init(x: 12, y: 9, width: 360, height: 36), oledRadius: 7)
        case (.inkAndSlip, .fullCard):
            return Layout(size: .init(width: 688, height: 148), cornerRadius: 8,
                textRect: .init(x: 66, y: 16, width: 602, height: 84),
                ruleRect: .init(x: 14, y: 14, width: 3.2, height: 120),
                waveRect: .init(x: 66, y: 108, width: 528, height: 28))
        case (.inkAndSlip, .inlinePill):
            return Layout(size: .init(width: 384, height: 48), cornerRadius: 7,
                ruleRect: .init(x: 12, y: 10, width: 3, height: 28),
                waveRect: .init(x: 24, y: 10, width: 48, height: 28))
        case (.inkAndSlip, .toast):
            return Layout(size: .init(width: 376, height: 52), cornerRadius: 8,
                ruleRect: .init(x: 12, y: 10, width: 3, height: 32))
        case (.studioAperture, .fullCard):
            return Layout(size: .init(width: 688, height: 142), cornerRadius: 10,
                bracketArm: 14, bracketStroke: 1.1, bracketInset: 7,
                stringBaseline: .init(x: 24, y: 124, width: 640, height: 0))
        case (.studioAperture, .inlinePill):
            return Layout(size: .init(width: 384, height: 50), cornerRadius: 9,
                bracketArm: 9, bracketStroke: 1, bracketInset: 5,
                stringBaseline: .init(x: 18, y: 40, width: 348, height: 0))
        case (.studioAperture, .toast):
            return Layout(size: .init(width: 376, height: 52), cornerRadius: 9,
                bracketArm: 9, bracketStroke: 1, bracketInset: 5)
        }
    }

    static func size(style: DictationHUDStyle, variant: PointeDictationHUDVariant) -> CGSize {
        layout(style: style, variant: variant).size
    }
}

struct PointeDictationHUDRenderState: Equatable, Sendable {
    var style: DictationHUDStyle
    var variant: PointeDictationHUDVariant
    var palette: DictationHUDPalette
    var dynamics: DictationAudioDynamics
    var isDark: Bool
    var isListening: Bool
    var isFinishing: Bool
    var statusTintOverride: CursorRGBA? = nil
    fileprivate var layout: PointeDictationHUDMetrics.Layout {
        PointeDictationHUDMetrics.layout(style: style, variant: variant)
    }
}

// Only float4 lanes cross the Swift/MSL boundary. History is bound separately without Array metadata.
private struct HUDUniforms {
    typealias V = SIMD4<Float>
    let canvas, motion, levels, flags, wheel, led, seams, vu, oled, rule, wave, brackets, stringLine: V
    let shell, edge, groove, glass, metalBase, polish, lamp, low, mid, peak: V
    let paper, rim, pigment, ink, wash, lens, bracket, primary, secondary: V

    init(_ state: PointeDictationHUDRenderState, texture: MTLTexture) {
        func rect(_ r: CGRect) -> V { V(Float(r.minX), Float(r.minY), Float(r.width), Float(r.height)) }
        func color(_ c: CursorRGBA) -> V { V(Float(c.red), Float(c.green), Float(c.blue), Float(c.alpha)) }
        let m = state.layout, d = state.dynamics, p = state.palette, tint = state.statusTintOverride
        canvas = V(Float(m.size.width), Float(m.size.height), Float(m.cornerRadius), Float(m.size.width) / Float(texture.width))
        motion = V(Float(d.phase), Float(d.wheelAngle), d.stringExcitation, d.stringPluckX)
        levels = V(d.smoothedLevel, d.vuLevel, d.vuPeakHold, Float(m.size.height) / Float(texture.height))
        flags = V(state.isListening ? 1 : 0, state.isFinishing ? 1 : 0, state.isDark ? 1 : 0, tint == nil ? 0 : 1)
        wheel = V(Float(m.wheelCenter.x), Float(m.wheelCenter.y), Float(m.wheelRadius), Float(m.wellRadius))
        led = V(Float(m.ledCenter.x), Float(m.ledCenter.y), Float(m.ledRadius), Float(m.oledRadius))
        seams = V(Float(m.seams.x), Float(m.seams.y), 0, 0)
        vu = rect(m.vuRect); oled = rect(m.oledRect); rule = rect(m.ruleRect); wave = rect(m.waveRect)
        brackets = V(Float(m.bracketArm), Float(m.bracketStroke), Float(m.bracketInset), 0)
        stringLine = rect(m.stringBaseline)
        shell = color(p.recorderChassis); edge = color(p.recorderChassisEdgeLight); groove = color(p.recorderSeam)
        glass = color(p.recorderOLED); metalBase = color(p.recorderWheelBase); polish = color(p.recorderWheelHighlight)
        lamp = color(tint ?? p.recorderLED); low = color(p.recorderVULow); mid = color(p.recorderVUMid); peak = color(p.recorderVUPeak)
        paper = color(p.paperBase); rim = color(p.paperEdgeShadow); pigment = color(tint ?? p.paperMarginRule)
        ink = color(p.paperWavePrimary); wash = color(p.paperWaveSecondary)
        lens = color(p.apertureLensTint); bracket = color(tint ?? p.apertureBracket)
        primary = color(p.apertureStringPrimary); secondary = color(p.apertureStringSecondary)
    }
}

final class PointeDictationHUDMetalRenderer {
    static let shared: PointeDictationHUDMetalRenderer? = PointeDictationHUDMetalRenderer()
    fileprivate let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipelines: [DictationHUDStyle: MTLRenderPipelineState]

    private init?() {
        guard let gpu = MTLCreateSystemDefaultDevice(), let commands = gpu.makeCommandQueue() else { return nil }
        device = gpu
        queue = commands
        do {
            let library = try gpu.makeLibrary(source: Self.source, options: nil)
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = library.makeFunction(name: "hudVertex")
            desc.colorAttachments[0].pixelFormat = .bgra8Unorm
            var compiled = [DictationHUDStyle: MTLRenderPipelineState]()
            for style in DictationHUDStyle.allCases {
                desc.fragmentFunction = library.makeFunction(name: style.rawValue + "Fragment")
                compiled[style] = try gpu.makeRenderPipelineState(descriptor: desc)
            }
            pipelines = compiled
        } catch {
            NSLog("Pointe HUD Metal: %@", String(describing: error))
            return nil
        }
    }

    fileprivate func encode(_ state: PointeDictationHUDRenderState, into texture: MTLTexture) -> MTLCommandBuffer? {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let pipeline = pipelines[state.style], let buffer = queue.makeCommandBuffer(),
              let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        encoder.setRenderPipelineState(pipeline)
        var uniforms = HUDUniforms(state, texture: texture)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<HUDUniforms>.stride, index: 0)
        state.dynamics.history.withUnsafeBytes { encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 1) }
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        return buffer
    }

    func renderOffscreenCGImage(size: CGSize, scale: CGFloat, state: PointeDictationHUDRenderState) -> CGImage? {
        let w = (size.width * scale).rounded(), h = (size.height * scale).rounded()
        guard scale > 0, (1...16384).contains(w), (1...16384).contains(h) else { return nil }
        let width = Int(w), height = Int(h), row = (Int(w) * 4 + 255) & ~255
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        desc.storageMode = .private
        desc.usage = .renderTarget
        guard let texture = device.makeTexture(descriptor: desc),
              let pixels = device.makeBuffer(length: row * height, options: .storageModeShared),
              let buffer = encode(state, into: texture), let blit = buffer.makeBlitCommandEncoder() else { return nil }
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: width, height: height, depth: 1), to: pixels, destinationOffset: 0,
                  destinationBytesPerRow: row, destinationBytesPerImage: row * height)
        blit.endEncoding()
        buffer.commit()
        buffer.waitUntilCompleted()
        guard buffer.status == .completed, buffer.error == nil, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: Data(bytes: pixels.contents(), count: row * height) as CFData) else { return nil }
        let info = CGBitmapInfo.byteOrder32Little.union(CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue))
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: row,
                       space: space, bitmapInfo: info, provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    @MainActor private var snapshotCache: [(state: PointeDictationHUDRenderState, scale: CGFloat, image: CGImage)] = []

    @MainActor func cachedOffscreenCGImage(scale: CGFloat, state: PointeDictationHUDRenderState) -> CGImage? {
        let effectiveScale = max(1.0, scale)
        if let hit = snapshotCache.first(where: { $0.state == state && $0.scale == effectiveScale }) {
            return hit.image
        }
        guard let image = renderOffscreenCGImage(size: state.layout.size, scale: effectiveScale, state: state) else {
            return nil
        }
        snapshotCache.append((state: state, scale: effectiveScale, image: image))
        if snapshotCache.count > 16 {
            snapshotCache.removeFirst()
        }
        return image
    }

    enum PipelineVerification: Equatable {
        case verified
        case skippedNoMetalDevice
        case failed
    }

    static func verifyPipeline() -> PipelineVerification {
        guard MTLCreateSystemDefaultDevice() != nil else { return .skippedNoMetalDevice }
        guard let renderer = shared else { return .failed }
        let palette = DictationHUDPalette.make(pack: nil, trailTheme: .defaultNeon, isDark: false)
        let ok = DictationHUDStyle.allCases.allSatisfy { style in
            let state = PointeDictationHUDRenderState(style: style, variant: .fullCard, palette: palette,
                dynamics: .samplePreviewState(), isDark: false, isListening: true, isFinishing: false)
            guard let image = renderer.renderOffscreenCGImage(size: state.layout.size, scale: 0.5, state: state),
                  let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return false }
            let i = image.height / 2 * image.bytesPerRow + image.width / 2 * 4
            return bytes[3] == 0 && bytes[i+3] > 0 && (bytes[i] | bytes[i+1] | bytes[i+2]) != 0
        }
        return ok ? .verified : .failed
    }
}

@MainActor final class PointeDictationHUDMetalView: NSView {
    private var state: PointeDictationHUDRenderState?
    override var isOpaque: Bool { false }
    override func makeBackingLayer() -> CALayer {
        let surface = CAMetalLayer()
        surface.device = PointeDictationHUDMetalRenderer.shared?.device
        surface.pixelFormat = .bgra8Unorm
        surface.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        surface.isOpaque = false
        surface.framebufferOnly = true
        surface.presentsWithTransaction = false
        return surface
    }

    func update(state: PointeDictationHUDRenderState) {
        self.state = state
        if !wantsLayer { wantsLayer = true }
        renderFrameNow()
    }

    override func layout() { super.layout(); renderFrameNow() }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); renderFrameNow() }
    override func viewDidUnhide() { super.viewDidUnhide(); renderFrameNow() }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let changes = NSWindow.didChangeOcclusionStateNotification
        NotificationCenter.default.removeObserver(self, name: changes, object: nil)
        guard let window else { return }
        // A static toast may be laid out before the panel is first ordered on screen.
        NotificationCenter.default.addObserver(self, selector: #selector(visibilityChanged(_:)), name: changes, object: window)
        renderFrameNow()
    }
    @objc private func visibilityChanged(_ note: Notification) {
        if window?.occlusionState.contains(.visible) == true { renderFrameNow() }
    }

    func renderFrameNow() {
        guard let state, let window, window.isVisible, window.alphaValue > 0, !isHiddenOrHasHiddenAncestor, !bounds.isEmpty,
              let surface = layer as? CAMetalLayer, let renderer = PointeDictationHUDMetalRenderer.shared else { return }
        let scale = window.backingScaleFactor
        let pixels = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
        if surface.contentsScale != scale { surface.contentsScale = scale }
        if surface.drawableSize != pixels { surface.drawableSize = pixels }
        autoreleasepool {
            guard let drawable = surface.nextDrawable(), let buffer = renderer.encode(state, into: drawable.texture) else { return }
            buffer.present(drawable)
            buffer.commit()
        }
    }
}

struct PointeDictationHUDMetalBackdrop: NSViewRepresentable {
    let state: PointeDictationHUDRenderState
    var snapshotMode = false
    @Environment(\.displayScale) private var scale

    final class Coordinator {
        var lastState: PointeDictationHUDRenderState?
        var lastScale: CGFloat = 0
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? { state.layout.size }
    func makeNSView(context: Context) -> NSView { NSView(frame: .zero) }
    func updateNSView(_ host: NSView, context: Context) {
        if host.subviews.isEmpty || (host.subviews.first is NSImageView) != snapshotMode {
            let child: NSView = snapshotMode ? NSImageView() : PointeDictationHUDMetalView()
            child.frame = host.bounds
            child.autoresizingMask = [.width, .height]
            host.subviews = [child]
            context.coordinator.lastState = nil
            context.coordinator.lastScale = 0
        }
        if let view = host.subviews.first as? NSImageView {
            let effectiveScale = max(1.0, scale)
            guard context.coordinator.lastState != state || context.coordinator.lastScale != effectiveScale || view.image == nil else {
                return
            }
            let size = state.layout.size
            view.imageScaling = .scaleAxesIndependently
            view.image = PointeDictationHUDMetalRenderer.shared?.cachedOffscreenCGImage(scale: effectiveScale, state: state)
                .map { NSImage(cgImage: $0, size: size) }
            context.coordinator.lastState = state
            context.coordinator.lastScale = effectiveScale
        } else {
            (host.subviews.first as? PointeDictationHUDMetalView)?.update(state: state)
        }
    }
}

private extension PointeDictationHUDMetalRenderer {
    static let source = """
    #include <metal_stdlib>
    using namespace metal;
    struct HUD {
        float4 canvas, motion, levels, flags, wheel, led, seams, vu, oled, rule, wave, brackets, stringLine;
        float4 shell, edge, groove, glass, metalBase, polish, lamp, low, mid, peak;
        float4 paper, rim, pigment, ink, wash, lens, bracket, primary, secondary;
    };
    vertex float4 hudVertex(uint id [[vertex_id]]) {
        return float4(id == 1 ? 3.f : -1.f, id == 2 ? 3.f : -1.f, 0, 1);
    }
    float hash21(float2 p) {
        float3 a = fract(p.xyx * float3(.1031,.1030,.0973));
        a += dot(a, a.yzx + 33.33);
        return fract((a.x + a.y) * a.z);
    }
    float noise2(float2 p) {
        float2 i = floor(p), f = smoothstep(0.f,1.f,fract(p));
        return mix(mix(hash21(i),hash21(i+float2(1,0)),f.x),
                   mix(hash21(i+float2(0,1)),hash21(i+1),f.x),f.y) - .5;
    }
    float box(float2 p, float2 extent, float radius) {
        float2 q = abs(p) - extent + radius;
        return length(max(q,0.f)) + min(max(q.x,q.y),0.f) - radius;
    }
    float rect(float2 p, float4 r, float radius) { return box(p-r.xy-r.zw*.5,r.zw*.5,radius); }
    float cover(float d, float px) { return saturate(.5-d/px); }
    float3 paint(float3 c, float4 tint, float k) { return mix(c,tint.rgb,saturate(tint.a*k)); }
    float4 over(float4 c, float4 tint, float k) {
        float a = saturate(tint.a*k);
        return c*(1-a)+float4(tint.rgb,1)*a;
    }
    float history(constant float *h, float u) {
        float x = saturate(u)*47;
        int i = min(int(x),46);
        float a = h[max(i-1,0)], b = h[i], c = h[i+1], d = h[min(i+2,47)], t = x-i;
        return saturate(b+.5*t*(c-a+t*(2*a-5*b+4*c-d+t*(3*(b-c)+d-a))));
    }
    float3 dial(float3 c, float2 p, constant HUD &s, float px) {
        float r = length(p), R = s.wheel.z, well = s.wheel.w;
        float2 light = normalize(float2(-.62, -.78));
        float2 normal = p / max(r, .001f);
        float facing = dot(normal, light);
        float angle = s.motion.y;
        float2 axis = float2(cos(angle), sin(angle));
        float2 local = float2(dot(p, axis), dot(p, float2(-axis.y, axis.x)));

        // Recessed circular pocket with soft directional cast shadow & machined outer rim catchlight.
        float rimCatch = cover(abs(r - well) - .65 * px, px) * saturate(-facing * .85 + .15);
        c = paint(c, s.edge, rimCatch * .85);
        float wellShadow = smoothstep(0.f, 3.6f, well - length(p + light * 1.9));
        float3 wellFloor = s.shell.rgb * (.14 + .28 * wellShadow);
        c = mix(c, wellFloor, cover(r - well, px));

        // Monolithic lathe-turned brushed aluminum (concentric micro-grooves + silky satin cone,
        // strictly anchored to the fixed top-left light source — zero triangular radial sectors).
        float rn = saturate(r / max(R, 1.f));
        float groove1 = noise2(float2(r * 2.15, 3.7));
        float groove2 = noise2(float2(r * 4.8, 11.3));
        float lathe = (.022 * groove1 + .012 * groove2) * smoothstep(.04f, .22f, rn);
        float fineMicro = .008 * noise2(local * 1.9);

        // Smooth satin anisotropic sheen (broad soft 2-lobe brushed cone + subtle spherical top-left fill).
        float theta = atan2(p.y, p.x) - atan2(light.y, light.x);
        float satinWave = .5 + .5 * cos(2.f * theta);
        float satin = pow(satinWave, 1.45) * (.32 + .10 * facing);
        float softDome = .11 * facing * (1.f - .35 * rn) + .055 * (1.f - rn * rn);
        float3 disk = mix(s.metalBase.rgb, s.polish.rgb, saturate(.24 + satin + softDome)) + lathe + fineMicro;

        // Subtle outer chamfer bevel & precision diamond edge around the wheel perimeter.
        float chamferMask = smoothstep(.84f, .96f, rn);
        disk += chamferMask * (.11 * facing - .065 * saturate(-facing));
        float edgeRim = cover(abs(r - (R - .75)) - .55, px);
        disk += edgeRim * (.16 * saturate(facing) - .07 * saturate(-facing));

        // Subtle machined spindle cap at the wheel axis for hardware coherence.
        float hubR = max(2.0f, .095f * R);
        float hubMask = cover(r - hubR, px);
        float hubShade = .04 * facing - .03;
        disk = mix(disk, disk * .90 + hubShade, hubMask * .55);

        // Smooth concave spherical finger dimple rotating cleanly with the wheel,
        // lit dynamically against the fixed top-left light source.
        float dimpleR = .195f * R;
        float2 dent = p - axis * (.58f * R);
        float q = length(dent) / max(dimpleR, .001f);
        if (q < 1.35f) {
            float inside = cover(q - 1.f, px / max(dimpleR, .001f));
            // Spherical normal of a shallow concave dimple slopes opposite to radial vector `dent`.
            float2 dN = dent / max(dimpleR, .001f);
            float z = sqrt(max(.08f, 1.f - min(.92f, dot(dN, dN))));
            float3 surfN = normalize(float3(-dN.x * .68f, -dN.y * .68f, z));
            float3 light3 = normalize(float3(light.x * .72f, light.y * .72f, .68f));
            float ndotl = dot(surfN, light3);
            float3 halfV = normalize(light3 + float3(0.f, 0.f, 1.f));
            float spec = pow(saturate(dot(surfN, halfV)), 14.f);
            float rimSmooth = exp(-18.f * (q - .96f) * (q - .96f));
            float3 dentCol = mix(s.metalBase.rgb * .62f, s.polish.rgb * .96f, saturate(.22f + .55f * ndotl)) + .16f * spec;
            disk = mix(disk, dentCol, inside);
            disk += rimSmooth * (.065f * dot(dN, -light) - .025f);
        }

        // Crisp cast edge shadow separating disk perimeter from well floor.
        return mix(c, disk, cover(r - R, px));
    }
    float3 meter(float3 c, float2 p, constant HUD &s, float px) {
        float d = rect(p,s.vu,3);
        c = paint(c,s.edge,cover(d-px,px));
        c = mix(c,float3(.033,.031,.029)+.04*cover(d+1.3,px),cover(d,px));
        float pitch = (s.vu.w-5)*.1, y = s.vu.y+s.vu.w-2.5-p.y;
        float bar = clamp(floor(y/pitch),0.f,9.f);
        float2 b = float2(p.x-s.vu.x-s.vu.z*.5,y-(bar+.5)*pitch);
        float dist = box(b,float2(s.vu.z*.5-2.5,pitch*.5-1),1.1);
        float3 dye = bar>=8 ? s.peak.rgb : mix(s.low.rgb,s.mid.rgb,bar/7);
        bool on = bar<ceil(s.levels.y*10-.01) || bar==ceil(s.levels.z*10-.01)-1;
        float3 diffuser = on ? dye*(.97+.052*b.y)+.045 : float3(.135,.13,.122)+.026*dye;
        return mix(c,diffuser,cover(dist,px)) + (on ? .14 : 0.)*dye*exp(-abs(dist)*.85);
    }
    fragment float4 pocketRecorderFragment(float4 pos [[position]], constant HUD &s [[buffer(0)]]) {
        float px = s.canvas.w;
        float2 size = s.canvas.xy, p = pos.xy*float2(px,s.levels.w), uv = p/size;
        float d = box(p-size*.5,size*.5,s.canvas.z);
        float3 c = s.shell.rgb + (.5-dot(uv,float2(.31,.69)))*.064;
        c += .026*noise2(p*1.9)+.016*(hash21(floor(pos.xy))-.5);
        if (s.seams.x>0) {
            float2 gap = p-s.seams.xy;
            float line = max(abs(gap.x-.5*px),gap.y);
            c = paint(c,s.edge,cover(min(max(abs(gap.x-1.5*px),gap.y),abs(gap.y-1.5*px))-.5*px,px));
            c = paint(c,s.groove,cover(min(line,abs(gap.y-.5*px))-.5*px,px));
            if (abs(p.x-s.vu.x-.5*s.vu.z)<.5*s.vu.z+6) c = meter(c,p,s,px);
        }
        if (s.wheel.z>0 && distance(p,s.wheel.xy)<s.wheel.w+2) c = dial(c,p-s.wheel.xy,s,px);
        float g = rect(p,s.oled,s.led.w), top = saturate((p.y-s.oled.y)/s.oled.w);
        float sheen = .035*(1-smoothstep(.02f,.74f,(p.x-s.oled.x)/s.oled.z+.48*top));
        float3 pane = s.glass.rgb+sheen+(.13*top-.061)*cover(-g-1.5,px);
        c = mix(c,pane,cover(g,px));
        float2 l = p-s.led.xy;
        float r = length(l), radius = s.led.z;
        if ((s.wheel.z>0 || s.flags.w>0) && r<radius*4) {
            float power = s.flags.y>0 ? .68+.14*sin(s.motion.x*3.6) : max(s.flags.w,.28+s.flags.x*.45+.39*s.levels.x);
            c = mix(c,float3(.105+.058*l.y/radius),cover(r-radius-.9,px));
            float3 dome = s.lamp.rgb*power*(1.12-.36*r/radius)+.56*cover(length(l+radius*.32)-radius*.21,px);
            c = mix(c,dome,cover(r-radius,px))+.095*power*s.lamp.rgb*exp(-.38*r*r/(radius*radius));
        }
        float bevel = cover(-d-.95,px), light = saturate(.98-.36*uv.x-.69*uv.y);
        c = paint(c,s.edge,bevel*light)-bevel*(1-light)*mix(.105,.042,s.flags.z);
        return float4(saturate(c),1)*cover(d,px);
    }
    float stroke(float delta, float width, float px) {
        float slope = dfdx(delta)/px;
        return cover(abs(delta)*rsqrt(1+slope*slope)-.5*width,px);
    }
    fragment float4 inkAndSlipFragment(float4 pos [[position]], constant HUD &s [[buffer(0)]],
                                       constant float *h [[buffer(1)]]) {
        float px = s.canvas.w, level = s.levels.x;
        float2 p = pos.xy*float2(px,s.levels.w), center = s.canvas.xy*.5;
        float d = box(p-center,center,s.canvas.z), pulp = hash21(floor(pos.xy))-.5;
        float grain = .028*noise2(p*float2(.24,1.7))+.017*noise2(p*float2(2.3,.56))+.021*pulp;
        float3 c = s.paper.rgb+grain-.019*exp(min(d,0.f)*.18);
        c = paint(c,s.rim,cover(-d-.75-.18*pulp,px));
        float4 rule = s.rule;
        float inset = level*.65;
        rule.y -= inset; rule.w += 2*inset;
        float tip = smoothstep(.36f,.5f,abs((p.y-rule.y)/rule.w-.5));
        c = paint(c,s.pigment,cover(rect(p,rule,.24),px)*(.92+tip*(.19*level-.09)));
        if (s.wave.z>0 && s.flags.x+s.flags.y>0) {
            float u = (p.x-s.wave.x)/s.wave.z, y = p.y-s.wave.y-s.wave.w*.5;
            float t = u*(s.wave.z>100 ? 44.f : 12.f)-s.motion.x*2.8;
            float taper = smoothstep(0.f,.095f,min(u,1-u)), a = history(h,u), b = history(h,u+.017);
            float mainY = (1+11*a)*(.8*sin(t)+.2*sin(2.7*t+.5));
            float echoY = (1+8*b)*(.78*sin(t+.75)+.22*sin(2.3*t))+.85;
            c = paint(c,s.wash,.59*taper*stroke(y-echoY,.95*taper,px));
            c = paint(c,s.ink,taper*stroke(y-mainY,(1.16+.32*a)*taper,px));
        }
        return float4(saturate(c),1)*cover(d,px);
    }
    fragment float4 studioApertureFragment(float4 pos [[position]], constant HUD &s [[buffer(0)]],
                                            constant float *h [[buffer(1)]]) {
        float px = s.canvas.w, arm = s.brackets.x, thickness = s.brackets.y;
        float2 p = pos.xy*float2(px,s.levels.w), center = s.canvas.xy*.5, q = (p-center)/center;
        float density = dot(q,q)*.034, alpha = saturate(s.lens.a+density);
        float4 c = float4((s.lens.rgb+.012*(hash21(floor(pos.xy))-.5)-density*.31)*alpha,alpha);
        float2 b = center-abs(p-center)-s.brackets.z;
        float2 extent = .5*float2(arm,thickness);
        float corner = min(box(b-extent,extent,.18),box(b-extent.yx,extent.yx,.18));
        c = over(c,s.bracket,cover(corner,px)*(1+.32*s.levels.x));
        if (s.stringLine.z>0 && s.flags.x+s.flags.y>0) {
            float u = saturate((p.x-s.stringLine.x)/s.stringLine.z), x = M_PI_F*u, t = s.motion.x*13;
            float pluck = (u-s.motion.w)*7, env = pow(max(0.f,sin(x)),1.5f);
            float carrier = sin(5*x)*cos(t)+.39*sin(9*x)*cos(1.8*t)+.18*sin(16*x)*cos(3.2*t);
            float amp = .24+s.motion.z*(1.6+3.5*exp(-pluck*pluck))+2.2*history(h,u);
            float y = p.y-s.stringLine.y-env*amp*carrier*(s.stringLine.z<400 ? .58 : 1.);
            float4 dye = mix(s.primary,s.secondary,smoothstep(0.f,1.f,u));
            float span = cover(abs(p.x-s.stringLine.x-.5*s.stringLine.z)-.5*s.stringLine.z,px);
            c = over(c,dye,span*.16*exp(-y*y/13));
            c = over(c,dye,span*stroke(y,1.15,px));
        }
        return c*cover(box(p-center,center,s.canvas.z),px);
    }
    """
}

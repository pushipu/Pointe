import AppKit
import PointeCore
import SwiftUI

/// Split obsidian/alabaster studio backdrop so both light and dark cursor sprites pop clearly.
struct PointeSplitSwatchBackground: View {
    private static let darkColor = Color(sRGB: 0x0D, 0x11, 0x18)
    private static let lightColor = Color(sRGB: 0xF3, 0xF5, 0xFA)
    var tint: Color? = nil

    var body: some View {
        ZStack {
            HStack(spacing: 0) {
                ZStack {
                    Self.darkColor
                    if let tint {
                        RadialGradient(
                            colors: [tint.opacity(0.24), .clear],
                            center: .center,
                            startRadius: 2,
                            endRadius: 90
                        )
                    }
                }
                ZStack {
                    Self.lightColor
                    if let tint {
                        RadialGradient(
                            colors: [tint.opacity(0.14), .clear],
                            center: .center,
                            startRadius: 2,
                            endRadius: 90
                        )
                    }
                }
            }
            Rectangle()
                .fill(Color.gray.opacity(0.22))
                .frame(width: 1)
        }
        .flipsForRightToLeftLayoutDirection(false)
    }
}

/// Crisp vector rendering of the standard macOS pointer arrow.
struct ClassicMacArrowGlyph: View {
    var body: some View {
        Canvas { context, size in
            let sx = size.width / 24.0
            let sy = size.height / 28.0
            var path = Path()
            path.move(to: CGPoint(x: 5 * sx, y: 3 * sy))
            path.addLine(to: CGPoint(x: 5 * sx, y: 22 * sy))
            path.addLine(to: CGPoint(x: 9.6 * sx, y: 17.6 * sy))
            path.addLine(to: CGPoint(x: 12.6 * sx, y: 24.2 * sy))
            path.addLine(to: CGPoint(x: 15.3 * sx, y: 23.0 * sy))
            path.addLine(to: CGPoint(x: 12.2 * sx, y: 16.5 * sy))
            path.addLine(to: CGPoint(x: 18.0 * sx, y: 16.5 * sy))
            path.closeSubpath()

            context.stroke(
                path,
                with: .color(.white),
                style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round)
            )
            context.fill(path, with: .color(.black))
        }
        .shadow(color: .black.opacity(0.30), radius: 1.5, y: 0.9)
        .flipsForRightToLeftLayoutDirection(false)
    }
}

/// Computes deterministic quantized phase `[0, 1)` for 24 fps animated cursor previews.
enum CursorPreviewClock {
    static func phase(at date: Date, frameCount: Int, fps: Double) -> CGFloat {
        let cycleDuration = Double(frameCount) / fps
        guard cycleDuration > 0 else { return 0 }
        let elapsed = date.timeIntervalSinceReferenceDate
        let wrapped = elapsed.truncatingRemainder(dividingBy: cycleDuration)
        let normalized = wrapped >= 0 ? wrapped : wrapped + cycleDuration
        let frameIndex = min(frameCount - 1, max(0, Int((normalized / cycleDuration) * Double(frameCount))))
        return CGFloat(frameIndex) / CGFloat(frameCount)
    }
}

/// Renders a single cursor pack role at `phase`, backed by a non-blocking LRU `CGImage` cache.
@MainActor
struct RenderedCursorGlyphImage: View {
    let pack: CursorPack
    let role: CursorPackRole
    let phase: CGFloat
    let pointSize: CGFloat
    var sizeTier: CursorSizeTier = .standard
    var prewarmAllFrames: Bool = false

    @State private var loadedImage: CGImage?
    @State private var loadedSlotKey: String = ""

    var body: some View {
        let lookup = CursorPreviewFrameCache.shared.lookup(
            for: pack,
            role: role,
            phase: phase,
            pointSize: pointSize,
            sizeTier: sizeTier
        )
        let slotKey = "\(pack.id)|\(role.rawValue)"
        let displayImage = lookup.image ?? (loadedSlotKey == slotKey ? loadedImage : nil)
        let requestID: String = lookup.isExactHit ? "ok" : "\(lookup.glyphKey)|\(lookup.phasePermille)"

        Group {
            if let cgImage = displayImage {
                Image(decorative: cgImage, scale: 2.0, orientation: .up)
                    .interpolation(.high)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: pointSize, height: pointSize)
                    .flipsForRightToLeftLayoutDirection(false)
            } else {
                Color.clear
                    .frame(width: pointSize, height: pointSize)
            }
        }
        .task(id: requestID) {
            guard !lookup.isExactHit else { return }
            if let image = await CursorPreviewFrameCache.shared.ensureImage(
                for: pack,
                role: role,
                phase: phase,
                pointSize: pointSize,
                sizeTier: sizeTier
            ), !Task.isCancelled {
                loadedSlotKey = slotKey
                loadedImage = image
            }
        }
    }
}

/// Animated (when active) or crisp static view of a single cursor glyph.
struct AnimatedCursorGlyph: View {
    let pack: CursorPack
    let role: CursorPackRole
    let pointSize: CGFloat
    let animating: Bool
    var sizeTier: CursorSizeTier = .standard
    var reducedMotion: Bool = false

    var body: some View {
        if animating && pack.animated && !reducedMotion && !PointeEnvironment.isIsolatedRun {
            let fps = min(24.0, max(12.0, pack.fps))
            let frameCount = max(2, pack.frameCount)
            TimelineView(.periodic(from: .now, by: 1.0 / fps)) { context in
                let phase = CursorPreviewClock.phase(at: context.date, frameCount: frameCount, fps: fps)
                RenderedCursorGlyphImage(
                    pack: pack,
                    role: role,
                    phase: phase,
                    pointSize: pointSize,
                    sizeTier: sizeTier,
                    prewarmAllFrames: true
                )
            }
        } else {
            let phase: CGFloat = (reducedMotion || !pack.animated) ? 0 : 0.14
            RenderedCursorGlyphImage(pack: pack, role: role, phase: phase, pointSize: pointSize, sizeTier: sizeTier)
        }
    }
}

struct CursorPreviewLookup {
    let glyphKey: String
    let phasePermille: Int
    let image: CGImage?
    let isExactHit: Bool
}

@MainActor
final class CursorPreviewFrameCache {
    static let shared = CursorPreviewFrameCache()
    static let idleAnimatedPhase: CGFloat = 0.14
    static let primaryCardRoles: [CursorPackRole] = [.arrow, .pointingHand]
    static let heroPreviewRoles: [CursorPackRole] = [.arrow, .pointingHand, .iBeam, .openHand, .wait]

    private let frameCache: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.countLimit = 2600
        cache.totalCostLimit = 80 * 1024 * 1024
        return cache
    }()

    private let lastKnownByGlyph: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.countLimit = 320
        cache.totalCostLimit = 12 * 1024 * 1024
        return cache
    }()

    private var inFlightTasks: [String: Task<Void, Never>] = [:]
    private var catalogWarmTask: Task<Void, Never>?
    private var catalogWarmKey: String?
    private var catalogWarmCompleted: Bool = false
    private var hoverWarmTask: Task<Void, Never>?
    private var hoverWarmPackID: String?

    private init() {}

    /// Maps UI point sizes to a single canonical `96 px` bucket for standard previews (`<= 56 pt`)
    /// so the menu-bar popover, sidebar, gallery cards, and hero stage share one `CGImage` cache.
    static func canonicalPixelSize(for pointSize: CGFloat) -> Int {
        if pointSize <= 56 { return 96 }
        return min(192, max(96, Int((pointSize * 2).rounded())))
    }

    static func idlePhase(for pack: CursorPack) -> CGFloat {
        pack.animated ? idleAnimatedPhase : 0
    }

    func lookup(
        for pack: CursorPack,
        role: CursorPackRole,
        phase: CGFloat,
        pointSize: CGFloat,
        sizeTier: CursorSizeTier = .standard
    ) -> CursorPreviewLookup {
        let pixelSize = Self.canonicalPixelSize(for: pointSize)
        guard let glyph = pack.glyph(for: role) else {
            return CursorPreviewLookup(glyphKey: "missing:\(pack.id):\(role.rawValue)", phasePermille: 0, image: nil, isExactHit: true)
        }

        let effectiveTier = effectiveSizeTier(for: glyph, requested: sizeTier)
        let glyphKey = makeGlyphKey(pack: pack, role: role, sizeTier: effectiveTier, pixelSize: pixelSize)
        let clamped = normalizedPhase(phase, for: pack, glyph: glyph)
        let permille = Int((clamped * 1000).rounded())
        let frameKey = "\(glyphKey)#\(permille)" as NSString

        if let exact = frameCache.object(forKey: frameKey) {
            return CursorPreviewLookup(glyphKey: glyphKey, phasePermille: permille, image: exact, isExactHit: true)
        }

        if PointeEnvironment.isIsolatedRun,
           let rendered = MBCursorPackRenderer.renderPreviewFrame(
               glyph: glyph,
               palette: pack.palette,
               phase: clamped,
               pixelSize: pixelSize,
               sizeTier: effectiveTier
           ) {
            store(image: rendered, glyphKey: glyphKey, permille: permille)
            return CursorPreviewLookup(glyphKey: glyphKey, phasePermille: permille, image: rendered, isExactHit: true)
        }

        let fallback = lastKnownByGlyph.object(forKey: glyphKey as NSString)
        return CursorPreviewLookup(glyphKey: glyphKey, phasePermille: permille, image: fallback, isExactHit: false)
    }

    func ensureImage(
        for pack: CursorPack,
        role: CursorPackRole,
        phase: CGFloat,
        pointSize: CGFloat,
        sizeTier: CursorSizeTier = .standard,
        allFrames: Bool = false
    ) async -> CGImage? {
        let pixelSize = Self.canonicalPixelSize(for: pointSize)
        guard let glyph = pack.glyph(for: role) else { return nil }

        let effectiveTier = effectiveSizeTier(for: glyph, requested: sizeTier)
        let glyphKey = makeGlyphKey(pack: pack, role: role, sizeTier: effectiveTier, pixelSize: pixelSize)
        let clamped = normalizedPhase(phase, for: pack, glyph: glyph)
        let permille = Int((clamped * 1000).rounded())
        let frameKey = "\(glyphKey)#\(permille)" as NSString

        if let exact = frameCache.object(forKey: frameKey) {
            return exact
        }

        let shouldRenderCycle = allFrames && isAnimatedGlyph(pack: pack, glyph: glyph)
        let targetPhases: [CGFloat]
        if shouldRenderCycle {
            targetPhases = cyclePhases(for: pack, including: clamped)
        } else {
            targetPhases = [clamped]
        }

        let flightKey = shouldRenderCycle ? "\(glyphKey)|cycle" : "\(glyphKey)|\(permille)"
        let worker: Task<Void, Never>
        if let existing = inFlightTasks[flightKey] {
            worker = existing
        } else if !shouldRenderCycle, let cycleWorker = inFlightTasks["\(glyphKey)|cycle"] {
            worker = cycleWorker
        } else {
            let palette = pack.palette
            worker = Task { [weak self] in
                let frames = await Task.detached(priority: .userInitiated) {
                    MBCursorPackRenderer.renderPreviewFrames(
                        glyph: glyph,
                        palette: palette,
                        phases: targetPhases,
                        pixelSize: pixelSize,
                        sizeTier: effectiveTier
                    )
                }.value
                guard let self else { return }
                for item in frames {
                    let p = Int((item.phase * 1000).rounded())
                    self.store(image: item.image, glyphKey: glyphKey, permille: p)
                }
                self.inFlightTasks.removeValue(forKey: flightKey)
            }
            inFlightTasks[flightKey] = worker
        }

        await worker.value
        return frameCache.object(forKey: frameKey) ?? lastKnownByGlyph.object(forKey: glyphKey as NSString)
    }

    /// Pre-renders all animation frames of `pack`'s hero preview roles off the main thread
    /// so hovering or switching packs animates immediately with zero frame drops.
    func prewarmPack(
        _ pack: CursorPack,
        sizeTier: CursorSizeTier,
        includeAnimationCycle: Bool = true,
        forHover: Bool = false
    ) {
        if forHover {
            if hoverWarmPackID == pack.id, hoverWarmTask != nil { return }
            hoverWarmTask?.cancel()
            hoverWarmPackID = pack.id
            hoverWarmTask = Task(priority: .userInitiated) { [weak self] in
                guard let self else { return }
                let pixelSize = Self.canonicalPixelSize(for: 42)
                for role in Self.heroPreviewRoles {
                    if Task.isCancelled { return }
                    await self.warmSingleGlyph(
                        pack: pack,
                        role: role,
                        sizeTier: sizeTier,
                        pixelSize: pixelSize,
                        includeAnimationCycle: includeAnimationCycle
                    )
                }
                if self.hoverWarmPackID == pack.id {
                    self.hoverWarmTask = nil
                }
            }
            return
        }

        let pixelSize = Self.canonicalPixelSize(for: 42)
        for role in Self.heroPreviewRoles {
            Task(priority: .userInitiated) { [weak self] in
                await self?.warmSingleGlyph(
                    pack: pack,
                    role: role,
                    sizeTier: sizeTier,
                    pixelSize: pixelSize,
                    includeAnimationCycle: includeAnimationCycle
                )
            }
        }
    }

    private func warmSingleGlyph(
        pack: CursorPack,
        role: CursorPackRole,
        sizeTier: CursorSizeTier,
        pixelSize: Int,
        includeAnimationCycle: Bool,
        priority: TaskPriority = .userInitiated
    ) async {
        guard let glyph = pack.glyph(for: role) else { return }
        let effectiveTier = effectiveSizeTier(for: glyph, requested: sizeTier)
        let glyphKey = makeGlyphKey(pack: pack, role: role, sizeTier: effectiveTier, pixelSize: pixelSize)
        let renderCycle = includeAnimationCycle && isAnimatedGlyph(pack: pack, glyph: glyph)
        let flightKey = renderCycle ? "\(glyphKey)|cycle" : "\(glyphKey)|idle"
        if let existing = inFlightTasks[flightKey] {
            await existing.value
            return
        }

        let idle = normalizedPhase(Self.idlePhase(for: pack), for: pack, glyph: glyph)
        let idlePermille = Int((idle * 1000).rounded())
        if !renderCycle, frameCache.object(forKey: "\(glyphKey)#\(idlePermille)" as NSString) != nil {
            return
        }

        let targetPhases: [CGFloat]
        if renderCycle {
            let all = cyclePhases(for: pack, including: idle)
            let missing = all.filter { phase in
                let p = Int((phase * 1000).rounded())
                return frameCache.object(forKey: "\(glyphKey)#\(p)" as NSString) == nil
            }
            if missing.isEmpty { return }
            targetPhases = missing
        } else {
            targetPhases = [idle]
        }

        let palette = pack.palette
        let worker = Task { [weak self] in
            let frames = await Task.detached(priority: priority) {
                MBCursorPackRenderer.renderPreviewFrames(
                    glyph: glyph,
                    palette: palette,
                    phases: targetPhases,
                    pixelSize: pixelSize,
                    sizeTier: effectiveTier
                )
            }.value
            guard let self else { return }
            for item in frames {
                let p = Int((item.phase * 1000).rounded())
                self.store(image: item.image, glyphKey: glyphKey, permille: p)
            }
            self.inFlightTasks.removeValue(forKey: flightKey)
        }
        inFlightTasks[flightKey] = worker
        await worker.value
    }

    func cancelHoverPrewarm() {
        hoverWarmTask?.cancel()
        hoverWarmTask = nil
        hoverWarmPackID = nil
    }

    func cancelCatalogPrewarm() {
        catalogWarmTask?.cancel()
        catalogWarmTask = nil
        if !catalogWarmCompleted {
            catalogWarmKey = nil
        }
    }

    /// Warms static preview frames for the entire gallery catalog (card roles first, then hero roles),
    /// followed by the active pack and remaining animated cycles one glyph at a time at `.background`
    /// priority so opening the window or sweeping across cards stays completely smooth.
    func prewarmCatalog(packs: [CursorPack], activePack: CursorPack?, sizeTier: CursorSizeTier) {
        let key = "\(sizeTier.rawValue)|\(activePack?.id ?? "-")|\(packs.count)|\(packs.map(\.id).joined(separator: ","))"
        if catalogWarmKey == key && (catalogWarmCompleted || catalogWarmTask != nil) {
            return
        }
        catalogWarmTask?.cancel()
        catalogWarmKey = key
        catalogWarmCompleted = false
        let pixelSize = Self.canonicalPixelSize(for: 42)
        let primarySnapshot: [(pack: CursorPack, role: CursorPackRole)] = {
            var items: [(CursorPack, CursorPackRole)] = []
            items.reserveCapacity(packs.count * Self.heroPreviewRoles.count)
            for pack in packs {
                for role in Self.primaryCardRoles {
                    items.append((pack, role))
                }
            }
            let secondaryRoles = Self.heroPreviewRoles.filter { !Self.primaryCardRoles.contains($0) }
            for pack in packs {
                for role in secondaryRoles {
                    items.append((pack, role))
                }
            }
            return items
        }()

        let orderedAnimated: [CursorPack] = {
            var list: [CursorPack] = []
            if let activePack, activePack.animated { list.append(activePack) }
            for pack in packs where pack.animated && pack.id != activePack?.id {
                list.append(pack)
            }
            return list
        }()

        catalogWarmTask = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            // 1) All static preview frames first (card roles -> hero roles) for instant hover display.
            for (pack, role) in primarySnapshot {
                if Task.isCancelled { return }
                let idle = Self.idlePhase(for: pack)
                let check = self.lookup(for: pack, role: role, phase: idle, pointSize: 42, sizeTier: sizeTier)
                if check.isExactHit { continue }
                await self.warmSingleGlyph(
                    pack: pack,
                    role: role,
                    sizeTier: sizeTier,
                    pixelSize: pixelSize,
                    includeAnimationCycle: false,
                    priority: .utility
                )
            }
            // 2) Full 24-frame cycles lazily, one glyph at a time, so animation hits cache with zero stutter.
            for pack in orderedAnimated {
                for role in Self.heroPreviewRoles {
                    if Task.isCancelled { return }
                    await self.warmSingleGlyph(
                        pack: pack,
                        role: role,
                        sizeTier: sizeTier,
                        pixelSize: pixelSize,
                        includeAnimationCycle: true,
                        priority: pack.id == activePack?.id ? .utility : .background
                    )
                    await Task.yield()
                }
            }
            if !Task.isCancelled && self.catalogWarmKey == key {
                self.catalogWarmCompleted = true
                self.catalogWarmTask = nil
            }
        }
    }

    private func store(image: CGImage, glyphKey: String, permille: Int) {
        let cost = max(1, image.bytesPerRow * image.height)
        frameCache.setObject(image, forKey: "\(glyphKey)#\(permille)" as NSString, cost: cost)
        lastKnownByGlyph.setObject(image, forKey: glyphKey as NSString, cost: cost)
    }

    private func effectiveSizeTier(for glyph: CursorGlyphRecipe, requested: CursorSizeTier) -> CursorSizeTier {
        if glyph.raster?.hasOpticalVariants == true || glyph.hotSpot1x != nil || glyph.hotSpot4x != nil {
            return requested
        }
        return .standard
    }

    private func isAnimatedGlyph(pack: CursorPack, glyph: CursorGlyphRecipe) -> Bool {
        guard pack.animated && pack.frameCount > 1 else { return false }
        if let raster = glyph.raster, raster.animationPreset == .none {
            return false
        }
        return true
    }

    private func normalizedPhase(_ phase: CGFloat, for pack: CursorPack, glyph: CursorGlyphRecipe) -> CGFloat {
        guard isAnimatedGlyph(pack: pack, glyph: glyph) else { return 0 }
        return min(1, max(0, phase.isFinite ? phase : 0))
    }

    private func cyclePhases(for pack: CursorPack, including extraPhase: CGFloat) -> [CGFloat] {
        let count = max(2, pack.frameCount)
        var phases: [CGFloat] = []
        phases.reserveCapacity(count + 2)
        var seen: Set<Int> = []
        func appendUnique(_ value: CGFloat) {
            let clamped = min(1, max(0, value))
            let permille = Int((clamped * 1000).rounded())
            if seen.insert(permille).inserted {
                phases.append(clamped)
            }
        }
        appendUnique(extraPhase)
        appendUnique(Self.idlePhase(for: pack))
        for i in 0..<count {
            appendUnique(CGFloat(i) / CGFloat(count))
        }
        return phases
    }

    private func makeGlyphKey(pack: CursorPack, role: CursorPackRole, sizeTier: CursorSizeTier, pixelSize: Int) -> String {
        let stamp: String
        if case .generated(_, let date) = pack.source {
            stamp = String(date.timeIntervalSinceReferenceDate.bitPattern)
        } else {
            stamp = "b"
        }
        return "\(pack.id)|\(stamp)|\(role.rawValue)|\(sizeTier.rawValue)|\(pixelSize)"
    }
}

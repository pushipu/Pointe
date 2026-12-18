import AppKit
import CoreGraphics
import Foundation
import ImageIO
import PointeCore
import SwiftUI
import UniformTypeIdentifiers

if let snapIdx = CommandLine.arguments.firstIndex(of: "--render-snapshots"),
   snapIdx + 1 < CommandLine.arguments.count {
    precondition(PointeEnvironment.isIsolatedRun, "Snapshot export must run in isolated mode")
    let outDir = URL(fileURLWithPath: CommandLine.arguments[snapIdx + 1], isDirectory: true)
    try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

    let packs = BuiltinCursorPacks.all
    let rowH = 112
    let colW = 620
    let width = colW * 2
    let height = rowH * packs.count
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil, width: width, height: height,
        bitsPerComponent: 8, bytesPerRow: width * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        fputs("Failed to allocate audit bitmap\n", stderr)
        exit(1)
    }

    // Flip to top-left coordinates for predictable row drawing.
    ctx.translateBy(x: 0, y: CGFloat(height))
    ctx.scaleBy(x: 1, y: -1)

    let darkBG = CGColor(srgbRed: 13 / 255.0, green: 17 / 255.0, blue: 24 / 255.0, alpha: 1)
    let lightBG = CGColor(srgbRed: 243 / 255.0, green: 245 / 255.0, blue: 250 / 255.0, alpha: 1)
    let divider = CGColor(srgbRed: 0.4, green: 0.44, blue: 0.5, alpha: 0.45)

    func drawImageTopLeft(_ img: CGImage, in rect: CGRect) {
        ctx.saveGState()
        ctx.translateBy(x: rect.minX, y: rect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(img, in: CGRect(origin: .zero, size: rect.size))
        ctx.restoreGState()
    }

    for (idx, pack) in packs.enumerated() {
        let y0 = idx * rowH
        ctx.setFillColor(darkBG)
        ctx.fill(CGRect(x: 0, y: y0, width: colW, height: rowH))
        ctx.setFillColor(lightBG)
        ctx.fill(CGRect(x: colW, y: y0, width: colW, height: rowH))
        ctx.setFillColor(divider)
        ctx.fill(CGRect(x: 0, y: y0 + rowH - 1, width: width, height: 1))

        guard let arrow = pack.glyph(for: .arrow),
              let hand = pack.glyph(for: .pointingHand),
              let wait = pack.glyph(for: .wait),
              let a1 = MBCursorPackRenderer.renderStrip(glyph: arrow, palette: pack.palette, frameCount: 1, fps: 24, reducedMotion: true, sizeTier: .standard, scales: [2])?.images.first,
              let a1Small = MBCursorPackRenderer.renderStrip(glyph: arrow, palette: pack.palette, frameCount: 1, fps: 24, reducedMotion: true, sizeTier: .standard, scales: [1])?.images.first,
              let a2 = MBCursorPackRenderer.renderStrip(glyph: arrow, palette: pack.palette, frameCount: 1, fps: 24, reducedMotion: true, sizeTier: .large, scales: [2])?.images.first,
              let a4 = MBCursorPackRenderer.renderStrip(glyph: arrow, palette: pack.palette, frameCount: 1, fps: 24, reducedMotion: true, sizeTier: .giant, scales: [1])?.images.first,
              let h1 = MBCursorPackRenderer.renderStrip(glyph: hand, palette: pack.palette, frameCount: 1, fps: 24, reducedMotion: true, sizeTier: .standard, scales: [2])?.images.first,
              let w1 = MBCursorPackRenderer.renderStrip(glyph: wait, palette: pack.palette, frameCount: 1, fps: 24, reducedMotion: true, sizeTier: .standard, scales: [2])?.images.first,
              let h1s = MBCursorPackRenderer.renderStrip(glyph: hand, palette: pack.palette, frameCount: 1, fps: 24, reducedMotion: true, sizeTier: .standard, scales: [1])?.images.first,
              let w1s = MBCursorPackRenderer.renderStrip(glyph: wait, palette: pack.palette, frameCount: 1, fps: 24, reducedMotion: true, sizeTier: .standard, scales: [1])?.images.first
        else { continue }

        for side in 0...1 {
            let ox = side * colW
            // Label: 24px (1x @1x), 48px (1x @2x Retina), 64px (2x optical), 96px (4x optical), hand, wait, tiny hand/wait
            drawImageTopLeft(a1Small, in: CGRect(x: ox + 20, y: y0 + 44, width: 24, height: 24))
            drawImageTopLeft(a1, in: CGRect(x: ox + 66, y: y0 + 32, width: 48, height: 48))
            drawImageTopLeft(a2, in: CGRect(x: ox + 138, y: y0 + 20, width: 72, height: 72))
            drawImageTopLeft(a4, in: CGRect(x: ox + 232, y: y0 + 8, width: 96, height: 96))
            drawImageTopLeft(h1, in: CGRect(x: ox + 358, y: y0 + 32, width: 48, height: 48))
            drawImageTopLeft(w1, in: CGRect(x: ox + 428, y: y0 + 34, width: 44, height: 44))
            drawImageTopLeft(h1s, in: CGRect(x: ox + 506, y: y0 + 44, width: 24, height: 24))
            drawImageTopLeft(w1s, in: CGRect(x: ox + 554, y: y0 + 45, width: 22, height: 22))
        }
    }

    let outURL = outDir.appendingPathComponent("cursor-audit.png")
    if let cg = ctx.makeImage(),
       let dest = CGImageDestinationCreateWithURL(outURL as CFURL, UTType.png.identifier as CFString, 1, nil) {
        CGImageDestinationAddImage(dest, cg, nil)
        CGImageDestinationFinalize(dest)
        print("Rendered audit sheet to \(outURL.path)")
    } else {
        fputs("Failed to save audit sheet\n", stderr)
        exit(1)
    }

    MainActor.assumeIsolated {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)

        let isoRoot = PointeEnvironment.snapshotDataDirectory
        let packsDir = isoRoot.appendingPathComponent("packs", isDirectory: true)
        let backupDir = isoRoot.appendingPathComponent("backups", isDirectory: true)
        try? FileManager.default.createDirectory(at: packsDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: backupDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: isoRoot) }

        @MainActor
        func writeGallerySnapshot(
            name: String,
            width: CGFloat,
            height: CGFloat,
            scheme: ColorScheme,
            language: AppLanguageChoice,
            selectedPackID: String
        ) {
            AppLocalization.shared.configure(preference: language)
            let defaults = PointeMemoryDefaults()
            let prefs = PointePreferences(defaults: defaults)
            prefs.osCursorPackID = selectedPackID
            prefs.isCursorEnabled = true
            let controller = MBOsCursorPackController(
                preferences: prefs,
                store: CursorPackStore(directory: packsDir),
                applier: MBOsCursorPackApplier(backupDirectory: backupDir)
            )
            let backdrop = PointeTheme.windowBackground(scheme)
            let view = GalleryView(
                controller: controller,
                preferences: prefs,
                isWindowVisible: false,
                onNavigateToCreate: {}
            )
            .padding(.top, 16)
            .frame(width: width, height: height)
            .background(backdrop)
            .environment(\.colorScheme, scheme)
            .environment(\.locale, AppLocalization.shared.locale)
            .environment(\.layoutDirection, AppLocalization.shared.isRightToLeft ? .rightToLeft : .leftToRight)

            let hosting = NSHostingView(rootView: view)
            hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
            hosting.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            let win = NSWindow(
                contentRect: NSRect(x: -10000, y: -10000, width: width, height: height),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            win.isReleasedWhenClosed = false
            win.appearance = hosting.appearance
            win.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.08))
            hosting.layoutSubtreeIfNeeded()

            if let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) {
                hosting.cacheDisplay(in: hosting.bounds, to: rep)
                if let png = rep.representation(using: .png, properties: [:]) {
                    let url = outDir.appendingPathComponent(name)
                    try? png.write(to: url)
                    print("Rendered \(name) (\(rep.pixelsWide)x\(rep.pixelsHigh))")
                }
            }
            win.orderOut(nil)
            win.close()
        }

        writeGallerySnapshot(
            name: "gallery-compact-dark-ru.png",
            width: 658,
            height: 544,
            scheme: .dark,
            language: .ru,
            selectedPackID: "builtin.midnight_sparkler"
        )
        writeGallerySnapshot(
            name: "gallery-compact-dark-de.png",
            width: 658,
            height: 544,
            scheme: .dark,
            language: .de,
            selectedPackID: "builtin.frost_crystal"
        )
        writeGallerySnapshot(
            name: "gallery-regular-light-en.png",
            width: 838,
            height: 704,
            scheme: .light,
            language: .en,
            selectedPackID: "builtin.winter_pine"
        )

        @MainActor
        func writeStudioSnapshot(
            name: String,
            tab: PointeStudioTab,
            scheme: ColorScheme,
            language: AppLanguageChoice,
            selectedPackID: String
        ) {
            AppLocalization.shared.configure(preference: language)
            let defaults = PointeMemoryDefaults()
            let prefs = PointePreferences(defaults: defaults)
            prefs.osCursorPackID = selectedPackID
            prefs.isCursorEnabled = true
            let controller = MBOsCursorPackController(
                preferences: prefs,
                store: CursorPackStore(directory: packsDir),
                applier: MBOsCursorPackApplier(backupDirectory: backupDir)
            )
            let nav = PointeStudioNavigation()
            nav.selectedTab = tab
            nav.isWindowVisible = false
            let view = PointeStudioView(
                controller: controller,
                preferences: prefs,
                navigation: nav,
                onPreviewGesture: { _, _ in }
            )
            .frame(width: 980, height: 660)
            .environment(\.colorScheme, scheme)

            let hosting = NSHostingView(rootView: view)
            hosting.frame = NSRect(x: 0, y: 0, width: 980, height: 660)
            hosting.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            let win = NSWindow(
                contentRect: NSRect(x: -10000, y: -10000, width: 980, height: 660),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            win.isOpaque = true
            win.isReleasedWhenClosed = false
            win.appearance = hosting.appearance
            win.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.08))
            hosting.layoutSubtreeIfNeeded()

            if let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) {
                hosting.cacheDisplay(in: hosting.bounds, to: rep)
                if let png = rep.representation(using: .png, properties: [:]) {
                    let url = outDir.appendingPathComponent(name)
                    try? png.write(to: url)
                    print("Rendered \(name) (\(rep.pixelsWide)x\(rep.pixelsHigh))")
                }
            }
            win.orderOut(nil)
            win.close()
        }

        writeStudioSnapshot(
            name: "studio-gallery-dark-en.png",
            tab: .gallery,
            scheme: .dark,
            language: .en,
            selectedPackID: "builtin.winter_pine"
        )
        writeStudioSnapshot(
            name: "studio-gallery-light-en.png",
            tab: .gallery,
            scheme: .light,
            language: .en,
            selectedPackID: "builtin.frost_crystal"
        )
        writeStudioSnapshot(
            name: "studio-effects-dark-ru.png",
            tab: .effects,
            scheme: .dark,
            language: .ru,
            selectedPackID: "builtin.winter_pine"
        )
        writeStudioSnapshot(
            name: "studio-settings-light-en.png",
            tab: .settings,
            scheme: .light,
            language: .en,
            selectedPackID: "builtin.frost_crystal"
        )

        // Render trail alignment & velocity-stretch audit (6 scenarios × dark/light) with cursor & sample sparks.
        let tTileW: CGFloat = 460
        let tTileH: CGFloat = 170
        let tScale: CGFloat = 2.0
        func linearSweep(endX: CGFloat, y: CGFloat, speedPtPerSec: CGFloat, steps: Int = 18, dt: Double = 1.0 / 60.0) -> [CGPoint] {
            let stepDist = speedPtPerSec * CGFloat(dt)
            let startX = endX - stepDist * CGFloat(steps)
            return (0...steps).map { i in CGPoint(x: startX + stepDist * CGFloat(i), y: y) }
        }
        let scenarios: [(packID: String, tier: CursorSizeTier, waypoints: [CGPoint], role: CursorPackRole, sparks: Bool, dt: Double)] = [
            // 1) Slow precision aiming (~120 pt/s) -> compact unobtrusive trail
            ("builtin.winter_pine", .standard, linearSweep(endX: 390, y: 86, speedPtPerSec: 120), .arrow, false, 1.0 / 60.0),
            // 2) Medium everyday glide (~800 pt/s) -> silky moderate trail
            ("builtin.winter_pine", .standard, linearSweep(endX: 390, y: 86, speedPtPerSec: 800), .arrow, false, 1.0 / 60.0),
            // 3) Fast sweep (~2400 pt/s) -> dramatically stretched trail + flying sparks
            ("builtin.winter_pine", .standard, linearSweep(endX: 390, y: 86, speedPtPerSec: 2400), .arrow, true, 1.0 / 60.0),
            // 4) Whip flick (~3600 pt/s) -> full boosted ribbon with acceleration surge
            ("builtin.winter_pine", .standard, linearSweep(endX: 410, y: 86, speedPtPerSec: 3600, steps: 10, dt: 1.0 / 60.0), .arrow, true, 1.0 / 60.0),
            // 5) Frost Crystal 1x curving up-right (with sparks)
            ("builtin.frost_crystal", .standard,
             [CGPoint(x: 110, y: 40), CGPoint(x: 205, y: 44), CGPoint(x: 290, y: 78), CGPoint(x: 332, y: 132)], .arrow, true, 0.016),
            // 6) Winter Pine 4x giant cursor sweeping right
            ("builtin.winter_pine", .giant,
             [CGPoint(x: 100, y: 108), CGPoint(x: 185, y: 108), CGPoint(x: 270, y: 108), CGPoint(x: 335, y: 108)], .arrow, true, 0.016),
        ]
        let tRows = scenarios.count
        let tW = Int(tTileW * 2 * tScale)
        let tH = Int(tTileH * CGFloat(tRows) * tScale)
        if let tCtx = CGContext(
            data: nil, width: tW, height: tH,
            bitsPerComponent: 8, bytesPerRow: tW * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) {
            tCtx.scaleBy(x: tScale, y: tScale)
            let viewport = CGRect(x: -600, y: -100, width: tTileW + 800, height: tTileH + 200)
            for (row, sc) in scenarios.enumerated() {
                guard let pack = BuiltinCursorPacks.pack(id: sc.packID),
                      let glyph = pack.glyph(for: sc.role) else { continue }
                let appearance = MBCursorTrailAppearance.make(for: pack)
                let hull = CursorView.silhouetteHull(for: sc.role, pack: pack, sizeTier: sc.tier)
                let offset = CursorView.emitterOffset(for: sc.role, pack: pack, sizeTier: sc.tier)
                let radius = CursorView.emitterRadius(for: sc.tier, hasCustomPack: true, shakeScale: 1.0, role: sc.role)
                let edge = CursorView.emitterEdge(radius: radius)
                var trail = NeonCursorTrail()
                var emitter = NeonLightFlashEmitter()
                let dt = sc.dt
                for (i, pt) in sc.waypoints.enumerated() {
                    let t = 1.0 + Double(i) * dt
                    let em = CGPoint(x: pt.x + offset.x, y: pt.y + offset.y)
                    trail.record(position: em, edge: edge, visibleFrame: viewport, now: t)
                    if sc.sparks {
                        emitter.recordMotion(position: em, visibleFrame: viewport, now: t, speed: 1850, accelerationBoost: i == sc.waypoints.count - 1 ? 0.5 : 0.15)
                    }
                }
                let endT = 1.0 + Double(sc.waypoints.count - 1) * dt
                let pointer = sc.waypoints.last!
                let headEm = CGPoint(x: pointer.x + offset.x, y: pointer.y + offset.y)
                let nodes = trail.renderPoints(relativeTo: .zero, now: endT)
                let sparks = sc.sparks ? emitter.activeSparks(relativeTo: .zero, now: endT + 0.04) : []
                let flashes = sc.sparks ? emitter.activeFlashes(relativeTo: .zero, now: endT + 0.02) : []
                let renderedCursor = MBCursorPackRenderer.renderStrip(
                    glyph: glyph, palette: pack.palette, frameCount: 1, fps: 24,
                    reducedMotion: true, sizeTier: sc.tier, scales: [2]
                )

                for side in 0...1 {
                    let ox = CGFloat(side) * tTileW
                    let oy = CGFloat(tRows - 1 - row) * tTileH
                    tCtx.saveGState()
                    tCtx.clip(to: CGRect(x: ox, y: oy, width: tTileW, height: tTileH))
                    tCtx.setFillColor(side == 0 ? darkBG : lightBG)
                    tCtx.fill(CGRect(x: ox, y: oy, width: tTileW, height: tTileH))
                    tCtx.translateBy(x: ox, y: oy)

                    CursorView.drawNeonRibbon(
                        nodes: nodes, headOffset: headEm, currentEdge: edge,
                        phase: endT, hueShift: 0.18, opacity: 0.92,
                        trailAppearance: appearance, silhouetteHull: hull,
                        alphaMaskOnly: false, in: tCtx
                    )
                    CursorView.drawDynamicFlashes(
                        flashes, sparks: sparks, opacity: 0.92,
                        trailAppearance: appearance, alphaMaskOnly: false, in: tCtx
                    )

                    if let renderedCursor, let cg = renderedCursor.images.first {
                        let ls = renderedCursor.logicalSize
                        let hs = renderedCursor.hotSpot
                        let cursorRect = CGRect(
                            x: pointer.x - hs.x,
                            y: pointer.y + hs.y - ls.height,
                            width: ls.width,
                            height: ls.height
                        )
                        tCtx.interpolationQuality = .high
                        tCtx.draw(cg, in: cursorRect)
                    }
                    tCtx.restoreGState()
                }
                tCtx.setFillColor(divider)
                tCtx.fill(CGRect(x: 0, y: CGFloat(row) * tTileH, width: tTileW * 2, height: 1))
            }
            if let cg = tCtx.makeImage() {
                let url = outDir.appendingPathComponent("trail-audit.png")
                if let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) {
                    CGImageDestinationAddImage(dest, cg, nil)
                    CGImageDestinationFinalize(dest)
                    print("Rendered trail-audit.png (\(cg.width)x\(cg.height))")
                }
            }
        }

        // Render kinetics-audit.png: 4 gesture kinds × 3 distinct kinetic seeds + anchored shake-locator strip.
        let kTile = 200
        let kCols = NeonGestureKind.allCases.count
        let kGridW = kTile * kCols
        let kGridH = kTile * 3
        let kShakeH = 340
        let kTotalH = kGridH + kShakeH
        let kCanvas = NSView(frame: CGRect(x: 0, y: 0, width: kGridW, height: kTotalH))
        kCanvas.wantsLayer = true
        kCanvas.layer?.backgroundColor = NSColor(white: 0.07, alpha: 1).cgColor
        let kVariants: [(seed: UInt64, dir: NeonRotationDirection, angle: CGFloat, energy: CGFloat, vel: CGPoint, angVel: CGFloat, aspect: CGFloat, anchors: [CGPoint])] = [
            (0x1010_2021, .counterClockwise,  0.00, 0.45, CGPoint(x:  900, y:  250),  10, 1.02, []),
            (0x7A7A_9093, .clockwise,         0.48, 0.88, CGPoint(x: -1750, y:  900), -18, 1.18, []),
            (0xE4E4_5557, .counterClockwise, -0.56, 0.96, CGPoint(x:  1500, y: -1100), 21, 0.84, [
                CGPoint(x: -0.92, y:  0.62), CGPoint(x:  0.48, y:  0.90),
                CGPoint(x: -0.42, y: -0.86), CGPoint(x:  0.94, y: -0.58),
            ]),
        ]
        for (row, v) in kVariants.enumerated() {
            for (col, kind) in NeonGestureKind.allCases.enumerated() {
                let tileY = kShakeH + (2 - row) * kTile
                let tile = NSView(frame: CGRect(x: col * kTile, y: tileY, width: kTile, height: kTile))
                tile.wantsLayer = true
                tile.layer?.backgroundColor = NSColor(white: 0.085, alpha: 1).cgColor
                tile.layer?.borderColor = NSColor(white: 1.0, alpha: 0.12).cgColor
                tile.layer?.borderWidth = 1
                let ev = NeonGestureEvent(
                    kind: kind, center: .zero, radius: 64, direction: v.dir, timestamp: 0,
                    velocity: v.vel, speed: hypot(v.vel.x, v.vel.y), angle: v.angle,
                    energy: v.energy, angularVelocity: v.angVel, aspect: v.aspect,
                    seed: v.seed, anchorPoints: kind == .lightning ? v.anchors : []
                )
                let view = MBNeonEffectView(frame: tile.bounds, event: ev)
                view.progress = 0.28 + CGFloat(row) * 0.04
                tile.addSubview(view)
                kCanvas.addSubview(tile)
            }
        }
        let shakeSnap = MBNeonEffectOverlay.makeShakeLocatorSnapshot()
        shakeSnap.frame = CGRect(x: (kGridW - Int(shakeSnap.frame.width)) / 2, y: 0,
                                 width: Int(shakeSnap.frame.width), height: kShakeH)
        kCanvas.addSubview(shakeSnap)
        if let rep = kCanvas.bitmapImageRepForCachingDisplay(in: kCanvas.bounds) {
            kCanvas.cacheDisplay(in: kCanvas.bounds, to: rep)
            if let png = rep.representation(using: .png, properties: [:]) {
                let url = outDir.appendingPathComponent("kinetics-audit.png")
                try? png.write(to: url)
                print("Rendered kinetics-audit.png (\(rep.pixelsWide)x\(rep.pixelsHigh))")
            }
        }

        // Render wait spinner stationary-lighting audit (13 packs × [0°, 90°, 180°, 270°] on dark & light).
        let waitAuditSpecs: [(packID: String, tier: CursorSizeTier, label: String)] = [
            ("builtin.amanita", .standard, "amanita"),
            ("builtin.peppermint_swirl", .standard, "peppermint 1x"),
            ("builtin.peppermint_swirl", .large, "peppermint 2x"),
            ("builtin.midnight_sparkler", .standard, "sparkler 1x"),
            ("builtin.midnight_sparkler", .large, "sparkler 2x"),
            ("builtin.winter_pine", .standard, "pine 1x"),
            ("builtin.winter_pine", .large, "pine 2x"),
            ("builtin.frost_crystal", .standard, "frost 1x"),
            ("builtin.frost_crystal", .large, "frost 2x"),
            ("builtin.liquid_glass", .standard, "liquid_glass"),
            ("builtin.starlight_comet", .standard, "starlight"),
            ("builtin.pixel_blade", .standard, "pixel_blade"),
            ("builtin.cyberpunk_rgb", .standard, "cyberpunk"),
        ]
        let wPhases: [CGFloat] = [0.0, 0.25, 0.50, 0.75]
        let wCell: CGFloat = 104
        let wLabelW: CGFloat = 0
        let wCols = wPhases.count * 2
        let wW = Int(wLabelW + wCell * CGFloat(wCols))
        let wH = Int(wCell * CGFloat(waitAuditSpecs.count))
        if let wCtx = CGContext(
            data: nil, width: wW, height: wH, bitsPerComponent: 8, bytesPerRow: wW * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) {
            let halfX = wLabelW + wCell * CGFloat(wPhases.count)
            wCtx.setFillColor(CGColor(srgbRed: 0.08, green: 0.09, blue: 0.11, alpha: 1))
            wCtx.fill(CGRect(x: 0, y: 0, width: halfX, height: CGFloat(wH)))
            wCtx.setFillColor(CGColor(srgbRed: 0.96, green: 0.97, blue: 0.985, alpha: 1))
            wCtx.fill(CGRect(x: halfX, y: 0, width: CGFloat(wW) - halfX, height: CGFloat(wH)))
            for (row, spec) in waitAuditSpecs.enumerated() {
                guard let pack = BuiltinCursorPacks.pack(id: spec.packID),
                      let glyph = pack.glyph(for: .wait) else { continue }
                let rowY = CGFloat(waitAuditSpecs.count - 1 - row) * wCell
                let frames = MBCursorPackRenderer.renderPreviewFrames(
                    glyph: glyph, palette: pack.palette, phases: wPhases, pixelSize: 96, sizeTier: spec.tier
                )
                for (pIdx, item) in frames.enumerated() {
                    let inset = (wCell - 84) * 0.5
                    let darkX = wLabelW + CGFloat(pIdx) * wCell + inset
                    let lightX = halfX + CGFloat(pIdx) * wCell + inset
                    wCtx.draw(item.image, in: CGRect(x: darkX, y: rowY + inset, width: 84, height: 84))
                    wCtx.draw(item.image, in: CGRect(x: lightX, y: rowY + inset, width: 84, height: 84))
                }
                wCtx.setFillColor(CGColor(srgbRed: 0.5, green: 0.55, blue: 0.62, alpha: 0.25))
                wCtx.fill(CGRect(x: 0, y: rowY, width: CGFloat(wW), height: 1))
                _ = spec.label
            }
            if let cg = wCtx.makeImage() {
                let url = outDir.appendingPathComponent("wait-lighting-audit.png")
                if let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) {
                    CGImageDestinationAddImage(dest, cg, nil)
                    CGImageDestinationFinalize(dest)
                    print("Rendered wait-lighting-audit.png (\(cg.width)x\(cg.height))")
                }
            }
        }
    }
    exit(0)
}

if CommandLine.arguments.contains("--check-standalone") {
    precondition(PointeEnvironment.isIsolatedRun, "Standalone check must run in isolated mode")
    precondition(PointeEnvironment.defaults is PointeMemoryDefaults, "Standalone check must use in-memory defaults")
    precondition(BuiltinCursorPacks.all.count == 14, "Expected 14 built-in cursor packs")
    precondition(BuiltinCursorPacks.winterDrop.count == 4, "Expected 4 Winter Drop cursor packs")

    for lang in AppLanguage.allCases {
        let table = AppLocalization.stringsTable(for: lang)
        precondition(!table.isEmpty, "Missing localization table for \(lang.rawValue)")
    }

    MainActor.assumeIsolated {
        MBAdaptiveBackdropController.verifyIsolation()
        MBCursorPackRenderer.verifyInvariants()
        MBCursorTrailAppearance.verifyInvariants()
        MBNeonEffectOverlay.verifyIsolation()
        MBNeonWindowTrailOverlay.verifyIsolation()
        MBOsCursorPackApplier.verifyIsolation()
        for pack in BuiltinCursorPacks.all {
            precondition(
                MBOsCursorPackController.verifyRenderedGlyphs(for: pack),
                "Built-in pack \(pack.id) failed render verification"
            )
        }
        // Verify all 3 optical size tiers render within Tahoe WindowServer limits for Winter Drop packs.
        for pack in BuiltinCursorPacks.winterDrop {
            for tier in CursorSizeTier.allCases {
                let rendered = MBCursorPackRenderer.renderPack(pack, reducedMotion: false, sizeTier: tier)
                precondition(rendered.count == CursorPackRole.allCases.count, "\(pack.id) missing roles at \(tier.rawValue)")
                if let arrow = rendered[.arrow] {
                    let expectedSide = CGFloat(Int((24.0 * tier.scaleMultiplier).rounded()))
                    precondition(arrow.logicalSize == CGSize(width: expectedSide, height: expectedSide), "\(pack.id) wrong logical size at \(tier.rawValue): \(arrow.logicalSize)")
                    precondition(arrow.images.allSatisfy { $0.height <= MBCursorPackRenderer.tahoeMaxStripHeightPixels })
                }
            }
        }

        // Verify preview cache bucket sharing, batch rendering, and static tier reuse.
        precondition(CursorPreviewFrameCache.canonicalPixelSize(for: 36) == 96)
        precondition(CursorPreviewFrameCache.canonicalPixelSize(for: 42) == 96)
        precondition(CursorPreviewFrameCache.canonicalPixelSize(for: 48) == 96)
        precondition(CursorPreviewFrameCache.canonicalPixelSize(for: 22) == 96)
        if let pine = BuiltinCursorPacks.pack(id: "builtin.winter_pine"),
           let arrow = pine.glyph(for: .arrow) {
            let phases = (0..<24).map { CGFloat($0) / 24.0 }
            let batch = MBCursorPackRenderer.renderPreviewFrames(
                glyph: arrow,
                palette: pine.palette,
                phases: phases,
                pixelSize: 96,
                sizeTier: .standard
            )
            precondition(batch.count == 24, "Expected 24 batched preview frames, got \(batch.count)")
            precondition(batch.allSatisfy { $0.image.width == 96 && $0.image.height == 96 })
        }
        if let amanita = BuiltinCursorPacks.pack(id: "builtin.amanita") {
            let first = CursorPreviewFrameCache.shared.lookup(for: amanita, role: .arrow, phase: 0.14, pointSize: 36, sizeTier: .standard)
            let sharedHero = CursorPreviewFrameCache.shared.lookup(for: amanita, role: .arrow, phase: 0.14, pointSize: 42, sizeTier: .giant)
            precondition(first.isExactHit && sharedHero.isExactHit)
            precondition(first.glyphKey == sharedHero.glyphKey, "Non-optical packs must share preview cache across size tiers and card/hero sizes")
        }

        // Benchmark batched 24-frame preview rendering across all 14 packs' 5 hero roles.
        let benchStart = CFAbsoluteTimeGetCurrent()
        var totalPreviewFrames = 0
        for pack in BuiltinCursorPacks.all {
            let count = pack.animated ? max(2, pack.frameCount) : 1
            let phases = (0..<count).map { CGFloat($0) / CGFloat(count) }
            for role in CursorPreviewFrameCache.heroPreviewRoles {
                guard let glyph = pack.glyph(for: role) else { continue }
                let frames = MBCursorPackRenderer.renderPreviewFrames(
                    glyph: glyph,
                    palette: pack.palette,
                    phases: phases,
                    pixelSize: 96,
                    sizeTier: .standard
                )
                precondition(frames.count == phases.count)
                totalPreviewFrames += frames.count
            }
        }
        let benchMs = (CFAbsoluteTimeGetCurrent() - benchStart) * 1000.0
        print(String(format: "Preview batch check OK: %d frames across 14 packs × 5 roles in %.1f ms", totalPreviewFrames, benchMs))

        // Verify trail origin alignment (zero stale -14/-14 offset), role inference against stale 4x hotspots, and draw latency.
        let samplePtr = CGPoint(x: 320, y: 240)
        precondition(CursorView.neonOrigin(at: samplePtr) == samplePtr, "neonOrigin must equal exact pointer/emitter center")
        if let pine = BuiltinCursorPacks.pack(id: "builtin.winter_pine") {
            let off1 = CursorView.emitterOffset(for: .arrow, pack: pine, sizeTier: .standard)
            let off4 = CursorView.emitterOffset(for: .arrow, pack: pine, sizeTier: .giant)
            precondition(off1.x > 0 && off1.x < 10 && off1.y < 0 && off1.y > -12, "1x arrow emitter offset out of body bounds: \(off1)")
            precondition(off4.x > off1.x * 3.0 && off4.y < off1.y * 3.0, "4x arrow emitter offset must scale with size tier: \(off1) -> \(off4)")
            precondition(CursorView.emitterOffset(for: .iBeam, pack: pine, sizeTier: .giant) == .zero)
            // Stale 4x arrow hotspot after switching back to 1x must stay `.arrow` with 1x offset (never `.iBeam` or stale offset).
            let staleRole = MBSystemCursorVisibility.inferRole(
                hotSpot: CGPoint(x: 18.36, y: 8.64),
                imageSize: CGSize(width: 96, height: 96),
                pack: pine,
                sizeTier: .standard
            )
            precondition(staleRole == .arrow, "Stale 4x hotspot must fall back to .arrow at 1x, got \(staleRole)")
            let handRole = MBSystemCursorVisibility.inferRole(
                hotSpot: CGPoint(x: 10.27, y: 2.40),
                imageSize: CGSize(width: 96, height: 96),
                pack: pine,
                sizeTier: .standard
            )
            precondition(handRole == .pointingHand, "Expected .pointingHand at 1x, got \(handRole)")
            let iBeamRole = MBSystemCursorVisibility.inferRole(
                hotSpot: CGPoint(x: 44.0, y: 44.0),
                imageSize: CGSize(width: 96, height: 96),
                pack: pine,
                sizeTier: .giant
            )
            precondition(iBeamRole == .iBeam || iBeamRole == .wait, "Expected centered role at 4x (44,44), got \(iBeamRole)")

            var trail = NeonCursorTrail()
            let edge = CursorView.emitterEdge(radius: CursorView.emitterRadius(for: .standard, hasCustomPack: true, shakeScale: 1.0))
            let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
            for i in 0...18 {
                trail.record(position: CGPoint(x: 160 + CGFloat(i) * 24, y: 400 + sin(CGFloat(i) * 0.35) * 24),
                             edge: edge, visibleFrame: screen, now: 1.0 + Double(i) * 0.008)
            }
            let head = CGPoint(x: 160 + 18 * 24, y: 400 + sin(18 * 0.35) * 24)
            let nodes = trail.renderPoints(relativeTo: head, now: 1.0 + 18 * 0.008)
            let appearance = MBCursorTrailAppearance.make(for: pine)
            let pineHull = CursorView.silhouetteHull(for: .arrow, pack: pine, sizeTier: .standard)
            let panelSide = Int(NeonTrailPanelAnchor.panelSize)
            if let ctx = CGContext(
                data: nil, width: panelSide, height: panelSide, bitsPerComponent: 8, bytesPerRow: panelSide * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) {
                ctx.translateBy(x: CGFloat(panelSide) / 2, y: CGFloat(panelSide) / 2)
                let t0 = CFAbsoluteTimeGetCurrent()
                for f in 0..<120 {
                    CursorView.drawNeonRibbon(
                        nodes: nodes, headOffset: .zero, currentEdge: edge,
                        phase: 1.08 + Double(f) * 0.008, hueShift: 0.2, opacity: 0.9,
                        trailAppearance: appearance, silhouetteHull: pineHull, in: ctx
                    )
                }
                let avgMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0 / 120.0
                print(String(format: "Trail ribbon check OK: %.2f ms/frame (120 frames, %d nodes)", avgMs, nodes.count))
            }
        }
    }

    // Verify spinning `wait` cursors keep their top-left light source stationary across 0° and 180°.
    func quadrantMeanLuminance(_ image: CGImage, topLeft: Bool) -> Double {
        let w = image.width, h = image.height
        guard let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let ptr = ctx.data else { return 0 }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let bytes = ptr.assumingMemoryBound(to: UInt8.self)
        let xRange = topLeft ? (0..<(w / 2)) : ((w / 2)..<w)
        let yRange = topLeft ? (0..<(h / 2)) : ((h / 2)..<h)
        var sum = 0.0, wt = 0.0
        for y in yRange {
            for x in xRange {
                let off = (y * w + x) * 4
                let a = Double(bytes[off + 3])
                guard a >= 120 else { continue }
                let r = Double(bytes[off + 0]) / a
                let g = Double(bytes[off + 1]) / a
                let b = Double(bytes[off + 2]) / a
                sum += (0.2126 * r + 0.7152 * g + 0.0722 * b) * a
                wt += a
            }
        }
        return wt > 0 ? sum / wt : 0
    }
    for (packID, tier) in [("builtin.amanita", CursorSizeTier.standard),
                           ("builtin.peppermint_swirl", CursorSizeTier.standard),
                           ("builtin.midnight_sparkler", CursorSizeTier.standard),
                           ("builtin.liquid_glass", CursorSizeTier.standard),
                           ("builtin.winter_pine", CursorSizeTier.standard),
                           ("builtin.frost_crystal", CursorSizeTier.standard)] {
        if let pack = BuiltinCursorPacks.pack(id: packID), let glyph = pack.glyph(for: .wait) {
            let frames = MBCursorPackRenderer.renderPreviewFrames(
                glyph: glyph, palette: pack.palette, phases: [0.0, 0.5, 1.0], pixelSize: 96, sizeTier: tier
            )
            precondition(frames.count == 3, "Expected 3 wait audit frames for \(packID)")
            for idx in [0, 1] {
                let tl = quadrantMeanLuminance(frames[idx].image, topLeft: true)
                let br = quadrantMeanLuminance(frames[idx].image, topLeft: false)
                precondition(
                    tl > br + 0.015,
                    "Wait spinner light flipped for \(packID) at phase \(frames[idx].phase): TL=\(tl) BR=\(br)"
                )
            }
            let d0 = frames[0].image.dataProvider?.data as Data?
            let d1 = frames[2].image.dataProvider?.data as Data?
            let dMid = frames[1].image.dataProvider?.data as Data?
            precondition(d0 == d1, "Wait spinner phase 0 and 1 diverged for \(packID)")
            precondition(d0 != dMid || packID == "builtin.peppermint_swirl", "Wait spinner did not rotate for \(packID)")
        }
    }

    // Regression check: synchronous `changedNotification` observers must be able to read every
    // `PointePreferences` property back while mutating it (guards against Swift `inout` exclusivity traps).
    do {
        let probePrefs = PointePreferences(defaults: PointeMemoryDefaults())
        var notifications = 0
        let token = NotificationCenter.default.addObserver(
            forName: PointePreferences.changedNotification,
            object: probePrefs,
            queue: nil
        ) { _ in
            notifications += 1
            _ = (
                probePrefs.osCursorPackID, probePrefs.cursorSize, probePrefs.isCursorEnabled,
                probePrefs.effectsEnabled, probePrefs.trailEnabled, probePrefs.trailIntensity,
                probePrefs.flashesAndSparksEnabled, probePrefs.shakeLocatorEnabled,
                probePrefs.gesturesEnabled, probePrefs.windowDragTrailEnabled,
                probePrefs.showInScreenRecordings, probePrefs.favoritePackIDs,
                probePrefs.languageChoice, probePrefs.appearanceChoice,
                probePrefs.showInDockWhenOpen, probePrefs.winterSnowEnabled
            )
        }
        defer { NotificationCenter.default.removeObserver(token) }
        probePrefs.osCursorPackID = "builtin.winter_pine"
        probePrefs.cursorSize = .large
        probePrefs.isCursorEnabled.toggle()
        probePrefs.effectsEnabled.toggle()
        probePrefs.trailEnabled.toggle()
        probePrefs.trailIntensity = 0.65
        probePrefs.flashesAndSparksEnabled.toggle()
        probePrefs.shakeLocatorEnabled.toggle()
        probePrefs.gesturesEnabled.toggle()
        probePrefs.windowDragTrailEnabled.toggle()
        probePrefs.showInScreenRecordings.toggle()
        probePrefs.toggleFavorite(packID: "builtin.sakura")
        probePrefs.languageChoice = .en
        probePrefs.appearanceChoice = .dark
        probePrefs.showInDockWhenOpen.toggle()
        probePrefs.winterSnowEnabled.toggle()
        precondition(notifications == 16, "Expected 16 re-entrant preference notifications, got \(notifications)")
        // Restore localization after probe.
        AppLocalization.shared.configure(preference: .system)
    }

    print("Pointe standalone check OK: \(BuiltinCursorPacks.all.count) packs (\(BuiltinCursorPacks.winterDrop.count) Winter Drop × 3 optical sizes), \(AppLanguage.allCases.count) languages, SkyLight/backdrop isolated.")
    exit(0)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let delegate = PointeAppDelegate()
    app.delegate = delegate
    withExtendedLifetime(delegate) {
        app.run()
    }
}

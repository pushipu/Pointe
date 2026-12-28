import AppKit
import PointeCore
import SwiftUI

/// Typography preset for `PointeDictationCaption`, adapting font design (Apple New York serif vs
/// crisp neo-grotesque) and live unstable-word treatment (italic solidification vs muted stone)
/// to each of the three dictation HUD instruments.
struct PointeDictationCaptionStyle: Equatable {
    enum TypographyKind: Equatable {
        case editorialSerif   // Ink & Slip: upright New York serif committed, italic serif open
        case instrumentOLED   // Pocket Recorder: crisp neo-grotesque on matte OLED + block caret
        case cinemaSubtitle   // Studio Aperture: luminous wide-tracking subtitles
    }

    let kind: TypographyKind
    let fontSize: CGFloat
    let lineSpacing: CGFloat
    let primaryColor: NSColor
    let openColor: NSColor
    let caretColor: NSColor
    let showCaret: Bool
    let isBlockCaret: Bool
    let alignment: NSTextAlignment
}

/// Read-only three-line viewport (~90–100 characters per line) that smoothly follows
/// the newest dictated words with editorial typography and zero interactivity.
final class PointeDictationCaption: NSScrollView {
    private let textView = NSTextView()
    static let lineSpacing: CGFloat = 3.5
    static let fontSize: CGFloat = 13.0
    static let viewportHeight: CGFloat = {
        let baseLine = ceil(NSLayoutManager().defaultLineHeight(for: .systemFont(ofSize: fontSize, weight: .regular)))
        return baseLine * 3 + lineSpacing * 2 + 2
    }()

    override init(frame: NSRect) {
        super.init(frame: frame)
        drawsBackground = false
        contentView.drawsBackground = false
        borderType = .noBorder
        hasVerticalScroller = false
        hasHorizontalScroller = false
        automaticallyAdjustsContentInsets = false
        verticalScrollElasticity = .none
        horizontalScrollElasticity = .none

        textView.isEditable = false
        textView.isSelectable = false
        textView.drawsBackground = false
        textView.font = .systemFont(ofSize: Self.fontSize, weight: .regular)
        textView.textContainerInset = .zero
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.minSize = .zero
        textView.maxSize = CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.autoresizingMask = [.width]
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        documentView = textView
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(_ attributed: NSAttributedString) {
        textView.textStorage?.setAttributedString(attributed)
        followTail()
    }

    override func layout() {
        super.layout()
        followTail()
    }

    private func followTail() {
        guard let container = textView.textContainer, let layout = textView.layoutManager else { return }
        let width = max(1, contentSize.width)
        if textView.frame.width != width {
            textView.setFrameSize(CGSize(width: width, height: textView.frame.height))
        }
        container.containerSize = CGSize(width: width, height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        let usedHeight = ceil(layout.usedRect(for: container).maxY)
        let targetSize = CGSize(width: width, height: max(contentSize.height, usedHeight))
        if textView.frame.size != targetSize {
            textView.setFrameSize(targetSize)
        }
        textView.scrollRangeToVisible(NSRange(location: textView.string.utf16.count, length: 0))
    }

    static func makeEditorialSerifFont(size: CGFloat, weight: NSFont.Weight, italic: Bool) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        var descriptor = base.fontDescriptor.withDesign(.serif) ?? base.fontDescriptor
        if italic {
            descriptor = descriptor.withSymbolicTraits(.italic)
        }
        if let font = NSFont(descriptor: descriptor, size: size) {
            return font
        }
        if italic {
            return NSFontManager.shared.convert(base, toHaveTrait: .italicFontMask)
        }
        return base
    }

    static func verifyInvariants() {
        let caption = PointeDictationCaption(frame: CGRect(x: 0, y: 0, width: 580, height: viewportHeight))
        let font = makeEditorialSerifFont(size: 14.0, weight: .regular, italic: false)
        let sample = String(repeating: "Pointe local offline dictation preview across three wide lines. ", count: 24) + "Newest words"
        caption.update(NSAttributedString(string: sample, attributes: [.font: font]))
        guard let doc = caption.documentView as? NSTextView,
              let layout = doc.layoutManager,
              let container = doc.textContainer else {
            preconditionFailure("PointeDictationCaption missing text document")
        }
        layout.ensureLayout(for: container)
        let visible = layout.glyphRange(forBoundingRect: caption.documentVisibleRect, in: container)
        precondition(NSLocationInRange(layout.numberOfGlyphs - 1, visible), "Caption did not scroll to tail")
        precondition(!doc.isEditable && !doc.isSelectable && !caption.drawsBackground, "Caption must remain non-interactive")
    }
}

private struct PointeDictationCaptionView: NSViewRepresentable {
    let committed: String
    let open: String
    let openJoinsPrevious: Bool
    let captionStyle: PointeDictationCaptionStyle

    func makeNSView(context: Context) -> PointeDictationCaption {
        PointeDictationCaption(frame: CGRect(x: 0, y: 0, width: 580, height: 76))
    }

    func updateNSView(_ nsView: PointeDictationCaption, context: Context) {
        let committedFont: NSFont
        let openFont: NSFont
        switch captionStyle.kind {
        case .editorialSerif:
            committedFont = PointeDictationCaption.makeEditorialSerifFont(size: captionStyle.fontSize, weight: .regular, italic: false)
            openFont = PointeDictationCaption.makeEditorialSerifFont(size: captionStyle.fontSize, weight: .regular, italic: true)
        case .instrumentOLED:
            committedFont = .systemFont(ofSize: captionStyle.fontSize, weight: .regular)
            openFont = .systemFont(ofSize: captionStyle.fontSize, weight: .regular)
        case .cinemaSubtitle:
            committedFont = .systemFont(ofSize: captionStyle.fontSize, weight: .medium)
            openFont = .systemFont(ofSize: captionStyle.fontSize, weight: .regular)
        }

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = captionStyle.lineSpacing
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.alignment = captionStyle.alignment

        let displayCommitted = DictationHUDPlacement.trailingWindow(committed, maxCharacters: 380)
        let result = NSMutableAttributedString()
        if !displayCommitted.isEmpty {
            result.append(NSAttributedString(string: displayCommitted, attributes: [
                .font: committedFont,
                .foregroundColor: captionStyle.primaryColor,
                .paragraphStyle: paragraph,
            ]))
        }
        if !open.isEmpty {
            if !displayCommitted.isEmpty && !openJoinsPrevious {
                result.append(NSAttributedString(string: " ", attributes: [
                    .font: openFont,
                    .paragraphStyle: paragraph,
                ]))
            }
            result.append(NSAttributedString(string: open, attributes: [
                .font: openFont,
                .foregroundColor: captionStyle.openColor,
                .paragraphStyle: paragraph,
            ]))
        }
        if captionStyle.showCaret && (!displayCommitted.isEmpty || !open.isEmpty) {
            let glyph = captionStyle.isBlockCaret ? " ▮" : " ▎"
            result.append(NSAttributedString(string: glyph, attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: captionStyle.fontSize * 0.92, weight: .semibold),
                .foregroundColor: captionStyle.caretColor,
                .paragraphStyle: paragraph,
            ]))
        }
        nsView.update(result)
    }
}

/// Behind-window frosted optical blur exclusively for `Studio Aperture`, so real desktop depth
/// breathes softly underneath the smoked Metal optical lens.
private struct PointeApertureBlurBackdrop: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        view.appearance = NSAppearance(named: .darkAqua)
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.appearance = NSAppearance(named: .darkAqua)
    }
}

@MainActor
final class PointeDictationHUDModel: ObservableObject {
    enum Mode: Equatable {
        case hidden
        case listening(handsFree: Bool)
        case finishing
        case success(String)
        case warning(String)
        case error(String)
    }

    @Published var style: DictationHUDStyle = .pocketRecorder
    @Published var mode: Mode = .hidden
    @Published var deliveryMode: DictationDeliveryMode = .cursorCardToClipboard
    @Published var languageBadge: String = "AUTO"
    @Published var committedText: String = ""
    @Published var openText: String = ""
    @Published var openJoinsPrevious: Bool = false
    @Published var totalCharacterCount: Int = 0
    @Published var activePack: CursorPack?
    @Published var trailTheme: CursorTrailTheme = .defaultNeon
    @Published var dynamics: DictationAudioDynamics = DictationAudioDynamics()
    @Published var snapshotMode: Bool = false

    var variant: PointeDictationHUDVariant {
        switch mode {
        case .listening, .finishing:
            return deliveryMode == .cursorCardToClipboard ? .fullCard : .inlinePill
        case .success, .warning, .error, .hidden:
            return .toast
        }
    }

    var statusTintOverride: CursorRGBA? {
        switch mode {
        case .success:
            return CursorRGBA(red: 0.28, green: 0.84, blue: 0.48, alpha: 1.0)
        case .warning:
            return CursorRGBA(red: 0.96, green: 0.65, blue: 0.18, alpha: 1.0)
        case .error:
            return CursorRGBA(red: 0.96, green: 0.30, blue: 0.25, alpha: 1.0)
        case .listening, .finishing, .hidden:
            return nil
        }
    }

    func resolvedPalette(isDark: Bool) -> DictationHUDPalette {
        DictationHUDPalette.make(pack: activePack, trailTheme: trailTheme, isDark: isDark)
    }
}

/// Cursor-following non-activating Metal dictation HUD supporting three tactile instruments:
/// - **Pocket Recorder** (matte ABS / anodized graphite + spinning TP-7 reel + 10-seg VU + recessed OLED)
/// - **Ink & Slip** (archival cotton paper / charcoal letterpress + italic->roman New York serif + ink seismograph)
/// - **Studio Aperture** (Leica smoked optical viewfinder + cinema subtitles + live vibrating acoustic string)
/// All three harmonize to the active cursor pack while strictly preserving physical material authenticity.
@MainActor
final class PointeDictationHUD {
    /// Generous transparent skirt around the visible HUD card so layered shadows fade cleanly
    /// to zero alpha well inside the borderless `NSPanel` bounds (never clipped at panel edges).
    static let shadowMargin: CGFloat = 44

    let model = PointeDictationHUDModel()
    var onStopTapped: (() -> Void)?
    var onCancelTapped: (() -> Void)?

    private var panel: NSPanel?
    private var dismissTimer: Timer?
    private var followTimer: Timer?
    private var previewTask: Task<Void, Never>?
    private var stabilizedAnchor: CGPoint?
    private var smoothedOrigin: CGPoint?
    private var lastFollowAt: TimeInterval = 0
    private var cursorSizeTier: CursorSizeTier = .standard

    func showListening(
        style: DictationHUDStyle,
        handsFree: Bool,
        deliveryMode: DictationDeliveryMode,
        languageBadge: String,
        pack: CursorPack?,
        trailTheme: CursorTrailTheme,
        cursorSizeTier: CursorSizeTier,
        allowRecording: Bool
    ) {
        guard !PointeEnvironment.isIsolatedRun else { return }
        cancelPreview()
        dismissTimer?.invalidate()
        dismissTimer = nil
        self.cursorSizeTier = cursorSizeTier
        model.style = style
        model.deliveryMode = deliveryMode
        model.languageBadge = languageBadge
        model.activePack = pack
        model.trailTheme = trailTheme
        model.committedText = ""
        model.openText = ""
        model.openJoinsPrevious = false
        model.totalCharacterCount = 0
        model.dynamics.reset()
        model.mode = .listening(handsFree: handsFree)
        stabilizedAnchor = nil
        smoothedOrigin = nil
        presentPanel(allowRecording: allowRecording, snapImmediately: true)
        startFollowingCursor()
    }

    /// Plays a brief live animated demonstration of `style` right beside the cursor using the active cursor pack.
    /// When `deliveryMode` is specified, previews that specific state (`.streamingIntoField` compact strip or
    /// `.cursorCardToClipboard` 3-line card); when `nil`, showcases both states in sequence.
    func showLivePreview(
        style: DictationHUDStyle,
        deliveryMode: DictationDeliveryMode? = nil,
        pack: CursorPack?,
        trailTheme: CursorTrailTheme,
        languageBadge: String,
        cursorSizeTier: CursorSizeTier,
        allowRecording: Bool
    ) {
        guard !PointeEnvironment.isIsolatedRun else { return }
        // Don't interrupt an active real dictation session.
        if case .listening = model.mode, previewTask == nil { return }
        if case .finishing = model.mode, previewTask == nil { return }

        cancelPreview()
        dismissTimer?.invalidate()
        dismissTimer = nil
        self.cursorSizeTier = cursorSizeTier
        model.style = style
        model.languageBadge = languageBadge
        model.activePack = pack
        model.trailTheme = trailTheme
        model.dynamics = .samplePreviewState(seedPhase: 0.4)

        @MainActor func configurePreviewContent(for mode: DictationDeliveryMode) {
            model.deliveryMode = mode
            switch mode {
            case .streamingIntoField:
                model.committedText = ""
                model.openText = L("dictation.hudStyle.previewInlineSample")
                model.openJoinsPrevious = false
                model.totalCharacterCount = model.openText.count
                model.mode = .listening(handsFree: false)
            case .cursorCardToClipboard:
                model.committedText = L("dictation.hudStyle.previewCommitted")
                model.openText = L("dictation.hudStyle.previewOpen")
                model.openJoinsPrevious = false
                model.totalCharacterCount = model.committedText.count + model.openText.count + 1
                model.mode = .listening(handsFree: true)
            }
        }

        let initialMode: DictationDeliveryMode = deliveryMode ?? .streamingIntoField
        configurePreviewContent(for: initialMode)
        stabilizedAnchor = nil
        smoothedOrigin = nil
        presentPanel(allowRecording: allowRecording, snapImmediately: true)
        startFollowingCursor()

        previewTask = Task { @MainActor [weak self] in
            @MainActor func runAnimatedSteps(_ steps: Int, timeOffset: Double = 0) async -> Bool {
                for step in 0..<steps {
                    if Task.isCancelled { return false }
                    let t = timeOffset + Double(step) * 0.06
                    let wave = Float(0.28 + 0.52 * abs(sin(t * 2.6) * cos(t * 1.15)))
                    self?.model.dynamics.pushAudioLevel(wave)
                    if step % 12 == 4 {
                        self?.model.dynamics.triggerWordImpulse(progressHint: Float(0.32 + 0.45 * Double(step) / Double(max(1, steps))))
                    }
                    try? await Task.sleep(nanoseconds: 60_000_000)
                }
                return !Task.isCancelled
            }

            if let specific = deliveryMode {
                let steps = specific == .streamingIntoField ? 40 : 46
                guard await runAnimatedSteps(steps) else { return }
            } else {
                // Stage 1: inside a text field (compact live streaming strip)
                guard await runAnimatedSteps(34, timeOffset: 0.0) else { return }
                // Stage 2: outside a text field (full 3-line card)
                configurePreviewContent(for: .cursorCardToClipboard)
                self?.updatePanelGeometry(snapImmediately: false)
                guard await runAnimatedSteps(40, timeOffset: 2.04) else { return }
            }

            if Task.isCancelled { return }
            self?.model.mode = .finishing
            try? await Task.sleep(nanoseconds: 420_000_000)
            if Task.isCancelled { return }
            self?.previewTask = nil
            self?.hide()
        }
    }

    func updatePreviewStyleIfRunning(_ style: DictationHUDStyle) {
        guard previewTask != nil else { return }
        model.style = style
        updatePanelGeometry(snapImmediately: false)
    }

    func switchToCursorCardFallback(preservedText: String) {
        guard model.deliveryMode != .cursorCardToClipboard else { return }
        model.deliveryMode = .cursorCardToClipboard
        if !preservedText.isEmpty && model.committedText.isEmpty {
            model.committedText = preservedText
            model.totalCharacterCount = preservedText.count
        }
        updatePanelGeometry(snapImmediately: false)
    }

    func updateTranscript(_ snapshot: DictationTranscriptSnapshot) {
        let changed = snapshot.text != (model.committedText + model.openText) && !snapshot.text.isEmpty
        model.committedText = snapshot.committed
        model.openText = snapshot.open
        model.openJoinsPrevious = snapshot.openJoinsPrevious
        model.totalCharacterCount = snapshot.text.count
        if let lang = snapshot.detectedLanguage, !lang.isEmpty {
            model.languageBadge = lang.uppercased()
        }
        if changed {
            let lineProgress = Float(min(92, snapshot.text.count % 96)) / 96.0
            model.dynamics.triggerWordImpulse(progressHint: 0.18 + lineProgress * 0.68)
        }
    }

    func updateAudioLevel(_ level: Float) {
        model.dynamics.pushAudioLevel(level)
    }

    func showFinishing() {
        guard !PointeEnvironment.isIsolatedRun else { return }
        cancelPreview()
        model.mode = .finishing
        updatePanelGeometry(snapImmediately: false)
    }

    func showResult(_ mode: PointeDictationHUDModel.Mode, autoHideAfter delay: TimeInterval = 2.0, allowRecording: Bool) {
        guard !PointeEnvironment.isIsolatedRun else { return }
        cancelPreview()
        dismissTimer?.invalidate()
        stopFollowingCursor()
        model.mode = mode
        presentPanel(allowRecording: allowRecording, snapImmediately: false)
        dismissTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.hide() }
        }
    }

    func hide() {
        cancelPreview()
        dismissTimer?.invalidate()
        dismissTimer = nil
        stopFollowingCursor()
        stabilizedAnchor = nil
        smoothedOrigin = nil
        model.mode = .hidden
        panel?.orderOut(nil)
    }

    private func cancelPreview() {
        previewTask?.cancel()
        previewTask = nil
    }

    // MARK: - Cursor-Following Panel Lifecycle

    private var desiredPanelSize: CGSize {
        let base = PointeDictationHUDMetrics.size(style: model.style, variant: model.variant)
        return CGSize(width: base.width + Self.shadowMargin * 2, height: base.height + Self.shadowMargin * 2)
    }

    private var verticalClearance: CGFloat {
        switch cursorSizeTier {
        case .standard: return 36
        case .large: return 48
        case .giant: return 68
        }
    }

    private func presentPanel(allowRecording: Bool, snapImmediately: Bool) {
        let panel = ensurePanel()
        panel.sharingType = allowRecording ? .readOnly : .none
        updatePanelGeometry(snapImmediately: snapImmediately)
        panel.orderFrontRegardless()
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }

        let size = desiredPanelSize
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentViewController = NSHostingController(
            rootView: PointeDictationHUDView(
                model: model,
                onStop: { [weak self] in self?.onStopTapped?() },
                onCancel: { [weak self] in self?.onCancelTapped?() }
            )
        )
        self.panel = panel
        return panel
    }

    private func startFollowingCursor() {
        stopFollowingCursor()
        lastFollowAt = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.followTick() }
        }
        timer.tolerance = 0.002
        followTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func stopFollowingCursor() {
        followTimer?.invalidate()
        followTimer = nil
    }

    private func followTick() {
        guard panel?.isVisible == true else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let dt = min(0.05, max(0.004, now - lastFollowAt))
        lastFollowAt = now
        let isListening: Bool
        let isFinishing: Bool
        switch model.mode {
        case .listening:
            isListening = true
            isFinishing = false
        case .finishing:
            isListening = false
            isFinishing = true
        default:
            isListening = false
            isFinishing = false
        }
        model.dynamics.advance(
            dt: dt,
            isListening: isListening,
            isFinishing: isFinishing,
            reducedMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        )
        updatePanelGeometry(snapImmediately: false, dt: dt)
    }

    private func updatePanelGeometry(snapImmediately: Bool, dt: TimeInterval = 1.0 / 60.0) {
        guard let panel else { return }
        let pointer = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }

        let visibleCardSize = PointeDictationHUDMetrics.size(style: model.style, variant: model.variant)
        let panelSize = desiredPanelSize
        let anchor = snapImmediately
            ? pointer
            : DictationHUDPlacement.stabilizedAnchor(pointer: pointer, currentAnchor: stabilizedAnchor, deadZone: 18)
        stabilizedAnchor = anchor

        // Compute placement against the visible card geometry, then offset outward by `shadowMargin`
        // so the extra transparent shadow skirt never pushes the HUD away from the cursor or screen edge.
        let cardTarget = DictationHUDPlacement.targetOrigin(
            anchor: anchor,
            panelSize: visibleCardSize,
            visibleFrame: visible,
            verticalClearance: verticalClearance,
            screenMargin: 12
        )
        let target = CGPoint(
            x: cardTarget.x - Self.shadowMargin,
            y: cardTarget.y - Self.shadowMargin
        )

        let nextOrigin: CGPoint
        if snapImmediately || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || smoothedOrigin == nil {
            nextOrigin = target
        } else if let prev = smoothedOrigin {
            let alpha = CGFloat(1.0 - exp(-16.0 * dt))
            let nx = prev.x + (target.x - prev.x) * alpha
            let ny = prev.y + (target.y - prev.y) * alpha
            nextOrigin = CGPoint(x: nx, y: ny)
        } else {
            nextOrigin = target
        }
        smoothedOrigin = nextOrigin

        let nextFrame = NSRect(origin: NSPoint(x: round(nextOrigin.x), y: round(nextOrigin.y)), size: panelSize)
        if panel.frame != nextFrame {
            panel.setFrame(nextFrame, display: true)
        }
    }

    // MARK: - Headless Metal Visual Audits

    /// Renders all three Metal HUD styles (Pocket Recorder, Ink & Slip, Studio Aperture) across
    /// dark & light desktop backdrops in full 3-line, inline whisper, and toast states.
    static func renderVisualAudit(to outURL: URL, language: AppLanguage = .en) {
        let isRussian = language == .ru
        let badge = isRussian ? "RU" : "EN"
        let fullCommitted = isRussian
            ? "Если курсор не в текстовом поле, Pointe мягко выводит последние три строки рядом с указателем и бережно сохраняет характер материала,"
            : "Outside a text field, Pointe shows your last three lines beside the pointer while keeping each material authentic,"
        let fullOpen = isRussian
            ? "а цветовые акценты подстраиваются под выбранный курсор"
            : "and harmonizing its accents with your active cursor"
        let inlineSample = isRussian
            ? "текст печатается прямо в поле"
            : "typing straight into the active field"
        let toastSample = isRussian
            ? "Скопировано в буфер · 284 симв."
            : "Copied to clipboard · 184 chars"

        let pack = BuiltinCursorPacks.pack(id: "builtin.winter_pine")
        let theme = pack.map { CursorTrailTheme.extract(from: $0) } ?? .defaultNeon
        let styles: [DictationHUDStyle] = [.pocketRecorder, .inkAndSlip, .studioAperture]
        let schemes: [ColorScheme] = [.light, .dark]
        let pad = shadowMargin * 2
        let colW: CGFloat = 736 + pad + 48
        let blockH: CGFloat = (148 + pad) + (52 + pad) + (54 + pad) + 46
        let totalW = colW * 2
        let totalH = blockH * CGFloat(styles.count) + 24

        let container = NSView(frame: CGRect(x: 0, y: 0, width: totalW, height: totalH))
        container.wantsLayer = true

        for (col, scheme) in schemes.enumerated() {
            let bg = NSView(frame: CGRect(x: CGFloat(col) * colW, y: 0, width: colW, height: totalH))
            bg.wantsLayer = true
            bg.layer?.backgroundColor = (scheme == .dark
                ? NSColor(srgbRed: 0.10, green: 0.10, blue: 0.095, alpha: 1)
                : NSColor(srgbRed: 0.87, green: 0.865, blue: 0.845, alpha: 1)).cgColor
            container.addSubview(bg)
            let appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)

            for (rowIndex, style) in styles.enumerated() {
                let rowBaseY = CGFloat(styles.count - 1 - rowIndex) * blockH + 16
                let x = CGFloat(col) * colW + 24
                let fullSize = PointeDictationHUDMetrics.size(style: style, variant: .fullCard)
                let pillSize = PointeDictationHUDMetrics.size(style: style, variant: .inlinePill)
                let toastSize = PointeDictationHUDMetrics.size(style: style, variant: .toast)

                // 1) Full 3-line card
                let m1 = PointeDictationHUDModel()
                m1.style = style
                m1.mode = .listening(handsFree: true)
                m1.deliveryMode = .cursorCardToClipboard
                m1.languageBadge = badge
                m1.activePack = pack
                m1.trailTheme = theme
                m1.dynamics = .samplePreviewState(seedPhase: 1.4 + Double(rowIndex) * 0.7)
                m1.snapshotMode = true
                m1.committedText = fullCommitted
                m1.openText = fullOpen
                m1.totalCharacterCount = m1.committedText.count + m1.openText.count + 1
                let h1 = NSHostingView(rootView: PointeDictationHUDView(model: m1, onStop: {}, onCancel: {})
                    .environment(\.colorScheme, scheme))
                h1.appearance = appearance
                h1.frame = CGRect(
                    x: x,
                    y: rowBaseY + (toastSize.height + pad) + (pillSize.height + pad) + 12,
                    width: fullSize.width + pad,
                    height: fullSize.height + pad
                )
                container.addSubview(h1)

                // 2) Inline streaming strip
                let m2 = PointeDictationHUDModel()
                m2.style = style
                m2.mode = .listening(handsFree: false)
                m2.deliveryMode = .streamingIntoField
                m2.languageBadge = badge
                m2.activePack = pack
                m2.trailTheme = theme
                m2.dynamics = .samplePreviewState(seedPhase: 2.1 + Double(rowIndex))
                m2.snapshotMode = true
                m2.openText = inlineSample
                let h2 = NSHostingView(rootView: PointeDictationHUDView(model: m2, onStop: {}, onCancel: {})
                    .environment(\.colorScheme, scheme))
                h2.appearance = appearance
                h2.frame = CGRect(
                    x: x,
                    y: rowBaseY + (toastSize.height + pad) + 6,
                    width: pillSize.width + pad,
                    height: pillSize.height + pad
                )
                container.addSubview(h2)

                // 3) Completion toast
                let m3 = PointeDictationHUDModel()
                m3.style = style
                m3.mode = .success(toastSample)
                m3.languageBadge = badge
                m3.activePack = pack
                m3.trailTheme = theme
                m3.snapshotMode = true
                let h3 = NSHostingView(rootView: PointeDictationHUDView(model: m3, onStop: {}, onCancel: {})
                    .environment(\.colorScheme, scheme))
                h3.appearance = appearance
                h3.frame = CGRect(
                    x: x,
                    y: rowBaseY,
                    width: toastSize.width + pad,
                    height: toastSize.height + pad
                )
                container.addSubview(h3)
            }
        }

        saveContainer(container, to: outURL)
    }

    /// Renders cursor-pack color harmonization across 4 contrasting packs (Winter Pine, Frost Crystal,
    /// Midnight Sparkler, Peppermint Swirl) for all 3 HUD styles to verify material preservation.
    static func renderPackHarmonizationAudit(to outURL: URL, language: AppLanguage = .en) {
        let isRussian = language == .ru
        let packIDs = [
            "builtin.winter_pine",
            "builtin.frost_crystal",
            "builtin.midnight_sparkler",
            "builtin.peppermint_swirl",
        ]
        let styles: [DictationHUDStyle] = [.pocketRecorder, .inkAndSlip, .studioAperture]
        let pad = shadowMargin * 2
        let colW: CGFloat = 736 + pad + 32
        let rowH: CGFloat = 148 + pad + 18
        let totalW = colW * CGFloat(styles.count)
        let totalH = rowH * CGFloat(packIDs.count) + 24

        let container = NSView(frame: CGRect(x: 0, y: 0, width: totalW, height: totalH))
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor(srgbRed: 0.14, green: 0.14, blue: 0.135, alpha: 1).cgColor

        for (rowIdx, packID) in packIDs.enumerated() {
            let pack = BuiltinCursorPacks.pack(id: packID)
            let theme = pack.map { CursorTrailTheme.extract(from: $0) } ?? .defaultNeon
            let scheme: ColorScheme = rowIdx % 2 == 0 ? .light : .dark
            let appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            let y = CGFloat(packIDs.count - 1 - rowIdx) * rowH + 12

            for (colIdx, style) in styles.enumerated() {
                let fullSize = PointeDictationHUDMetrics.size(style: style, variant: .fullCard)
                let m = PointeDictationHUDModel()
                m.style = style
                m.mode = .listening(handsFree: true)
                m.deliveryMode = .cursorCardToClipboard
                m.languageBadge = isRussian ? "RU" : "EN"
                m.activePack = pack
                m.trailTheme = theme
                m.dynamics = .samplePreviewState(seedPhase: 1.1 + Double(rowIdx) * 0.6)
                m.snapshotMode = true
                m.committedText = isRussian
                    ? "\(pack?.name ?? packID): физический материал корпуса, бумаги и оптики сохраняется неизменным,"
                    : "\(pack?.name ?? packID): chassis, archival paper, and smoked glass stay authentic,"
                m.openText = isRussian
                    ? "а акценты гармонируют с палитрой курсора"
                    : "while subtle accents harmonize with your cursor palette"
                m.totalCharacterCount = m.committedText.count + m.openText.count + 1

                let h = NSHostingView(rootView: PointeDictationHUDView(model: m, onStop: {}, onCancel: {})
                    .environment(\.colorScheme, scheme))
                h.appearance = appearance
                h.frame = CGRect(
                    x: CGFloat(colIdx) * colW + 16,
                    y: y,
                    width: fullSize.width + pad,
                    height: fullSize.height + pad
                )
                container.addSubview(h)
            }
        }

        saveContainer(container, to: outURL)
    }

    private static func saveContainer(_ container: NSView, to outURL: URL) {
        container.layoutSubtreeIfNeeded()
        if let rep = container.bitmapImageRepForCachingDisplay(in: container.bounds) {
            container.cacheDisplay(in: container.bounds, to: rep)
            if let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: outURL)
                print("Rendered \(outURL.lastPathComponent) (\(rep.pixelsWide)x\(rep.pixelsHigh))")
            }
        }
    }
}

// MARK: - SwiftUI Foreground Composition Over Metal Shaders

private struct PointeDictationHUDView: View {
    @ObservedObject var model: PointeDictationHUDModel
    @ObservedObject private var localization = AppLocalization.shared
    @Environment(\.colorScheme) private var scheme

    let onStop: () -> Void
    let onCancel: () -> Void

    private var isDark: Bool { scheme == .dark }

    private var isListening: Bool {
        if case .listening = model.mode { return true }
        return false
    }

    private var isHandsFree: Bool {
        if case .listening(let hf) = model.mode { return hf }
        return false
    }

    private var isFinishing: Bool {
        if case .finishing = model.mode { return true }
        return false
    }

    var body: some View {
        let palette = model.resolvedPalette(isDark: isDark)
        let variant = model.variant
        let layout = PointeDictationHUDMetrics.layout(style: model.style, variant: variant)
        let renderState = PointeDictationHUDRenderState(
            style: model.style,
            variant: variant,
            palette: palette,
            dynamics: model.dynamics,
            isDark: isDark,
            isListening: isListening,
            isFinishing: isFinishing,
            statusTintOverride: model.statusTintOverride
        )

        Group {
            if model.mode == .hidden {
                EmptyView()
            } else {
                ZStack {
                    PointeHUDOuterShadow(
                        size: layout.size,
                        cornerRadius: layout.cornerRadius,
                        contactOpacity: contactShadowOpacity(for: model.style),
                        ambientOpacity: ambientShadowOpacity(for: model.style),
                        ambientRadius: model.style == .inkAndSlip ? 12 : 14,
                        ambientY: model.style == .inkAndSlip ? 6 : 7
                    )

                    ZStack(alignment: .topLeading) {
                        if model.style == .studioAperture && !model.snapshotMode {
                            PointeApertureBlurBackdrop()
                                .frame(width: layout.size.width, height: layout.size.height)
                                .clipShape(RoundedRectangle(cornerRadius: layout.cornerRadius, style: .continuous))
                        }

                        PointeDictationHUDMetalBackdrop(state: renderState, snapshotMode: model.snapshotMode)
                            .frame(width: layout.size.width, height: layout.size.height)

                        foregroundOverlay(palette: palette, layout: layout, variant: variant)
                            .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
                    }
                    .frame(width: layout.size.width, height: layout.size.height)
                }
                .frame(
                    width: layout.size.width + PointeDictationHUD.shadowMargin * 2,
                    height: layout.size.height + PointeDictationHUD.shadowMargin * 2
                )
            }
        }
        .environment(\.locale, localization.locale)
        .environment(\.layoutDirection, localization.isRightToLeft ? .rightToLeft : .leftToRight)
    }

    private func contactShadowOpacity(for style: DictationHUDStyle) -> Double {
        switch style {
        case .pocketRecorder: return isDark ? 0.36 : 0.14
        case .inkAndSlip:     return isDark ? 0.32 : 0.12
        case .studioAperture: return isDark ? 0.30 : 0.18
        }
    }

    private func ambientShadowOpacity(for style: DictationHUDStyle) -> Double {
        switch style {
        case .pocketRecorder: return isDark ? 0.44 : 0.18
        case .inkAndSlip:     return isDark ? 0.40 : 0.16
        case .studioAperture: return isDark ? 0.40 : 0.24
        }
    }

    @ViewBuilder
    private func foregroundOverlay(
        palette: DictationHUDPalette,
        layout: PointeDictationHUDMetrics.Layout,
        variant: PointeDictationHUDVariant
    ) -> some View {
        switch (model.style, variant) {
        case (.pocketRecorder, .fullCard):
            pocketRecorderFullOverlay(palette: palette, layout: layout)
        case (.pocketRecorder, .inlinePill):
            pocketRecorderInlineOverlay(palette: palette, layout: layout)
        case (.pocketRecorder, .toast):
            pocketRecorderToastOverlay(palette: palette, layout: layout)
        case (.inkAndSlip, .fullCard):
            inkAndSlipFullOverlay(palette: palette, layout: layout)
        case (.inkAndSlip, .inlinePill):
            inkAndSlipInlineOverlay(palette: palette, layout: layout)
        case (.inkAndSlip, .toast):
            inkAndSlipToastOverlay(palette: palette, layout: layout)
        case (.studioAperture, .fullCard):
            studioApertureFullOverlay(palette: palette, layout: layout)
        case (.studioAperture, .inlinePill):
            studioApertureInlineOverlay(palette: palette, layout: layout)
        case (.studioAperture, .toast):
            studioApertureToastOverlay(palette: palette, layout: layout)
        }
    }

    // MARK: - 1. Pocket Recorder Overlays

    private func pocketRecorderFullOverlay(
        palette: DictationHUDPalette,
        layout: PointeDictationHUDMetrics.Layout
    ) -> some View {
        let hasText = !model.committedText.isEmpty || !model.openText.isEmpty
        let oled = layout.oledRect
        let silkColor = rgbaColor(palette.recorderSilkscreen)

        return ZStack(alignment: .topLeading) {
            // Text recessed inside the OLED window
            Group {
                if hasText {
                    PointeDictationCaptionView(
                        committed: model.committedText,
                        open: model.openText,
                        openJoinsPrevious: model.openJoinsPrevious,
                        captionStyle: PointeDictationCaptionStyle(
                            kind: .instrumentOLED,
                            fontSize: 13.4,
                            lineSpacing: 3.4,
                            primaryColor: rgbaNSColor(palette.recorderTextPrimary),
                            openColor: rgbaNSColor(palette.recorderTextOpen),
                            caretColor: rgbaNSColor(palette.recorderLED),
                            showCaret: isListening,
                            isBlockCaret: true,
                            alignment: .natural
                        )
                    )
                    .mask(topFadeMask(active: model.totalCharacterCount > 190))
                } else {
                    Text(isFinishing ? L("dictation.hud.finishing") : L("dictation.hud.speakNow"))
                        .font(.system(size: 13.0, weight: .regular))
                        .foregroundStyle(rgbaColor(palette.recorderTextOpen))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(width: oled.width, height: oled.height, alignment: .topLeading)
            .offset(x: oled.minX, y: oled.minY)

            // Silkscreened lower ABS chin bezel (y: 114...148)
            HStack(spacing: 12) {
                Text(model.languageBadge)
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .tracking(0.8)
                    .foregroundStyle(silkColor)

                Text(model.dynamics.formattedElapsed)
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(silkColor.opacity(0.74))

                Spacer(minLength: 10)

                if model.totalCharacterCount > 0 {
                    Text("\(model.totalCharacterCount)")
                        .font(.system(size: 11.0, weight: .medium, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(silkColor)
                }

                if isListening {
                    Button(action: onCancel) {
                        Text("ESC")
                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                            .tracking(0.6)
                            .foregroundStyle(silkColor)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3.5)
                            .background(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(isDark ? Color.white.opacity(0.06) : Color.black.opacity(0.05))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                                            .strokeBorder(rgbaColor(palette.recorderSeam), lineWidth: 0.9)
                                    )
                            )
                    }
                    .buttonStyle(TactileMicroKeyStyle())
                    .help(L("dictation.hud.cancel"))

                    if isHandsFree {
                        Button(action: onStop) {
                            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                                .fill(silkColor)
                                .frame(width: 7, height: 7)
                                .frame(width: 22, height: 19)
                                .background(
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .fill(isDark ? Color.white.opacity(0.06) : Color.black.opacity(0.05))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                                .strokeBorder(rgbaColor(palette.recorderSeam), lineWidth: 0.9)
                                        )
                                )
                        }
                        .buttonStyle(TactileMicroKeyStyle())
                        .help(L("dictation.hud.stop"))
                    }
                } else if isFinishing {
                    ProgressView()
                        .controlSize(.mini)
                }
            }
            .padding(.leading, oled.minX + 4)
            .padding(.trailing, 14)
            .frame(width: layout.size.width, height: layout.size.height - layout.seams.y, alignment: .center)
            .offset(y: layout.seams.y)
        }
    }

    private func pocketRecorderInlineOverlay(
        palette: DictationHUDPalette,
        layout: PointeDictationHUDMetrics.Layout
    ) -> some View {
        let oled = layout.oledRect
        let silkColor = rgbaColor(palette.recorderSilkscreen)
        let shown = !model.openText.isEmpty
            ? model.openText
            : (isFinishing ? L("dictation.hud.finishing") : L("dictation.hud.streamingLive"))
        let isWhisper = !model.openText.isEmpty

        return ZStack(alignment: .topLeading) {
            HStack(spacing: 4) {
                Text(shown)
                    .font(.system(size: 12.2, weight: isWhisper ? .medium : .regular))
                    .foregroundStyle(rgbaColor(isWhisper ? palette.recorderTextPrimary : palette.recorderTextOpen))
                    .lineLimit(1)
                    .truncationMode(.head)
                if isListening && isWhisper {
                    RoundedRectangle(cornerRadius: 1, style: .continuous)
                        .fill(rgbaColor(palette.recorderLED))
                        .frame(width: 5.5, height: 12)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(width: oled.width, height: oled.height, alignment: .leading)
            .offset(x: oled.minX, y: oled.minY)

            HStack(spacing: 4) {
                if isListening && isHandsFree {
                    Button(action: onStop) {
                        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                            .fill(rgbaColor(palette.recorderLED))
                            .frame(width: 8, height: 8)
                            .frame(width: 22, height: 22)
                            .background(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(isDark ? Color.white.opacity(0.06) : Color.black.opacity(0.06))
                            )
                    }
                    .buttonStyle(TactileMicroKeyStyle())
                    .help(L("dictation.hud.stop"))
                } else {
                    Text(Self.compactLanguageBadge(model.languageBadge))
                        .font(.system(size: 10.0, weight: .semibold, design: .monospaced))
                        .tracking(0.5)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .foregroundStyle(silkColor)
                }
            }
            .frame(width: layout.size.width - oled.maxX - 4, height: layout.size.height, alignment: .center)
            .offset(x: oled.maxX + 2, y: 0)
        }
    }

    private func pocketRecorderToastOverlay(
        palette: DictationHUDPalette,
        layout: PointeDictationHUDMetrics.Layout
    ) -> some View {
        let oled = layout.oledRect
        return HStack(spacing: 8) {
            // Leave x = 12..34 clear for the physical recessed LED rendered inside the OLED.
            Text(toastMessage)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(rgbaColor(palette.recorderTextPrimary))
                .lineLimit(1)
            Spacer(minLength: 4)
        }
        .padding(.leading, 26)
        .padding(.trailing, 12)
        .frame(width: oled.width, height: oled.height, alignment: .leading)
        .offset(x: oled.minX, y: oled.minY)
    }

    // MARK: - 2. Ink & Slip Overlays

    private func inkAndSlipFullOverlay(
        palette: DictationHUDPalette,
        layout: PointeDictationHUDMetrics.Layout
    ) -> some View {
        let hasText = !model.committedText.isEmpty || !model.openText.isEmpty
        let textRect = layout.textRect
        let metaColor = rgbaColor(palette.paperInkSecondary)

        return ZStack(alignment: .topLeading) {
            // Left margin typographic stamp
            VStack(alignment: .leading, spacing: 3) {
                Text(Self.compactLanguageBadge(model.languageBadge))
                    .font(.system(size: 10.0, weight: .semibold, design: .monospaced))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .foregroundStyle(metaColor)
                if model.totalCharacterCount > 0 {
                    Text("\(model.totalCharacterCount)")
                        .font(.system(size: 10.0, weight: .regular, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(metaColor.opacity(0.82))
                } else {
                    Text(model.dynamics.formattedElapsed)
                        .font(.system(size: 9.5, weight: .regular, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(metaColor.opacity(0.72))
                }
            }
            .frame(width: 36, alignment: .leading)
            .offset(x: 24, y: 19)

            // Editorial New York Serif caption (committed upright roman, live open italic!)
            Group {
                if hasText {
                    PointeDictationCaptionView(
                        committed: model.committedText,
                        open: model.openText,
                        openJoinsPrevious: model.openJoinsPrevious,
                        captionStyle: PointeDictationCaptionStyle(
                            kind: .editorialSerif,
                            fontSize: 14.5,
                            lineSpacing: 3.6,
                            primaryColor: rgbaNSColor(palette.paperInkPrimary),
                            openColor: rgbaNSColor(palette.paperInkOpen),
                            caretColor: rgbaNSColor(palette.editorialInk),
                            showCaret: false,
                            isBlockCaret: false,
                            alignment: .natural
                        )
                    )
                    .mask(topFadeMask(active: model.totalCharacterCount > 190))
                } else {
                    Text(isFinishing ? L("dictation.hud.finishing") : L("dictation.hud.speakNow"))
                        .font(.system(size: 14.2, weight: .regular, design: .serif))
                        .italic()
                        .foregroundStyle(rgbaColor(palette.paperInkOpen))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
            .frame(width: textRect.width, height: textRect.height, alignment: .topLeading)
            .offset(x: textRect.minX, y: textRect.minY)

            // Minimal letterpress controls bottom-right beside the ink seismograph
            HStack(spacing: 10) {
                if isListening && isHandsFree {
                    Button(action: onStop) {
                        RoundedRectangle(cornerRadius: 1.8, style: .continuous)
                            .fill(rgbaColor(palette.editorialInk))
                            .frame(width: 8, height: 8)
                            .padding(4)
                    }
                    .buttonStyle(TactileMicroKeyStyle())
                    .help(L("dictation.hud.stop"))
                } else if isFinishing {
                    ProgressView().controlSize(.mini)
                }
                if isListening {
                    Button(action: onCancel) {
                        Text("esc")
                            .font(.system(size: 11.0, weight: .medium, design: .monospaced))
                            .foregroundStyle(metaColor)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 2)
                    }
                    .buttonStyle(TactileMicroKeyStyle())
                    .help(L("dictation.hud.cancel"))
                }
            }
            .frame(width: 72, height: layout.waveRect.height, alignment: .trailing)
            .offset(x: layout.size.width - 88, y: layout.waveRect.minY)
        }
    }

    private func inkAndSlipInlineOverlay(
        palette: DictationHUDPalette,
        layout: PointeDictationHUDMetrics.Layout
    ) -> some View {
        let shown = !model.openText.isEmpty
            ? model.openText
            : (isFinishing ? L("dictation.hud.finishing") : L("dictation.hud.streamingLive"))

        return HStack(spacing: 8) {
            Text(shown)
                .font(.system(size: 13.6, weight: .regular, design: .serif))
                .italic()
                .foregroundStyle(rgbaColor(!model.openText.isEmpty ? palette.paperInkPrimary : palette.paperInkOpen))
                .lineLimit(1)
                .truncationMode(.head)

            Spacer(minLength: 6)

            if isListening && isHandsFree {
                Button(action: onStop) {
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(rgbaColor(palette.editorialInk))
                        .frame(width: 7.5, height: 7.5)
                        .padding(4)
                }
                .buttonStyle(TactileMicroKeyStyle())
                .help(L("dictation.hud.stop"))
            }

            Text(Self.compactLanguageBadge(model.languageBadge))
                .font(.system(size: 10.0, weight: .semibold, design: .monospaced))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .foregroundStyle(rgbaColor(palette.paperInkSecondary))
        }
        .padding(.leading, layout.waveRect.maxX + 10)
        .padding(.trailing, 14)
        .frame(width: layout.size.width, height: layout.size.height, alignment: .leading)
    }

    private func inkAndSlipToastOverlay(
        palette: DictationHUDPalette,
        layout: PointeDictationHUDMetrics.Layout
    ) -> some View {
        HStack(spacing: 8) {
            Text(toastMessage)
                .font(.system(size: 13.8, weight: .regular, design: .serif))
                .foregroundStyle(rgbaColor(palette.paperInkPrimary))
                .lineLimit(1)
            Spacer(minLength: 4)
        }
        .padding(.leading, 26)
        .padding(.trailing, 16)
        .frame(width: layout.size.width, height: layout.size.height, alignment: .leading)
    }

    // MARK: - 3. Studio Aperture Overlays

    private func studioApertureFullOverlay(
        palette: DictationHUDPalette,
        layout: PointeDictationHUDMetrics.Layout
    ) -> some View {
        let hasText = !model.committedText.isEmpty || !model.openText.isEmpty
        let teleColor = rgbaColor(palette.apertureTelemetry)

        return ZStack(alignment: .topLeading) {
            // Cinema viewfinder top corner telemetry
            HStack(spacing: 6) {
                Circle()
                    .fill(rgbaColor(palette.apertureTally))
                    .frame(width: 6.5, height: 6.5)
                    .opacity(isListening ? (0.78 + 0.22 * Double(model.dynamics.smoothedLevel)) : 0.45)

                Text(model.dynamics.formattedElapsed)
                    .font(.system(size: 10.0, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(teleColor)

                Spacer()

                Text(model.languageBadge)
                    .font(.system(size: 10.0, weight: .semibold, design: .monospaced))
                    .tracking(0.6)
                    .foregroundStyle(teleColor)

                if isListening && isHandsFree {
                    Button(action: onStop) {
                        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                            .fill(rgbaColor(palette.apertureStringPrimary))
                            .frame(width: 7.5, height: 7.5)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 2)
                    }
                    .buttonStyle(TactileMicroKeyStyle())
                    .help(L("dictation.hud.stop"))
                } else if isFinishing {
                    ProgressView().controlSize(.mini)
                }

                if isListening {
                    Button(action: onCancel) {
                        Text("ESC")
                            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                            .tracking(0.6)
                            .foregroundStyle(teleColor.opacity(0.88))
                            .padding(.horizontal, 3)
                    }
                    .buttonStyle(TactileMicroKeyStyle())
                    .help(L("dictation.hud.cancel"))
                }
            }
            .padding(.horizontal, 18)
            .frame(width: layout.size.width, height: 22)
            .offset(y: 9)

            // Cinema subtitle 3-line viewport above the live acoustic string
            Group {
                if hasText {
                    PointeDictationCaptionView(
                        committed: model.committedText,
                        open: model.openText,
                        openJoinsPrevious: model.openJoinsPrevious,
                        captionStyle: PointeDictationCaptionStyle(
                            kind: .cinemaSubtitle,
                            fontSize: 13.8,
                            lineSpacing: 3.4,
                            primaryColor: rgbaNSColor(palette.apertureTextPrimary),
                            openColor: rgbaNSColor(palette.apertureTextOpen),
                            caretColor: rgbaNSColor(palette.apertureStringPrimary),
                            showCaret: false,
                            isBlockCaret: false,
                            alignment: .center
                        )
                    )
                    .mask(topFadeMask(active: model.totalCharacterCount > 190))
                } else {
                    Text(isFinishing ? L("dictation.hud.finishing") : L("dictation.hud.speakNow"))
                        .font(.system(size: 13.5, weight: .regular))
                        .foregroundStyle(rgbaColor(palette.apertureTextOpen))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                }
            }
            .frame(width: layout.size.width - 64, height: 78, alignment: .center)
            .offset(x: 32, y: 33)
        }
    }

    private func studioApertureInlineOverlay(
        palette: DictationHUDPalette,
        layout: PointeDictationHUDMetrics.Layout
    ) -> some View {
        let shown = !model.openText.isEmpty
            ? model.openText
            : (isFinishing ? L("dictation.hud.finishing") : L("dictation.hud.streamingLive"))

        return HStack(spacing: 8) {
            Circle()
                .fill(rgbaColor(palette.apertureTally))
                .frame(width: 6.5, height: 6.5)

            Text(shown)
                .font(.system(size: 12.8, weight: !model.openText.isEmpty ? .medium : .regular))
                .foregroundStyle(rgbaColor(!model.openText.isEmpty ? palette.apertureTextPrimary : palette.apertureTextOpen))
                .lineLimit(1)
                .truncationMode(.head)

            Spacer(minLength: 4)

            if isListening && isHandsFree {
                Button(action: onStop) {
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(rgbaColor(palette.apertureStringPrimary))
                        .frame(width: 7.5, height: 7.5)
                        .padding(3)
                }
                .buttonStyle(TactileMicroKeyStyle())
                .help(L("dictation.hud.stop"))
            }

            Text(Self.compactLanguageBadge(model.languageBadge))
                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .foregroundStyle(rgbaColor(palette.apertureTelemetry))
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 10)
        .frame(width: layout.size.width, height: layout.size.height, alignment: .center)
    }

    private func studioApertureToastOverlay(
        palette: DictationHUDPalette,
        layout: PointeDictationHUDMetrics.Layout
    ) -> some View {
        let dotColor = rgbaColor(model.statusTintOverride ?? palette.apertureTally)
        return HStack(spacing: 9) {
            Circle()
                .fill(dotColor)
                .frame(width: 7, height: 7)
            Text(toastMessage)
                .font(.system(size: 12.8, weight: .medium))
                .foregroundStyle(rgbaColor(palette.apertureTextPrimary))
                .lineLimit(1)
            Spacer(minLength: 4)
        }
        .padding(.horizontal, 18)
        .frame(width: layout.size.width, height: layout.size.height, alignment: .leading)
    }

    // MARK: - Helpers

    /// Keeps narrow instrument badge slots single-line when multi-language auto mode yields e.g. `"EN/RU/UK"`.
    static func compactLanguageBadge(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "AUTO" }
        if trimmed.count <= 4 && !trimmed.contains("/") { return trimmed }
        return trimmed.contains("/") ? "AUTO" : String(trimmed.prefix(4))
    }

    private var toastMessage: String {
        switch model.mode {
        case .success(let msg), .warning(let msg), .error(let msg):
            return msg
        default:
            return ""
        }
    }

    private func topFadeMask(active: Bool) -> some View {
        LinearGradient(
            stops: [
                .init(color: active ? .black.opacity(0.28) : .black, location: 0.0),
                .init(color: .black, location: 0.18),
                .init(color: .black, location: 1.0),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    private func rgbaColor(_ c: CursorRGBA) -> Color {
        Color(.sRGB, red: c.red, green: c.green, blue: c.blue, opacity: c.alpha)
    }

    private func rgbaNSColor(_ c: CursorRGBA) -> NSColor {
        NSColor(srgbRed: c.red, green: c.green, blue: c.blue, alpha: c.alpha)
    }
}

private struct PointeHUDOuterShadow: View {
    let size: CGSize
    let cornerRadius: CGFloat
    let contactOpacity: Double
    let ambientOpacity: Double
    let ambientRadius: CGFloat
    let ambientY: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            shape
                .fill(Color.black)
                .frame(width: size.width, height: size.height)
                .shadow(color: Color.black.opacity(contactOpacity), radius: 2.5, y: 1.5)
                .shadow(color: Color.black.opacity(ambientOpacity), radius: ambientRadius, y: ambientY)
            shape
                .fill(Color.black)
                .frame(width: size.width, height: size.height)
                .blendMode(.destinationOut)
        }
        .padding(PointeDictationHUD.shadowMargin)
        .compositingGroup()
        .allowsHitTesting(false)
    }
}

private struct TactileMicroKeyStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
            .opacity(configuration.isPressed ? 0.78 : 1.0)
            .animation(.easeOut(duration: 0.10), value: configuration.isPressed)
    }
}

// MARK: - Static Studio Preview Specimen (Zero Idle GPU / Pure SwiftUI Scale-Safe)

/// Pure-SwiftUI static preview specimen of a dictation HUD style in either `.inlinePill` (inside text field)
/// or `.fullCard` (outside text field) mode, backed by a cached offscreen Metal texture.
/// Uses pure SwiftUI text + `Image(cgImage:)` so proportional downscaling never clips AppKit `NSView` bounds
/// and scrolling Pointe Studio consumes zero GPU/CPU cycles at rest.
struct PointeDictationHUDPreviewTile: View {
    let style: DictationHUDStyle
    let variant: PointeDictationHUDVariant
    let pack: CursorPack?
    let trailTheme: CursorTrailTheme
    let languageBadge: String
    let maxWidth: CGFloat

    @ObservedObject private var localization = AppLocalization.shared
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var displayScale

    private var isDark: Bool { scheme == .dark }

    private var previewDynamics: DictationAudioDynamics {
        .samplePreviewState(seedPhase: variant == .inlinePill ? 2.15 : 1.45)
    }

    var body: some View {
        let palette = DictationHUDPalette.make(pack: pack, trailTheme: trailTheme, isDark: isDark)
        let layout = PointeDictationHUDMetrics.layout(style: style, variant: variant)
        let dynamics = previewDynamics
        let renderState = PointeDictationHUDRenderState(
            style: style,
            variant: variant,
            palette: palette,
            dynamics: dynamics,
            isDark: isDark,
            isListening: true,
            isFinishing: false
        )
        let effectiveScale = max(1.0, displayScale)
        let backdropImage = PointeDictationHUDMetalRenderer.shared?.cachedOffscreenCGImage(
            scale: effectiveScale,
            state: renderState
        )
        let fitScale = min(1.0, max(0.45, maxWidth / layout.size.width))
        let scaledSize = CGSize(
            width: (layout.size.width * fitScale).rounded(.down),
            height: (layout.size.height * fitScale).rounded(.down)
        )

        ZStack(alignment: .topLeading) {
            if let cgImage = backdropImage {
                Image(cgImage, scale: effectiveScale, label: Text(""))
                    .resizable()
                    .interpolation(.high)
                    .frame(width: layout.size.width, height: layout.size.height)
            } else {
                RoundedRectangle(cornerRadius: layout.cornerRadius, style: .continuous)
                    .fill(isDark ? Color(white: 0.12) : Color(white: 0.90))
                    .frame(width: layout.size.width, height: layout.size.height)
            }

            previewOverlay(palette: palette, layout: layout, dynamics: dynamics)
                .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
        }
        .frame(width: layout.size.width, height: layout.size.height)
        .background(
            PointeHUDOuterShadow(
                size: layout.size,
                cornerRadius: layout.cornerRadius,
                contactOpacity: isDark ? 0.34 : 0.14,
                ambientOpacity: isDark ? 0.42 : 0.18,
                ambientRadius: style == .inkAndSlip ? 10 : 12,
                ambientY: style == .inkAndSlip ? 5 : 6
            )
        )
        .scaleEffect(fitScale, anchor: .center)
        .frame(width: scaledSize.width, height: scaledSize.height)
        .allowsHitTesting(false)
        .environment(\.locale, localization.locale)
        .environment(\.layoutDirection, localization.isRightToLeft ? .rightToLeft : .leftToRight)
    }

    @ViewBuilder
    private func previewOverlay(
        palette: DictationHUDPalette,
        layout: PointeDictationHUDMetrics.Layout,
        dynamics: DictationAudioDynamics
    ) -> some View {
        let committed = L("dictation.hudStyle.previewCommitted")
        let open = L("dictation.hudStyle.previewOpen")
        let inlineSample = L("dictation.hudStyle.previewInlineSample")
        let totalChars = committed.count + open.count + 1

        switch (style, variant) {
        case (.pocketRecorder, .fullCard):
            pocketRecorderFullPreview(
                palette: palette,
                layout: layout,
                dynamics: dynamics,
                committed: committed,
                open: open,
                totalChars: totalChars
            )
        case (.pocketRecorder, .inlinePill), (.pocketRecorder, .toast):
            pocketRecorderInlinePreview(
                palette: palette,
                layout: layout,
                sample: inlineSample
            )
        case (.inkAndSlip, .fullCard):
            inkAndSlipFullPreview(
                palette: palette,
                layout: layout,
                committed: committed,
                open: open,
                totalChars: totalChars
            )
        case (.inkAndSlip, .inlinePill), (.inkAndSlip, .toast):
            inkAndSlipInlinePreview(
                palette: palette,
                layout: layout,
                sample: inlineSample
            )
        case (.studioAperture, .fullCard):
            studioApertureFullPreview(
                palette: palette,
                layout: layout,
                dynamics: dynamics,
                committed: committed,
                open: open
            )
        case (.studioAperture, .inlinePill), (.studioAperture, .toast):
            studioApertureInlinePreview(
                palette: palette,
                layout: layout,
                sample: inlineSample
            )
        }
    }

    private func pocketRecorderFullPreview(
        palette: DictationHUDPalette,
        layout: PointeDictationHUDMetrics.Layout,
        dynamics: DictationAudioDynamics,
        committed: String,
        open: String,
        totalChars: Int
    ) -> some View {
        let oled = layout.oledRect
        let silkColor = rgbaColor(palette.recorderSilkscreen)

        return ZStack(alignment: .topLeading) {
            (
                Text(committed)
                    .font(.system(size: 13.4, weight: .regular))
                    .foregroundColor(rgbaColor(palette.recorderTextPrimary))
                + Text(" ")
                + Text(open)
                    .font(.system(size: 13.4, weight: .regular))
                    .foregroundColor(rgbaColor(palette.recorderTextOpen))
                + Text(" ▮")
                    .font(.system(size: 12.3, weight: .semibold, design: .monospaced))
                    .foregroundColor(rgbaColor(palette.recorderLED))
            )
            .lineSpacing(3.4)
            .lineLimit(3)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(width: oled.width, height: oled.height, alignment: .topLeading)
            .offset(x: oled.minX, y: oled.minY)

            HStack(spacing: 12) {
                Text(languageBadge)
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .tracking(0.8)
                    .foregroundStyle(silkColor)

                Text(dynamics.formattedElapsed)
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(silkColor.opacity(0.74))

                Spacer(minLength: 10)

                Text("\(totalChars)")
                    .font(.system(size: 11.0, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(silkColor)

                Text("ESC")
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .tracking(0.6)
                    .foregroundStyle(silkColor)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3.5)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(isDark ? Color.white.opacity(0.06) : Color.black.opacity(0.05))
                            .overlay(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .strokeBorder(rgbaColor(palette.recorderSeam), lineWidth: 0.9)
                            )
                    )

                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(silkColor)
                    .frame(width: 7, height: 7)
                    .frame(width: 22, height: 19)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(isDark ? Color.white.opacity(0.06) : Color.black.opacity(0.05))
                            .overlay(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .strokeBorder(rgbaColor(palette.recorderSeam), lineWidth: 0.9)
                            )
                    )
            }
            .padding(.leading, oled.minX + 4)
            .padding(.trailing, 14)
            .frame(width: layout.size.width, height: layout.size.height - layout.seams.y, alignment: .center)
            .offset(y: layout.seams.y)
        }
    }

    private func pocketRecorderInlinePreview(
        palette: DictationHUDPalette,
        layout: PointeDictationHUDMetrics.Layout,
        sample: String
    ) -> some View {
        let oled = layout.oledRect
        let silkColor = rgbaColor(palette.recorderSilkscreen)

        return ZStack(alignment: .topLeading) {
            HStack(spacing: 4) {
                Text(sample)
                    .font(.system(size: 12.2, weight: .medium))
                    .foregroundStyle(rgbaColor(palette.recorderTextPrimary))
                    .lineLimit(1)
                    .truncationMode(.head)
                RoundedRectangle(cornerRadius: 1, style: .continuous)
                    .fill(rgbaColor(palette.recorderLED))
                    .frame(width: 5.5, height: 12)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(width: oled.width, height: oled.height, alignment: .leading)
            .offset(x: oled.minX, y: oled.minY)

            Text(PointeDictationHUDView.compactLanguageBadge(languageBadge))
                .font(.system(size: 10.0, weight: .semibold, design: .monospaced))
                .tracking(0.5)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .foregroundStyle(silkColor)
                .frame(width: layout.size.width - oled.maxX - 4, height: layout.size.height, alignment: .center)
                .offset(x: oled.maxX + 2, y: 0)
        }
    }

    private func inkAndSlipFullPreview(
        palette: DictationHUDPalette,
        layout: PointeDictationHUDMetrics.Layout,
        committed: String,
        open: String,
        totalChars: Int
    ) -> some View {
        let textRect = layout.textRect
        let metaColor = rgbaColor(palette.paperInkSecondary)

        return ZStack(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: 3) {
                Text(PointeDictationHUDView.compactLanguageBadge(languageBadge))
                    .font(.system(size: 10.0, weight: .semibold, design: .monospaced))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .foregroundStyle(metaColor)
                Text("\(totalChars)")
                    .font(.system(size: 10.0, weight: .regular, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(metaColor.opacity(0.82))
            }
            .frame(width: 36, alignment: .leading)
            .offset(x: 24, y: 19)

            (
                Text(committed)
                    .font(.system(size: 14.5, weight: .regular, design: .serif))
                    .foregroundColor(rgbaColor(palette.paperInkPrimary))
                + Text(" ")
                + Text(open)
                    .font(.system(size: 14.5, weight: .regular, design: .serif))
                    .italic()
                    .foregroundColor(rgbaColor(palette.paperInkOpen))
            )
            .lineSpacing(3.6)
            .lineLimit(3)
            .frame(width: textRect.width, height: textRect.height, alignment: .topLeading)
            .offset(x: textRect.minX, y: textRect.minY)

            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 1.8, style: .continuous)
                    .fill(rgbaColor(palette.editorialInk))
                    .frame(width: 8, height: 8)
                    .padding(4)
                Text("esc")
                    .font(.system(size: 11.0, weight: .medium, design: .monospaced))
                    .foregroundStyle(metaColor)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
            }
            .frame(width: 72, height: layout.waveRect.height, alignment: .trailing)
            .offset(x: layout.size.width - 88, y: layout.waveRect.minY)
        }
    }

    private func inkAndSlipInlinePreview(
        palette: DictationHUDPalette,
        layout: PointeDictationHUDMetrics.Layout,
        sample: String
    ) -> some View {
        HStack(spacing: 8) {
            Text(sample)
                .font(.system(size: 13.6, weight: .regular, design: .serif))
                .italic()
                .foregroundStyle(rgbaColor(palette.paperInkPrimary))
                .lineLimit(1)
                .truncationMode(.head)

            Spacer(minLength: 6)

            Text(PointeDictationHUDView.compactLanguageBadge(languageBadge))
                .font(.system(size: 10.0, weight: .semibold, design: .monospaced))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .foregroundStyle(rgbaColor(palette.paperInkSecondary))
        }
        .padding(.leading, layout.waveRect.maxX + 10)
        .padding(.trailing, 14)
        .frame(width: layout.size.width, height: layout.size.height, alignment: .leading)
    }

    private func studioApertureFullPreview(
        palette: DictationHUDPalette,
        layout: PointeDictationHUDMetrics.Layout,
        dynamics: DictationAudioDynamics,
        committed: String,
        open: String
    ) -> some View {
        let teleColor = rgbaColor(palette.apertureTelemetry)

        return ZStack(alignment: .topLeading) {
            HStack(spacing: 6) {
                Circle()
                    .fill(rgbaColor(palette.apertureTally))
                    .frame(width: 6.5, height: 6.5)

                Text(dynamics.formattedElapsed)
                    .font(.system(size: 10.0, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(teleColor)

                Spacer()

                Text(languageBadge)
                    .font(.system(size: 10.0, weight: .semibold, design: .monospaced))
                    .tracking(0.6)
                    .foregroundStyle(teleColor)

                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(rgbaColor(palette.apertureStringPrimary))
                    .frame(width: 7.5, height: 7.5)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)

                Text("ESC")
                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                    .tracking(0.6)
                    .foregroundStyle(teleColor.opacity(0.88))
                    .padding(.horizontal, 3)
            }
            .padding(.horizontal, 18)
            .frame(width: layout.size.width, height: 22)
            .offset(y: 9)

            (
                Text(committed)
                    .font(.system(size: 13.8, weight: .medium))
                    .foregroundColor(rgbaColor(palette.apertureTextPrimary))
                + Text(" ")
                + Text(open)
                    .font(.system(size: 13.8, weight: .regular))
                    .foregroundColor(rgbaColor(palette.apertureTextOpen))
            )
            .multilineTextAlignment(.center)
            .lineSpacing(3.4)
            .lineLimit(3)
            .frame(width: layout.size.width - 64, height: 78, alignment: .center)
            .offset(x: 32, y: 33)
        }
    }

    private func studioApertureInlinePreview(
        palette: DictationHUDPalette,
        layout: PointeDictationHUDMetrics.Layout,
        sample: String
    ) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(rgbaColor(palette.apertureTally))
                .frame(width: 6.5, height: 6.5)

            Text(sample)
                .font(.system(size: 12.8, weight: .medium))
                .foregroundStyle(rgbaColor(palette.apertureTextPrimary))
                .lineLimit(1)
                .truncationMode(.head)

            Spacer(minLength: 4)

            Text(PointeDictationHUDView.compactLanguageBadge(languageBadge))
                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .foregroundStyle(rgbaColor(palette.apertureTelemetry))
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 10)
        .frame(width: layout.size.width, height: layout.size.height, alignment: .center)
    }

    private func rgbaColor(_ c: CursorRGBA) -> Color {
        Color(.sRGB, red: c.red, green: c.green, blue: c.blue, opacity: c.alpha)
    }
}

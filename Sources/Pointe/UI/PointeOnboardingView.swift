import AppKit
import PointeCore
import SwiftUI

enum PointeOnboardingStep: Int, CaseIterable, Identifiable {
    case cursor = 0
    case dictation = 1
    case tryIt = 2

    var id: Int { rawValue }
}

/// Hosts the centered welcome & dictation permission onboarding window.
@MainActor
final class PointeOnboardingWindowController: NSObject, NSWindowDelegate {
    private let controller: MBOsCursorPackController
    private let preferences: PointePreferences
    private let dictation: PointeDictationController
    private let onVisibilityChanged: (Bool) -> Void

    private var window: NSWindow?
    private var preferencesObserver: NSObjectProtocol?
    private var activeStep: PointeOnboardingStep = .cursor
    private var openStudioWhenDone = false
    private var onCompleteCallback: ((Bool) -> Void)?

    var isVisible: Bool { window?.isVisible == true && window?.isMiniaturized == false }

    init(
        controller: MBOsCursorPackController,
        preferences: PointePreferences,
        dictation: PointeDictationController,
        onVisibilityChanged: @escaping (Bool) -> Void
    ) {
        self.controller = controller
        self.preferences = preferences
        self.dictation = dictation
        self.onVisibilityChanged = onVisibilityChanged
        super.init()

        preferencesObserver = NotificationCenter.default.addObserver(
            forName: PointePreferences.changedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.applyWindowAppearance()
            }
        }
    }

    func show(
        startingAt step: PointeOnboardingStep = .cursor,
        openStudioOnFinish: Bool,
        onComplete: @escaping (Bool) -> Void
    ) {
        activeStep = step
        openStudioWhenDone = openStudioOnFinish
        onCompleteCallback = onComplete

        let rootView = PointeOnboardingView(
            controller: controller,
            preferences: preferences,
            dictation: dictation,
            access: dictation.shortcutAccess,
            modelManager: dictation.modelManager,
            initialStep: step,
            onFinish: { [weak self] in
                self?.finishAndClose(shouldOpenStudio: openStudioOnFinish)
            }
        )

        let win = ensureWindow(rootView: rootView)
        applyWindowAppearance()
        onVisibilityChanged(true)
        NSApp.activate(ignoringOtherApps: true)
        win.center()
        win.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.close()
    }

    private func finishAndClose(shouldOpenStudio: Bool) {
        preferences.hasCompletedOnboarding = true
        let callback = onCompleteCallback
        onCompleteCallback = nil
        window?.orderOut(nil)
        onVisibilityChanged(false)
        callback?(shouldOpenStudio)
    }

    private func ensureWindow(rootView: PointeOnboardingView) -> NSWindow {
        if let existing = window {
            existing.contentViewController = NSHostingController(rootView: rootView)
            return existing
        }
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 530),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = L("app.name")
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.backgroundColor = .windowBackgroundColor
        win.isOpaque = true
        win.collectionBehavior = [.fullScreenNone]
        win.contentViewController = NSHostingController(rootView: rootView)
        win.isReleasedWhenClosed = false
        win.delegate = self
        self.window = win
        return win
    }

    private func applyWindowAppearance() {
        guard let window else { return }
        let targetName: NSAppearance.Name?
        switch preferences.appearanceChoice {
        case .system: targetName = nil
        case .dark: targetName = .darkAqua
        case .light: targetName = .aqua
        }
        guard window.appearance?.name != targetName else { return }
        window.appearance = targetName.flatMap { NSAppearance(named: $0) }
    }

    func windowWillClose(_ notification: Notification) {
        preferences.hasCompletedOnboarding = true
        let callback = onCompleteCallback
        let openStudio = openStudioWhenDone
        onCompleteCallback = nil
        onVisibilityChanged(false)
        callback?(openStudio)
    }

    deinit {
        if let preferencesObserver {
            NotificationCenter.default.removeObserver(preferencesObserver)
        }
    }
}

/// Calm, three-step welcome flow:
/// 1. Pick a living cursor and feel it immediately (zero permissions).
/// 2. Introduce local on-device dictation and grant only the 2 permissions that matter (Mic + Accessibility).
/// 3. Five-second live sandbox to confirm `⌃ ⌥` dictation works end-to-end.
struct PointeOnboardingView: View {
    private static let featuredPackIDs = [
        "builtin.frost_crystal",
        "builtin.winter_pine",
        "builtin.amanita",
        "builtin.liquid_glass",
    ]

    @ObservedObject var controller: MBOsCursorPackController
    @ObservedObject var preferences: PointePreferences
    @ObservedObject var dictation: PointeDictationController
    @ObservedObject var access: PointeShortcutAccess
    @ObservedObject var modelManager: PointeTinyASRModelManager
    @ObservedObject private var localization = AppLocalization.shared

    let onFinish: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var step: PointeOnboardingStep
    @State private var didPromptAccessibility = false
    @State private var sandboxText = ""
    @FocusState private var sandboxFocused: Bool
    @Namespace private var hudNamespace

    init(
        controller: MBOsCursorPackController,
        preferences: PointePreferences,
        dictation: PointeDictationController,
        access: PointeShortcutAccess,
        modelManager: PointeTinyASRModelManager,
        initialStep: PointeOnboardingStep = .cursor,
        onFinish: @escaping () -> Void
    ) {
        self.controller = controller
        self.preferences = preferences
        self.dictation = dictation
        self.access = access
        self.modelManager = modelManager
        self.onFinish = onFinish
        _step = State(initialValue: initialStep)
    }

    private var featuredPacks: [CursorPack] {
        Self.featuredPackIDs.compactMap { controller.pack(id: $0) }
    }

    private var allDictationPermissionsGranted: Bool {
        access.isMicrophoneAuthorized && access.accessibilityTrusted
    }

    private var recommendedPackIfMissing: TinyASRModelPack? {
        let recommended = TinyASRModelCatalog.recommendedPack(for: localization.resolvedLanguage)
        let state = modelManager.state(for: recommended.id)
        return state.isInstalled ? nil : recommended
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Divider().opacity(0.32)

            Group {
                switch step {
                case .cursor:
                    cursorStep
                case .dictation:
                    dictationStep
                case .tryIt:
                    tryItStep
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.horizontal, 28)
            .padding(.top, 22)
            .padding(.bottom, 18)

            Divider().opacity(0.32)
            footerBar
        }
        .frame(width: 560, height: 530)
        .background(PointeTheme.windowBackground(scheme))
        .environment(\.locale, localization.locale)
        .environment(\.layoutDirection, localization.isRightToLeft ? .rightToLeft : .leftToRight)
        .onAppear {
            access.refresh()
            modelManager.refreshInstalledPacks()
            if step == .tryIt {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    sandboxFocused = true
                }
            }
        }
        .onChange(of: step) { _, next in
            if next == .dictation {
                access.refresh()
                modelManager.refreshInstalledPacks()
            } else if next == .tryIt {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    sandboxFocused = true
                }
            }
        }
    }

    // MARK: - Top Bar

    private var topBar: some View {
        HStack(spacing: 8) {
            Spacer().frame(width: 56) // Clears macOS traffic lights cleanly
            PointeAppIconView(size: 20)
            Text(L("app.name"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
            Spacer()
            HStack(spacing: 5) {
                ForEach(PointeOnboardingStep.allCases) { item in
                    let active = item == step
                    let completed = item.rawValue < step.rawValue
                    Capsule()
                        .fill(
                            active
                                ? PointeTheme.primaryActionFill(scheme)
                                : (completed ? Color.primary.opacity(0.35) : PointeTheme.hairline(scheme, strong: true))
                        )
                        .frame(width: active ? 22 : 8, height: 4)
                        .animation(reduceMotion ? nil : PointeTheme.snappySpring, value: step)
                }
            }
        }
        .padding(.horizontal, 18)
        .frame(height: 44)
    }

    // MARK: - Step 1: Cursor Showcase

    private var cursorStep: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text(L("onboarding.cursor.title"))
                    .font(.system(size: 22, weight: .semibold))
                    .tracking(-0.35)
                Text(L("onboarding.cursor.body"))
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // 5 iconic packs — clicking applies live right away
            HStack(spacing: 8) {
                ForEach(featuredPacks) { pack in
                    let selected = controller.selectedPackID == pack.id && !controller.isPaused
                    Button {
                        withAnimation(PointeTheme.snappySpring) {
                            controller.selectPack(id: pack.id)
                        }
                    } label: {
                        VStack(spacing: 6) {
                            RenderedCursorGlyphImage(
                                pack: pack,
                                role: .arrow,
                                phase: CursorPreviewFrameCache.idlePhase(for: pack),
                                pointSize: 30,
                                sizeTier: preferences.cursorSize
                            )
                            .frame(height: 36)

                            Text(BuiltinCursorPacks.localizedName(for: pack))
                                .font(.system(size: 10.5, weight: selected ? .semibold : .regular))
                                .foregroundStyle(selected ? .primary : .secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.86)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(PointeTheme.surfaceFill(scheme, elevated: selected))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(
                                    selected ? PointeTheme.selectedBorder(scheme) : PointeTheme.hairline(scheme),
                                    lineWidth: selected ? 1.5 : 1
                                )
                        )
                    }
                    .buttonStyle(PointePressButtonStyle(pressedScale: 0.97))
                }
            }

            // Calm live playground + quick size & trail toggles
            VStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(PointeTheme.specimenTrayFill(scheme))
                    VStack(spacing: 5) {
                        Image(systemName: "cursorarrow.motionlines")
                            .font(.system(size: 20, weight: .light))
                            .foregroundStyle(.secondary.opacity(0.65))
                        Text(L("onboarding.cursor.playgroundHint"))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .allowsHitTesting(false)
                }
                .frame(height: 112)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(PointeTheme.hairline(scheme), lineWidth: 1)
                )

                HStack(spacing: 12) {
                    Text(L("size.title"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    PointeSizeTierPicker(selection: $preferences.cursorSize, compact: true)
                        .frame(width: 126)

                    Spacer()

                    HStack(spacing: 6) {
                        Text(L("popover.toggle.trail"))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                        Toggle("", isOn: Binding(
                            get: { preferences.effectsEnabled && preferences.trailEnabled },
                            set: { value in
                                if value { preferences.effectsEnabled = true }
                                preferences.trailEnabled = value
                            }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                    }
                }
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(PointeTheme.surfaceFill(scheme))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(PointeTheme.hairline(scheme), lineWidth: 1)
            )

            Spacer(minLength: 0)
        }
    }

    // MARK: - Step 2: Local Dictation Privacy & 2 Permissions

    private var dictationStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "lock.shield")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text(L("onboarding.dictation.eyebrow"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }

                Text(L("onboarding.dictation.title"))
                    .font(.system(size: 22, weight: .semibold))
                    .tracking(-0.35)

                Text(L("onboarding.dictation.body"))
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Exactly 2 permissions: Microphone + Accessibility
            VStack(spacing: 0) {
                onboardingPermissionRow(
                    icon: "mic",
                    title: L("dictation.perm.mic.title"),
                    subtitle: L("onboarding.dictation.micHint"),
                    granted: access.isMicrophoneAuthorized,
                    buttonTitle: L("dictation.perm.grant"),
                    prominentButton: !access.isMicrophoneAuthorized
                ) {
                    access.requestMicrophonePermission()
                }

                Divider().opacity(0.36).padding(.leading, 44)

                VStack(alignment: .leading, spacing: 6) {
                    onboardingPermissionRow(
                        icon: "accessibility",
                        title: L("dictation.perm.accessibility.title"),
                        subtitle: L("onboarding.dictation.axHint"),
                        granted: access.accessibilityTrusted,
                        buttonTitle: L("dictation.perm.openSettings"),
                        prominentButton: access.isMicrophoneAuthorized && !access.accessibilityTrusted
                    ) {
                        didPromptAccessibility = true
                        access.requestAccessibilityPermission()
                    }

                    if didPromptAccessibility && !access.accessibilityTrusted {
                        Text(L("onboarding.dictation.axReturnTip"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .padding(.leading, 34)
                            .padding(.bottom, 4)
                    }
                }
            }
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(PointeTheme.surfaceFill(scheme))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(PointeTheme.hairline(scheme), lineWidth: 1)
            )

            // Optional language pack prompt for non-bundled languages
            if let pack = recommendedPackIfMissing {
                recommendedPackRow(pack)
            }

            Spacer(minLength: 0)
        }
    }

    private func onboardingPermissionRow(
        icon: String,
        title: String,
        subtitle: String,
        granted: Bool,
        buttonTitle: String,
        prominentButton: Bool,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 12) {
            PointeRowIcon(systemName: icon)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13.5, weight: .medium))
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 10)
            if granted {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 12.5, weight: .medium))
                    Text(L("dictation.perm.granted"))
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(PointeTheme.statusGreen(scheme))
                .padding(.horizontal, 9)
                .padding(.vertical, 4.5)
                .background(Capsule().fill(PointeTheme.statusGreen(scheme).opacity(scheme == .dark ? 0.14 : 0.10)))
            } else {
                PointePillButton(title: buttonTitle, prominent: prominentButton, compact: true, action: action)
            }
        }
        .padding(.vertical, 6)
    }

    private func recommendedPackRow(_ pack: TinyASRModelPack) -> some View {
        let state = modelManager.state(for: pack.id)
        return HStack(spacing: 12) {
            PointeRowIcon(systemName: "arrow.down.circle")
            VStack(alignment: .leading, spacing: 2) {
                Text(L("onboarding.dictation.languagePackTitle", pack.displayName))
                    .font(.system(size: 12.5, weight: .medium))
                if case .downloading(let progress, _, _) = state {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                } else {
                    Text(pack.formattedDownloadSize)
                        .font(.system(size: 11.5))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            if !state.isBusy {
                PointePillButton(title: L("dictation.action.download"), compact: true) {
                    modelManager.downloadPack(pack, activateOnComplete: true)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(PointeTheme.surfaceFill(scheme))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(PointeTheme.hairline(scheme), lineWidth: 1)
        )
    }

    // MARK: - Step 3: Live 5-Second Dictation Sandbox

    private var tryItStep: some View {
        let hasDictatedText = !sandboxText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        return VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(L("onboarding.try.title"))
                    .font(.system(size: 22, weight: .semibold))
                    .tracking(-0.35)

                HStack(spacing: 6) {
                    Text(L("onboarding.try.holdPrefix"))
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                    PointeShortcutKeycapView(shortcut: preferences.resolvedHoldShortcut)
                    Text(L("onboarding.try.holdSuffix"))
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                ZStack(alignment: .topLeading) {
                    TextEditor(text: $sandboxText)
                        .font(.system(size: 14))
                        .scrollContentBackground(.hidden)
                        .focused($sandboxFocused)
                        .padding(8)

                    if sandboxText.isEmpty {
                        Text(L("onboarding.try.placeholder"))
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary.opacity(0.65))
                            .padding(.horizontal, 13)
                            .padding(.vertical, 10)
                            .allowsHitTesting(false)
                    }
                }
                .frame(height: 112)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(PointeTheme.specimenTrayFill(scheme))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(
                            hasDictatedText ? PointeTheme.statusGreen(scheme).opacity(0.55) : PointeTheme.hairline(scheme, strong: true),
                            lineWidth: 1
                        )
                )

                HStack(spacing: 8) {
                    if hasDictatedText {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 12.5))
                            .foregroundStyle(PointeTheme.statusGreen(scheme))
                        Text(L("onboarding.try.success"))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(PointeTheme.statusGreen(scheme))
                        Spacer()
                        Button(L("onboarding.try.clear")) {
                            sandboxText = ""
                            sandboxFocused = true
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    } else if dictation.isListening {
                        Circle()
                            .fill(PointeTheme.statusRed(scheme))
                            .frame(width: 7, height: 7)
                        Text(L("dictation.badge.listening"))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(PointeTheme.statusRed(scheme))
                        Spacer()
                    } else {
                        Text(L("onboarding.try.handsFreeHint", preferences.resolvedHandsFreeShortcut.displayString))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                }
            }
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(PointeTheme.surfaceFill(scheme))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(PointeTheme.hairline(scheme), lineWidth: 1)
            )

            // Quick HUD style selector right inside the test step
            HStack(spacing: 10) {
                Text(L("dictation.hudStyle.title"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                HStack(spacing: 3) {
                    ForEach(DictationHUDStyle.allCases) { style in
                        let selected = preferences.dictationHUDStyle == style
                        Button {
                            withAnimation(PointeTheme.snappySpring) {
                                preferences.dictationHUDStyle = style
                            }
                        } label: {
                            Text(hudStyleTitle(style))
                                .font(.system(size: 11, weight: selected ? .semibold : .medium))
                                .foregroundStyle(selected ? .primary : .secondary)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4.5)
                                .background {
                                    if selected {
                                        Capsule()
                                            .fill(PointeTheme.surfaceFill(scheme, elevated: true))
                                            .overlay(Capsule().strokeBorder(PointeTheme.hairline(scheme), lineWidth: 1))
                                            .matchedGeometryEffect(id: "onboardingHUDStyle", in: hudNamespace)
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(3)
                .background(Capsule().fill(PointeTheme.subtleFill(scheme)))
            }

            Spacer(minLength: 0)
        }
    }

    private func hudStyleTitle(_ style: DictationHUDStyle) -> String {
        switch style {
        case .pocketRecorder: return L("dictation.hudStyle.pocketRecorder")
        case .inkAndSlip: return L("dictation.hudStyle.inkAndSlip")
        case .studioAperture: return L("dictation.hudStyle.studioAperture")
        }
    }

    // MARK: - Footer Navigation

    private var footerBar: some View {
        HStack {
            switch step {
            case .cursor:
                Button(L("onboarding.action.skip")) {
                    onFinish()
                }
                .buttonStyle(.plain)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.secondary)

                Spacer()

                PointePillButton(title: L("onboarding.action.next"), prominent: true) {
                    withAnimation(reduceMotion ? .easeOut(duration: 0.14) : PointeTheme.snappySpring) {
                        step = .dictation
                    }
                }

            case .dictation:
                Button(L("onboarding.action.back")) {
                    withAnimation(reduceMotion ? .easeOut(duration: 0.14) : PointeTheme.snappySpring) {
                        step = .cursor
                    }
                }
                .buttonStyle(.plain)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.secondary)

                Spacer()

                if allDictationPermissionsGranted {
                    PointePillButton(title: L("onboarding.action.tryDictation"), prominent: true) {
                        withAnimation(reduceMotion ? .easeOut(duration: 0.14) : PointeTheme.snappySpring) {
                            step = .tryIt
                        }
                    }
                } else {
                    PointePillButton(title: L("onboarding.action.later")) {
                        onFinish()
                    }
                }

            case .tryIt:
                Button(L("onboarding.action.back")) {
                    withAnimation(reduceMotion ? .easeOut(duration: 0.14) : PointeTheme.snappySpring) {
                        step = .dictation
                    }
                }
                .buttonStyle(.plain)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.secondary)

                Spacer()

                PointePillButton(title: L("onboarding.action.done"), prominent: true) {
                    onFinish()
                }
            }
        }
        .padding(.horizontal, 24)
        .frame(height: 58)
    }
}

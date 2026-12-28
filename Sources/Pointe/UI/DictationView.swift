import AppKit
import AVFoundation
import PointeCore
import SwiftUI

/// Pointe Studio tab for local offline speech-to-text powered by `dkaraush/tinyasr` (GPL-3.0-or-later):
/// hotkeys, microphone/permissions, active model languages, and on-demand downloads of all 37 upstream packs.
struct DictationView: View {
    enum CatalogFilter: String, CaseIterable, Identifiable {
        case recommended
        case installed
        case all

        var id: String { rawValue }
    }

    @ObservedObject var dictation: PointeDictationController
    @ObservedObject var preferences: PointePreferences
    @ObservedObject var modelManager: PointeTinyASRModelManager
    @ObservedObject var access: PointeShortcutAccess
    @ObservedObject var packController: MBOsCursorPackController
    @ObservedObject private var localization = AppLocalization.shared
    var onOpenPermissionSetup: (() -> Void)? = nil

    @Environment(\.colorScheme) private var scheme
    @Namespace private var filterNamespace
    @Namespace private var hudStyleNamespace

    @State private var searchQuery = ""
    @State private var filter: CatalogFilter = .recommended
    @State private var recorderMode: PointeShortcutRecorderSheet.Mode?
    @State private var runtimeStatusRevision = 0
    @State private var previewStageWidth: CGFloat = 640
    @State private var hoveredPreviewVariant: PointeDictationHUDVariant?
    @State private var showInputMonitoringFallback = false

    private var needsPermissionSetupBanner: Bool {
        guard !PointeEnvironment.isIsolatedRun, preferences.dictationEnabled else { return false }
        return !access.isMicrophoneAuthorized || !access.accessibilityTrusted
    }

    private var activePackID: String {
        dictation.resolvedActivePackID() ?? TinyASRModelCatalog.defaultPackID
    }

    private var activePack: TinyASRModelPack {
        TinyASRModelCatalog.pack(id: activePackID) ?? TinyASRModelCatalog.allPacks[0]
    }

    private var activeAvailability: PointeTinyASRAvailability {
        _ = runtimeStatusRevision
        return dictation.runtime.availability(forPackID: activePackID)
    }

    private var filteredPacks: [TinyASRModelPack] {
        let base: [TinyASRModelPack]
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            base = TinyASRModelCatalog.allPacks.filter { $0.matches(searchQuery: trimmed, locale: localization.locale) }
        } else {
            switch filter {
            case .recommended:
                let topID = TinyASRModelCatalog.recommendedPack(for: localization.resolvedLanguage).id
                base = TinyASRModelCatalog.featuredPacks.sorted { lhs, rhs in
                    if lhs.id == topID { return true }
                    if rhs.id == topID { return false }
                    if lhs.id == activePackID { return true }
                    if rhs.id == activePackID { return false }
                    return false
                }
            case .installed:
                base = TinyASRModelCatalog.allPacks.filter { modelManager.installedPackIDs.contains($0.id) }
            case .all:
                base = TinyASRModelCatalog.allPacks
            }
        }
        return base
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                headerRow
                if needsPermissionSetupBanner {
                    permissionSetupBanner
                }
                if dictation.isListening || dictation.isFinishing || !dictation.lastTranscript.isEmpty || dictation.lastStatusMessage != nil {
                    transcriptBannerCard
                }
                shortcutsCard
                modelsAndLanguagesCard
                permissionsAndMicCard
                creditsCard
            }
            .padding(.horizontal, 26)
            .padding(.top, 18)
            .padding(.bottom, 30)
        }
        .onAppear {
            modelManager.refreshInstalledPacks()
            dictation.refreshInputDevices()
            access.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: PointeTinyASRRuntime.statusChangedNotification)) { _ in
            runtimeStatusRevision &+= 1
            modelManager.refreshInstalledPacks()
        }
        .sheet(item: $recorderMode) { mode in
            PointeShortcutRecorderSheet(
                mode: mode,
                currentShortcut: mode == .holdToDictate ? preferences.resolvedHoldShortcut : preferences.resolvedHandsFreeShortcut,
                onSave: { shortcut in
                    switch mode {
                    case .holdToDictate:
                        preferences.dictationHoldShortcut = shortcut.storageValue
                    case .handsFree:
                        preferences.dictationHandsFreeShortcut = shortcut.storageValue
                    }
                    dictation.setShortcutRecorderActive(false)
                    recorderMode = nil
                },
                onCancel: {
                    dictation.setShortcutRecorderActive(false)
                    recorderMode = nil
                }
            )
            .onAppear { dictation.setShortcutRecorderActive(true) }
            .onDisappear { dictation.setShortcutRecorderActive(false) }
        }
    }

    // MARK: - Header

    private var headerRow: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 10) {
                    Text(L("dictation.title"))
                        .font(.system(size: 23, weight: .semibold))
                        .tracking(-0.35)
                    statusPill
                }
                Text(L("dictation.subtitle"))
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 10)

            HStack(spacing: 10) {
                if case .ready = activeAvailability, preferences.dictationEnabled {
                    PointePillButton(
                        title: dictation.isListening ? L("dictation.action.stop") : L("dictation.action.test"),
                        systemImage: dictation.isListening ? "stop.fill" : "mic.fill",
                        prominent: true,
                        accent: dictation.isListening ? PointeTheme.statusRed(scheme) : nil
                    ) {
                        dictation.toggleHandsFreeDictation()
                    }
                }

                Toggle("", isOn: $preferences.dictationEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .help(L("dictation.enable.tooltip"))
            }
        }
    }

    private var permissionSetupBanner: some View {
        HStack(spacing: 12) {
            PointeRowIcon(systemName: "lock.shield", tint: PointeTheme.statusAmber(scheme))
            VStack(alignment: .leading, spacing: 2) {
                Text(L("dictation.setupBanner.title"))
                    .font(.system(size: 13, weight: .medium))
                Text(L("dictation.setupBanner.subtitle"))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 10)
            if let onOpenPermissionSetup {
                PointePillButton(title: L("dictation.setupBanner.action"), prominent: true, compact: true, action: onOpenPermissionSetup)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(PointeTheme.surfaceFill(scheme))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(PointeTheme.statusAmber(scheme).opacity(0.40), lineWidth: 1)
        )
    }

    private var statusPill: some View {
        let (label, color): (String, Color) = {
            if !preferences.dictationEnabled {
                return (L("dictation.badge.off"), .secondary)
            }
            if dictation.isListening {
                return (L("dictation.badge.listening"), PointeTheme.statusRed(scheme))
            }
            switch activeAvailability {
            case .ready:
                return (L("dictation.badge.ready"), PointeTheme.statusGreen(scheme))
            case .missingModel:
                return (L("dictation.badge.modelNeeded"), PointeTheme.statusAmber(scheme))
            case .missingRuntime:
                return (L("dictation.badge.runtimeMissing"), PointeTheme.statusAmber(scheme))
            }
        }()

        return HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 6.5, height: 6.5)
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(color)
        }
        .padding(.horizontal, 8.5)
        .padding(.vertical, 3.5)
        .background(Capsule().fill(color.opacity(scheme == .dark ? 0.14 : 0.10)))
    }

    // MARK: - Live / Recent Transcript

    private var transcriptBannerCard: some View {
        PointeGlassCard(elevated: true) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: dictation.isListening ? "waveform" : "text.quote")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(dictation.isListening ? PointeTheme.statusRed(scheme) : Color.secondary)
                    PointeSectionTitle(text: dictation.isListening ? L("dictation.live.title") : L("dictation.recent.title"))
                    Spacer()
                    if let status = dictation.lastStatusMessage, !dictation.isListening {
                        Text(status)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if !dictation.lastTranscript.isEmpty && !dictation.isListening {
                        PointePillButton(title: L("action.copy"), systemImage: "doc.on.doc") {
                            dictation.copyLastTranscriptToClipboard()
                        }
                    }
                }

                let shownText = dictation.isListening ? dictation.liveTranscript : dictation.lastTranscript
                if !shownText.isEmpty {
                    Text(shownText)
                        .font(.system(size: 13.5, weight: .medium))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                } else if dictation.isListening {
                    Text(L("dictation.hud.speakNow"))
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - Shortcuts Card

    private var shortcutsCard: some View {
        PointeGlassCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    sectionTitle(L("dictation.section.shortcuts"))
                    Spacer()
                    Button(L("dictation.shortcuts.reset")) {
                        preferences.resetDictationShortcuts()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                }

                shortcutRow(
                    icon: "hand.tap",
                    title: L("dictation.shortcut.hold.title"),
                    subtitle: L("dictation.shortcut.hold.subtitle"),
                    shortcut: preferences.resolvedHoldShortcut
                ) {
                    recorderMode = .holdToDictate
                }

                Divider().opacity(0.4)

                shortcutRow(
                    icon: "waveform",
                    title: L("dictation.shortcut.handsFree.title"),
                    subtitle: L("dictation.shortcut.handsFree.subtitle"),
                    shortcut: preferences.resolvedHandsFreeShortcut
                ) {
                    recorderMode = .handsFree
                }

                if let carbonError = access.carbonHotKeyError {
                    Text(carbonError)
                        .font(.system(size: 11.5))
                        .foregroundStyle(PointeTheme.statusAmber(scheme))
                        .padding(.leading, 34)
                }

                Divider().opacity(0.4)

                HStack(spacing: 12) {
                    PointeRowIcon(systemName: "text.cursor")
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("dictation.autoPaste.title"))
                            .font(.system(size: 13.5, weight: .medium))
                        Text(L("dictation.autoPaste.subtitle"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Toggle("", isOn: $preferences.dictationAutoPaste)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }

                Divider().opacity(0.4)

                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 12) {
                        PointeRowIcon(systemName: "macwindow")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("dictation.hudStyle.title"))
                                .font(.system(size: 13.5, weight: .medium))
                            Text(L("dictation.hudStyle.subtitle"))
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 10)
                        PointePillButton(title: L("action.preview"), systemImage: "play.fill", compact: true) {
                            dictation.previewHUDStyle(preferences.dictationHUDStyle, deliveryMode: nil)
                        }
                    }

                    HStack(spacing: 3) {
                        ForEach(DictationHUDStyle.allCases) { style in
                            let selected = preferences.dictationHUDStyle == style
                            Button {
                                withAnimation(PointeTheme.snappySpring) {
                                    preferences.dictationHUDStyle = style
                                }
                                dictation.updatePreviewStyleIfRunning(style)
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: hudStyleIcon(style))
                                        .font(.system(size: 11, weight: .medium))
                                    Text(hudStyleLabel(style))
                                        .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                                }
                                .foregroundStyle(selected ? .primary : .secondary)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 5.5)
                                .background {
                                    if selected {
                                        Capsule()
                                            .fill(PointeTheme.surfaceFill(scheme, elevated: true))
                                            .overlay(Capsule().strokeBorder(PointeTheme.hairline(scheme), lineWidth: 1))
                                            .matchedGeometryEffect(id: "dictationHUDStyle", in: hudStyleNamespace)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(3)
                    .background(Capsule().fill(PointeTheme.subtleFill(scheme)))
                    .padding(.leading, 34)

                    hudStylePreviewStage
                }

                Text(L("dictation.shortcuts.hint"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var hudStylePreviewStage: some View {
        let activeCursorPack = packController.activeEffectivePack
        let trailTheme = MBCursorTrailAppearance.make(for: activeCursorPack).theme
        let languageBadge = dictation.activeLanguageBadgeForPreview()
        let maxTileWidth = max(360, previewStageWidth - 36)

        return VStack(alignment: .leading, spacing: 14) {
            hudSpecimenRow(
                icon: "character.cursor.ibeam",
                title: L("dictation.hudStyle.previewInsideField"),
                variant: .inlinePill,
                deliveryMode: .streamingIntoField,
                pack: activeCursorPack,
                trailTheme: trailTheme,
                languageBadge: languageBadge,
                maxTileWidth: maxTileWidth
            )

            Divider().opacity(0.32)

            hudSpecimenRow(
                icon: "doc.on.clipboard",
                title: L("dictation.hudStyle.previewOutsideField"),
                variant: .fullCard,
                deliveryMode: .cursorCardToClipboard,
                pack: activeCursorPack,
                trailTheme: trailTheme,
                languageBadge: languageBadge,
                maxTileWidth: maxTileWidth
            )
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(PointeTheme.specimenTrayFill(scheme))
                LinearGradient(
                    colors: scheme == .dark
                        ? [Color.white.opacity(0.025), Color.clear, Color.black.opacity(0.14)]
                        : [Color.white.opacity(0.28), Color.clear, Color.black.opacity(0.03)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(PointeTheme.hairline(scheme), lineWidth: 1)
            )
        )
        .background(
            GeometryReader { proxy in
                Color.clear
                    .onAppear {
                        let w = proxy.size.width
                        if w > 120 && abs(previewStageWidth - w) > 0.5 {
                            previewStageWidth = w
                        }
                    }
                    .onChange(of: proxy.size.width) { _, w in
                        if w > 120 && abs(previewStageWidth - w) > 0.5 {
                            previewStageWidth = w
                        }
                    }
            }
        )
    }

    private func hudSpecimenRow(
        icon: String,
        title: String,
        variant: PointeDictationHUDVariant,
        deliveryMode: DictationDeliveryMode,
        pack: CursorPack?,
        trailTheme: CursorTrailTheme,
        languageBadge: String,
        maxTileWidth: CGFloat
    ) -> some View {
        let hovered = hoveredPreviewVariant == variant
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                HStack(spacing: 4) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 8.5, weight: .semibold))
                    Text(L("action.preview"))
                        .font(.system(size: 10.5, weight: .medium))
                }
                .foregroundStyle(hovered ? Color.primary.opacity(0.88) : Color.secondary.opacity(0.72))
            }

            Button {
                dictation.previewHUDStyle(preferences.dictationHUDStyle, deliveryMode: deliveryMode)
            } label: {
                HStack {
                    Spacer(minLength: 0)
                    PointeDictationHUDPreviewTile(
                        style: preferences.dictationHUDStyle,
                        variant: variant,
                        pack: pack,
                        trailTheme: trailTheme,
                        languageBadge: languageBadge,
                        maxWidth: maxTileWidth
                    )
                    Spacer(minLength: 0)
                }
                .padding(.top, 2)
                .padding(.bottom, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(PointePressButtonStyle(pressedScale: variant == .inlinePill ? 0.98 : 0.988))
            .onHover { inside in
                withAnimation(.easeOut(duration: 0.14)) {
                    hoveredPreviewVariant = inside ? variant : (hoveredPreviewVariant == variant ? nil : hoveredPreviewVariant)
                }
            }
            .help(L("dictation.hudStyle.previewClickHint"))
        }
    }

    private func shortcutRow(
        icon: String,
        title: String,
        subtitle: String,
        shortcut: PointeShortcut,
        onChange: @escaping () -> Void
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
            HStack(spacing: 8) {
                PointeShortcutKeycapView(shortcut: shortcut)
                PointePillButton(title: L("dictation.action.change"), compact: true, action: onChange)
            }
        }
    }

    // MARK: - Models & Languages Card

    private var modelsAndLanguagesCard: some View {
        PointeGlassCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center) {
                    sectionTitle(L("dictation.section.models"))
                    Spacer()
                    PointePillButton(title: L("action.openFolder"), systemImage: "folder") {
                        modelManager.openModelsFolder()
                    }
                }

                if case .missingRuntime = activeAvailability {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "wrench.and.screwdriver.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(L("dictation.runtime.missingTitle"))
                                .font(.system(size: 12.5, weight: .semibold))
                            Text(L("dictation.runtime.missingBody"))
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.orange.opacity(scheme == .dark ? 0.14 : 0.10))
                    )
                }

                if let loadError = dictation.runtime.lastLoadError {
                    Text(loadError)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.red)
                }

                // Active model language filter (for multi-language packs like en-ru-uk, zh, ja, ar, etc.)
                activePackLanguageControls

                Divider().opacity(0.4)

                // Search & filter bar
                HStack(spacing: 10) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                        TextField(L("dictation.models.searchPlaceholder"), text: $searchQuery)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12.5))
                        if !searchQuery.isEmpty {
                            Button {
                                searchQuery = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(PointeTheme.subtleFill(scheme))
                    )

                    HStack(spacing: 3) {
                        ForEach(CatalogFilter.allCases) { item in
                            let selected = filter == item && searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            Button {
                                searchQuery = ""
                                withAnimation(PointeTheme.snappySpring) { filter = item }
                            } label: {
                                Text(filterTitle(item))
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(selected ? .primary : .secondary)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background {
                                        if selected {
                                            Capsule()
                                                .fill(PointeTheme.surfaceFill(scheme, elevated: true))
                                                .overlay(Capsule().strokeBorder(PointeTheme.hairline(scheme), lineWidth: 1))
                                                .matchedGeometryEffect(id: "asrFilter", in: filterNamespace)
                                        }
                                    }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(3)
                    .background(Capsule().fill(PointeTheme.subtleFill(scheme)))
                }

                // Pack catalog list
                if filteredPacks.isEmpty {
                    Text(L("dictation.models.empty"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 12)
                } else {
                    VStack(spacing: 8) {
                        ForEach(filteredPacks) { pack in
                            modelPackRow(pack)
                        }
                    }
                }
            }
        }
    }

    private var activePackLanguageControls: some View {
        let pack = activePack
        let state = modelManager.state(for: pack.id)
        let supported = dictation.runtime.supportedLanguageCodes(forPackID: pack.id)
        let selected = Set(preferences.dictationSelectedLanguages.map { $0.lowercased() })
        let isAuto = selected.isEmpty || selected.count >= supported.count

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                PointeRowIcon(systemName: "globe")
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("dictation.models.activePack", pack.displayName))
                        .font(.system(size: 13.5, weight: .medium))
                    Text(state.isInstalled ? L("dictation.models.activeReady", pack.formattedDownloadSize) : L("dictation.models.notDownloadedHint", pack.formattedDownloadSize))
                        .font(.system(size: 12))
                        .foregroundStyle(state.isInstalled ? AnyShapeStyle(.secondary) : AnyShapeStyle(PointeTheme.statusAmber(scheme)))
                }
                Spacer(minLength: 8)
                if !state.isInstalled && !state.isBusy {
                    PointePillButton(title: L("dictation.action.download"), systemImage: "arrow.down.circle.fill", prominent: true, compact: true) {
                        modelManager.downloadPack(pack, activateOnComplete: true)
                    }
                }
            }

            if supported.count > 1 {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L("dictation.models.recognitionLanguages"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)

                    PointeWrappingHStack(spacing: 6, lineSpacing: 6) {
                        languageChip(
                            title: L("dictation.models.langAuto"),
                            isSelected: isAuto
                        ) {
                            preferences.dictationSelectedLanguages = []
                        }

                        ForEach(supported, id: \.self) { code in
                            let on = !isAuto && selected.contains(code.lowercased())
                            languageChip(
                                title: TinyASRModelCatalog.languageDisplayName(for: code, locale: localization.locale),
                                isSelected: on
                            ) {
                                toggleRecognitionLanguage(code, supported: supported)
                            }
                        }
                    }
                }
                .padding(.leading, 34)
            }
        }
    }

    private func toggleRecognitionLanguage(_ code: String, supported: [String]) {
        var current = preferences.dictationSelectedLanguages
        if let idx = current.firstIndex(where: { $0.caseInsensitiveCompare(code) == .orderedSame }) {
            current.remove(at: idx)
        } else {
            current.append(code)
        }
        if current.count >= supported.count {
            current = []
        }
        preferences.dictationSelectedLanguages = current
    }

    private func languageChip(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? PointeTheme.primaryActionForeground(scheme) : Color.primary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    Capsule().fill(isSelected ? PointeTheme.primaryActionFill(scheme) : PointeTheme.subtleFill(scheme))
                )
                .overlay(
                    Capsule().strokeBorder(isSelected ? Color.clear : PointeTheme.hairline(scheme), lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }

    private func modelPackRow(_ pack: TinyASRModelPack) -> some View {
        let state = modelManager.state(for: pack.id)
        let isActive = pack.id == activePackID && state.isInstalled

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 7) {
                        Text(pack.displayName)
                            .font(.system(size: 13, weight: .medium))
                        if pack.id == TinyASRModelCatalog.recommendedPack(for: localization.resolvedLanguage).id {
                            Text(L("dictation.models.recommendedBadge"))
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(PointeTheme.subtleFill(scheme)))
                        }
                    }
                    HStack(spacing: 8) {
                        Text(pack.formattedDownloadSize)
                            .font(.system(size: 11, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Text("·")
                            .foregroundStyle(.secondary)
                        Text(pack.languages.prefix(6).joined(separator: ", ") + (pack.languages.count > 6 ? " +\(pack.languages.count - 6)" : ""))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                packActionControls(pack: pack, state: state, isActive: isActive)
            }

            if case .downloading(let progress, _, _) = state {
                HStack(spacing: 8) {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                    Text("\(Int((progress * 100).rounded()))%")
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 36, alignment: .trailing)
                }
            } else if case .verifying = state {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text(L("dictation.models.verifying"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            } else if case .failed(let message) = state {
                Text(message)
                    .font(.system(size: 11))
                    .foregroundStyle(PointeTheme.statusRed(scheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isActive ? PointeTheme.surfaceFill(scheme, elevated: true) : PointeTheme.subtleFill(scheme))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    isActive ? PointeTheme.selectedBorder(scheme) : PointeTheme.hairline(scheme),
                    lineWidth: isActive ? 1.25 : 1
                )
        )
    }

    @ViewBuilder
    private func packActionControls(
        pack: TinyASRModelPack,
        state: PointeTinyASRModelManager.PackInstallState,
        isActive: Bool
    ) -> some View {
        switch state {
        case .notInstalled:
            PointePillButton(title: L("dictation.action.download"), systemImage: "arrow.down.circle") {
                modelManager.downloadPack(pack, activateOnComplete: true)
            }

        case .downloading, .verifying:
            PointePillButton(title: L("action.cancel"), systemImage: "xmark") {
                modelManager.cancelDownload(packID: pack.id)
            }

        case .failed:
            PointePillButton(title: L("dictation.action.retry"), systemImage: "arrow.clockwise") {
                modelManager.downloadPack(pack, activateOnComplete: true)
            }

        case .installed(let bundled, _):
            HStack(spacing: 6) {
                if isActive {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 12, weight: .semibold))
                        Text(L("status.active"))
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .foregroundStyle(.green)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color.green.opacity(scheme == .dark ? 0.16 : 0.12)))
                } else {
                    PointePillButton(title: L("dictation.action.use"), systemImage: "checkmark", prominent: true) {
                        preferences.dictationModelPackID = pack.id
                        preferences.dictationSelectedLanguages = []
                        dictation.runtime.warmInBackgroundIfNeeded(packID: pack.id)
                    }
                }

                if !bundled && modelManager.canDeleteUserPack(packID: pack.id) {
                    Button {
                        modelManager.deleteUserPack(packID: pack.id)
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 28, height: 28)
                            .background(Circle().fill(PointeTheme.surfaceFill(scheme, elevated: true)))
                    }
                    .buttonStyle(PointePressButtonStyle())
                    .help(L("action.delete"))
                }
            }
        }
    }

    private func filterTitle(_ item: CatalogFilter) -> String {
        switch item {
        case .recommended: return L("dictation.models.filterRecommended")
        case .installed: return L("dictation.models.filterInstalled", modelManager.installedPackIDs.count)
        case .all: return L("dictation.models.filterAll", TinyASRModelCatalog.allPacks.count)
        }
    }

    private func hudStyleLabel(_ style: DictationHUDStyle) -> String {
        switch style {
        case .pocketRecorder: return L("dictation.hudStyle.pocketRecorder")
        case .inkAndSlip: return L("dictation.hudStyle.inkAndSlip")
        case .studioAperture: return L("dictation.hudStyle.studioAperture")
        }
    }

    private func hudStyleIcon(_ style: DictationHUDStyle) -> String {
        switch style {
        case .pocketRecorder: return "dial.medium"
        case .inkAndSlip: return "text.quote"
        case .studioAperture: return "camera.metering.center.weighted"
        }
    }

    // MARK: - Microphone & Permissions Card

    private var permissionsAndMicCard: some View {
        PointeGlassCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    sectionTitle(L("dictation.section.permissions"))
                    Spacer()
                    Button(L("dictation.action.recheck")) {
                        dictation.recheckPermissionsAndShortcuts()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                }

                HStack(spacing: 12) {
                    PointeRowIcon(systemName: "mic")
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("dictation.mic.title"))
                            .font(.system(size: 13.5, weight: .medium))
                        Text(L("dictation.mic.subtitle"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 10)
                    Picker("", selection: $preferences.dictationMicrophoneUID) {
                        Text(L("dictation.mic.systemDefault")).tag("")
                        if !dictation.inputDevices.isEmpty {
                            Divider()
                            ForEach(dictation.inputDevices) { device in
                                Text(device.name).tag(device.id)
                            }
                        }
                    }
                    .labelsHidden()
                    .frame(width: 210)
                }

                Divider().opacity(0.4)

                permissionRow(
                    icon: "waveform",
                    title: L("dictation.perm.mic.title"),
                    subtitle: L("dictation.perm.mic.subtitle"),
                    granted: access.isMicrophoneAuthorized,
                    buttonTitle: L("dictation.perm.grant")
                ) {
                    access.requestMicrophonePermission()
                }

                Divider().opacity(0.4)

                permissionRow(
                    icon: "accessibility",
                    title: L("dictation.perm.accessibility.title"),
                    subtitle: L("dictation.perm.accessibility.subtitle"),
                    granted: access.accessibilityTrusted,
                    buttonTitle: L("dictation.perm.openSettings")
                ) {
                    access.requestAccessibilityPermission()
                }

                if !access.accessibilityTrusted {
                    Divider().opacity(0.32)

                    DisclosureGroup(isExpanded: $showInputMonitoringFallback) {
                        permissionRow(
                            icon: "keyboard",
                            title: L("dictation.perm.inputMonitoring.title"),
                            subtitle: L("dictation.perm.inputMonitoring.subtitle"),
                            granted: access.canListenGlobalModifiers,
                            buttonTitle: L("dictation.perm.openSettings")
                        ) {
                            access.requestInputMonitoringPermission()
                        }
                        .padding(.top, 10)
                    } label: {
                        Text(L("dictation.perm.inputMonitoring.optionalHeader"))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func permissionRow(
        icon: String,
        title: String,
        subtitle: String,
        granted: Bool,
        buttonTitle: String,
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
                        .font(.system(size: 12, weight: .medium))
                    Text(L("dictation.perm.granted"))
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(PointeTheme.statusGreen(scheme))
                .padding(.horizontal, 9)
                .padding(.vertical, 4.5)
                .background(Capsule().fill(PointeTheme.statusGreen(scheme).opacity(scheme == .dark ? 0.14 : 0.10)))
            } else {
                PointePillButton(title: buttonTitle, systemImage: "arrow.up.forward.square", compact: true, action: action)
            }
        }
    }

    // MARK: - Credits & Upstream License Card

    private var creditsCard: some View {
        PointeGlassCard {
            VStack(alignment: .leading, spacing: 10) {
                sectionTitle(L("dictation.section.credits"))

                Text(L("dictation.credits.body", TinyASRUpstream.shortCommit))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                PointeWrappingHStack(spacing: 8, lineSpacing: 8) {
                    PointePillButton(title: "dkaraush/tinyasr (GPLv3+)", systemImage: "arrow.up.right") {
                        NSWorkspace.shared.open(TinyASRUpstream.repositoryURL)
                    }
                    PointePillButton(title: "YODAS v3 (CC BY 3.0)", systemImage: "arrow.up.right") {
                        NSWorkspace.shared.open(TinyASRUpstream.yodasDatasetURL)
                    }
                    PointePillButton(title: "Silero VAD (MIT)", systemImage: "arrow.up.right") {
                        NSWorkspace.shared.open(TinyASRUpstream.sileroVADURL)
                    }
                    PointePillButton(title: "kotib.ai", systemImage: "arrow.up.right") {
                        NSWorkspace.shared.open(TinyASRUpstream.kotibURL)
                    }
                }
            }
        }
    }

    private func sectionTitle(_ text: String) -> some View {
        PointeSectionTitle(text: text)
    }
}

/// Simple pure-SwiftUI flow layout for wrapping language chips and credit links cleanly in macOS 14+.
private struct PointeWrappingHStack: Layout {
    let spacing: CGFloat
    let lineSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? 600
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0

        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += rowHeight + lineSpacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: maxWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + lineSpacing
                rowHeight = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

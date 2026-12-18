import AppKit
import PointeCore
import SwiftUI

enum GalleryFilter: String, CaseIterable, Identifiable {
    case all
    case winterDrop
    case animated
    case minimal
    case favorites
    case myPacks

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return L("filter.all")
        case .winterDrop: return L("filter.winterDrop")
        case .animated: return L("filter.animated")
        case .minimal: return L("filter.minimal")
        case .favorites: return L("filter.favorites")
        case .myPacks: return L("filter.myPacks")
        }
    }

    var systemImage: String? {
        switch self {
        case .winterDrop: return "snowflake"
        case .favorites: return "heart.fill"
        default: return nil
        }
    }
}

/// Holds transient hover preview state outside `GalleryView` so moving the pointer across cards
/// only invalidates `GalleryHeroStageView` (never the surrounding filter bar or sibling cards).
/// Coalesces rapid pointer sweeps (`40 ms`) and defers 24 fps hover animation until settled (`160 ms`)
/// so dragging quickly across all 14 cards stays instant with zero background task churn.
@MainActor
final class GalleryPreviewState: ObservableObject {
    static let systemPackID = "__system__"

    @Published private(set) var hoveredPackID: String?
    @Published private(set) var isHoverSettled: Bool = true
    private var rawHoveredID: String?
    private var isHeroHovered = false
    private var pendingEnterTask: Task<Void, Never>?
    private var pendingSettleTask: Task<Void, Never>?
    private var pendingClearTask: Task<Void, Never>?

    func setCardHovered(_ id: String, isHovered: Bool) {
        if isHovered {
            rawHoveredID = id
            pendingClearTask?.cancel()
            pendingClearTask = nil
            if hoveredPackID == id {
                pendingEnterTask?.cancel()
                pendingEnterTask = nil
                return
            }
            pendingEnterTask?.cancel()
            pendingSettleTask?.cancel()
            if isHoverSettled {
                isHoverSettled = false
            }
            pendingEnterTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 40_000_000)
                guard !Task.isCancelled, let self, self.rawHoveredID == id else { return }
                self.hoveredPackID = id
                self.scheduleSettle(for: id)
            }
        } else {
            if rawHoveredID == id {
                rawHoveredID = nil
                pendingEnterTask?.cancel()
                pendingEnterTask = nil
                pendingSettleTask?.cancel()
                pendingSettleTask = nil
            }
            if hoveredPackID == id {
                scheduleClear()
            }
        }
    }

    func setHeroHovered(_ isHovered: Bool) {
        isHeroHovered = isHovered
        if isHovered {
            pendingClearTask?.cancel()
            pendingClearTask = nil
            if let hoveredPackID, !isHoverSettled {
                scheduleSettle(for: hoveredPackID)
            }
        } else if hoveredPackID != nil && rawHoveredID == nil {
            scheduleClear()
        }
    }

    func clearImmediately() {
        pendingEnterTask?.cancel()
        pendingEnterTask = nil
        pendingSettleTask?.cancel()
        pendingSettleTask = nil
        pendingClearTask?.cancel()
        pendingClearTask = nil
        rawHoveredID = nil
        isHeroHovered = false
        CursorPreviewFrameCache.shared.cancelHoverPrewarm()
        if hoveredPackID != nil {
            hoveredPackID = nil
        }
        if !isHoverSettled {
            isHoverSettled = true
        }
    }

    private func scheduleSettle(for id: String) {
        pendingSettleTask?.cancel()
        pendingSettleTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 140_000_000)
            guard !Task.isCancelled, let self, self.hoveredPackID == id else { return }
            self.isHoverSettled = true
        }
    }

    private func scheduleClear() {
        pendingClearTask?.cancel()
        pendingClearTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 140_000_000)
            guard !Task.isCancelled, let self, !self.isHeroHovered, self.rawHoveredID == nil else { return }
            self.pendingSettleTask?.cancel()
            self.pendingSettleTask = nil
            CursorPreviewFrameCache.shared.cancelHoverPrewarm()
            if self.hoveredPackID != nil {
                self.hoveredPackID = nil
            }
            if !self.isHoverSettled {
                self.isHoverSettled = true
            }
        }
    }
}

/// Non-publishing `@StateObject` box so `GalleryView` keeps `GalleryPreviewState` alive across
/// re-renders without subscribing its own `body` to `hoveredPackID` changes.
@MainActor
private final class GalleryPreviewStateHolder: ObservableObject {
    let state = GalleryPreviewState()
}

/// Main cursor showcase with a pinned compact live preview header and a scrollable pack gallery below.
struct GalleryView: View {
    @ObservedObject var controller: MBOsCursorPackController
    @ObservedObject var preferences: PointePreferences
    @ObservedObject private var localization = AppLocalization.shared
    let isWindowVisible: Bool
    let onNavigateToCreate: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var selectedFilter: GalleryFilter = .all
    @State private var deletingPack: CursorPack?
    @StateObject private var previewHolder = GalleryPreviewStateHolder()
    @Namespace private var filterNamespace

    private let columns = [GridItem(.adaptive(minimum: 186, maximum: 240), spacing: 14)]

    var body: some View {
        VStack(spacing: 0) {
            pinnedHeader

            Divider()
                .opacity(scheme == .dark ? 0.55 : 0.35)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    banners
                    gridContent
                    safetyFooter
                }
                .padding(.horizontal, 22)
                .padding(.top, 14)
                .padding(.bottom, 26)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .scrollIndicators(.automatic)
            .overlay(alignment: .top) {
                LinearGradient(
                    colors: [
                        Color.black.opacity(scheme == .dark ? 0.22 : 0.06),
                        .clear,
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 8)
                .allowsHitTesting(false)
            }
        }
        .onAppear {
            if isWindowVisible && !PointeEnvironment.isIsolatedRun {
                CursorPreviewFrameCache.shared.prewarmCatalog(
                    packs: controller.allPacks,
                    activePack: controller.selectedPack,
                    sizeTier: preferences.cursorSize
                )
            }
        }
        .onChange(of: isWindowVisible) { _, visible in
            if visible && !PointeEnvironment.isIsolatedRun {
                CursorPreviewFrameCache.shared.prewarmCatalog(
                    packs: controller.allPacks,
                    activePack: controller.selectedPack,
                    sizeTier: preferences.cursorSize
                )
            } else {
                previewHolder.state.clearImmediately()
            }
        }
        .onChange(of: preferences.cursorSize) { _, newTier in
            guard isWindowVisible && !PointeEnvironment.isIsolatedRun else { return }
            CursorPreviewFrameCache.shared.prewarmCatalog(
                packs: controller.allPacks,
                activePack: controller.selectedPack,
                sizeTier: newTier
            )
        }
        .onChange(of: controller.customPacks.count) { _, _ in
            guard isWindowVisible && !PointeEnvironment.isIsolatedRun else { return }
            CursorPreviewFrameCache.shared.prewarmCatalog(
                packs: controller.allPacks,
                activePack: controller.selectedPack,
                sizeTier: preferences.cursorSize
            )
        }
        .onChange(of: selectedFilter) { _, _ in
            previewHolder.state.clearImmediately()
        }
        .alert(
            L("gallery.delete.title"),
            isPresented: Binding(
                get: { deletingPack != nil },
                set: { if !$0 { deletingPack = nil } }
            )
        ) {
            Button(L("action.cancel"), role: .cancel) { deletingPack = nil }
            Button(L("action.delete"), role: .destructive) {
                if let pack = deletingPack {
                    previewHolder.state.clearImmediately()
                    withAnimation(PointeTheme.smoothSpring) {
                        controller.deleteCustomPack(id: pack.id)
                    }
                }
                deletingPack = nil
            }
        } message: {
            Text(L("gallery.delete.message", deletingPack?.name ?? ""))
        }
    }

    // MARK: - Pinned Header & Banners

    private var pinnedHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            headerRow
            GalleryHeroStageView(
                selectedPack: controller.selectedPack,
                packLookup: { controller.pack(id: $0) },
                previewState: previewHolder.state,
                cursorSize: $preferences.cursorSize,
                isFavorite: { preferences.isFavorite(packID: $0) },
                onToggleFavorite: { id in
                    withAnimation(PointeTheme.snappySpring) {
                        preferences.toggleFavorite(packID: id)
                    }
                },
                winterSnowEnabled: preferences.winterSnowEnabled,
                isWindowVisible: isWindowVisible,
                forceWinterSnow: selectedFilter == .winterDrop
            )
            filterBar
        }
        .padding(.horizontal, 22)
        .padding(.top, 4)
        .padding(.bottom, 9)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var headerRow: some View {
        HStack(alignment: .center, spacing: 10) {
            Text(L("gallery.title"))
                .font(.system(size: 20, weight: .bold, design: .rounded))
                .tracking(-0.3)
                .lineLimit(1)
                .help(L("gallery.subtitle"))
            Spacer(minLength: 8)
            if controller.selectedPack != nil {
                PointePillButton(
                    title: L("action.resetToMacOS"),
                    systemImage: "arrow.counterclockwise",
                    compact: true
                ) {
                    previewHolder.state.clearImmediately()
                    withAnimation(PointeTheme.snappySpring) {
                        controller.resetToSystem()
                    }
                }
            }
        }
        .frame(minHeight: 26)
    }

    @ViewBuilder
    private var banners: some View {
        if !preferences.showInScreenRecordings {
            inlineBanner(
                icon: "eye.slash.fill",
                tint: .orange,
                message: L("gallery.banner.recordingPrivacy"),
                buttonTitle: L("action.enable")
            ) {
                preferences.showInScreenRecordings = true
            }
        }
        if controller.hasAccessibilityCursorColorConflict {
            inlineBanner(
                icon: "exclamationmark.triangle.fill",
                tint: .orange,
                message: L("gallery.banner.accessibilityConflict"),
                buttonTitle: L("action.openSettings")
            ) {
                if let url = URL(string: "x-apple.systempreferences:com.apple.Accessibility-Settings.extension?Seeing_Display") {
                    NSWorkspace.shared.open(url)
                }
            }
        }
        if let status = controller.statusMessage, !status.isEmpty {
            inlineBanner(
                icon: "exclamationmark.circle.fill",
                tint: .red,
                message: status,
                buttonTitle: nil,
                action: nil
            )
        }
    }

    private func inlineBanner(
        icon: String,
        tint: Color,
        message: String,
        buttonTitle: String?,
        action: (() -> Void)?
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(tint)
            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if let buttonTitle, let action {
                PointePillButton(title: buttonTitle, prominent: true, accent: tint, compact: true, action: action)
                    .fixedSize()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(tint.opacity(scheme == .dark ? 0.16 : 0.10))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(tint.opacity(0.36), lineWidth: 1)
        )
    }

    // MARK: - Filter Bar

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                ForEach(GalleryFilter.allCases) { filter in
                    let isSelected = selectedFilter == filter
                    let count = countForFilter(filter)
                    Button {
                        withAnimation(PointeTheme.snappySpring) {
                            selectedFilter = filter
                        }
                    } label: {
                        HStack(spacing: 5) {
                            if let icon = filter.systemImage {
                                Image(systemName: icon)
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(
                                        isSelected
                                            ? .white
                                            : (filter == .winterDrop ? PointeTheme.accentCyan : Color.pink)
                                    )
                            }
                            Text(filter.title)
                                .font(.system(size: 11.5, weight: .semibold))
                                .lineLimit(1)
                            if count > 0 && filter != .all {
                                Text("\(count)")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .monospacedDigit()
                                    .padding(.horizontal, 4.5)
                                    .padding(.vertical, 1)
                                    .background(
                                        Capsule().fill(isSelected ? Color.white.opacity(0.24) : PointeTheme.subtleFill(scheme))
                                    )
                            }
                        }
                        .foregroundStyle(isSelected ? .white : .primary.opacity(0.84))
                        .padding(.horizontal, 9.5)
                        .padding(.vertical, 5)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(filter == .winterDrop ? PointeTheme.winterGradient : PointeTheme.studioGradient)
                                    .matchedGeometryEffect(id: "activeGalleryFilter", in: filterNamespace)
                            } else {
                                Capsule()
                                    .fill(PointeTheme.surfaceFill(scheme))
                                    .overlay(Capsule().strokeBorder(PointeTheme.hairline(scheme), lineWidth: 1))
                            }
                        }
                    }
                    .buttonStyle(PointePressButtonStyle())
                }
            }
            .padding(.vertical, 1)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func countForFilter(_ filter: GalleryFilter) -> Int {
        switch filter {
        case .all: return controller.allPacks.count
        case .winterDrop: return BuiltinCursorPacks.winterDrop.count
        case .animated: return controller.allPacks.filter(\.animated).count
        case .minimal: return BuiltinCursorPacks.all.filter { BuiltinCursorPacks.collection(for: $0.id) == .minimal }.count
        case .favorites: return controller.allPacks.filter { preferences.isFavorite(packID: $0.id) }.count
        case .myPacks: return controller.customPacks.count
        }
    }

    // MARK: - Pack Grids

    @ViewBuilder
    private var gridContent: some View {
        switch selectedFilter {
        case .all:
            VStack(alignment: .leading, spacing: 18) {
                sectionHeader(
                    title: L("gallery.section.winterDrop"),
                    subtitle: L("gallery.section.winterDropHint"),
                    icon: "snowflake",
                    iconColor: PointeTheme.accentCyan
                )
                LazyVGrid(columns: columns, spacing: 14) {
                    ForEach(BuiltinCursorPacks.winterDrop) { pack in
                        makePackCard(pack, isCustom: false)
                    }
                }

                sectionHeader(
                    title: L("gallery.section.collection"),
                    subtitle: nil,
                    icon: "sparkles",
                    iconColor: PointeTheme.accentViolet
                )
                LazyVGrid(columns: columns, spacing: 14) {
                    GallerySystemPackCardView(
                        isSelected: controller.selectedPack == nil,
                        onSelect: {
                            previewHolder.state.clearImmediately()
                            withAnimation(PointeTheme.snappySpring) {
                                controller.resetToSystem()
                            }
                        },
                        onHoverChanged: { hovering in
                            previewHolder.state.setCardHovered(GalleryPreviewState.systemPackID, isHovered: hovering)
                        }
                    )
                    ForEach(BuiltinCursorPacks.all.filter { !BuiltinCursorPacks.isWinterDrop(id: $0.id) }) { pack in
                        makePackCard(pack, isCustom: false)
                    }
                }

                if !controller.customPacks.isEmpty {
                    sectionHeader(
                        title: L("gallery.section.myPacks"),
                        subtitle: nil,
                        icon: "folder.fill",
                        iconColor: PointeTheme.accentGold
                    )
                    LazyVGrid(columns: columns, spacing: 14) {
                        ForEach(controller.customPacks) { pack in
                            makePackCard(pack, isCustom: true)
                        }
                    }
                }
            }

        case .winterDrop:
            LazyVGrid(columns: columns, spacing: 14) {
                ForEach(BuiltinCursorPacks.winterDrop) { pack in
                    makePackCard(pack, isCustom: false)
                }
            }

        case .animated:
            LazyVGrid(columns: columns, spacing: 14) {
                ForEach(controller.allPacks.filter(\.animated)) { pack in
                    makePackCard(pack, isCustom: pack.source != .builtin)
                }
            }

        case .minimal:
            LazyVGrid(columns: columns, spacing: 14) {
                GallerySystemPackCardView(
                    isSelected: controller.selectedPack == nil,
                    onSelect: {
                        previewHolder.state.clearImmediately()
                        withAnimation(PointeTheme.snappySpring) {
                            controller.resetToSystem()
                        }
                    },
                    onHoverChanged: { hovering in
                        previewHolder.state.setCardHovered(GalleryPreviewState.systemPackID, isHovered: hovering)
                    }
                )
                ForEach(BuiltinCursorPacks.all.filter { BuiltinCursorPacks.collection(for: $0.id) == .minimal }) { pack in
                    makePackCard(pack, isCustom: false)
                }
            }

        case .favorites:
            let favs = controller.allPacks.filter { preferences.isFavorite(packID: $0.id) }
            if favs.isEmpty {
                emptyState(
                    icon: "heart",
                    title: L("gallery.empty.favorites"),
                    subtitle: L("gallery.empty.favoritesHint"),
                    actionTitle: nil,
                    action: nil
                )
            } else {
                LazyVGrid(columns: columns, spacing: 14) {
                    ForEach(favs) { pack in
                        makePackCard(pack, isCustom: pack.source != .builtin)
                    }
                }
            }

        case .myPacks:
            if controller.customPacks.isEmpty {
                emptyState(
                    icon: "wand.and.stars",
                    title: L("gallery.empty.myPacks"),
                    subtitle: L("gallery.empty.myPacksHint"),
                    actionTitle: L("gallery.empty.goToCreate"),
                    action: onNavigateToCreate
                )
            } else {
                LazyVGrid(columns: columns, spacing: 14) {
                    ForEach(controller.customPacks) { pack in
                        makePackCard(pack, isCustom: true)
                    }
                }
            }
        }
    }

    private func makePackCard(_ pack: CursorPack, isCustom: Bool) -> some View {
        let sizeTier = preferences.cursorSize
        return GalleryPackCardView(
            pack: pack,
            isCustom: isCustom,
            isSelected: controller.selectedPackID == pack.id && !controller.isPaused,
            isFavorite: preferences.isFavorite(packID: pack.id),
            sizeTier: sizeTier,
            isWindowVisible: isWindowVisible,
            reduceMotion: reduceMotion,
            onSelect: {
                previewHolder.state.clearImmediately()
                withAnimation(PointeTheme.snappySpring) {
                    controller.selectPack(id: pack.id)
                }
            },
            onToggleFavorite: {
                withAnimation(PointeTheme.snappySpring) {
                    preferences.toggleFavorite(packID: pack.id)
                }
            },
            onRequestDelete: { deletingPack = pack },
            onHoverChanged: { hovering in
                previewHolder.state.setCardHovered(pack.id, isHovered: hovering)
            }
        )
    }

    private func sectionHeader(title: String, subtitle: String?, icon: String, iconColor: Color) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(iconColor)
            Text(title)
                .font(.system(size: 14.5, weight: .bold, design: .rounded))
            if let subtitle {
                Text("·  \(subtitle)")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
        }
    }

    private func emptyState(
        icon: String,
        title: String,
        subtitle: String,
        actionTitle: String?,
        action: (() -> Void)?
    ) -> some View {
        PointeGlassCard {
            VStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 28, weight: .light))
                    .foregroundStyle(.secondary)
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                Text(subtitle)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 340)
                if let actionTitle, let action {
                    PointePillButton(title: actionTitle, systemImage: "plus", prominent: true, action: action)
                        .padding(.top, 4)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 28)
        }
    }

    private var safetyFooter: some View {
        HStack(spacing: 8) {
            Image(systemName: "shield.checkered")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            Text(L("gallery.footer.safety"))
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 2)
    }
}

// MARK: - Compact Pinned Hero Stage

@MainActor
private struct GalleryHeroStageView: View {
    private static let previewRoles: [(role: CursorPackRole, labelKey: String)] = [
        (.arrow, "role.arrow"),
        (.pointingHand, "role.pointingHand"),
        (.iBeam, "role.iBeam"),
        (.openHand, "role.openHand"),
        (.wait, "role.wait"),
    ]

    private static let outerRadius: CGFloat = 18
    private static let stagePadding: CGFloat = 10
    private static let innerRadius: CGFloat = 8

    let selectedPack: CursorPack?
    let packLookup: (String) -> CursorPack?
    @ObservedObject var previewState: GalleryPreviewState
    @Binding var cursorSize: CursorSizeTier
    let isFavorite: (String) -> Bool
    let onToggleFavorite: (String) -> Void
    let winterSnowEnabled: Bool
    let isWindowVisible: Bool
    let forceWinterSnow: Bool

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var heroPack: CursorPack? {
        if let hoveredID = previewState.hoveredPackID {
            if hoveredID == GalleryPreviewState.systemPackID { return nil }
            if let hovered = packLookup(hoveredID) { return hovered }
        }
        return selectedPack
    }

    private var heroAccent: Color {
        if let pack = heroPack, let c = Color(hex: pack.palette.primary) {
            return c
        }
        return PointeTheme.accentCyan
    }

    private var heroSecondary: Color {
        if let pack = heroPack, let c = Color(hex: pack.palette.secondary) {
            return c
        }
        return PointeTheme.accentViolet
    }

    var body: some View {
        let pack = heroPack
        let isWinter = pack.map { BuiltinCursorPacks.isWinterDrop(id: $0.id) } ?? false
        let outerShape = RoundedRectangle(cornerRadius: Self.outerRadius, style: .continuous)
        let innerShape = RoundedRectangle(cornerRadius: Self.innerRadius, style: .continuous)

        VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    // Row 1: pack title + winter badge + size switcher + favorite (fixed height so hover never jumps)
                    HStack(alignment: .center, spacing: 8) {
                        Text(pack.map(BuiltinCursorPacks.localizedName(for:)) ?? L("gallery.system.title"))
                            .font(.system(size: 16.5, weight: .bold, design: .rounded))
                            .tracking(-0.2)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        if isWinter {
                            Label(L("badge.winterDrop"), systemImage: "snowflake")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 7.5)
                                .padding(.vertical, 2.5)
                                .background(Capsule().fill(PointeTheme.winterGradient))
                                .fixedSize(horizontal: true, vertical: false)
                        }

                        Spacer(minLength: 8)

                        HStack(spacing: 6) {
                            PointeSizeTierPicker(selection: $cursorSize, compact: true)
                                .frame(width: 118)

                            if let pack {
                                let fav = isFavorite(pack.id)
                                Button {
                                    onToggleFavorite(pack.id)
                                } label: {
                                    Image(systemName: fav ? "heart.fill" : "heart")
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundStyle(fav ? Color.pink : Color.secondary)
                                        .frame(width: 28, height: 28)
                                        .background(Circle().fill(PointeTheme.surfaceFill(scheme, elevated: true)))
                                        .overlay(Circle().strokeBorder(PointeTheme.hairline(scheme), lineWidth: 1))
                                }
                                .buttonStyle(PointePressButtonStyle())
                                .help(fav ? L("action.unfavorite") : L("action.favorite"))
                            }
                        }
                    }
                    .frame(height: 28)

                    // Row 2: single-line summary + compact metadata pills
                    HStack(alignment: .center, spacing: 8) {
                        Text(pack.map(BuiltinCursorPacks.localizedSummary(for:)) ?? L("gallery.system.subtitle"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        Spacer(minLength: 6)

                        if let pack {
                            HStack(spacing: 5) {
                                if pack.animated {
                                    Text(L("badge.animated"))
                                        .font(.system(size: 10, weight: .semibold))
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 6.5)
                                        .padding(.vertical, 2)
                                        .background(Capsule().fill(PointeTheme.subtleFill(scheme)))
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                                Text(L("badge.rolesCount", pack.glyphs.count))
                                    .font(.system(size: 10, weight: .medium))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6.5)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(PointeTheme.subtleFill(scheme)))
                                    .fixedSize(horizontal: true, vertical: false)
                                if pack.glyph(for: .arrow)?.raster?.hasOpticalVariants == true {
                                    Text(L("size.opticalBadge"))
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(PointeTheme.accentCyan)
                                        .padding(.horizontal, 6.5)
                                        .padding(.vertical, 2)
                                        .background(Capsule().fill(PointeTheme.accentCyan.opacity(scheme == .dark ? 0.16 : 0.12)))
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                            }
                        }
                    }
                    .frame(height: 18)
                }

                // Concentric split dark/light 5-role live stage (isolated so 24 fps ticks never rebuild hero header)
                ZStack {
                    PointeSplitSwatchBackground(tint: heroAccent)
                    if let pack {
                        let allowAnimation = previewState.hoveredPackID == nil || previewState.isHoverSettled
                        GalleryHeroRolesView(
                            pack: pack,
                            roles: Self.previewRoles,
                            cursorSize: cursorSize,
                            shouldAnimate: pack.animated && allowAnimation && isWindowVisible && !reduceMotion && !PointeEnvironment.isIsolatedRun,
                            reduceMotion: reduceMotion
                        )
                    } else {
                        HStack(spacing: 48) {
                            ClassicMacArrowGlyph().frame(width: 26, height: 30)
                            ClassicMacArrowGlyph().frame(width: 26, height: 30)
                        }
                    }
                }
                .frame(height: 68)
                .clipShape(innerShape)
                .overlay(innerShape.strokeBorder(PointeTheme.hairline(scheme, strong: true), lineWidth: 1))
        }
        .padding(Self.stagePadding)
        .background {
            ZStack {
                outerShape
                    .fill(scheme == .dark ? Color(sRGB: 0x10, 0x14, 0x20) : Color(sRGB: 0xF7, 0xF9, 0xFD))
                    .shadow(color: PointeTheme.shadowColor(scheme, strong: false), radius: 8, y: 3)
                ZStack {
                    RadialGradient(
                        colors: [heroAccent.opacity(scheme == .dark ? 0.28 : 0.18), .clear],
                        center: .topLeading,
                        startRadius: 10,
                        endRadius: 360
                    )
                    RadialGradient(
                        colors: [heroSecondary.opacity(scheme == .dark ? 0.22 : 0.13), .clear],
                        center: .bottomTrailing,
                        startRadius: 10,
                        endRadius: 320
                    )
                    SnowfallCanvas(
                        enabled: isWindowVisible && winterSnowEnabled && (isWinter || forceWinterSnow),
                        flakeCount: 18,
                        tint: scheme == .dark ? .white : PointeTheme.accentCyan.opacity(0.85)
                    )
                }
                .allowsHitTesting(false)
                .clipShape(outerShape)
            }
        }
        .overlay(
            outerShape
                .strokeBorder(heroAccent.opacity(scheme == .dark ? 0.34 : 0.26), lineWidth: 1)
                .allowsHitTesting(false)
        )
        .fixedSize(horizontal: false, vertical: true)
        .onHover { previewState.setHeroHovered($0) }
        .onChange(of: previewState.isHoverSettled) { _, settled in
            guard settled, !PointeEnvironment.isIsolatedRun,
                  let hoveredID = previewState.hoveredPackID,
                  hoveredID != GalleryPreviewState.systemPackID,
                  let hovered = packLookup(hoveredID),
                  hovered.animated else { return }
            CursorPreviewFrameCache.shared.prewarmPack(hovered, sizeTier: cursorSize, forHover: true)
        }
    }
}

@MainActor
private struct GalleryHeroRolesView: View {
    let pack: CursorPack
    let roles: [(role: CursorPackRole, labelKey: String)]
    let cursorSize: CursorSizeTier
    let shouldAnimate: Bool
    let reduceMotion: Bool

    @State private var hoveredRole: CursorPackRole?

    var body: some View {
        if shouldAnimate {
            let fps = min(24.0, max(12.0, pack.fps))
            let frameCount = max(2, pack.frameCount)
            TimelineView(.periodic(from: .now, by: 1.0 / fps)) { context in
                let phase = CursorPreviewClock.phase(at: context.date, frameCount: frameCount, fps: fps)
                rolesRow(phase: phase)
            }
        } else {
            rolesRow(phase: CursorPreviewFrameCache.idlePhase(for: pack))
        }
    }

    private func rolesRow(phase: CGFloat) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(roles.enumerated()), id: \.element.role) { index, entry in
                let isDarkHalf = index < 2
                let isHovered = hoveredRole == entry.role
                VStack(spacing: 3) {
                    RenderedCursorGlyphImage(
                        pack: pack,
                        role: entry.role,
                        phase: phase,
                        pointSize: 36,
                        sizeTier: cursorSize
                    )
                    .scaleEffect(isHovered ? 1.15 : 1.0)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isHovered)

                    Text(L(entry.labelKey))
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(
                            index == 2
                                ? Color.white
                                : (isDarkHalf ? Color.white.opacity(0.74) : Color.black.opacity(0.64))
                        )
                        .padding(.horizontal, index == 2 ? 6.5 : 0)
                        .padding(.vertical, index == 2 ? 1 : 0)
                        .background {
                            if index == 2 {
                                Capsule().fill(Color.black.opacity(0.55))
                            }
                        }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onHover { hoveredRole = $0 ? entry.role : (hoveredRole == entry.role ? nil : hoveredRole) }
            }
        }
        .flipsForRightToLeftLayoutDirection(false)
    }
}

// MARK: - Isolated Pack Cards

@MainActor
private struct GallerySystemPackCardView: View {
    let isSelected: Bool
    let onSelect: () -> Void
    let onHoverChanged: (Bool) -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var isHovered = false

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 9) {
                ZStack(alignment: .topTrailing) {
                    PointeSplitSwatchBackground()
                    HStack(spacing: 0) {
                        ClassicMacArrowGlyph()
                            .frame(width: 24, height: 28)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        ClassicMacArrowGlyph()
                            .frame(width: 24, height: 28)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    if isSelected {
                        GallerySelectedBadge(color: PointeTheme.accentCyan)
                            .padding(6)
                    }
                }
                .frame(height: 68)
                .clipShape(RoundedRectangle(cornerRadius: PointeTheme.cardInnerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: PointeTheme.cardInnerRadius, style: .continuous)
                        .strokeBorder(PointeTheme.hairline(scheme), lineWidth: 1)
                )

                VStack(alignment: .leading, spacing: 2) {
                    Text(L("gallery.system.title"))
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(L("gallery.system.subtitle"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 4)
                .padding(.bottom, 2)
                Spacer(minLength: 0)
            }
            .padding(PointeTheme.cardPadding)
            .frame(maxWidth: .infinity, minHeight: 134, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: PointeTheme.cardOuterRadius, style: .continuous)
                    .fill(PointeTheme.surfaceFill(scheme, elevated: isSelected || isHovered))
                    .shadow(
                        color: isSelected ? PointeTheme.accentCyan.opacity(0.20) : PointeTheme.shadowColor(scheme),
                        radius: isSelected ? 10 : 5,
                        y: isSelected ? 4 : 2
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: PointeTheme.cardOuterRadius, style: .continuous)
                    .strokeBorder(
                        isSelected ? PointeTheme.accentCyan.opacity(0.85) : PointeTheme.hairline(scheme, strong: isHovered),
                        lineWidth: isSelected ? 1.8 : 1
                    )
            )
            .offset(y: isHovered ? -1.5 : 0)
        }
        .buttonStyle(PointePressButtonStyle())
        .onHover { hovering in
            if isHovered != hovering { isHovered = hovering }
            onHoverChanged(hovering)
        }
        .animation(.easeOut(duration: 0.12), value: isHovered)
    }
}

@MainActor
private struct GalleryPackCardView: View {
    let pack: CursorPack
    let isCustom: Bool
    let isSelected: Bool
    let isFavorite: Bool
    let sizeTier: CursorSizeTier
    let isWindowVisible: Bool
    let reduceMotion: Bool
    let onSelect: () -> Void
    let onToggleFavorite: () -> Void
    let onRequestDelete: () -> Void
    let onHoverChanged: (Bool) -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var isHovered = false

    var body: some View {
        let isWinter = BuiltinCursorPacks.isWinterDrop(id: pack.id)
        let accent = Color(hex: pack.palette.primary) ?? PointeTheme.accentCyan
        // Keep grid cards static (zero TimelineViews inside the ScrollView);
        // the pinned hero stage above animates the active/hovered pack across all 5 roles.
        let actionBadgeFill = scheme == .dark
            ? Color(sRGB: 0x16, 0x1A, 0x24, opacity: 0.78)
            : Color.white.opacity(0.92)
        let actionBadgeStroke = scheme == .dark
            ? Color.white.opacity(0.18)
            : Color.black.opacity(0.10)

        ZStack(alignment: .topTrailing) {
            Button(action: onSelect) {
                VStack(alignment: .leading, spacing: 9) {
                    ZStack {
                        PointeSplitSwatchBackground(tint: isSelected ? accent : nil)
                        cardSpritesRow(phase: CursorPreviewFrameCache.idlePhase(for: pack))
                    }
                    .frame(height: 68)
                    .clipShape(RoundedRectangle(cornerRadius: PointeTheme.cardInnerRadius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: PointeTheme.cardInnerRadius, style: .continuous)
                            .strokeBorder(PointeTheme.hairline(scheme), lineWidth: 1)
                    )

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 5) {
                            Text(BuiltinCursorPacks.localizedName(for: pack))
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            if isWinter {
                                Image(systemName: "snowflake")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(PointeTheme.accentCyan)
                            }
                            Spacer(minLength: 2)
                            if isSelected {
                                GallerySelectedBadge(color: accent)
                            }
                        }
                        Text(BuiltinCursorPacks.localizedSummary(for: pack))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 4)
                    .padding(.bottom, 2)
                    Spacer(minLength: 0)
                }
                .padding(PointeTheme.cardPadding)
                .frame(maxWidth: .infinity, minHeight: 134, alignment: .topLeading)
                .background(
                    RoundedRectangle(cornerRadius: PointeTheme.cardOuterRadius, style: .continuous)
                        .fill(PointeTheme.surfaceFill(scheme, elevated: isSelected || isHovered))
                        .shadow(
                            color: isSelected ? accent.opacity(0.22) : PointeTheme.shadowColor(scheme),
                            radius: isSelected ? 10 : 5,
                            y: isSelected ? 4 : 2
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: PointeTheme.cardOuterRadius, style: .continuous)
                        .strokeBorder(
                            isSelected ? accent.opacity(0.88) : PointeTheme.hairline(scheme, strong: isHovered),
                            lineWidth: isSelected ? 1.8 : 1
                        )
                )
                .offset(y: isHovered ? -1.5 : 0)
            }
            .buttonStyle(PointePressButtonStyle())

            // Floating favorite & delete controls (kept mounted without `.ultraThinMaterial` or `.blur`
            // so hovering across cards never spawns CABackdropLayer or CAGaussianBlur passes).
            HStack(spacing: 4) {
                if isCustom {
                    Button(action: onRequestDelete) {
                        Image(systemName: "trash")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.red)
                            .frame(width: 24, height: 24)
                            .background(Circle().fill(actionBadgeFill))
                            .overlay(Circle().strokeBorder(actionBadgeStroke, lineWidth: 0.75))
                    }
                    .buttonStyle(PointePressButtonStyle())
                    .opacity(isHovered ? 1 : 0)
                    .allowsHitTesting(isHovered)
                    .help(L("action.delete"))
                }
                Button(action: onToggleFavorite) {
                    Image(systemName: isFavorite ? "heart.fill" : "heart")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(isFavorite ? Color.pink : (scheme == .dark ? Color.white.opacity(0.88) : Color.black.opacity(0.68)))
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(actionBadgeFill))
                        .overlay(Circle().strokeBorder(actionBadgeStroke, lineWidth: 0.75))
                }
                .buttonStyle(PointePressButtonStyle())
                .opacity(isHovered || isFavorite ? 1 : 0)
                .allowsHitTesting(isHovered || isFavorite)
                .help(isFavorite ? L("action.unfavorite") : L("action.favorite"))
            }
            .padding(14)
            .offset(y: isHovered ? -1.5 : 0)
        }
        .onHover { hovering in
            if isHovered != hovering { isHovered = hovering }
            onHoverChanged(hovering)
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
    }

    private func cardSpritesRow(phase: CGFloat) -> some View {
        HStack(spacing: 0) {
            RenderedCursorGlyphImage(
                pack: pack,
                role: .arrow,
                phase: phase,
                pointSize: 36,
                sizeTier: sizeTier
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            RenderedCursorGlyphImage(
                pack: pack,
                role: .pointingHand,
                phase: phase,
                pointSize: 36,
                sizeTier: sizeTier
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .flipsForRightToLeftLayoutDirection(false)
    }
}

private struct GallerySelectedBadge: View {
    let color: Color

    var body: some View {
        Image(systemName: "checkmark.circle.fill")
            .font(.system(size: 15, weight: .semibold))
            .symbolRenderingMode(.palette)
            .foregroundStyle(.white, color)
    }
}

import PointeCore
import SwiftUI

enum PointeStudioTab: String, CaseIterable, Identifiable {
    case gallery
    case effects
    case create
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .gallery: return L("nav.gallery")
        case .effects: return L("nav.effects")
        case .create: return L("nav.create")
        case .settings: return L("nav.settings")
        }
    }

    var systemImage: String {
        switch self {
        case .gallery: return "square.grid.2x2"
        case .effects: return "sparkles"
        case .create: return "wand.and.stars"
        case .settings: return "gearshape"
        }
    }

    var selectedSystemImage: String {
        switch self {
        case .gallery: return "square.grid.2x2.fill"
        case .effects: return "sparkles"
        case .create: return "wand.and.stars"
        case .settings: return "gearshape.fill"
        }
    }
}

/// Root opaque studio window for Pointe with an isolated sidebar rail and smooth animated panes.
/// Keeps `controller`, `preferences`, and hover state scoped to leaf subviews so moving the mouse
/// or dragging sliders never rebuilds the entire window, and avoids `behindWindow` backdrop blur.
struct PointeStudioView: View {
    let controller: MBOsCursorPackController
    let preferences: PointePreferences
    @ObservedObject var navigation: PointeStudioNavigation
    @ObservedObject private var localization = AppLocalization.shared
    let onPreviewGesture: (NeonGestureKind, CGPoint) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            PointeSidebarView(
                controller: controller,
                preferences: preferences,
                navigation: navigation
            )
            Divider().opacity(0.45)
            contentPane
        }
        .background(PointeStudioBackdrop(controller: controller))
        .ignoresSafeArea(.container, edges: .top)
        .frame(minWidth: 880, minHeight: 560)
        .environment(\.locale, localization.locale)
        .environment(\.layoutDirection, localization.isRightToLeft ? .rightToLeft : .leftToRight)
    }

    // MARK: - Content Pane

    private var contentPane: some View {
        ZStack {
            switch navigation.selectedTab {
            case .gallery:
                GalleryView(
                    controller: controller,
                    preferences: preferences,
                    isWindowVisible: navigation.isWindowVisible,
                    onNavigateToCreate: {
                        withAnimation(reduceMotion ? .easeOut(duration: 0.14) : PointeTheme.snappySpring) {
                            navigation.selectedTab = .create
                        }
                    }
                )
                .transition(tabTransition)

            case .effects:
                EffectsView(
                    controller: controller,
                    preferences: preferences,
                    onPreviewGesture: onPreviewGesture
                )
                .transition(tabTransition)

            case .create:
                CreateImportView(controller: controller)
                    .transition(tabTransition)

            case .settings:
                SettingsView(controller: controller, preferences: preferences)
                    .transition(tabTransition)
            }
        }
        .padding(.top, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var tabTransition: AnyTransition {
        if reduceMotion {
            return .opacity
        }
        return .asymmetric(
            insertion: .opacity.combined(with: .offset(y: 6)),
            removal: .opacity
        )
    }
}

private struct PointeStudioBackdrop: View {
    @ObservedObject var controller: MBOsCursorPackController
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let activeAccent: Color = {
            if let pack = controller.activeEffectivePack,
               let c = Color(hex: pack.palette.primary) {
                return c
            }
            return PointeTheme.accentCyan
        }()
        ZStack {
            PointeTheme.windowBackground(scheme)
            RadialGradient(
                colors: [activeAccent.opacity(scheme == .dark ? 0.10 : 0.06), .clear],
                center: .topTrailing,
                startRadius: 20,
                endRadius: 520
            )
            .allowsHitTesting(false)
        }
    }
}

private struct PointeSidebarView: View {
    @ObservedObject var controller: MBOsCursorPackController
    let preferences: PointePreferences
    @ObservedObject var navigation: PointeStudioNavigation
    @ObservedObject private var localization = AppLocalization.shared

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var navNamespace

    var body: some View {
        let _ = localization.locale
        VStack(alignment: .leading, spacing: 18) {
            // Brand header (clears macOS traffic-light window controls)
            HStack(spacing: 11) {
                PointeAppIconView(size: 36)
                VStack(alignment: .leading, spacing: 1) {
                    Text(L("app.name"))
                        .font(.system(size: 16, weight: .bold, design: .rounded))
                        .tracking(-0.2)
                    Text(L("app.tagline"))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.top, 42)
            .padding(.horizontal, 14)

            // Navigation items (each owns its own hover state so hovering never rebuilds the rail or content)
            VStack(spacing: 4) {
                ForEach(PointeStudioTab.allCases) { tab in
                    PointeSidebarTabButton(
                        tab: tab,
                        isSelected: navigation.selectedTab == tab,
                        badgeCount: tab == .gallery ? controller.allPacks.count : nil,
                        namespace: navNamespace
                    ) {
                        withAnimation(reduceMotion ? .easeOut(duration: 0.14) : PointeTheme.snappySpring) {
                            navigation.selectedTab = tab
                        }
                    }
                }
            }
            .padding(.horizontal, 10)

            Spacer()

            // Active pack mini status card at bottom of rail
            PointeSidebarFooterCard(controller: controller, preferences: preferences)
                .padding(.horizontal, 10)
                .padding(.bottom, 14)
        }
        .frame(width: 222)
        .background(PointeTheme.sidebarBackground(scheme))
    }
}

private struct PointeSidebarTabButton: View {
    let tab: PointeStudioTab
    let isSelected: Bool
    let badgeCount: Int?
    let namespace: Namespace.ID
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: isSelected ? tab.selectedSystemImage : tab.systemImage)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(isSelected ? .white : (isHovered ? .primary : .secondary))
                    .frame(width: 20)
                Text(tab.title)
                    .font(.system(size: 13.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? .white : .primary.opacity(0.88))
                Spacer(minLength: 0)
                if let badgeCount {
                    Text("\(badgeCount)")
                        .font(.system(size: 10.5, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(isSelected ? Color.white.opacity(0.92) : .secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(
                            Capsule().fill(isSelected ? Color.white.opacity(0.22) : PointeTheme.subtleFill(scheme))
                        )
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(PointeTheme.studioGradient)
                        .shadow(color: PointeTheme.accentViolet.opacity(0.26), radius: 8, y: 3)
                        .matchedGeometryEffect(id: "sidebarSelection", in: namespace)
                } else if isHovered {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(PointeTheme.subtleFill(scheme))
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(PointePressButtonStyle(pressedScale: 0.98))
        .onHover { hovering in
            if isHovered != hovering { isHovered = hovering }
        }
    }
}

private struct PointeSidebarFooterCard: View {
    @ObservedObject var controller: MBOsCursorPackController
    @ObservedObject var preferences: PointePreferences

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let activeAccent: Color = {
            if let pack = controller.activeEffectivePack,
               let c = Color(hex: pack.palette.primary) {
                return c
            }
            return PointeTheme.accentCyan
        }()
        HStack(spacing: 10) {
            ZStack {
                PointeSplitSwatchBackground(tint: activeAccent)
                if let pack = controller.selectedPack {
                    // Static cached thumbnail so non-gallery tabs stay at 0 Hz idle (no background 24 fps TimelineView).
                    RenderedCursorGlyphImage(
                        pack: pack,
                        role: .arrow,
                        phase: CursorPreviewFrameCache.idlePhase(for: pack),
                        pointSize: 22,
                        sizeTier: preferences.cursorSize
                    )
                } else {
                    ClassicMacArrowGlyph().frame(width: 14, height: 17)
                }
            }
            .frame(width: 36, height: 36)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(PointeTheme.hairline(scheme), lineWidth: 1))

            VStack(alignment: .leading, spacing: 1.5) {
                Text(controller.selectedPack.map(BuiltinCursorPacks.localizedName(for:)) ?? L("gallery.system.title"))
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                HStack(spacing: 4) {
                    Circle()
                        .fill(statusDotColor)
                        .frame(width: 5.5, height: 5.5)
                    Text(statusText)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 0)

            Button {
                withAnimation(PointeTheme.snappySpring) {
                    if controller.selectedPack == nil {
                        controller.setCursorEnabled(true)
                    } else {
                        controller.setCursorEnabled(!preferences.isCursorEnabled)
                    }
                }
            } label: {
                PointeMorphIcon(
                    isAlternate: !preferences.isCursorEnabled || controller.selectedPack == nil,
                    primary: "pause.fill",
                    alternate: "play.fill",
                    size: 10.5,
                    weight: .bold
                )
                .foregroundStyle(.primary)
                .frame(width: 26, height: 26)
                .background(Circle().fill(PointeTheme.subtleFill(scheme)))
            }
            .buttonStyle(PointePressButtonStyle())
            .help(preferences.isCursorEnabled ? L("popover.pause") : L("popover.resume"))
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(PointeTheme.surfaceFill(scheme, elevated: true))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(PointeTheme.hairline(scheme), lineWidth: 1)
        )
    }

    private var statusDotColor: Color {
        if controller.selectedPack == nil { return .secondary.opacity(0.6) }
        if controller.isSuspendedForRecordingPrivacy { return .orange }
        if controller.isPaused { return .yellow }
        return .green
    }

    private var statusText: String {
        if controller.selectedPack == nil { return L("status.systemDefault") }
        if controller.isSuspendedForRecordingPrivacy { return L("status.suspendedRecording") }
        if controller.isPaused { return L("status.paused") }
        if controller.isApplying { return L("status.applying") }
        return L("status.active")
    }
}

@MainActor
final class PointeStudioNavigation: ObservableObject {
    @Published var selectedTab: PointeStudioTab = .gallery
    @Published var isWindowVisible: Bool = false
}

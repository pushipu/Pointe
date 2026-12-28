import PointeCore
import SwiftUI

enum PointeStudioTab: String, CaseIterable, Identifiable {
    case gallery
    case effects
    case dictation
    case create
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .gallery: return L("nav.gallery")
        case .effects: return L("nav.effects")
        case .dictation: return L("nav.dictation")
        case .create: return L("nav.create")
        case .settings: return L("nav.settings")
        }
    }

    var systemImage: String {
        switch self {
        case .gallery: return "square.grid.2x2"
        case .effects: return "sparkles"
        case .dictation: return "waveform"
        case .create: return "wand.and.stars"
        case .settings: return "gearshape"
        }
    }

    var selectedSystemImage: String {
        switch self {
        case .gallery: return "square.grid.2x2.fill"
        case .effects: return "sparkles"
        case .dictation: return "waveform"
        case .create: return "wand.and.stars"
        case .settings: return "gearshape.fill"
        }
    }
}

/// Root opaque studio window for Pointe with a quiet neutral sidebar and clean panes.
/// Keeps `controller`, `preferences`, and hover state scoped to leaf subviews so moving the mouse
/// or dragging sliders never rebuilds the entire window, and avoids `behindWindow` backdrop blur.
struct PointeStudioView: View {
    let controller: MBOsCursorPackController
    let preferences: PointePreferences
    let dictation: PointeDictationController
    @ObservedObject var navigation: PointeStudioNavigation
    @ObservedObject private var localization = AppLocalization.shared
    let onPreviewGesture: (NeonGestureKind, CGPoint) -> Void
    var onOpenOnboarding: ((PointeOnboardingStep) -> Void)? = nil

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            PointeSidebarView(
                controller: controller,
                preferences: preferences,
                access: dictation.shortcutAccess,
                navigation: navigation
            )
            Divider().opacity(0.45)
            contentPane
        }
        .background(PointeTheme.windowBackground(scheme))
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

            case .dictation:
                DictationView(
                    dictation: dictation,
                    preferences: preferences,
                    modelManager: dictation.modelManager,
                    access: dictation.shortcutAccess,
                    packController: controller,
                    onOpenPermissionSetup: {
                        onOpenOnboarding?(.dictation)
                    }
                )
                .transition(tabTransition)

            case .create:
                CreateImportView(controller: controller)
                    .transition(tabTransition)

            case .settings:
                SettingsView(
                    controller: controller,
                    preferences: preferences,
                    onOpenOnboarding: {
                        onOpenOnboarding?(.cursor)
                    }
                )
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

private struct PointeSidebarView: View {
    @ObservedObject var controller: MBOsCursorPackController
    @ObservedObject var preferences: PointePreferences
    @ObservedObject var access: PointeShortcutAccess
    @ObservedObject var navigation: PointeStudioNavigation
    @ObservedObject private var localization = AppLocalization.shared

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var navNamespace

    private var needsDictationSetupDot: Bool {
        guard !PointeEnvironment.isIsolatedRun, preferences.dictationEnabled else { return false }
        return !access.isMicrophoneAuthorized || !access.accessibilityTrusted
    }

    var body: some View {
        let _ = localization.locale
        VStack(alignment: .leading, spacing: 18) {
            // Brand header (clears macOS traffic-light window controls)
            HStack(spacing: 10) {
                PointeAppIconView(size: 30)
                Text(L("app.name"))
                    .font(.system(size: 15.5, weight: .semibold))
                    .tracking(-0.2)
            }
            .padding(.top, 42)
            .padding(.horizontal, 14)

            // Navigation items (each owns its own hover state so hovering never rebuilds the rail or content)
            VStack(spacing: 2) {
                ForEach(PointeStudioTab.allCases) { tab in
                    PointeSidebarTabButton(
                        tab: tab,
                        isSelected: navigation.selectedTab == tab,
                        badgeCount: tab == .gallery ? controller.allPacks.count : nil,
                        showAttentionDot: tab == .dictation && needsDictationSetupDot,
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
                .padding(.bottom, 12)
        }
        .frame(width: 208)
        .background(PointeTheme.sidebarBackground(scheme))
    }
}

private struct PointeSidebarTabButton: View {
    let tab: PointeStudioTab
    let isSelected: Bool
    let badgeCount: Int?
    let showAttentionDot: Bool
    let namespace: Namespace.ID
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: isSelected ? tab.selectedSystemImage : tab.systemImage)
                    .font(.system(size: 13.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? .primary : (isHovered ? .primary : .secondary))
                    .frame(width: 18)
                Text(tab.title)
                    .font(.system(size: 13.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? Color.primary : Color.primary.opacity(0.82))
                Spacer(minLength: 0)
                if showAttentionDot {
                    Circle()
                        .fill(PointeTheme.statusAmber(scheme))
                        .frame(width: 6, height: 6)
                }
                if let badgeCount {
                    Text("\(badgeCount)")
                        .font(.system(size: 10.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1)
                        .background(
                            Capsule().fill(PointeTheme.subtleFill(scheme))
                        )
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7.5)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(PointeTheme.sidebarSelectionFill(scheme))
                        .matchedGeometryEffect(id: "sidebarSelection", in: namespace)
                } else if isHovered {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(PointeTheme.subtleFill(scheme))
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(PointePressButtonStyle(pressedScale: 0.985))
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
        HStack(spacing: 9) {
            ZStack {
                PointeSplitSwatchBackground()
                if let pack = controller.selectedPack {
                    RenderedCursorGlyphImage(
                        pack: pack,
                        role: .arrow,
                        phase: CursorPreviewFrameCache.idlePhase(for: pack),
                        pointSize: 20,
                        sizeTier: preferences.cursorSize
                    )
                } else {
                    ClassicMacArrowGlyph().frame(width: 13, height: 16)
                }
            }
            .frame(width: 32, height: 32)
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(PointeTheme.hairline(scheme), lineWidth: 1))

            VStack(alignment: .leading, spacing: 1.5) {
                Text(controller.selectedPack.map(BuiltinCursorPacks.localizedName(for:)) ?? L("gallery.system.title"))
                    .font(.system(size: 12, weight: .medium))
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
                    size: 10,
                    weight: .semibold
                )
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
                .background(Circle().fill(PointeTheme.subtleFill(scheme)))
            }
            .buttonStyle(PointePressButtonStyle())
            .help(preferences.isCursorEnabled ? L("popover.pause") : L("popover.resume"))
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(PointeTheme.surfaceFill(scheme))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(PointeTheme.hairline(scheme), lineWidth: 1)
        )
    }

    private var statusDotColor: Color {
        if controller.selectedPack == nil { return .secondary.opacity(0.6) }
        if controller.isSuspendedForRecordingPrivacy { return PointeTheme.statusAmber(scheme) }
        if controller.isPaused { return PointeTheme.statusAmber(scheme) }
        return PointeTheme.statusGreen(scheme)
    }

    private var statusText: String {
        if controller.selectedPack == nil { return L("status.systemDefault") }
        if controller.isSuspendedForRecordingPrivacy { return L("status.suspendedRecording") }
        if controller.isPaused { return L("status.paused") }
        if controller.isApplying && !PointeEnvironment.isIsolatedRun { return L("status.applying") }
        return L("status.active")
    }
}

@MainActor
final class PointeStudioNavigation: ObservableObject {
    @Published var selectedTab: PointeStudioTab = .gallery
    @Published var isWindowVisible: Bool = false
}

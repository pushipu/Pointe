import AppKit
import PointeCore
import SwiftUI

private enum PlaygroundBackdrop: String, CaseIterable, Identifiable {
    case dark
    case light

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dark: return L("effects.stage.dark")
        case .light: return L("effects.stage.light")
        }
    }
}

/// Interactive controls for Pointe's cursor trail, sparks, gestures, and window wake.
struct EffectsView: View {
    @ObservedObject var controller: MBOsCursorPackController
    @ObservedObject var preferences: PointePreferences
    @ObservedObject private var localization = AppLocalization.shared
    let onPreviewGesture: (NeonGestureKind, CGPoint) -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var backdrop: PlaygroundBackdrop = .dark
    @Namespace private var backdropNamespace

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                headerRow
                if reduceMotion {
                    reducedMotionBanner
                }
                playgroundCard
                masterAndTrailCard
                gesturesCard
                windowAndPrivacyCard
            }
            .padding(.horizontal, 26)
            .padding(.top, 18)
            .padding(.bottom, 30)
        }
    }

    private var headerRow: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(L("effects.title"))
                .font(.system(size: 23, weight: .semibold))
                .tracking(-0.35)
            Text(L("effects.subtitle"))
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
        }
    }

    private var reducedMotionBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "figure.walk.motion")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(PointeTheme.statusAmber(scheme))
            Text(L("effects.reducedMotion.banner"))
                .font(.system(size: 12.5))
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(PointeTheme.statusAmber(scheme).opacity(0.11)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(PointeTheme.statusAmber(scheme).opacity(0.32), lineWidth: 1))
    }

    // MARK: - Live Playground

    private var playgroundCard: some View {
        PointeGlassCard(padding: 12, cornerRadius: 14) {
            VStack(spacing: 10) {
                HStack {
                    Text(L("effects.stage.title"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    HStack(spacing: 3) {
                        ForEach(PlaygroundBackdrop.allCases) { item in
                            let selected = backdrop == item
                            Button {
                                withAnimation(PointeTheme.snappySpring) {
                                    backdrop = item
                                }
                            } label: {
                                Text(item.title)
                                    .font(.system(size: 11, weight: selected ? .semibold : .medium))
                                    .foregroundStyle(selected ? .primary : .secondary)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background {
                                        if selected {
                                            Capsule()
                                                .fill(PointeTheme.surfaceFill(scheme, elevated: true))
                                                .overlay(Capsule().strokeBorder(PointeTheme.hairline(scheme), lineWidth: 1))
                                                .matchedGeometryEffect(id: "playgroundBackdrop", in: backdropNamespace)
                                        }
                                    }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(3)
                    .background(Capsule().fill(PointeTheme.subtleFill(scheme)))
                }
                .padding(.horizontal, 2)

                ZStack {
                    playgroundSurface
                    VStack(spacing: 6) {
                        Image(systemName: "cursorarrow.motionlines")
                            .font(.system(size: 22, weight: .light))
                            .foregroundStyle(backdrop == .light ? Color.black.opacity(0.36) : Color.white.opacity(0.48))
                        Text(L("effects.stage.hint"))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(backdrop == .light ? Color.black.opacity(0.48) : Color.white.opacity(0.56))
                    }
                    .allowsHitTesting(false)
                }
                .frame(height: 146)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(PointeTheme.hairline(scheme), lineWidth: 1)
                )
            }
        }
    }

    @ViewBuilder
    private var playgroundSurface: some View {
        switch backdrop {
        case .dark:
            Color(sRGB: 0x16, 0x16, 0x14)
        case .light:
            Color(sRGB: 0xF3, 0xF2, 0xEE)
        }
    }

    // MARK: - Effect Toggle Cards

    private var masterAndTrailCard: some View {
        PointeGlassCard {
            VStack(spacing: 14) {
                effectRow(
                    icon: "sparkles",
                    title: L("effects.master.title"),
                    subtitle: L("effects.master.subtitle"),
                    isOn: $preferences.effectsEnabled
                )

                Divider().opacity(0.4)

                VStack(spacing: 12) {
                    effectRow(
                        icon: "wind",
                        title: L("effects.trail.title"),
                        subtitle: L("effects.trail.subtitle"),
                        isOn: $preferences.trailEnabled
                    )

                    if preferences.trailEnabled {
                        HStack(spacing: 12) {
                            Text(L("effects.trail.intensity"))
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.secondary)
                                .frame(minWidth: 72, alignment: .leading)
                            Slider(value: Binding(
                                get: { min(1.0, max(0.25, preferences.trailIntensity)) },
                                set: { preferences.trailIntensity = $0 }
                            ), in: 0.25...1.0)
                            Text("\(Int((min(1.0, max(0.25, preferences.trailIntensity)) * 100).rounded()))%")
                                .font(.system(size: 12, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .frame(width: 40, alignment: .trailing)
                        }
                        .padding(.leading, 34)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                    }

                    Divider().opacity(0.32).padding(.leading, 34)

                    effectRow(
                        icon: "sparkle",
                        title: L("effects.sparks.title"),
                        subtitle: L("effects.sparks.subtitle"),
                        isOn: $preferences.flashesAndSparksEnabled
                    )

                    Divider().opacity(0.32).padding(.leading, 34)

                    effectRow(
                        icon: "dot.radiowaves.left.and.right",
                        title: L("effects.shake.title"),
                        subtitle: L("effects.shake.subtitle"),
                        isOn: $preferences.shakeLocatorEnabled
                    )
                }
                .disabled(!preferences.effectsEnabled)
                .opacity(preferences.effectsEnabled ? 1.0 : 0.45)
                .animation(PointeTheme.snappySpring, value: preferences.effectsEnabled)
                .animation(PointeTheme.snappySpring, value: preferences.trailEnabled)
            }
        }
    }

    private var gesturesCard: some View {
        PointeGlassCard {
            VStack(alignment: .leading, spacing: 14) {
                effectRow(
                    icon: "scribble.variable",
                    title: L("effects.gestures.title"),
                    subtitle: L("effects.gestures.subtitle"),
                    isOn: $preferences.gesturesEnabled
                )
                .disabled(!preferences.effectsEnabled)
                .opacity(preferences.effectsEnabled ? 1.0 : 0.45)

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 155), spacing: 10)], spacing: 10) {
                    gestureTile(kind: .portal, icon: "circle.dashed", title: L("effects.gesture.portal"), hint: L("effects.gesture.portalHint"))
                    gestureTile(kind: .infinity, icon: "infinity", title: L("effects.gesture.infinity"), hint: L("effects.gesture.infinityHint"))
                    gestureTile(kind: .lightning, icon: "bolt", title: L("effects.gesture.lightning"), hint: L("effects.gesture.lightningHint"))
                    gestureTile(kind: .star, icon: "star", title: L("effects.gesture.star"), hint: L("effects.gesture.starHint"))
                }
                .disabled(!preferences.effectsEnabled || !preferences.gesturesEnabled || reduceMotion)
                .opacity(preferences.effectsEnabled && preferences.gesturesEnabled && !reduceMotion ? 1.0 : 0.45)
            }
        }
    }

    private func gestureTile(kind: NeonGestureKind, icon: String, title: String, hint: String) -> some View {
        Button {
            if let window = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible }) {
                let winFrame = window.frame
                let sidebarWidth: CGFloat = 208
                let contentCenterX = localization.isRightToLeft
                    ? winFrame.minX + (winFrame.width - sidebarWidth) * 0.5
                    : winFrame.minX + sidebarWidth + (winFrame.width - sidebarWidth) * 0.5
                let center = CGPoint(x: contentCenterX, y: winFrame.maxY - 190)
                onPreviewGesture(kind, center)
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(PointeTheme.surfaceFill(scheme, elevated: true)))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(PointeTheme.hairline(scheme), lineWidth: 1))
                VStack(alignment: .leading, spacing: 1.5) {
                    Text(title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(hint)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(9)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(PointeTheme.subtleFill(scheme)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(PointeTheme.hairline(scheme), lineWidth: 1))
        }
        .buttonStyle(PointePressButtonStyle())
        .help(L("action.preview"))
    }

    private var windowAndPrivacyCard: some View {
        PointeGlassCard {
            VStack(spacing: 14) {
                effectRow(
                    icon: "macwindow.on.rectangle",
                    title: L("effects.windowTrail.title"),
                    subtitle: L("effects.windowTrail.subtitle"),
                    isOn: $preferences.windowDragTrailEnabled
                )
                .disabled(!preferences.effectsEnabled)
                .opacity(preferences.effectsEnabled ? 1.0 : 0.45)

                Divider().opacity(0.4)

                effectRow(
                    icon: "record.circle",
                    title: L("effects.recording.title"),
                    subtitle: L("effects.recording.subtitle"),
                    isOn: $preferences.showInScreenRecordings
                )
            }
        }
    }

    private func effectRow(icon: String, title: String, subtitle: String, isOn: Binding<Bool>) -> some View {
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
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
        }
    }
}

import PointeCore
import SwiftUI

@MainActor
final class PointePopoverState: ObservableObject {
    @Published var isShown: Bool = false
}

/// Compact menu-bar popover for instant pack switching and quick effect toggles.
struct PointePopoverView: View {
    @ObservedObject var controller: MBOsCursorPackController
    @ObservedObject var preferences: PointePreferences
    @ObservedObject var popoverState: PointePopoverState
    @ObservedObject private var localization = AppLocalization.shared

    let onOpenStudio: () -> Void
    let onOpenSettings: () -> Void
    let onQuit: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var quickPacks: [CursorPack] {
        var result: [CursorPack] = []
        var seen = Set<String>()
        for id in preferences.favoritePackIDs {
            if let pack = controller.pack(id: id), seen.insert(pack.id).inserted {
                result.append(pack)
            }
            if result.count >= 5 { break }
        }
        if result.count < 5 {
            for pack in BuiltinCursorPacks.winterDrop + BuiltinCursorPacks.all {
                if seen.insert(pack.id).inserted {
                    result.append(pack)
                }
                if result.count >= 5 { break }
            }
        }
        return result
    }

    private var activeAccent: Color {
        if let pack = controller.activeEffectivePack,
           let c = Color(hex: pack.palette.primary) {
            return c
        }
        return PointeTheme.accentCyan
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            headerCard
            quickSwitchSection
            sizeSection
            quickEffectsSection
            Divider().opacity(0.45)
            footerRow
        }
        .padding(14)
        .frame(width: 316)
        .environment(\.locale, localization.locale)
        .environment(\.layoutDirection, localization.isRightToLeft ? .rightToLeft : .leftToRight)
    }

    private var headerCard: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(PointeTheme.surfaceFill(scheme, elevated: true))
            if let pack = controller.selectedPack, BuiltinCursorPacks.isWinterDrop(id: pack.id) {
                SnowfallCanvas(enabled: popoverState.isShown && preferences.winterSnowEnabled, flakeCount: 14, tint: activeAccent.opacity(0.9))
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            HStack(spacing: 12) {
                ZStack {
                    PointeSplitSwatchBackground(tint: activeAccent)
                    if let pack = controller.selectedPack {
                        AnimatedCursorGlyph(
                            pack: pack,
                            role: .arrow,
                            pointSize: 30,
                            animating: popoverState.isShown && !controller.isPaused && !controller.isSuspendedForRecordingPrivacy,
                            sizeTier: preferences.cursorSize,
                            reducedMotion: reduceMotion
                        )
                    } else {
                        ClassicMacArrowGlyph()
                            .frame(width: 18, height: 22)
                    }
                }
                .frame(width: 48, height: 48)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(PointeTheme.hairline(scheme, strong: true), lineWidth: 1)
                )

                VStack(alignment: .leading, spacing: 3) {
                    Text(controller.selectedPack.map(BuiltinCursorPacks.localizedName(for:)) ?? L("gallery.system.title"))
                        .font(.system(size: 13.5, weight: .semibold))
                        .lineLimit(1)
                    HStack(spacing: 5) {
                        Circle()
                            .fill(statusDotColor)
                            .frame(width: 6.5, height: 6.5)
                        Text(statusLabel)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 4)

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
                        size: 12,
                        weight: .bold
                    )
                    .foregroundStyle(preferences.isCursorEnabled && controller.selectedPack != nil ? Color.primary : Color.white)
                    .frame(width: 32, height: 32)
                    .background(
                        Circle().fill(
                            preferences.isCursorEnabled && controller.selectedPack != nil
                                ? PointeTheme.subtleFill(scheme)
                                : PointeTheme.accentCyan.opacity(0.9)
                        )
                    )
                    .overlay(
                        Circle().strokeBorder(PointeTheme.hairline(scheme), lineWidth: 1)
                    )
                }
                .buttonStyle(PointePressButtonStyle())
                .help(preferences.isCursorEnabled ? L("popover.pause") : L("popover.resume"))
            }
            .padding(10)
        }
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(PointeTheme.hairline(scheme), lineWidth: 1)
        )
        .fixedSize(horizontal: false, vertical: true)
    }

    private var statusDotColor: Color {
        if controller.selectedPack == nil { return .secondary.opacity(0.6) }
        if controller.isSuspendedForRecordingPrivacy { return .orange }
        if controller.isPaused { return .yellow }
        return .green
    }

    private var statusLabel: String {
        if controller.selectedPack == nil { return L("status.systemDefault") }
        if controller.isSuspendedForRecordingPrivacy { return L("status.suspendedRecording") }
        if controller.isPaused { return L("status.paused") }
        if controller.isApplying { return L("status.applying") }
        return L("status.active")
    }

    private var quickSwitchSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L("popover.quickPacks"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                Spacer()
                if controller.selectedPack != nil {
                    Button(L("action.reset")) {
                        withAnimation(PointeTheme.snappySpring) {
                            controller.resetToSystem()
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(PointeTheme.accentCyan)
                }
            }

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                PopoverSystemTileView(isSelected: controller.selectedPack == nil) {
                    withAnimation(PointeTheme.snappySpring) {
                        controller.resetToSystem()
                    }
                }
                ForEach(quickPacks) { pack in
                    PopoverPackTileView(
                        pack: pack,
                        isSelected: controller.selectedPackID == pack.id && !controller.isPaused,
                        isPopoverShown: popoverState.isShown,
                        sizeTier: preferences.cursorSize,
                        reduceMotion: reduceMotion
                    ) {
                        withAnimation(PointeTheme.snappySpring) {
                            controller.selectPack(id: pack.id)
                        }
                    }
                }
            }
        }
    }

    private var sizeSection: some View {
        HStack(spacing: 10) {
            Text(L("size.title"))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
            Spacer(minLength: 4)
            PointeSizeTierPicker(selection: $preferences.cursorSize, compact: true)
                .frame(width: 148)
        }
    }

    private var quickEffectsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("popover.quickEffects"))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)

            VStack(spacing: 2) {
                quickToggleRow(icon: "sparkles", title: L("popover.toggle.trail"), isOn: Binding(
                    get: { preferences.effectsEnabled && preferences.trailEnabled },
                    set: { value in
                        if value { preferences.effectsEnabled = true }
                        preferences.trailEnabled = value
                    }
                ))
                quickToggleRow(icon: "wand.and.stars", title: L("popover.toggle.sparks"), isOn: Binding(
                    get: { preferences.effectsEnabled && preferences.flashesAndSparksEnabled },
                    set: { value in
                        if value { preferences.effectsEnabled = true }
                        preferences.flashesAndSparksEnabled = value
                    }
                ))
                quickToggleRow(icon: "macwindow.on.rectangle", title: L("popover.toggle.windowTrail"), isOn: Binding(
                    get: { preferences.effectsEnabled && preferences.windowDragTrailEnabled },
                    set: { value in
                        if value { preferences.effectsEnabled = true }
                        preferences.windowDragTrailEnabled = value
                    }
                ))
                quickToggleRow(icon: "record.circle", title: L("popover.toggle.recordings"), isOn: $preferences.showInScreenRecordings)
            }
            .padding(6)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(PointeTheme.subtleFill(scheme))
            )
        }
    }

    private func quickToggleRow(icon: String, title: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 9) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(isOn.wrappedValue ? activeAccent : .secondary)
                .frame(width: 18)
            Text(title)
                .font(.system(size: 12.5, weight: .medium))
                .lineLimit(1)
            Spacer()
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
    }

    private var footerRow: some View {
        HStack(spacing: 8) {
            PointePillButton(title: L("action.openStudio"), systemImage: "macwindow", prominent: true) {
                onOpenStudio()
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button(action: onOpenSettings) {
                Image(systemName: "gearshape")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(PointeTheme.subtleFill(scheme)))
                    .contentShape(Circle())
            }
            .buttonStyle(PointePressButtonStyle())
            .help(L("nav.settings"))

            Button(action: onQuit) {
                Image(systemName: "power")
                    .font(.system(size: 12.5, weight: .semibold))
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(PointeTheme.subtleFill(scheme)))
                    .contentShape(Circle())
            }
            .buttonStyle(PointePressButtonStyle())
            .help(L("action.quit"))
        }
    }
}

@MainActor
private struct PopoverSystemTileView: View {
    let isSelected: Bool
    let onSelect: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var isHovered = false

    var body: some View {
        Button(action: onSelect) {
            VStack(spacing: 4) {
                ZStack {
                    PointeSplitSwatchBackground()
                    ClassicMacArrowGlyph()
                        .frame(width: 15, height: 18)
                }
                .frame(height: 40)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

                Text(L("badge.system"))
                    .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                    .lineLimit(1)
                    .foregroundStyle(isSelected ? .primary : .secondary)
            }
            .padding(5)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(PointeTheme.surfaceFill(scheme, elevated: isHovered || isSelected))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        isSelected ? PointeTheme.accentCyan.opacity(0.85) : PointeTheme.hairline(scheme, strong: isHovered),
                        lineWidth: isSelected ? 1.5 : 1
                    )
            )
        }
        .buttonStyle(PointePressButtonStyle())
        .onHover { hovering in
            if isHovered != hovering { isHovered = hovering }
        }
    }
}

@MainActor
private struct PopoverPackTileView: View {
    let pack: CursorPack
    let isSelected: Bool
    let isPopoverShown: Bool
    let sizeTier: CursorSizeTier
    let reduceMotion: Bool
    let onSelect: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var isHovered = false

    var body: some View {
        let accent = Color(hex: pack.palette.primary) ?? PointeTheme.accentCyan
        Button(action: onSelect) {
            VStack(spacing: 4) {
                ZStack {
                    PointeSplitSwatchBackground(tint: isSelected ? accent : nil)
                    AnimatedCursorGlyph(
                        pack: pack,
                        role: .arrow,
                        pointSize: 25,
                        animating: isSelected && isPopoverShown,
                        sizeTier: sizeTier,
                        reducedMotion: reduceMotion
                    )
                }
                .frame(height: 40)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

                Text(BuiltinCursorPacks.localizedName(for: pack))
                    .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                    .lineLimit(1)
                    .foregroundStyle(isSelected ? .primary : .secondary)
            }
            .padding(5)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(PointeTheme.surfaceFill(scheme, elevated: isHovered || isSelected))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        isSelected ? accent.opacity(0.88) : PointeTheme.hairline(scheme, strong: isHovered),
                        lineWidth: isSelected ? 1.5 : 1
                    )
            )
        }
        .buttonStyle(PointePressButtonStyle())
        .onHover { hovering in
            if isHovered != hovering { isHovered = hovering }
        }
    }
}

import PointeCore
import SwiftUI

@MainActor
final class PointePopoverState: ObservableObject {
    @Published var isShown: Bool = false
}

/// Calm, fast macOS menu-bar popover for instant pack switching, size, effects, and dictation status.
struct PointePopoverView: View {
    @ObservedObject var controller: MBOsCursorPackController
    @ObservedObject var preferences: PointePreferences
    @ObservedObject var dictation: PointeDictationController
    @ObservedObject var access: PointeShortcutAccess
    @ObservedObject var popoverState: PointePopoverState
    @ObservedObject private var localization = AppLocalization.shared

    let onOpenStudio: () -> Void
    let onOpenDictation: () -> Void
    let onOpenDictationSetup: () -> Void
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

    private var needsDictationPermissions: Bool {
        guard !PointeEnvironment.isIsolatedRun, preferences.dictationEnabled else { return false }
        return !access.isMicrophoneAuthorized || !access.accessibilityTrusted
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerRow
            Divider().opacity(0.38)
            quickSwitchSection
            sizeRow
            quickEffectsSection
            quickDictationRow
            Divider().opacity(0.38)
            footerSection
        }
        .padding(12)
        .frame(width: 308)
        .background(PointeTheme.windowBackground(scheme))
        .environment(\.locale, localization.locale)
        .environment(\.layoutDirection, localization.isRightToLeft ? .rightToLeft : .leftToRight)
    }

    // MARK: - Compact Header

    private var headerRow: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(PointeTheme.surfaceFill(scheme, elevated: true))
                if let pack = controller.selectedPack {
                    AnimatedCursorGlyph(
                        pack: pack,
                        role: .arrow,
                        pointSize: 24,
                        animating: popoverState.isShown && !controller.isPaused && !controller.isSuspendedForRecordingPrivacy,
                        sizeTier: preferences.cursorSize,
                        reducedMotion: reduceMotion
                    )
                } else {
                    ClassicMacArrowGlyph()
                        .frame(width: 14, height: 18)
                }
            }
            .frame(width: 36, height: 36)
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(PointeTheme.hairline(scheme), lineWidth: 1)
            )

            VStack(alignment: .leading, spacing: 2) {
                Text(controller.selectedPack.map(BuiltinCursorPacks.localizedName(for:)) ?? L("gallery.system.title"))
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                HStack(spacing: 5) {
                    Circle()
                        .fill(statusDotColor)
                        .frame(width: 6, height: 6)
                    Text(statusLabel)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            if controller.selectedPack != nil {
                Button {
                    withAnimation(PointeTheme.snappySpring) {
                        controller.resetToSystem()
                    }
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(PointeTheme.subtleFill(scheme)))
                }
                .buttonStyle(PointePressButtonStyle())
                .help(L("action.resetToMacOS"))
            }

            Button {
                withAnimation(PointeTheme.snappySpring) {
                    if controller.selectedPack == nil {
                        controller.setCursorEnabled(true)
                    } else {
                        controller.setCursorEnabled(!preferences.isCursorEnabled)
                    }
                }
            } label: {
                let paused = !preferences.isCursorEnabled || controller.selectedPack == nil
                PointeMorphIcon(
                    isAlternate: paused,
                    primary: "pause.fill",
                    alternate: "play.fill",
                    size: 11,
                    weight: .semibold
                )
                .foregroundStyle(paused ? PointeTheme.primaryActionForeground(scheme) : Color.primary)
                .frame(width: 28, height: 28)
                .background(
                    Circle().fill(paused ? PointeTheme.primaryActionFill(scheme) : PointeTheme.subtleFill(scheme))
                )
                .overlay(
                    Circle().strokeBorder(paused ? Color.clear : PointeTheme.hairline(scheme), lineWidth: 1)
                )
            }
            .buttonStyle(PointePressButtonStyle())
            .help(preferences.isCursorEnabled ? L("popover.pause") : L("popover.resume"))
        }
    }

    private var statusDotColor: Color {
        if controller.selectedPack == nil { return .secondary.opacity(0.6) }
        if controller.isSuspendedForRecordingPrivacy || controller.isPaused { return PointeTheme.statusAmber(scheme) }
        return PointeTheme.statusGreen(scheme)
    }

    private var statusLabel: String {
        if controller.selectedPack == nil { return L("status.systemDefault") }
        if controller.isSuspendedForRecordingPrivacy { return L("status.suspendedRecording") }
        if controller.isPaused { return L("status.paused") }
        if controller.isApplying && !PointeEnvironment.isIsolatedRun { return L("status.applying") }
        return L("status.active")
    }

    // MARK: - Quick Cursor Grid

    private var quickSwitchSection: some View {
        LazyVGrid(
            columns: [
                GridItem(.flexible(), spacing: 6),
                GridItem(.flexible(), spacing: 6),
                GridItem(.flexible(), spacing: 6),
            ],
            spacing: 6
        ) {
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

    // MARK: - Size

    private var sizeRow: some View {
        HStack(spacing: 8) {
            Text(L("size.title"))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            PointeSizeTierPicker(selection: $preferences.cursorSize, compact: true)
                .frame(width: 142)
        }
    }

    // MARK: - Quiet Effects Group

    private var quickEffectsSection: some View {
        VStack(spacing: 0) {
            quickToggleRow(icon: "wind", title: L("popover.toggle.trail"), isOn: Binding(
                get: { preferences.effectsEnabled && preferences.trailEnabled },
                set: { value in
                    if value { preferences.effectsEnabled = true }
                    preferences.trailEnabled = value
                }
            ))
            Divider().opacity(0.28).padding(.leading, 30)
            quickToggleRow(icon: "sparkle", title: L("popover.toggle.sparks"), isOn: Binding(
                get: { preferences.effectsEnabled && preferences.flashesAndSparksEnabled },
                set: { value in
                    if value { preferences.effectsEnabled = true }
                    preferences.flashesAndSparksEnabled = value
                }
            ))
            Divider().opacity(0.28).padding(.leading, 30)
            quickToggleRow(icon: "macwindow.on.rectangle", title: L("popover.toggle.windowTrail"), isOn: Binding(
                get: { preferences.effectsEnabled && preferences.windowDragTrailEnabled },
                set: { value in
                    if value { preferences.effectsEnabled = true }
                    preferences.windowDragTrailEnabled = value
                }
            ))
            Divider().opacity(0.28).padding(.leading, 30)
            quickToggleRow(icon: "record.circle", title: L("popover.toggle.recordings"), isOn: $preferences.showInScreenRecordings)
        }
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(PointeTheme.surfaceFill(scheme))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(PointeTheme.hairline(scheme), lineWidth: 1)
        )
    }

    private func quickToggleRow(icon: String, title: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 11.5, weight: .regular))
                .foregroundStyle(isOn.wrappedValue ? Color.primary.opacity(0.82) : Color.secondary)
                .frame(width: 16)
            Text(title)
                .font(.system(size: 12.5, weight: .regular))
                .lineLimit(1)
            Spacer()
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5.5)
    }

    // MARK: - Dictation Row

    private var quickDictationRow: some View {
        let activeShortcut = !preferences.resolvedHoldShortcut.isDisabled
            ? preferences.resolvedHoldShortcut
            : preferences.resolvedHandsFreeShortcut

        return HStack(spacing: 8) {
            Image(systemName: dictation.isListening ? "waveform" : "mic")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(dictation.isListening ? PointeTheme.statusRed(scheme) : Color.secondary)
                .frame(width: 18)

            Button(action: needsDictationPermissions ? onOpenDictationSetup : onOpenDictation) {
                HStack(spacing: 6) {
                    Text(L("nav.dictation"))
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.primary)

                    if dictation.isListening {
                        Text(L("dictation.badge.listening"))
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(PointeTheme.statusRed(scheme))
                    } else if needsDictationPermissions {
                        Text(L("popover.dictation.setup"))
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(PointeTheme.statusAmber(scheme))
                    } else if !activeShortcut.isDisabled {
                        Text(activeShortcut.displayString)
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Toggle("", isOn: $preferences.dictationEnabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(PointeTheme.surfaceFill(scheme))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(PointeTheme.hairline(scheme), lineWidth: 1)
        )
    }

    // MARK: - Native Menu Footer

    private var footerSection: some View {
        VStack(spacing: 2) {
            PopoverFooterButton(title: L("action.openStudio"), shortcut: "⌘O", action: onOpenStudio)
            PopoverFooterButton(title: L("nav.settings"), shortcut: "⌘,", action: onOpenSettings)
            PopoverFooterButton(title: L("action.quit"), shortcut: "⌘Q", action: onQuit)
        }
    }
}

private struct PopoverFooterButton: View {
    let title: String
    let shortcut: String
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .font(.system(size: 12.5, weight: .regular))
                    .foregroundStyle(.primary)
                Spacer()
                Text(shortcut)
                    .font(.system(size: 11, weight: .regular, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5.5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isHovered ? PointeTheme.subtleFill(scheme) : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if isHovered != hovering { isHovered = hovering }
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
                ClassicMacArrowGlyph()
                    .frame(width: 15, height: 18)
                    .frame(height: 30)

                Text(L("badge.system"))
                    .font(.system(size: 10, weight: isSelected ? .semibold : .regular))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .foregroundStyle(isSelected ? .primary : .secondary)
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(PointeTheme.surfaceFill(scheme, elevated: isHovered || isSelected))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(
                        isSelected ? PointeTheme.selectedBorder(scheme) : PointeTheme.hairline(scheme, strong: isHovered),
                        lineWidth: isSelected ? 1.5 : 1
                    )
            )
        }
        .buttonStyle(PointePressButtonStyle(pressedScale: 0.97))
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
        Button(action: onSelect) {
            VStack(spacing: 4) {
                AnimatedCursorGlyph(
                    pack: pack,
                    role: .arrow,
                    pointSize: 24,
                    animating: isSelected && isPopoverShown,
                    sizeTier: sizeTier,
                    reducedMotion: reduceMotion
                )
                .frame(height: 30)

                Text(BuiltinCursorPacks.localizedName(for: pack))
                    .font(.system(size: 10, weight: isSelected ? .semibold : .regular))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .foregroundStyle(isSelected ? .primary : .secondary)
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(PointeTheme.surfaceFill(scheme, elevated: isHovered || isSelected))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(
                        isSelected ? PointeTheme.selectedBorder(scheme) : PointeTheme.hairline(scheme, strong: isHovered),
                        lineWidth: isSelected ? 1.5 : 1
                    )
            )
        }
        .buttonStyle(PointePressButtonStyle(pressedScale: 0.97))
        .onHover { hovering in
            if isHovered != hovering { isHovered = hovering }
        }
    }
}

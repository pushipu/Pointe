import AppKit
import PointeCore
import SwiftUI

/// Interactive macOS shortcut recorder sheet supporting modifier-only chords (`⌃ ⌥`, `⌃ ⌥ ×2`, `Fn`)
/// and (for hands-free dictation) conventional Carbon global hotkeys (`⌘ ⇧ D`, `⌥ Space`, `F5`).
struct PointeShortcutRecorderSheet: View {
    enum Mode: Identifiable {
        case holdToDictate
        case handsFree

        var id: String {
            switch self {
            case .holdToDictate: return "hold"
            case .handsFree: return "handsFree"
            }
        }
    }

    let mode: Mode
    let currentShortcut: PointeShortcut
    let onSave: (PointeShortcut) -> Void
    let onCancel: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var captured: PointeShortcut?
    @State private var liveModifiers: PointeModifierFlags = []
    @State private var flagsMonitor: Any?
    @State private var keyMonitor: Any?

    var body: some View {
        VStack(spacing: 18) {
            VStack(spacing: 5) {
                Text(mode == .holdToDictate ? L("dictation.recorder.titleHold") : L("dictation.recorder.titleHandsFree"))
                    .font(.system(size: 15.5, weight: .semibold))
                Text(mode == .holdToDictate ? L("dictation.recorder.subtitleHold") : L("dictation.recorder.subtitleHandsFree"))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            keycapStage

            if let badge = transportBadge {
                HStack(spacing: 6) {
                    Image(systemName: badge.icon)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(badge.tint)
                    Text(badge.text)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(PointeTheme.subtleFill(scheme)))
            }

            HStack(spacing: 10) {
                PointePillButton(title: L("dictation.recorder.disable")) {
                    stopMonitoring()
                    onSave(.disabled)
                }
                Spacer()
                PointePillButton(title: L("action.cancel")) {
                    stopMonitoring()
                    onCancel()
                }
                PointePillButton(
                    title: L("dictation.recorder.save"),
                    systemImage: "checkmark",
                    prominent: true,
                    disabled: captured == nil
                ) {
                    if let captured {
                        stopMonitoring()
                        onSave(captured)
                    }
                }
            }
        }
        .padding(22)
        .frame(width: 410)
        .background(PointeTheme.windowBackground(scheme))
        .onAppear(perform: startMonitoring)
        .onDisappear(perform: stopMonitoring)
    }

    private var keycapStage: some View {
        let preview = captured ?? currentShortcut
        let tokens = keycapTokens(for: preview)

        return ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(PointeTheme.surfaceFill(scheme, elevated: true))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(
                            captured != nil ? PointeTheme.selectedBorder(scheme) : PointeTheme.hairline(scheme, strong: true),
                            lineWidth: captured != nil ? 1.5 : 1
                        )
                )

            if tokens.isEmpty {
                Text(L("dictation.recorder.pressKeys"))
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(.secondary)
            } else {
                HStack(spacing: 8) {
                    ForEach(Array(tokens.enumerated()), id: \.offset) { _, token in
                        Text(token)
                            .font(.system(size: 15.5, weight: .semibold, design: .monospaced))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(PointeTheme.subtleFill(scheme))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(PointeTheme.hairline(scheme, strong: true), lineWidth: 1)
                            )
                    }
                }
            }
        }
        .frame(height: 68)
    }

    private var transportBadge: (icon: String, text: String, tint: Color)? {
        guard let candidate = captured else { return nil }
        switch candidate {
        case .keyCombo:
            return ("bolt.fill", L("dictation.recorder.badgeCarbon"), PointeTheme.statusGreen(scheme))
        case .modifier:
            return ("hand.raised.fill", L("dictation.recorder.badgeModifier"), .secondary)
        case .disabled:
            return nil
        }
    }

    private func keycapTokens(for shortcut: PointeShortcut) -> [String] {
        if !liveModifiers.isEmpty, captured == nil {
            return liveModifiers.symbols
        }
        switch shortcut {
        case .modifier(let mod):
            return mod.doubleTap ? mod.modifiers.symbols + ["×2"] : mod.modifiers.symbols
        case .keyCombo(let combo):
            return combo.modifiers.symbols + [combo.keyLabel]
        case .disabled:
            return []
        }
    }

    private func startMonitoring() {
        guard !PointeEnvironment.isIsolatedRun else { return }
        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
            let flags = PointeShortcutRuntime.convertModifiers(event.modifierFlags)
            liveModifiers = flags
            if !flags.isEmpty {
                switch mode {
                case .holdToDictate:
                    captured = .modifier(PointeModifierShortcut(modifiers: flags, doubleTap: false))
                case .handsFree:
                    captured = .modifier(PointeModifierShortcut(modifiers: flags, doubleTap: true))
                }
            }
            return nil
        }

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 && PointeShortcutRuntime.convertModifiers(event.modifierFlags).isEmpty {
                stopMonitoring()
                onCancel()
                return nil
            }
            guard mode == .handsFree else { return nil }
            let flags = PointeShortcutRuntime.convertModifiers(event.modifierFlags)
            let combo = PointeKeyCombo(keyCode: UInt32(event.keyCode), modifiers: flags)
            if combo.isValidGlobalHotKey {
                captured = .keyCombo(combo)
            }
            return nil
        }
    }

    private func stopMonitoring() {
        if let m = flagsMonitor { NSEvent.removeMonitor(m); flagsMonitor = nil }
        if let m = keyMonitor { NSEvent.removeMonitor(m); keyMonitor = nil }
    }
}

/// Compact reusable keycap pill used in Dictation settings and the menu-bar popover.
struct PointeShortcutKeycapView: View {
    let shortcut: PointeShortcut
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let label = shortcut.isDisabled ? L("dictation.shortcut.disabled") : shortcut.displayString
        Text(label)
            .font(.system(size: 12, weight: .semibold, design: .monospaced))
            .foregroundStyle(shortcut.isDisabled ? .secondary : .primary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(PointeTheme.subtleFill(scheme))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(PointeTheme.hairline(scheme, strong: true), lineWidth: 1)
            )
    }
}

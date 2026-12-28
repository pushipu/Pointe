import AppKit
import PointeCore
import ServiceManagement
import SwiftUI

/// Application settings: startup, 14-language selector, theme, onboarding, cursor restore, and about.
struct SettingsView: View {
    @ObservedObject var controller: MBOsCursorPackController
    @ObservedObject var preferences: PointePreferences
    @ObservedObject private var localization = AppLocalization.shared
    var onOpenOnboarding: (() -> Void)? = nil

    @Environment(\.colorScheme) private var scheme
    @Namespace private var appearanceNamespace

    @State private var launchAtLoginEnabled = false
    @State private var launchAtLoginNote: String?

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.1.1"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                headerRow
                generalCard
                appearanceCard
                safetyCard
                aboutCard
            }
            .padding(.horizontal, 26)
            .padding(.top, 18)
            .padding(.bottom, 30)
        }
        .onAppear(perform: refreshLaunchAtLoginState)
    }

    private var headerRow: some View {
        Text(L("settings.title"))
            .font(.system(size: 23, weight: .semibold))
            .tracking(-0.35)
    }

    private var generalCard: some View {
        PointeGlassCard {
            VStack(alignment: .leading, spacing: 14) {
                PointeSectionTitle(text: L("settings.section.general"))

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 12) {
                        PointeRowIcon(systemName: "power")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("settings.launchAtLogin.title"))
                                .font(.system(size: 13.5, weight: .medium))
                            Text(L("settings.launchAtLogin.subtitle"))
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Toggle("", isOn: Binding(
                            get: { launchAtLoginEnabled },
                            set: { setLaunchAtLogin($0) }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                    }
                    if let launchAtLoginNote {
                        Text(launchAtLoginNote)
                            .font(.system(size: 11.5))
                            .foregroundStyle(PointeTheme.statusAmber(scheme))
                            .padding(.leading, 34)
                    }
                }

                Divider().opacity(0.4)

                HStack(spacing: 12) {
                    PointeRowIcon(systemName: "dock.rectangle")
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("settings.dock.title"))
                            .font(.system(size: 13.5, weight: .medium))
                        Text(L("settings.dock.subtitle"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Toggle("", isOn: $preferences.showInDockWhenOpen)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }

                Divider().opacity(0.4)

                HStack(spacing: 12) {
                    PointeRowIcon(systemName: "globe")
                    Text(L("settings.language.title"))
                        .font(.system(size: 13.5, weight: .medium))
                    Spacer(minLength: 10)
                    Picker("", selection: $preferences.languageChoice) {
                        Text(L("settings.language.system")).tag(AppLanguageChoice.system)
                        Divider()
                        ForEach(AppLanguage.allCases) { lang in
                            Text(lang.nativeDisplayName).tag(AppLanguageChoice(rawValue: lang.rawValue) ?? .system)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 196)
                }

                if let onOpenOnboarding {
                    Divider().opacity(0.4)

                    HStack(spacing: 12) {
                        PointeRowIcon(systemName: "hand.wave")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("settings.onboarding.title"))
                                .font(.system(size: 13.5, weight: .medium))
                            Text(L("settings.onboarding.subtitle"))
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 10)
                        PointePillButton(title: L("settings.onboarding.action"), compact: true, action: onOpenOnboarding)
                    }
                }
            }
        }
    }

    private var appearanceCard: some View {
        PointeGlassCard {
            VStack(alignment: .leading, spacing: 14) {
                PointeSectionTitle(text: L("settings.section.appearance"))

                HStack(spacing: 12) {
                    PointeRowIcon(systemName: "arrow.up.left.and.arrow.down.right")
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("size.title"))
                            .font(.system(size: 13.5, weight: .medium))
                        Text(L("size.subtitle"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 10)
                    PointeSizeTierPicker(selection: $preferences.cursorSize, compact: false)
                        .fixedSize()
                }

                Divider().opacity(0.4)

                HStack(spacing: 12) {
                    PointeRowIcon(systemName: "circle.lefthalf.filled")
                    Text(L("settings.appearance.title"))
                        .font(.system(size: 13.5, weight: .medium))
                    Spacer(minLength: 10)
                    HStack(spacing: 3) {
                        ForEach(PointeAppearanceChoice.allCases) { item in
                            let selected = preferences.appearanceChoice == item
                            Button {
                                withAnimation(PointeTheme.snappySpring) {
                                    preferences.appearanceChoice = item
                                }
                            } label: {
                                Text(appearanceLabel(item))
                                    .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                                    .foregroundStyle(selected ? .primary : .secondary)
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 5)
                                    .background {
                                        if selected {
                                            Capsule()
                                                .fill(PointeTheme.surfaceFill(scheme, elevated: true))
                                                .overlay(Capsule().strokeBorder(PointeTheme.hairline(scheme), lineWidth: 1))
                                                .matchedGeometryEffect(id: "appearanceChoice", in: appearanceNamespace)
                                        }
                                    }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(3)
                    .background(Capsule().fill(PointeTheme.subtleFill(scheme)))
                }

                Divider().opacity(0.4)

                HStack(spacing: 12) {
                    PointeRowIcon(systemName: "snowflake")
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("settings.snow.title"))
                            .font(.system(size: 13.5, weight: .medium))
                        Text(L("settings.snow.subtitle"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: $preferences.winterSnowEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
            }
        }
    }

    private func appearanceLabel(_ item: PointeAppearanceChoice) -> String {
        switch item {
        case .system: return L("settings.appearance.system")
        case .dark: return L("settings.appearance.dark")
        case .light: return L("settings.appearance.light")
        }
    }

    private var safetyCard: some View {
        PointeGlassCard {
            VStack(alignment: .leading, spacing: 14) {
                PointeSectionTitle(text: L("settings.section.safety"))

                HStack(spacing: 12) {
                    PointeRowIcon(systemName: "arrow.uturn.backward")
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("settings.safety.restore.title"))
                            .font(.system(size: 13.5, weight: .medium))
                        Text(L("settings.safety.restore.subtitle"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 10)
                    PointePillButton(title: L("action.reset"), systemImage: "arrow.counterclockwise", compact: true) {
                        controller.forceRestoreSystemCursors()
                    }
                }

                Divider().opacity(0.4)

                HStack(spacing: 12) {
                    PointeRowIcon(systemName: "folder")
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("settings.safety.folder.title"))
                            .font(.system(size: 13.5, weight: .medium))
                        Text(L("settings.safety.folder.subtitle"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 10)
                    PointePillButton(title: L("action.openFolder"), systemImage: "arrow.up.forward.square", compact: true) {
                        let dir = MBOsCursorPackApplier.defaultCursorPacksDirectory
                        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(dir)
                    }
                }
            }
        }
    }

    private var aboutCard: some View {
        PointeGlassCard {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 14) {
                    PointeAppIconView(size: 52)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(L("app.name"))
                                .font(.system(size: 17, weight: .semibold))
                            Text(L("settings.about.version", appVersion))
                                .font(.system(size: 12, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        Text(L("settings.about.description"))
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("\(L("settings.about.packsLoaded", BuiltinCursorPacks.all.count, controller.customPacks.count)) · \(L("settings.about.licenseLine"))")
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .foregroundStyle(.secondary.opacity(0.85))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }

                Divider().opacity(0.4)

                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("settings.support.title"))
                            .font(.system(size: 13.5, weight: .medium))
                        Text(L("settings.support.subtitle"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 10)
                    HStack(spacing: 8) {
                        if let donateURL = PointeLinks.donateURL {
                            PointePillButton(title: L("settings.support.title"), systemImage: "heart.fill", prominent: true, compact: true) {
                                NSWorkspace.shared.open(donateURL)
                            }
                        } else {
                            PointePillButton(title: L("settings.support.donate"), systemImage: "heart", disabled: true, compact: true) {}
                        }
                        if let repoURL = PointeLinks.repositoryURL {
                            PointePillButton(title: L("settings.support.github"), systemImage: "arrow.up.right", prominent: PointeLinks.donateURL == nil, compact: true) {
                                NSWorkspace.shared.open(repoURL)
                            }
                        }
                    }
                }
            }
        }
    }

    private func refreshLaunchAtLoginState() {
        guard !PointeEnvironment.isIsolatedRun else { return }
        switch SMAppService.mainApp.status {
        case .enabled:
            launchAtLoginEnabled = true
            launchAtLoginNote = nil
        case .requiresApproval:
            launchAtLoginEnabled = true
            launchAtLoginNote = L("settings.launchAtLogin.requiresApproval")
        case .notRegistered, .notFound:
            launchAtLoginEnabled = false
            launchAtLoginNote = nil
        @unknown default:
            launchAtLoginEnabled = false
            launchAtLoginNote = nil
        }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        guard !PointeEnvironment.isIsolatedRun else { return }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            refreshLaunchAtLoginState()
        } catch {
            launchAtLoginEnabled = SMAppService.mainApp.status == .enabled
            launchAtLoginNote = L("settings.launchAtLogin.unavailable")
        }
    }
}

import AppKit
import PointeCore
import ServiceManagement
import SwiftUI

/// Application settings: startup, 14-language selector (with live RTL), theme, safety, and about/support.
struct SettingsView: View {
    @ObservedObject var controller: MBOsCursorPackController
    @ObservedObject var preferences: PointePreferences
    @ObservedObject private var localization = AppLocalization.shared

    @Environment(\.colorScheme) private var scheme
    @Namespace private var appearanceNamespace

    @State private var launchAtLoginEnabled = false
    @State private var launchAtLoginNote: String?

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                headerRow
                generalCard
                appearanceCard
                safetyCard
                aboutCard
            }
            .padding(.horizontal, 26)
            .padding(.top, 20)
            .padding(.bottom, 30)
        }
        .onAppear(perform: refreshLaunchAtLoginState)
    }

    private var headerRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L("settings.title"))
                .font(.system(size: 26, weight: .bold, design: .rounded))
                .tracking(-0.4)
            Text(L("settings.subtitle"))
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
        }
    }

    private var generalCard: some View {
        PointeGlassCard {
            VStack(alignment: .leading, spacing: 14) {
                sectionTitle(L("settings.section.general"))

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 12) {
                        rowIcon("power.circle", .green)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("settings.launchAtLogin.title"))
                                .font(.system(size: 13.5, weight: .semibold))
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
                            .foregroundStyle(.orange)
                            .padding(.leading, 40)
                    }
                }

                Divider().opacity(0.4)

                HStack(spacing: 12) {
                    rowIcon("dock.rectangle", PointeTheme.accentCyan)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("settings.dock.title"))
                            .font(.system(size: 13.5, weight: .semibold))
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
                    rowIcon("globe", PointeTheme.accentViolet)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("settings.language.title"))
                            .font(.system(size: 13.5, weight: .semibold))
                        Text(L("settings.language.subtitle"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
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
            }
        }
    }

    private var appearanceCard: some View {
        PointeGlassCard {
            VStack(alignment: .leading, spacing: 14) {
                sectionTitle(L("settings.section.appearance"))

                HStack(spacing: 12) {
                    rowIcon("arrow.up.left.and.arrow.down.right", PointeTheme.accentCyan)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("size.title"))
                            .font(.system(size: 13.5, weight: .semibold))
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
                    rowIcon("circle.lefthalf.filled", PointeTheme.accentGold)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("settings.appearance.title"))
                            .font(.system(size: 13.5, weight: .semibold))
                        Text(L("settings.appearance.subtitle"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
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
                                    .font(.system(size: 11.5, weight: .semibold))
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
                    rowIcon("snowflake", PointeTheme.accentCyan)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("settings.snow.title"))
                            .font(.system(size: 13.5, weight: .semibold))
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
                sectionTitle(L("settings.section.safety"))

                HStack(spacing: 12) {
                    rowIcon("arrow.uturn.backward.circle", .orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("settings.safety.restore.title"))
                            .font(.system(size: 13.5, weight: .semibold))
                        Text(L("settings.safety.restore.subtitle"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 10)
                    PointePillButton(title: L("action.reset"), systemImage: "arrow.counterclockwise") {
                        controller.forceRestoreSystemCursors()
                    }
                }

                Divider().opacity(0.4)

                HStack(spacing: 12) {
                    rowIcon("folder", .blue)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("settings.safety.folder.title"))
                            .font(.system(size: 13.5, weight: .semibold))
                        Text(L("settings.safety.folder.subtitle"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 10)
                    PointePillButton(title: L("action.openFolder"), systemImage: "arrow.up.forward.square") {
                        let dir = MBOsCursorPackApplier.defaultCursorPacksDirectory
                        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(dir)
                    }
                }
            }
        }
    }

    private var aboutCard: some View {
        PointeGlassCard(elevated: true) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 16) {
                    PointeAppIconView(size: 62)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(L("app.name"))
                                .font(.system(size: 20, weight: .bold, design: .rounded))
                            Text(L("settings.about.version", appVersion))
                                .font(.system(size: 12, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        Text(L("settings.about.description"))
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(L("settings.about.packsLoaded", BuiltinCursorPacks.all.count, controller.customPacks.count))
                            .font(.system(size: 11.5, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }

                Divider().opacity(0.4)

                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L("settings.support.title"))
                            .font(.system(size: 13.5, weight: .semibold))
                        Text(L("settings.support.subtitle"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 10)
                    HStack(spacing: 8) {
                        if let donateURL = PointeLinks.donateURL {
                            PointePillButton(title: L("settings.support.title"), systemImage: "heart.fill", prominent: true, accent: .pink) {
                                NSWorkspace.shared.open(donateURL)
                            }
                        } else {
                            PointePillButton(title: L("settings.support.donate"), systemImage: "heart.fill", disabled: true) {}
                        }
                        if let repoURL = PointeLinks.repositoryURL {
                            PointePillButton(title: L("settings.support.github"), systemImage: "arrow.up.right", prominent: PointeLinks.donateURL == nil) {
                                NSWorkspace.shared.open(repoURL)
                            }
                        }
                    }
                }
            }
        }
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
    }

    private func rowIcon(_ name: String, _ tint: Color) -> some View {
        Image(systemName: name)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: 28, height: 28)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(tint.opacity(scheme == .dark ? 0.20 : 0.14)))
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

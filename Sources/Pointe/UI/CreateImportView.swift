import AppKit
import PointeCore
import SwiftUI
import UniformTypeIdentifiers

/// Keyless pack studio: copy a tailored prompt for any external AI and drop ZIPs, folders, or 2×2 sprite sheets.
struct CreateImportView: View {
    private static let chipKeys = [
        "create.chip.frostFox",
        "create.chip.hollyLantern",
        "create.chip.porcelainCat",
        "create.chip.crystalDagger",
        "create.chip.goldArtDeco",
        "create.chip.matchaCloud",
    ]

    @ObservedObject var controller: MBOsCursorPackController
    @ObservedObject private var localization = AppLocalization.shared

    @Environment(\.colorScheme) private var scheme

    @State private var themeDraft = ""
    @State private var includeAnimation = true
    @State private var showPromptPreview = false
    @State private var didCopyPrompt = false
    @State private var isDropTargeted = false
    @State private var copyResetTask: Task<Void, Never>?
    @State private var deletingPack: CursorPack?

    private var generatedPrompt: String {
        CursorPackExternalImporter.buildPrompt(
            theme: themeDraft,
            animated: includeAnimation,
            language: localization.resolvedLanguage
        )
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                headerRow
                promptBuilderCard
                importDropCard
                formatGuideCard
                if !controller.customPacks.isEmpty {
                    myPacksCard
                }
            }
            .padding(.horizontal, 26)
            .padding(.top, 20)
            .padding(.bottom, 30)
        }
        .onDisappear {
            copyResetTask?.cancel()
            copyResetTask = nil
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
                    controller.deleteCustomPack(id: pack.id)
                }
                deletingPack = nil
            }
        } message: {
            Text(L("gallery.delete.message", deletingPack?.name ?? ""))
        }
    }

    private var headerRow: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(L("create.title"))
                .font(.system(size: 23, weight: .semibold))
                .tracking(-0.35)
            Text(L("create.subtitle"))
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Step 1: Prompt Builder

    private var promptBuilderCard: some View {
        PointeGlassCard {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L("create.step1.title"))
                        .font(.system(size: 14.5, weight: .semibold))
                    Text(L("create.step1.subtitle"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 10) {
                    TextField(L("create.theme.placeholder"), text: $themeDraft)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13.5))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(PointeTheme.subtleFill(scheme))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(PointeTheme.hairline(scheme), lineWidth: 1)
                        )

                    Button(action: copyPromptToPasteboard) {
                        HStack(spacing: 7) {
                            PointeMorphIcon(
                                isAlternate: didCopyPrompt,
                                primary: "doc.on.doc",
                                alternate: "checkmark",
                                size: 12.5,
                                weight: .bold
                            )
                            Text(didCopyPrompt ? L("action.copied") : L("action.copyPrompt"))
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                        .foregroundStyle(didCopyPrompt ? .white : PointeTheme.primaryActionForeground(scheme))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(
                            Capsule().fill(
                                didCopyPrompt
                                    ? PointeTheme.statusGreen(scheme)
                                    : PointeTheme.primaryActionFill(scheme)
                            )
                        )
                    }
                    .buttonStyle(PointePressButtonStyle())
                    .animation(PointeTheme.iconSwapSpring, value: didCopyPrompt)
                }

                // Quick inspiration chips
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 7) {
                        ForEach(Self.chipKeys, id: \.self) { key in
                            let label = L(key)
                            let active = themeDraft.trimmingCharacters(in: .whitespacesAndNewlines) == label
                            Button {
                                withAnimation(PointeTheme.snappySpring) {
                                    themeDraft = label
                                }
                            } label: {
                                Text(label)
                                    .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                                    .foregroundStyle(active ? PointeTheme.primaryActionForeground(scheme) : Color.primary.opacity(0.84))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(
                                        Capsule().fill(active ? PointeTheme.primaryActionFill(scheme) : PointeTheme.subtleFill(scheme))
                                    )
                                    .overlay(
                                        Capsule().strokeBorder(active ? Color.clear : PointeTheme.hairline(scheme), lineWidth: 0.8)
                                    )
                            }
                            .buttonStyle(PointePressButtonStyle())
                        }
                    }
                }

                HStack {
                    Toggle(isOn: $includeAnimation) {
                        Text(L("create.animated.toggle"))
                            .font(.system(size: 12.5, weight: .medium))
                    }
                    .toggleStyle(.switch)
                    .controlSize(.small)

                    Spacer()

                    Button {
                        withAnimation(PointeTheme.smoothSpring) {
                            showPromptPreview.toggle()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(showPromptPreview ? L("action.hidePrompt") : L("action.showPrompt"))
                                .font(.system(size: 12, weight: .semibold))
                            Image(systemName: showPromptPreview ? "chevron.up" : "chevron.down")
                                .font(.system(size: 10, weight: .bold))
                        }
                        .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }

                if showPromptPreview {
                    ScrollView {
                        Text(generatedPrompt)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                    }
                    .frame(maxHeight: 200)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(PointeTheme.subtleFill(scheme)))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(PointeTheme.hairline(scheme), lineWidth: 1))
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
    }

    private func copyPromptToPasteboard() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(generatedPrompt, forType: .string)
        didCopyPrompt = true
        copyResetTask?.cancel()
        copyResetTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.0))
            guard !Task.isCancelled else { return }
            didCopyPrompt = false
        }
    }

    // MARK: - Step 2: Drop Zone

    private var importDropCard: some View {
        PointeGlassCard {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L("create.step2.title"))
                        .font(.system(size: 14.5, weight: .semibold))
                    Text(L("create.step2.subtitle"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }

                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(
                            isDropTargeted
                                ? PointeTheme.sidebarSelectionFill(scheme)
                                : PointeTheme.subtleFill(scheme)
                        )
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(
                            isDropTargeted ? PointeTheme.selectedBorder(scheme) : PointeTheme.hairline(scheme, strong: true),
                            style: StrokeStyle(lineWidth: isDropTargeted ? 1.6 : 1.1, dash: [7, 5])
                        )

                    VStack(spacing: 10) {
                        if controller.isImporting {
                            ProgressView()
                                .controlSize(.regular)
                            Text(L("create.drop.importing"))
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(.secondary)
                        } else {
                            Image(systemName: isDropTargeted ? "arrow.down.circle.fill" : "square.and.arrow.down")
                                .font(.system(size: 26, weight: .light))
                                .foregroundStyle(isDropTargeted ? Color.primary : Color.secondary)
                                .scaleEffect(isDropTargeted ? 1.12 : 1.0)
                                .animation(PointeTheme.snappySpring, value: isDropTargeted)
                            Text(L("create.drop.title"))
                                .font(.system(size: 13.5, weight: .semibold))
                            Text(L("create.drop.subtitle"))
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                            PointePillButton(title: L("action.chooseFile"), systemImage: "folder", prominent: false, action: openFilePicker)
                                .padding(.top, 2)
                        }
                    }
                    .padding(.vertical, 26)
                }
                .onDrop(of: [.fileURL], isTargeted: $isDropTargeted, perform: handleDrop(providers:))
                .animation(PointeTheme.snappySpring, value: isDropTargeted)

                if let error = controller.importError, !error.isEmpty {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let success = controller.importSuccessMessage, !success.isEmpty {
                    Label(success, systemImage: "checkmark.circle.fill")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.green)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func openFilePicker() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        var types: [UTType] = [.zip, .png, .jpeg]
        if let webp = UTType(filenameExtension: "webp") {
            types.append(webp)
        }
        panel.allowedContentTypes = types
        if panel.runModal() == .OK, let url = panel.url {
            let trimmed = themeDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            controller.importPack(from: url, fallbackName: trimmed.isEmpty ? nil : trimmed, defaultAnimated: includeAnimation)
        }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first(where: { $0.canLoadObject(ofClass: URL.self) }) else {
            return false
        }
        let fallback = themeDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let animated = includeAnimation
        _ = provider.loadObject(ofClass: URL.self) { url, _ in
            guard let url else { return }
            Task { @MainActor in
                controller.importPack(from: url, fallbackName: fallback.isEmpty ? nil : fallback, defaultAnimated: animated)
            }
        }
        return true
    }

    // MARK: - Guide & Imported Packs

    private var formatGuideCard: some View {
        PointeGlassCard {
            HStack(alignment: .center, spacing: 18) {
                VStack(spacing: 4) {
                    HStack(spacing: 4) {
                        guideCell("arrow.up.left", "arrow")
                        guideCell("hand.point.up.left", "pointingHand")
                    }
                    HStack(spacing: 4) {
                        guideCell("character.cursor.ibeam", "iBeam")
                        guideCell("rays", "wait")
                    }
                }
                .flipsForRightToLeftLayoutDirection(false)

                VStack(alignment: .leading, spacing: 5) {
                    Text(L("create.guide.title"))
                        .font(.system(size: 13.5, weight: .semibold))
                    Text(L("create.guide.subtitle"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func guideCell(_ icon: String, _ label: String) -> some View {
        VStack(spacing: 2) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
            Text(label)
                .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(width: 66, height: 42)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(PointeTheme.subtleFill(scheme)))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(PointeTheme.hairline(scheme), lineWidth: 0.8))
    }

    private var myPacksCard: some View {
        PointeGlassCard {
            VStack(alignment: .leading, spacing: 12) {
                Text(L("create.myPacks.title"))
                    .font(.system(size: 13.5, weight: .semibold))
                ForEach(controller.customPacks) { pack in
                    let isSelected = controller.selectedPackID == pack.id
                    HStack(spacing: 12) {
                        ZStack {
                            PointeSplitSwatchBackground(tint: Color(hex: pack.palette.primary))
                            RenderedCursorGlyphImage(pack: pack, role: .arrow, phase: 0.1, pointSize: 26)
                        }
                        .frame(width: 40, height: 40)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(PointeTheme.hairline(scheme), lineWidth: 1))

                        VStack(alignment: .leading, spacing: 2) {
                            Text(pack.name)
                                .font(.system(size: 13, weight: .semibold))
                            Text(pack.summary)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        if isSelected {
                            Text(L("badge.active"))
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.green)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(Color.green.opacity(0.14)))
                        } else {
                            PointePillButton(title: L("action.apply")) {
                                controller.selectPack(id: pack.id)
                            }
                        }
                        Button {
                            deletingPack = pack
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 12.5))
                                .foregroundStyle(.red.opacity(0.85))
                                .frame(width: 28, height: 28)
                                .background(Circle().fill(PointeTheme.subtleFill(scheme)))
                        }
                        .buttonStyle(PointePressButtonStyle())
                    }
                    if pack.id != controller.customPacks.last?.id {
                        Divider().opacity(0.35)
                    }
                }
            }
        }
    }
}

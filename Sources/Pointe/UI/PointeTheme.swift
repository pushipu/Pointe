import AppKit
import PointeCore
import SwiftUI

/// Design tokens and tactile SwiftUI primitives for Pointe.
enum PointeTheme {
    // Concentric radii: outer = inner + padding
    static let heroOuterRadius: CGFloat = 22
    static let heroPadding: CGFloat = 12
    static let heroInnerRadius: CGFloat = 10

    static let cardOuterRadius: CGFloat = 16
    static let cardPadding: CGFloat = 8
    static let cardInnerRadius: CGFloat = 8

    static let sectionOuterRadius: CGFloat = 14
    static let sectionPadding: CGFloat = 14
    static let sectionInnerRadius: CGFloat = 9

    /// Quiet semantic colors — used strictly for real status signals, never decorative rainbow chrome.
    static func statusGreen(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(sRGB: 0x3A, 0xB8, 0x76) : Color(sRGB: 0x1D, 0x8A, 0x4E)
    }

    static func statusAmber(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(sRGB: 0xE5, 0x99, 0x34) : Color(sRGB: 0xC4, 0x6A, 0x0B)
    }

    static func statusRed(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(sRGB: 0xE5, 0x53, 0x4B) : Color(sRGB: 0xCE, 0x2C, 0x31)
    }

    static let favoriteRose = Color(sRGB: 0xD9, 0x4B, 0x64)

    static func windowBackground(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(sRGB: 0x14, 0x14, 0x13) : Color(sRGB: 0xF4, 0xF3, 0xEF)
    }

    static func sidebarBackground(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(sRGB: 0x1A, 0x1A, 0x18) : Color(sRGB: 0xEC, 0xEA, 0xE4)
    }

    static func surfaceFill(_ scheme: ColorScheme, elevated: Bool = false) -> Color {
        if scheme == .dark {
            return elevated ? Color(sRGB: 0x24, 0x24, 0x22) : Color(sRGB: 0x1C, 0x1C, 0x1A)
        }
        return elevated ? Color.white : Color(sRGB: 0xFC, 0xFB, 0xF8)
    }

    static func specimenTrayFill(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(sRGB: 0x15, 0x15, 0x14) : Color(sRGB: 0xE8, 0xE6, 0xE0)
    }

    static func subtleFill(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.045)
    }

    static func sidebarSelectionFill(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.11) : Color.black.opacity(0.075)
    }

    static func primaryActionFill(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(sRGB: 0xF2, 0xF0, 0xEA) : Color(sRGB: 0x1A, 0x1A, 0x18)
    }

    static func primaryActionForeground(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(sRGB: 0x14, 0x14, 0x13) : Color(sRGB: 0xFA, 0xF9, 0xF6)
    }

    static func selectedBorder(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.56) : Color.black.opacity(0.56)
    }

    /// Pure monochrome 1px hairline outline — pure white in dark mode, pure black in light mode.
    static func hairline(_ scheme: ColorScheme, strong: Bool = false) -> Color {
        if scheme == .dark {
            return Color.white.opacity(strong ? 0.16 : 0.09)
        }
        return Color.black.opacity(strong ? 0.14 : 0.08)
    }

    static func shadowColor(_ scheme: ColorScheme, strong: Bool = false) -> Color {
        if scheme == .dark {
            return Color.black.opacity(strong ? 0.38 : 0.20)
        }
        return Color.black.opacity(strong ? 0.10 : 0.05)
    }

    static let snappySpring = Animation.spring(response: 0.28, dampingFraction: 0.82)
    static let smoothSpring = Animation.spring(response: 0.36, dampingFraction: 0.86)
    static let iconSwapSpring = Animation.spring(duration: 0.30, bounce: 0.0)
}

extension Color {
    init(sRGB r: Int, _ g: Int, _ b: Int, opacity: Double = 1.0) {
        self.init(
            .sRGB,
            red: Double(r) / 255.0,
            green: Double(g) / 255.0,
            blue: Double(b) / 255.0,
            opacity: opacity
        )
    }

    init?(hex: String) {
        guard let rgba = CursorRGBA.parseHex(hex) else { return nil }
        self.init(.sRGB, red: rgba.red, green: rgba.green, blue: rgba.blue, opacity: rgba.alpha)
    }
}

/// Tactile press style applying an exact `0.96` scale on press with interruptible spring physics.
struct PointePressButtonStyle: ButtonStyle {
    var pressedScale: CGFloat = 0.96
    var animated: Bool = true

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && animated ? pressedScale : 1.0)
            .opacity(configuration.isPressed ? 0.92 : 1.0)
            .animation(.spring(response: 0.20, dampingFraction: 0.78), value: configuration.isPressed)
    }
}

/// Soft frosted glass pill button with tactile `0.96` press feedback.
struct PointePillButton: View {
    let title: String
    var systemImage: String? = nil
    var prominent: Bool = false
    var accent: Color? = nil
    var destructive: Bool = false
    var disabled: Bool = false
    var compact: Bool = false
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: compact ? 11 : 12, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: compact ? 11.5 : 12.5, weight: .semibold))
                    .lineLimit(1)
            }
            .padding(.horizontal, compact ? 10 : 13)
            .padding(.vertical, compact ? 4.5 : 7)
            .foregroundStyle(foregroundColor)
            .background(backgroundShape)
            .overlay(
                Capsule()
                    .strokeBorder(borderColor, lineWidth: 1)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(PointePressButtonStyle())
        .disabled(disabled)
        .opacity(disabled ? 0.5 : 1.0)
        .onHover { hovering in
            if hovered != hovering { hovered = hovering }
        }
    }

    private var foregroundColor: Color {
        if destructive { return .white }
        if prominent {
            return accent != nil ? .white : PointeTheme.primaryActionForeground(scheme)
        }
        return .primary
    }

    @ViewBuilder
    private var backgroundShape: some View {
        if destructive {
            Capsule().fill(PointeTheme.statusRed(scheme).opacity(hovered ? 0.96 : 0.88))
        } else if prominent {
            if let accent {
                Capsule().fill(accent.opacity(hovered ? 0.96 : 0.88))
            } else {
                Capsule().fill(PointeTheme.primaryActionFill(scheme).opacity(hovered ? 0.92 : 1.0))
            }
        } else {
            Capsule().fill(
                scheme == .dark
                    ? Color.white.opacity(hovered ? 0.11 : 0.07)
                    : Color.black.opacity(hovered ? 0.08 : 0.045)
            )
        }
    }

    private var borderColor: Color {
        if prominent || destructive {
            return .clear
        }
        return PointeTheme.hairline(scheme, strong: hovered)
    }
}

/// Contextual icon swap animating `scale` (0.45 -> 1) and `opacity` (0 -> 1)
/// with a bounce-free `0.3s` spring (no continuous Gaussian blur filter layer).
struct PointeMorphIcon: View {
    let isAlternate: Bool
    let primary: String
    let alternate: String
    var size: CGFloat = 13
    var weight: Font.Weight = .semibold

    var body: some View {
        ZStack {
            Image(systemName: primary)
                .font(.system(size: size, weight: weight))
                .opacity(isAlternate ? 0 : 1)
                .scaleEffect(isAlternate ? 0.45 : 1)
            Image(systemName: alternate)
                .font(.system(size: size, weight: weight))
                .opacity(isAlternate ? 1 : 0)
                .scaleEffect(isAlternate ? 1 : 0.45)
        }
        .animation(PointeTheme.iconSwapSpring, value: isAlternate)
    }
}

/// Clean monochrome SF Symbol icon for settings rows (zero decorative colored badges).
struct PointeRowIcon: View {
    let systemName: String
    var tint: Color? = nil

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 14.5, weight: .regular))
            .foregroundStyle(tint ?? Color.secondary)
            .frame(width: 22, height: 22, alignment: .center)
    }
}

/// Quiet uppercase section label used consistently across Studio cards.
struct PointeSectionTitle: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .tracking(0.4)
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
    }
}

/// Matte neutral studio card with crisp 1px hairline border and subtle contact shadow.
struct PointeGlassCard<Content: View>: View {
    var padding: CGFloat = PointeTheme.sectionPadding
    var cornerRadius: CGFloat = PointeTheme.sectionOuterRadius
    var elevated: Bool = false
    @ViewBuilder let content: Content

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .padding(padding)
            .background(
                shape
                    .fill(PointeTheme.surfaceFill(scheme, elevated: elevated))
                    .shadow(color: PointeTheme.shadowColor(scheme, strong: false), radius: 4, y: 1.5)
            )
            .overlay(
                shape
                    .strokeBorder(PointeTheme.hairline(scheme, strong: elevated && scheme == .dark), lineWidth: 1)
            )
    }
}

/// Renders Pointe's bundled squircle app icon with a subtle monochrome 1px rim.
struct PointeAppIconView: View {
    var size: CGFloat = 48
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let radius = size * 0.225
        Group {
            if let image = Self.cachedIconImage {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
            } else {
                ZStack {
                    Color(sRGB: 0x16, 0x16, 0x15)
                    Image(systemName: "cursorarrow.rays")
                        .font(.system(size: size * 0.48, weight: .medium))
                        .foregroundStyle(Color(sRGB: 0xF2, 0xF0, 0xEA))
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .background(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(Color.black)
                .shadow(color: .black.opacity(scheme == .dark ? 0.36 : 0.16), radius: size * 0.12, y: size * 0.06)
        )
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(scheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.12), lineWidth: 1)
        )
    }

    private static let cachedIconImage: NSImage? = {
        if let url = Bundle.main.url(forResource: "AppIconPreview", withExtension: "png"),
           let img = NSImage(contentsOf: url) {
            return img
        }
        if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let img = NSImage(contentsOf: url) {
            return img
        }
        if let coreURL = PointeIconResources.previewURL,
           let img = NSImage(contentsOf: coreURL) {
            return img
        }
        return nil
    }()
}

/// Sleek `1× | 2× | 4×` cursor size segmented switcher with sliding capsule transition.
struct PointeSizeTierPicker: View {
    @Binding var selection: CursorSizeTier
    var compact: Bool = false

    @Environment(\.colorScheme) private var scheme
    @Namespace private var namespace

    var body: some View {
        HStack(spacing: compact ? 2 : 3) {
            ForEach(CursorSizeTier.allCases) { tier in
                let selected = selection == tier
                Button {
                    withAnimation(PointeTheme.snappySpring) {
                        selection = tier
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(tier.badgeLabel)
                            .font(.system(size: compact ? 11 : 11.5, weight: .bold))
                            .monospacedDigit()
                        if !compact {
                            Text(label(for: tier))
                                .font(.system(size: 11, weight: .medium))
                                .lineLimit(1)
                        }
                    }
                    .foregroundStyle(selected ? .primary : .secondary)
                    .padding(.horizontal, compact ? 9 : 10)
                    .padding(.vertical, compact ? 4 : 5)
                    .frame(maxWidth: compact ? .infinity : nil)
                    .background {
                        if selected {
                            Capsule()
                                .fill(PointeTheme.surfaceFill(scheme, elevated: true))
                                .overlay(Capsule().strokeBorder(PointeTheme.hairline(scheme), lineWidth: 1))
                                .matchedGeometryEffect(id: "cursorSizeTier", in: namespace)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("\(label(for: tier)) · \(tier.displayPoints) pt")
            }
        }
        .padding(3)
        .background(Capsule().fill(PointeTheme.subtleFill(scheme)))
    }

    private func label(for tier: CursorSizeTier) -> String {
        switch tier {
        case .standard: return L("size.standard")
        case .large: return L("size.large")
        case .giant: return L("size.giant")
        }
    }
}

/// Crisp vector template image drawn procedurally for the macOS menu bar (`NSStatusItem`).
enum PointeMenuBarIcon {
    private static let cachedActive: NSImage = buildImage(active: true)
    private static let cachedInactive: NSImage = buildImage(active: false)

    static func makeImage(active: Bool) -> NSImage {
        active ? cachedActive : cachedInactive
    }

    private static func buildImage(active: Bool) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: true) { _ in
            // Sleek sculpted cursor arrow
            let arrow = NSBezierPath()
            arrow.move(to: NSPoint(x: 3.2, y: 2.0))
            arrow.line(to: NSPoint(x: 3.2, y: 14.3))
            arrow.line(to: NSPoint(x: 6.4, y: 11.4))
            arrow.line(to: NSPoint(x: 8.6, y: 15.8))
            arrow.line(to: NSPoint(x: 10.6, y: 14.8))
            arrow.line(to: NSPoint(x: 8.4, y: 10.5))
            arrow.line(to: NSPoint(x: 12.6, y: 10.5))
            arrow.close()
            arrow.lineJoinStyle = .round

            NSColor.labelColor.withAlphaComponent(active ? 1.0 : 0.58).setFill()
            arrow.fill()

            // Crisp 4-point sparkle beside the tip when active
            if active {
                let cx: CGFloat = 14.0
                let cy: CGFloat = 4.6
                let outer: CGFloat = 2.6
                let inner: CGFloat = 0.72
                let star = NSBezierPath()
                for i in 0..<8 {
                    let angle = CGFloat(i) * .pi / 4.0 - .pi / 2.0
                    let r = i.isMultiple(of: 2) ? outer : inner
                    let pt = NSPoint(x: cx + cos(angle) * r, y: cy + sin(angle) * r)
                    if i == 0 { star.move(to: pt) } else { star.line(to: pt) }
                }
                star.close()
                NSColor.labelColor.setFill()
                star.fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}

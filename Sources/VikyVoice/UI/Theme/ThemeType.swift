import AppKit
import SwiftUI

enum TextRole: Hashable, Sendable {
    case windowTitle
    case sectionTitle
    case sidebarSection
    case sidebarItem
    case row
    case detail
    case control
    case caption
    case mono
    case timer
    case brandTitle
}

enum IconRole: Hashable, Sendable {
    case micro
    case badge
    case inline
    case inlineEmphasis
    case small
    case menu
    case control
    case notice
    case row
    case sidebar
    case feature
    case placeholder
    case emptyState
}

struct TextSpec: Sendable {
    let size: CGFloat
    let weight: Font.Weight
    let design: Font.Design
    let tracking: CGFloat
    let monospacedDigits: Bool

    init(
        size: CGFloat,
        weight: Font.Weight = .regular,
        design: Font.Design = .default,
        tracking: CGFloat = 0,
        monospacedDigits: Bool = false
    ) {
        self.size = size
        self.weight = weight
        self.design = design
        self.tracking = tracking
        self.monospacedDigits = monospacedDigits
    }

    var font: Font {
        let base = Font.system(size: size, weight: weight, design: design)
        return monospacedDigits ? base.monospacedDigit() : base
    }

    var nsFont: NSFont {
        let nsWeight: NSFont.Weight =
            switch weight {
            case .ultraLight: .ultraLight
            case .thin: .thin
            case .light: .light
            case .regular: .regular
            case .medium: .medium
            case .semibold: .semibold
            case .bold: .bold
            case .heavy: .heavy
            case .black: .black
            default: .regular
            }
        switch design {
        case .monospaced:
            return NSFont.monospacedSystemFont(ofSize: size, weight: nsWeight)
        case .rounded:
            let base = NSFont.systemFont(ofSize: size, weight: nsWeight)
            if let descriptor = base.fontDescriptor.withDesign(.rounded),
                let rounded = NSFont(descriptor: descriptor, size: size)
            {
                return rounded
            }
            return base
        case .serif:
            let base = NSFont.systemFont(ofSize: size, weight: nsWeight)
            if let descriptor = base.fontDescriptor.withDesign(.serif),
                let serif = NSFont(descriptor: descriptor, size: size)
            {
                return serif
            }
            return base
        default:
            return monospacedDigits
                ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: nsWeight)
                : NSFont.systemFont(ofSize: size, weight: nsWeight)
        }
    }
}

struct ThemeType: Sendable {
    let windowTitle: TextSpec
    let sectionTitle: TextSpec
    let sidebarSection: TextSpec
    let sidebarItem: TextSpec
    let row: TextSpec
    let detail: TextSpec
    let control: TextSpec
    let caption: TextSpec
    let mono: TextSpec
    let timer: TextSpec
    let brandTitle: TextSpec

    func spec(for role: TextRole) -> TextSpec {
        switch role {
        case .windowTitle: windowTitle
        case .sectionTitle: sectionTitle
        case .sidebarSection: sidebarSection
        case .sidebarItem: sidebarItem
        case .row: row
        case .detail: detail
        case .control: control
        case .caption: caption
        case .mono: mono
        case .timer: timer
        case .brandTitle: brandTitle
        }
    }

    func iconFont(for role: IconRole, themeID: AppTheme) -> Font {
        switch role {
        case .micro: .system(size: 9, weight: .semibold)
        case .badge: .system(size: 10, weight: .semibold)
        case .inline: .system(size: 11, weight: .medium)
        case .inlineEmphasis: .system(size: 11, weight: .semibold)
        case .small: .system(size: 12)
        case .menu: .system(size: 12, weight: .medium)
        case .control: .system(size: 12, weight: .semibold)
        case .notice: .system(size: 13, weight: .semibold)
        case .row: .system(size: 14, weight: .semibold)
        case .sidebar: .system(size: themeID == .folio ? 14.5 : 14, weight: .medium)
        case .feature: .system(size: 18)
        case .placeholder: .system(size: 30, weight: .light)
        case .emptyState: .system(size: 32, weight: .light)
        }
    }

    func displayTimerFont(size: CGFloat, themeID: AppTheme) -> Font {
        Font.system(size: size, weight: .semibold, design: themeID == .folio ? .rounded : .default).monospacedDigit()
    }

    func transcriptFont(size: CGFloat) -> Font {
        Font.system(size: size)
    }

    static let folio = ThemeType(
        windowTitle: TextSpec(size: 30, weight: .bold, design: .rounded, tracking: -1.0),
        sectionTitle: TextSpec(size: 24, weight: .bold, design: .rounded, tracking: -0.8),
        sidebarSection: TextSpec(size: 14, weight: .semibold, design: .rounded, tracking: 0),
        sidebarItem: TextSpec(size: 14.5, weight: .semibold, design: .default, tracking: -0.2),
        row: TextSpec(size: 15.5, weight: .medium, design: .default, tracking: -0.22),
        detail: TextSpec(size: 13, weight: .regular, design: .default, tracking: 0),
        control: TextSpec(size: 14, weight: .semibold, design: .default, tracking: -0.22),
        caption: TextSpec(size: 12, weight: .medium, design: .default, tracking: 0),
        mono: TextSpec(size: 12.5, weight: .medium, design: .monospaced, tracking: 0),
        timer: TextSpec(size: 15, weight: .semibold, design: .default, tracking: 0, monospacedDigits: true),
        brandTitle: TextSpec(size: 17, weight: .bold, design: .rounded, tracking: -0.5)
    )

    static let prism = ThemeType(
        windowTitle: TextSpec(size: 23, weight: .bold, design: .default, tracking: -0.69),
        sectionTitle: TextSpec(size: 15, weight: .semibold, design: .default, tracking: -0.27),
        sidebarSection: TextSpec(size: 12, weight: .semibold, design: .default, tracking: 0),
        sidebarItem: TextSpec(size: 14, weight: .medium, design: .default, tracking: -0.17),
        row: TextSpec(size: 14.5, weight: .medium, design: .default, tracking: -0.17),
        detail: TextSpec(size: 13, weight: .regular, design: .default, tracking: 0),
        control: TextSpec(size: 13.5, weight: .medium, design: .default, tracking: -0.17),
        caption: TextSpec(size: 12, weight: .medium, design: .default, tracking: 0),
        mono: TextSpec(size: 12, weight: .medium, design: .monospaced, tracking: 0),
        timer: TextSpec(size: 14, weight: .semibold, design: .default, tracking: 0, monospacedDigits: true),
        brandTitle: TextSpec(size: 15, weight: .bold, design: .default, tracking: -0.4)
    )
}

private struct TextRoleModifier: ViewModifier {
    @Environment(\.theme) private var theme
    let role: TextRole

    func body(content: Content) -> some View {
        let spec = theme.type.spec(for: role)
        content
            .font(spec.font)
            .tracking(spec.tracking)
    }
}

private struct IconRoleModifier: ViewModifier {
    @Environment(\.theme) private var theme
    let role: IconRole

    func body(content: Content) -> some View {
        content.font(theme.type.iconFont(for: role, themeID: theme.id))
    }
}

private struct DisplayTimerFontModifier: ViewModifier {
    @Environment(\.theme) private var theme
    let size: CGFloat

    func body(content: Content) -> some View {
        content.font(theme.type.displayTimerFont(size: size, themeID: theme.id))
    }
}

private struct TranscriptFontModifier: ViewModifier {
    @Environment(\.theme) private var theme
    let size: CGFloat

    func body(content: Content) -> some View {
        content.font(theme.type.transcriptFont(size: size))
    }
}

extension View {
    func textRole(_ role: TextRole) -> some View {
        modifier(TextRoleModifier(role: role))
    }

    func iconRole(_ role: IconRole) -> some View {
        modifier(IconRoleModifier(role: role))
    }

    func displayTimerFont(size: CGFloat) -> some View {
        modifier(DisplayTimerFontModifier(size: size))
    }

    func transcriptFont(size: CGFloat) -> some View {
        modifier(TranscriptFontModifier(size: size))
    }
}

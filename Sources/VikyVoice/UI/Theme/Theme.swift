import AppKit
import SwiftUI

struct Theme: Equatable, Sendable {
    let colors: ThemeColors
    let palette: ThemePalette
    let type: ThemeType
    let metrics: ThemeMetrics
    let motion: ThemeMotion

    var id: AppTheme { colors.theme }

    static func == (lhs: Theme, rhs: Theme) -> Bool {
        lhs.colors == rhs.colors
    }

    static let folio = Theme.named(.lilac)
    static let prism = Theme.named(.dusk)

    static func named(_ colors: ThemeColors) -> Theme {
        let palette = ThemePalette.named(colors)
        return switch colors.theme {
        case .folio: Theme(colors: colors, palette: palette, type: .folio, metrics: .folio, motion: .folio)
        case .prism: Theme(colors: colors, palette: palette, type: .prism, metrics: .prism, motion: .prism)
        }
    }

    static func named(_ id: AppTheme) -> Theme { named(id.defaultColors) }

    func color(_ role: InkRole, for scheme: ColorScheme) -> Color {
        Color(palette.ink(role, for: scheme))
    }

    func color(_ role: FillRole, for scheme: ColorScheme) -> Color {
        Color(palette.fill(role, for: scheme))
    }

    func nsColor(_ role: InkRole, for appearance: NSAppearance?) -> NSColor {
        let resolved = palette.pair(for: role).resolved(for: appearance)
        return NSColor(
            srgbRed: CGFloat(resolved.red),
            green: CGFloat(resolved.green),
            blue: CGFloat(resolved.blue),
            alpha: CGFloat(resolved.opacity)
        )
    }

    func nsColor(_ role: FillRole, for appearance: NSAppearance?) -> NSColor {
        let resolved = palette.pair(for: role).resolved(for: appearance)
        return NSColor(
            srgbRed: CGFloat(resolved.red),
            green: CGFloat(resolved.green),
            blue: CGFloat(resolved.blue),
            alpha: CGFloat(resolved.opacity)
        )
    }
}

extension Color.Resolved {
    var swiftUIColor: Color { Color(self) }

    var cgColorValue: CGColor {
        CGColor(
            srgbRed: CGFloat(red),
            green: CGFloat(green),
            blue: CGFloat(blue),
            alpha: CGFloat(opacity)
        )
    }
}

extension EnvironmentValues {
    @Entry var theme: Theme = .folio
}

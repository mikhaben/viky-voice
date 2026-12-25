import AppKit
import SwiftUI

enum ThemeAppearance {
    @MainActor
    static func apply(_ mode: AppearanceMode? = nil) {
        let active = mode ?? SettingsPreferences.appearanceMode
        if let app = NSApp {
            let target = active.appearance
            if app.appearance?.name != target?.name {
                app.appearance = target
            }
            for window in app.windows where window.isVisible {
                window.viewsNeedDisplay = true
                window.invalidateShadow()
            }
            DispatchQueue.main.async {
                for window in NSApp?.windows ?? [] where window.isVisible {
                    window.invalidateShadow()
                }
            }
        }
        StatusWidgetController.shared.refreshTheme()
    }
}

extension EnvironmentValues {
    @Entry var panePadding = EdgeInsets(top: 15, leading: 16, bottom: 16, trailing: 16)
}

private struct ThemeRootModifier: ViewModifier {
    @AppStorage(SettingsKeys.appTheme) private var appTheme = SettingsDefaults.appTheme
    @AppStorage(SettingsKeys.folioColors) private var folioColorsRaw = SettingsDefaults.folioColors.rawValue
    @AppStorage(SettingsKeys.prismColors) private var prismColorsRaw = SettingsDefaults.prismColors.rawValue
    @AppStorage(SettingsKeys.appearanceMode) private var appearanceMode = SettingsDefaults.appearanceMode
    @Environment(\.colorScheme) private var systemColorScheme

    private var activeColors: ThemeColors {
        let raw = appTheme == .folio ? folioColorsRaw : prismColorsRaw
        if let stored = ThemeColors(rawValue: raw), stored.theme == appTheme {
            return stored
        }
        return appTheme.defaultColors
    }

    private var theme: Theme { Theme.named(activeColors) }

    private var resolvedScheme: ColorScheme {
        appearanceMode.colorScheme ?? systemColorScheme
    }

    func body(content: Content) -> some View {
        let tintColor: Color =
            switch appTheme {
            case .folio: theme.color(.accent, for: resolvedScheme)
            case .prism: theme.color(.accentFill, for: resolvedScheme)
            }
        content
            .environment(\.theme, theme)
            .environment(\.colorScheme, resolvedScheme)
            .tint(tintColor)
            .onAppear { ThemeAppearance.apply(appearanceMode) }
            .onChange(of: appearanceMode) { _, updated in ThemeAppearance.apply(updated) }
            .onChange(of: appTheme) { _, _ in ThemeAppearance.apply(appearanceMode) }
            .onChange(of: folioColorsRaw) { _, _ in ThemeAppearance.apply(appearanceMode) }
            .onChange(of: prismColorsRaw) { _, _ in ThemeAppearance.apply(appearanceMode) }
            .onChange(of: systemColorScheme) { _, _ in ThemeAppearance.apply(appearanceMode) }
    }
}

private struct FixedThemeModifier: ViewModifier {
    let theme: Theme
    let forcedScheme: ColorScheme?
    @Environment(\.colorScheme) private var systemColorScheme

    private var resolvedScheme: ColorScheme {
        forcedScheme ?? systemColorScheme
    }

    func body(content: Content) -> some View {
        let tintColor: Color =
            switch theme.id {
            case .folio: theme.color(.accent, for: resolvedScheme)
            case .prism: theme.color(.accentFill, for: resolvedScheme)
            }
        content
            .environment(\.theme, theme)
            .environment(\.colorScheme, resolvedScheme)
            .tint(tintColor)
    }
}

extension View {
    func themed() -> some View {
        modifier(ThemeRootModifier())
    }

    func themed(_ theme: Theme, colorScheme: ColorScheme? = nil) -> some View {
        modifier(FixedThemeModifier(theme: theme, forcedScheme: colorScheme))
    }
}

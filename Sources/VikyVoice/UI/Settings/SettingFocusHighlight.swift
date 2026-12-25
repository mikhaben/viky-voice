import SwiftUI

extension EnvironmentValues {
    @Entry var windowManager: WindowManager? = nil
}

private struct SettingFocusHighlight: ViewModifier {
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.windowManager) private var windowManager
    @Environment(\.pageVisibility) private var pageVisibility
    let focus: SettingFocus
    @State private var holder = PageDataFeedHolder<Bool>()

    func body(content: Content) -> some View {
        let manager = windowManager ?? .shared
        let feed = holder.resolve(
            visibility: pageVisibility,
            read: { manager.highlightedSetting == focus }
        )
        let isFocused = feed.value
        let accent = theme.color(.accentFill, for: colorScheme)
        let shape = RoundedRectangle(cornerRadius: theme.metrics.controlRadius, style: .continuous)
        content
            .background(accent.opacity(isFocused && !reduceMotion ? 0.16 : 0), in: shape)
            .overlay {
                shape
                    .strokeBorder(accent.opacity(isFocused ? 0.85 : 0), lineWidth: 1.5)
                    .allowsHitTesting(false)
            }
            .animation(theme.motion.animation(.reveal, reduceMotion: reduceMotion), value: isFocused)
            .id(focus)
            .onDisappear { holder.stop() }
    }
}

extension View {
    func settingFocus(_ focus: SettingFocus) -> some View {
        modifier(SettingFocusHighlight(focus: focus))
    }
}

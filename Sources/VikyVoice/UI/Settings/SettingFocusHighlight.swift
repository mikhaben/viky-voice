import SwiftUI

private struct SettingFocusHighlight: ViewModifier {
    let focus: SettingFocus
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    func body(content: Content) -> some View {
        let isFocused = WindowManager.shared.highlightedSetting == focus
        content
            .background(Color.csVoice.opacity(isFocused && !reducesMotion ? 0.22 : 0))
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.csVoice.opacity(isFocused ? 0.8 : 0), lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .animation(reducesMotion ? nil : .easeOut(duration: isFocused ? 0.15 : 0.6), value: isFocused)
            .id(focus)
    }
}

extension View {
    func settingFocus(_ focus: SettingFocus) -> some View { modifier(SettingFocusHighlight(focus: focus)) }
}

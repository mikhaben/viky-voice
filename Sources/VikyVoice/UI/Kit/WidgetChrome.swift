import AppKit
import SwiftUI

extension View {
    func widgetGlassChrome(
        radius: CGFloat = 15,
        tintGradient: LinearGradient? = nil,
        borderColor: Color? = nil,
        borderLineWidth: CGFloat = 2,
        widgetTheme: WidgetTheme? = nil,
        radiusForSize: (@Sendable (CGSize) -> CGFloat)? = nil
    ) -> some View {
        let shape = WidgetChromeShape(fixed: radius, live: radiusForSize)
        let glassTint = widgetTheme.map { WidgetTheme.color($0.chrome.glassTint) } ?? WidgetTheme.prismGlassTint
        let defaultBorder = widgetTheme.map { WidgetTheme.color($0.chrome.border) } ?? WidgetTheme.prismBorder
        let topHighlight =
            widgetTheme.map { WidgetTheme.color($0.chrome.topHighlight) } ?? Color.white.opacity(0.14)
        return
            self
            .background {
                VisualEffectBackground(radius: radius)
                    .overlay(glassTint)
                    .overlay { tintGradient }
            }
            .overlay {
                shape.stroke(borderColor ?? defaultBorder, lineWidth: borderLineWidth)
            }
            .overlay(alignment: .top) {
                shape.stroke(
                    LinearGradient(
                        colors: [topHighlight, .clear], startPoint: .top, endPoint: .bottom),
                    lineWidth: 2
                )
                .mask(LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .center))
            }
            .clipShape(shape)
    }
}

struct WidgetChromeShape: Shape {
    let fixed: CGFloat
    let live: (@Sendable (CGSize) -> CGFloat)?

    func path(in rect: CGRect) -> Path {
        RoundedRectangle(cornerRadius: live?(rect.size) ?? fixed, style: .continuous).path(in: rect)
    }
}

struct WidgetGhostIconButton: View {
    @Environment(\.widgetTheme) private var widgetTheme
    let systemName: String
    var tint: Color? = nil
    var hoverTint: Color? = nil
    let action: () -> Void
    @State private var hovering = false

    private var foreground: Color {
        let normal = WidgetTheme.color(widgetTheme.chrome.dismissForeground)
        let active = WidgetTheme.color(widgetTheme.chrome.dismissHoverForeground)
        return tint ?? (hovering ? (hoverTint ?? active) : normal)
    }
    private var fill: Color {
        hovering ? (hoverTint?.opacity(0.15) ?? WidgetTheme.color(widgetTheme.chrome.dismissHoverFill)) : .clear
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(foreground)
                .frame(width: 22, height: 22)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(fill))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerOnHover { hovering = $0 }
        .animation(.easeInOut(duration: 0.12), value: hovering)
    }
}

struct WidgetCopyConfirmingButton<Content: View>: View {
    @ViewBuilder var content: (_ isConfirming: Bool, _ trigger: @escaping () -> Void) -> Content
    @State private var clickCount = 0

    var body: some View {
        content(clickCount > 0) { clickCount += 1 }
            .task(id: clickCount) {
                guard clickCount > 0 else { return }
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                clickCount = 0
            }
    }
}

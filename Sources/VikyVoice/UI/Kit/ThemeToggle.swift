import SwiftUI

struct ThemeToggle: View {
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.settingRowLabel) private var rowLabel
    @Binding var isOn: Bool
    var label: String = ""
    var identifier: String?
    @State private var hovering = false

    var body: some View {
        let width = theme.metrics.switchWidth
        let height = theme.metrics.switchHeight
        let inset: CGFloat = theme.id == .folio ? 3 : 2
        let knobSize = height - inset * 2
        let travel = width - knobSize - inset * 2

        let effectiveLabel = label.isEmpty ? rowLabel : label

        Button {
            withAnimation(theme.motion.animation(.toggle, reduceMotion: reduceMotion)) {
                isOn.toggle()
            }
        } label: {
            ZStack(alignment: .leading) {
                track()
                knob(size: knobSize)
                    .offset(x: inset + (isOn ? travel : 0))
            }
            .frame(width: width, height: height)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .controlProbe(
            identifier: identifier,
            label: effectiveLabel,
            role: .checkBox,
            value: isOn ? "On" : "Off"
        )
        .opacity(isEnabled ? 1 : 0.48)
        .pointerOnHover { hovering = $0 }
        .animation(theme.motion.animation(.quick, reduceMotion: reduceMotion), value: hovering)
        .animation(theme.motion.animation(.toggle, reduceMotion: reduceMotion), value: isOn)
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(.isButton)
        .modifier(OptionalAccessibilityLabel(label: label))
    }

    @ViewBuilder
    private func track() -> some View {
        let shape = Capsule()
        let fillRole: FillRole =
            if isOn {
                .trackOn
            } else {
                hovering && isEnabled ? .trackOffHover : .trackOff
            }

        switch theme.id {
        case .folio:
            shape
                .fill(.fill(fillRole))
                .overlay {
                    shape.fill(
                        LinearGradient(
                            colors: [
                                theme.color(.shadow, for: colorScheme).opacity(isOn ? 0.5 : 0.72),
                                .clear,
                            ],
                            startPoint: .top,
                            endPoint: UnitPoint(x: 0.5, y: 0.48)
                        )
                    )
                }
                .overlay {
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [
                                theme.color(.shadow, for: colorScheme).opacity(0.65),
                                .clear,
                                theme.color(.topHighlight, for: colorScheme),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 1.2
                    )
                }
        case .prism:
            shape
                .fill(.fill(fillRole))
                .shadow(
                    color: isOn ? theme.color(.accentFill, for: colorScheme).opacity(0.38) : .clear,
                    radius: isOn ? 8 : 0,
                    x: 0,
                    y: 0
                )
                .overlay {
                    shape.strokeBorder(
                        theme.color(isOn ? .topHighlight : .divider, for: colorScheme),
                        lineWidth: 1
                    )
                }
        }
    }

    @ViewBuilder
    private func knob(size: CGFloat) -> some View {
        Circle()
            .fill(.fill(isOn ? .thumbOn : .thumb))
            .frame(width: size, height: size)
            .shadow(
                color: theme.color(.shadow, for: colorScheme).opacity(theme.id == .folio ? 0.55 : 0.45),
                radius: 2.5,
                x: 0,
                y: 1.5
            )
    }
}

private struct OptionalAccessibilityLabel: ViewModifier {
    let label: String

    func body(content: Content) -> some View {
        if label.isEmpty {
            content
        } else {
            content.accessibilityLabel(label)
        }
    }
}

import SwiftUI

struct SegmentedControl<Value: Hashable>: View {
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let options: [(String, Value)]
    @Binding var selection: Value
    var idPrefix: String?

    var body: some View {
        let outerRadius: CGFloat = theme.id == .folio ? 18 : 12
        let shape = RoundedRectangle(cornerRadius: outerRadius, style: .continuous)
        HStack(spacing: 2) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                SegmentItem(
                    label: option.0,
                    isSelected: option.1 == selection,
                    identifier: idPrefix.map { "\($0)-\(option.0.lowercased())" }
                ) {
                    withAnimation(theme.motion.animation(.toggle, reduceMotion: reduceMotion)) {
                        selection = option.1
                    }
                }
            }
        }
        .padding(4)
        .background { containerBackground(shape: shape) }
        .opacity(isEnabled ? 1 : 0.45)
    }

    @ViewBuilder
    private func containerBackground(shape: RoundedRectangle) -> some View {
        switch theme.id {
        case .folio:
            shape
                .fill(.fill(.well))
                .overlay {
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [
                                theme.color(.bottomEdge, for: colorScheme),
                                theme.color(.topHighlight, for: colorScheme),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 1
                    )
                }
        case .prism:
            shape
                .fill(.fill(.control))
                .overlay { shape.strokeBorder(.fill(.divider), lineWidth: 1) }
        }
    }
}

private struct SegmentItem: View {
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let label: String
    let isSelected: Bool
    let identifier: String?
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let radius: CGFloat = theme.id == .folio ? 14 : 9
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let button = Button(action: action) {
            Text(label)
                .textRole(.control)
                .lineLimit(1)
                .foregroundStyle(foreground)
                .padding(.horizontal, theme.id == .folio ? 16 : 13)
                .frame(minHeight: theme.id == .folio ? 31 : 28)
                .fixedSize(horizontal: true, vertical: false)
                .background { itemBackground(shape: shape) }
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .pointerOnHover { hovering = $0 }
        .animation(theme.motion.animation(.quick, reduceMotion: reduceMotion), value: hovering)
        .animation(theme.motion.animation(.quick, reduceMotion: reduceMotion), value: isSelected)
        .accessibilityAddTraits(isSelected ? .isSelected : [])

        if let identifier {
            button.accessibilityIdentifier(identifier)
        } else {
            button
        }
    }

    private var foreground: Color {
        if isSelected {
            return theme.color(.onAccent, for: colorScheme)
        }
        return switch theme.id {
        case .folio: theme.color(.accent, for: colorScheme)
        case .prism: theme.color(.label, for: colorScheme)
        }
    }

    @ViewBuilder
    private func itemBackground(shape: RoundedRectangle) -> some View {
        if isSelected {
            switch theme.id {
            case .folio:
                shape
                    .fill(.fill(.selected))
                    .shadow(color: theme.color(.shadow, for: colorScheme), radius: 5, x: 0, y: 2)
                    .overlay {
                        shape.strokeBorder(
                            LinearGradient(
                                colors: [
                                    theme.color(.topHighlight, for: colorScheme),
                                    theme.color(.bottomEdge, for: colorScheme),
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 1
                        )
                    }
            case .prism:
                shape
                    .fill(.fill(.accentFill))
                    .overlay { shape.strokeBorder(.fill(.topHighlight), lineWidth: 1) }
            }
        } else if hovering {
            shape.fill(theme.id == .folio ? .fill(.sidebarHover) : .fill(.controlHover))
        } else {
            Color.clear
        }
    }
}

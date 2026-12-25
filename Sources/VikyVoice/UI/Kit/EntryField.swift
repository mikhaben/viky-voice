import SwiftUI

struct EntryField: View {
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let placeholder: String
    @Binding var text: String
    var isSecure = false
    var leadingIcon: String?
    var width: CGFloat?
    var clearable = false
    var trailingAligned = false
    var onFocusChange: ((Bool) -> Void)?
    var onCommit: (() -> Void)?
    var onClear: (() -> Void)?

    @State private var isRevealed = false
    @State private var hovering = false
    @FocusState private var isFocused: Bool

    private var prompt: Text {
        Text(placeholder).foregroundStyle(.ink(.label))
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.metrics.fieldRadius, style: .continuous)
        HStack(spacing: 6) {
            HStack(spacing: 8) {
                if let leadingIcon {
                    Image(systemName: leadingIcon)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.ink(.faint))
                }
                Group {
                    if isSecure && !isRevealed {
                        SecureField(placeholder, text: $text, prompt: prompt)
                    } else {
                        TextField(placeholder, text: $text, prompt: prompt)
                    }
                }
                .textFieldStyle(.plain)
                .multilineTextAlignment(trailingAligned && leadingIcon == nil ? .trailing : .leading)
                .textRole(.control)
                .fontWeight(text.isEmpty ? .regular : nil)
                .foregroundStyle(.ink(.title))
                .focused($isFocused)
                .onSubmit { onCommit?() }
                .onChange(of: isFocused) { _, focused in onFocusChange?(focused) }
            }
            .padding(.horizontal, theme.id == .folio ? 14 : 12)
            .frame(width: width, height: theme.metrics.fieldHeight)
            .background {
                fieldBackground(shape: shape)
            }
            .overlay {
                if isFocused {
                    shape.strokeBorder(.fill(.focusRing), lineWidth: 2)
                } else {
                    shape.strokeBorder(
                        theme.color(hovering ? .rim : .divider, for: colorScheme),
                        lineWidth: 1
                    )
                }
            }
            .onHover { hovering = $0 }
            .opacity(isEnabled ? 1 : 0.45)
            .animation(theme.motion.animation(.quick, reduceMotion: reduceMotion), value: isFocused)
            .animation(theme.motion.animation(.quick, reduceMotion: reduceMotion), value: hovering)

            if isSecure {
                IconButton(
                    systemName: isRevealed ? "eye.slash" : "eye",
                    accessibilityLabel: isRevealed ? "Hide value" : "Show value",
                    size: 32,
                    iconSize: 13
                ) {
                    let wasFocused = isFocused
                    isRevealed.toggle()
                    if wasFocused { isFocused = true }
                }
                .help(isRevealed ? "Hide" : "Show")
            }
            if clearable && !text.isEmpty {
                IconButton(
                    systemName: "xmark",
                    accessibilityLabel: "Clear",
                    size: 32,
                    iconSize: 12,
                    hoverTint: .danger
                ) {
                    if let onClear {
                        onClear()
                    } else {
                        text = ""
                        onCommit?()
                    }
                }
                .help("Clear")
            }
        }
        .onPageHidden {
            if isRevealed { isRevealed = false }
        }
    }

    @ViewBuilder
    private func fieldBackground(shape: RoundedRectangle) -> some View {
        switch theme.id {
        case .folio:
            shape
                .fill(.fill(.well))
                .overlay {
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [theme.color(.bottomEdge, for: colorScheme), .clear],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 1.5
                    )
                }
        case .prism:
            shape.fill(.fill(.well))
        }
    }
}

import SwiftUI

struct TileStyle: ButtonStyle {
    let isSelected: Bool
    var radius: CGFloat = 10

    func makeBody(configuration: Configuration) -> some View {
        HoverReader { isHovering in
            let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
            configuration.label
                .foregroundStyle(.primary.opacity(isSelected || isHovering ? 1 : 0.8))
                .background {
                    shape.fill(.primary.opacity(isSelected ? 0.16 : isHovering ? 0.11 : 0.065))
                }
                .overlay {
                    shape.strokeBorder(.primary.opacity(isSelected ? 0.34 : 0.06), lineWidth: 1)
                }
                .opacity(configuration.isPressed ? 0.7 : 1)
                .contentShape(shape)
        }
    }
}

struct StopStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        HoverReader { isHovering in
            configuration.label
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .frame(height: 34)
                .background {
                    Capsule().fill(WidgetCardMetrics.stop).brightness(isHovering ? 0.07 : 0)
                }
                .opacity(configuration.isPressed ? 0.7 : 1)
                .contentShape(.capsule)
        }
    }
}

struct QuietTextStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        HoverReader { isHovering in
            configuration.label
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(isHovering ? .primary : .secondary)
                .padding(.horizontal, 12)
                .frame(height: 28)
                .contentShape(.rect)
        }
    }
}

private struct HoverReader<Content: View>: View {
    @ViewBuilder let content: (Bool) -> Content
    @State private var isHovering = false

    var body: some View {
        content(isHovering)
            .onHover { isHovering = $0 }
            .animation(.easeOut(duration: 0.12), value: isHovering)
    }
}

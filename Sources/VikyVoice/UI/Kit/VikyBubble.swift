import SwiftUI

struct VikyBubble: View {
    static let ringParts = 7

    @Environment(\.stage) private var stage
    let style: WidgetStyle
    let state: WidgetVisualState
    let diameter: CGFloat
    let litParts: Int?
    var microphoneLevel: (@MainActor () -> Float)?

    var body: some View {
        let widget = widgetSize
        Circle()
            .fill(stage[.card])
            .overlay { Circle().strokeBorder(stage[.rim], lineWidth: 1) }
            .shadow(color: stage[.shadow], radius: diameter * 0.12, y: diameter * 0.09)
            .overlay {
                WidgetPreview(style: style, state: state, microphoneLevel: microphoneLevel)
                    .frame(width: widget.width, height: widget.height)
                    .clipShape(
                        Circle().size(width: diameter, height: diameter).offset(
                            x: (widget.width - diameter) / 2, y: (widget.height - diameter) / 2))
            }
            .frame(width: diameter, height: diameter)
            .overlay { ring.padding(-diameter * 0.065) }
            .accessibilityHidden(true)
    }

    private var widgetSize: CGSize {
        let size = style.widgetSize
        if size.width > size.height {
            return CGSize(width: diameter * 0.84, height: diameter * 0.84 * size.height / size.width)
        }
        return CGSize(width: diameter * 0.88, height: diameter * 0.88)
    }

    private var ring: some View {
        let width = diameter * 0.023
        return ZStack {
            ForEach(0..<Self.ringParts, id: \.self) { index in
                let start = Double(index) / Double(Self.ringParts)
                Circle()
                    .trim(from: start + 0.011, to: start + 1 / Double(Self.ringParts) - 0.011)
                    .stroke(
                        stage[.ink].opacity(index < litParts ?? 0 ? 1 : 0.17),
                        style: StrokeStyle(lineWidth: width, lineCap: .round))
            }
        }
        .rotationEffect(.degrees(-90))
        .opacity(litParts == nil ? 0 : 1)
    }
}

import SwiftUI

struct StageButton: View {
    enum Kind {
        case primary
        case soft
        case link
        case answer
    }

    @Environment(\.stage) private var stage
    @Environment(\.stageUnit) private var unit
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let title: String
    let kind: Kind
    var icon: String?
    let action: () -> Void
    @State private var hovering = false

    init(_ title: String, kind: Kind = .primary, icon: String? = nil, action: @escaping () -> Void) {
        self.title = title
        self.kind = kind
        self.icon = icon
        self.action = action
    }

    var body: some View {
        let button = Button(action: action) { label }
            .buttonStyle(StagePressStyle())
            .controlProbe(label: title, role: .button)
            .opacity(isEnabled ? 1 : 0.5)
            .pointerOnHover { hovering = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: hovering)
        if kind == .primary {
            button.keyboardShortcut(.defaultAction)
        } else {
            button
        }
    }

    @ViewBuilder
    private var label: some View {
        switch kind {
        case .primary:
            Text(title)
                .stageText(.button)
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(stage[.onFill])
                .padding(.horizontal, 32 * unit)
                .frame(minHeight: 58 * unit)
                .background {
                    Capsule()
                        .fill(stage[.fill])
                        .brightness(hovering && isEnabled ? 0.06 : 0)
                        .shadow(color: stage[.shadow], radius: 5, y: 3)
                }
                .contentShape(Capsule())
        case .soft:
            HStack(spacing: 8 * unit) {
                if let icon { Image(systemName: icon).imageScale(.small) }
                Text(title).lineLimit(1).fixedSize()
            }
            .stageText(.answerLink)
            .foregroundStyle(stage[.cardInk])
            .padding(.horizontal, 22 * unit)
            .frame(minHeight: 58 * unit)
            .background {
                Capsule()
                    .fill(stage[hovering && isEnabled ? .cardControl : .card])
                    .overlay { Capsule().strokeBorder(stage[.rim], lineWidth: 1) }
                    .shadow(color: stage[.shadow], radius: 5, y: 3)
            }
            .contentShape(Capsule())
        case .link, .answer:
            HStack(spacing: 7 * unit) {
                if let icon { Image(systemName: icon).imageScale(.small) }
                Text(title).underline(hovering).lineLimit(1).fixedSize()
            }
            .stageText(kind == .link ? .link : .answerLink)
            .foregroundStyle(stage[hovering ? .ink : .label])
            .frame(minHeight: 32 * unit)
            .contentShape(Rectangle())
        }
    }
}

private struct StagePressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.985 : 1)
            .opacity(configuration.isPressed ? 0.88 : 1)
    }
}

struct StageCloseButton: View {
    @Environment(\.stage) private var stage
    @Environment(\.stageUnit) private var unit
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(stage[hovering ? .danger : .ink])
                .frame(width: 36, height: 36)
                .background(stage[hovering ? .controlHover : .control], in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(StagePressStyle())
        .controlProbe(label: "Close", role: .button)
        .pointerOnHover { hovering = $0 }
        .accessibilityLabel("Close")
        .help("Close")
    }
}

struct StageKeycaps: View {
    @Environment(\.stage) private var stage
    @Environment(\.stageUnit) private var unit
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let caps: [String]
    let isPressed: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9 * unit) {
                ForEach(Array(caps.enumerated()), id: \.offset) { _, cap in keycap(cap) }
            }
            .padding(.bottom, 6 * unit)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .controlProbe(label: "Dictation keys", role: .button, value: isPressed ? "Listening" : "Ready")
        .pointerOnHover()
        .animation(reduceMotion ? nil : .easeOut(duration: 0.09), value: isPressed)
        .accessibilityLabel(isPressed ? "Stop dictating" : "Start dictating")
        .accessibilityValue(caps.joined(separator: " "))
    }

    private func keycap(_ cap: String) -> some View {
        let side = 76 * unit
        let isWide = cap.count > 2
        let shape = RoundedRectangle(cornerRadius: side * 0.27, style: .continuous)
        return Text(cap)
            .stageText(isWide ? .spaceKey : .keycap)
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(stage[isPressed ? .onFill : .cardInk])
            .padding(.horizontal, side * 0.2)
            .frame(minWidth: isWide ? side * 2.9 : side, minHeight: side)
            .background {
                shape
                    .fill(stage[isPressed ? .fill : .card])
                    .overlay { shape.strokeBorder(stage[.rim], lineWidth: 1) }
                    .background {
                        shape
                            .fill(stage[isPressed ? .fill : .card])
                            .overlay { shape.fill(stage[.cardInk].opacity(isPressed ? 0 : 0.2)) }
                            .offset(y: (isPressed ? 1 : 6) * unit)
                    }
                    .shadow(color: stage[.shadow], radius: 8 * unit, y: 8 * unit)
            }
            .offset(y: isPressed ? 5 * unit : 0)
    }
}

struct StageChips<Value: Hashable>: View {
    @Environment(\.stageUnit) private var unit
    let label: String
    let options: [(title: String, value: Value)]
    @Binding var selection: Value

    var body: some View {
        HStack(spacing: 8 * unit) {
            ForEach(options, id: \.value) { option in
                StageChip(title: option.title, isSelected: option.value == selection) { selection = option.value }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}

private struct StageChip: View {
    @Environment(\.stage) private var stage
    @Environment(\.stageUnit) private var unit
    let title: String
    let isSelected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .stageText(.chip)
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(stage[isSelected ? .onFill : .ink])
                .padding(.horizontal, 24 * unit)
                .frame(height: 52 * unit)
                .background(stage[isSelected ? .fill : hovering ? .controlHover : .control], in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(StagePressStyle())
        .controlProbe(label: title, role: .radioButton, value: isSelected ? "Selected" : nil)
        .pointerOnHover { hovering = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

struct StageTells<Value: Hashable>: View {
    @Environment(\.stage) private var stage
    @Environment(\.stageUnit) private var unit
    let lead: String
    let options: [(title: String, value: Value)]
    @Binding var selection: Value

    var body: some View {
        StageFlow(spacing: 13 * unit, lineSpacing: 6 * unit) {
            ForEach(Array(lead.split(separator: " ").enumerated()), id: \.offset) { _, part in
                word(String(part))
            }
            ForEach(Array(options.enumerated()), id: \.element.value) { index, option in
                if index == options.count - 1 { word("and") }
                StageTell(
                    title: option.title, trailing: Self.trailing(index, of: options.count),
                    isSelected: option.value == selection
                ) { selection = option.value }
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func word(_ text: String) -> some View {
        Text(text).stageText(.tells).foregroundStyle(stage[.ink]).fixedSize()
    }

    private static func trailing(_ index: Int, of count: Int) -> String {
        if index == count - 1 { return "." }
        return index < count - 2 ? "," : ""
    }
}

private struct StageTell: View {
    @Environment(\.stage) private var stage
    @Environment(\.stageUnit) private var unit
    let title: String
    let trailing: String
    let isSelected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 1 * unit) {
            Button(action: action) {
                Text(title)
                    .stageText(.tells)
                    .lineLimit(1)
                    .fixedSize()
                    .foregroundStyle(stage[isSelected ? .onFill : .ink])
                    .padding(.horizontal, 14 * unit)
                    .overlay(alignment: .bottom) {
                        if !isSelected {
                            Capsule()
                                .fill(stage[.ink].opacity(hovering ? 1 : 0.3))
                                .frame(height: 4 * unit)
                                .padding(.horizontal, 14 * unit)
                                .padding(.bottom, 4 * unit)
                        }
                    }
                    .background {
                        if isSelected {
                            RoundedRectangle(cornerRadius: 22 * unit, style: .continuous).fill(stage[.fill])
                        }
                    }
                    .contentShape(Rectangle())
            }
            .buttonStyle(StagePressStyle())
            .controlProbe(label: title, role: .radioButton, value: isSelected ? "Selected" : nil)
            .pointerOnHover { hovering = $0 }
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            if !trailing.isEmpty {
                Text(trailing).stageText(.tells).foregroundStyle(stage[.ink]).fixedSize()
                    .padding(.leading, isSelected ? 0 : -12 * unit)
            }
        }
        .padding(.leading, isSelected ? 0 : -14 * unit)
        .padding(.trailing, isSelected || !trailing.isEmpty ? 0 : -14 * unit)
    }
}

struct StageFlow: Layout {
    let spacing: CGFloat
    let lineSpacing: CGFloat
    var isLeading = false

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let lines = lines(in: proposal.width ?? .infinity, subviews: subviews)
        return CGSize(
            width: proposal.width ?? lines.map(\.width).max() ?? 0,
            height: lines.map(\.height).reduce(0, +) + lineSpacing * CGFloat(max(0, lines.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for line in lines(in: bounds.width, subviews: subviews) {
            var x = isLeading ? bounds.minX : bounds.midX - line.width / 2
            for index in line.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(
                    at: CGPoint(x: x, y: y + line.height / 2), anchor: .leading, proposal: .unspecified)
                x += size.width + spacing
            }
            y += line.height + lineSpacing
        }
    }

    private struct Line {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func lines(in width: CGFloat, subviews: Subviews) -> [Line] {
        var lines: [Line] = [Line()]
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let gap = lines[lines.count - 1].indices.isEmpty ? 0 : spacing
            if lines[lines.count - 1].width + gap + size.width > width, !lines[lines.count - 1].indices.isEmpty {
                lines.append(Line(indices: [index], width: size.width, height: size.height))
            } else {
                lines[lines.count - 1].indices.append(index)
                lines[lines.count - 1].width += gap + size.width
                lines[lines.count - 1].height = max(lines[lines.count - 1].height, size.height)
            }
        }
        return lines
    }
}

struct StageSegments<Value: Hashable>: View {
    @Environment(\.stage) private var stage
    @Environment(\.stageUnit) private var unit
    let options: [(title: String, icon: String, value: Value)]
    let selection: Value?
    let action: (Value) -> Void

    var body: some View {
        HStack(spacing: 4 * unit) {
            ForEach(options, id: \.value) { option in
                let isSelected = option.value == selection
                let shape = RoundedRectangle(cornerRadius: 13 * unit, style: .continuous)
                Button {
                    action(option.value)
                } label: {
                    HStack(spacing: 8 * unit) {
                        Image(systemName: option.icon)
                        Text(option.title)
                    }
                    .stageText(.segment)
                    .foregroundStyle(stage[isSelected ? .cardInk : .label])
                    .padding(.horizontal, 18 * unit)
                    .frame(height: 40 * unit)
                    .background {
                        if isSelected { shape.fill(stage[.card]).shadow(color: stage[.shadow], radius: 2, y: 1) }
                    }
                    .contentShape(shape)
                }
                .buttonStyle(StagePressStyle())
                .controlProbe(label: option.title, role: .radioButton, value: isSelected ? "Selected" : nil)
                .pointerOnHover()
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(4 * unit)
        .background(stage[.control], in: RoundedRectangle(cornerRadius: 17 * unit, style: .continuous))
    }
}

struct StageProgress: View {
    @Environment(\.stage) private var stage
    @Environment(\.stageUnit) private var unit
    let fraction: Double

    var body: some View {
        GeometryReader { geometry in
            Capsule().fill(stage[.control])
                .overlay(alignment: .leading) {
                    Capsule().fill(stage[.fill])
                        .frame(width: max(geometry.size.height, geometry.size.width * min(1, max(0, fraction))))
                }
        }
        .frame(height: 8 * unit)
        .accessibilityElement()
        .accessibilityLabel("Download")
        .accessibilityValue("\(Int(min(1, max(0, fraction)) * 100)) percent")
    }
}

struct StageSwatch: View {
    @Environment(\.stage) private var stage
    @Environment(\.stageUnit) private var unit
    @Environment(\.colorScheme) private var colorScheme
    let colors: ThemeColors
    let isSelected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let theme = Theme.named(colors)
        let look = StagePalette(theme: theme, scheme: colorScheme)
        let shape = RoundedRectangle(cornerRadius: 40 * unit, style: .continuous)
        Button(action: action) {
            VStack(spacing: 12 * unit) {
                Image(nsImage: BrandAssets.aboutIcon(for: theme, scheme: colorScheme))
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 66 * unit, height: 66 * unit)
                Text(colors.label).stageText(.swatch).foregroundStyle(look[.ink]).lineLimit(1)
            }
            .frame(width: 150 * unit, height: 168 * unit)
            .background(look[.stage], in: shape)
            .overlay { shape.strokeBorder(stage[.ink].opacity(0.34), lineWidth: 2) }
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: 45 * unit, style: .continuous)
                        .strokeBorder(stage[.ink], lineWidth: 3)
                        .padding(-6 * unit)
                }
            }
            .offset(y: hovering ? -2 : 0)
            .contentShape(shape)
        }
        .buttonStyle(StagePressStyle())
        .controlProbe(label: colors.label, role: .radioButton, value: isSelected ? "Selected" : nil)
        .pointerOnHover { hovering = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

struct StageWidgetPod: View {
    @Environment(\.stage) private var stage
    @Environment(\.stageUnit) private var unit
    let style: WidgetStyle
    let isSelected: Bool
    let animates: Bool
    let action: () -> Void

    var body: some View {
        let height = 48 * unit
        let size = CGSize(
            width: height * style.widgetSize.width / style.widgetSize.height, height: height)
        let shape = Capsule(style: .circular)
        return Button(action: action) {
            WidgetPreview(style: style, state: animates ? .recording : .idle)
                .frame(width: size.width, height: size.height)
                .padding(4 * unit)
                .background { shape.fill(stage[.card]).shadow(color: stage[.shadow], radius: 8, y: 5) }
                .overlay { shape.strokeBorder(stage[.rim], lineWidth: 1) }
                .overlay {
                    if isSelected {
                        shape.strokeBorder(stage[.ink], lineWidth: 3).padding(-6)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(StagePressStyle())
        .controlProbe(label: style.label, role: .radioButton, value: isSelected ? "Selected" : nil)
        .pointerOnHover()
        .accessibilityLabel(style.label)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .help(style.label)
    }
}

struct StageSwitch: View {
    @Environment(\.stage) private var stage
    @Environment(\.stageUnit) private var unit
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            HStack(spacing: 12 * unit) {
                Capsule()
                    .fill(isOn ? stage[.fill] : stage[.label].opacity(0.45))
                    .frame(width: 44, height: 26)
                    .overlay(alignment: isOn ? .trailing : .leading) {
                        Circle().fill(stage[isOn ? .onFill : .card]).padding(3)
                    }
                Text(title).stageText(.segment).foregroundStyle(stage[.text])
            }
            .frame(minHeight: 40 * unit)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .controlProbe(label: title, role: .checkBox, value: isOn ? "On" : "Off")
        .pointerOnHover()
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: isOn)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(isOn ? "On" : "Off")
    }
}

import SwiftUI

struct SelectControl<Value: Hashable, Accessory: View>: View {
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.settingRowLabel) private var rowLabel

    let options: [(String, Value)]
    @Binding var selection: Value
    var minWidth: CGFloat?
    @ViewBuilder var accessory: (Value) -> Accessory

    @State private var open = false
    @State private var hovering = false

    init(
        options: [(String, Value)],
        selection: Binding<Value>,
        minWidth: CGFloat? = nil,
        @ViewBuilder accessory: @escaping (Value) -> Accessory
    ) {
        self.options = options
        self._selection = selection
        self.minWidth = minWidth
        self.accessory = accessory
    }

    private var currentLabel: String {
        options.first { $0.1 == selection }?.0 ?? options.first?.0 ?? ""
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.metrics.popupRadius, style: .continuous)
        Button {
            open.toggle()
        } label: {
            HStack(spacing: theme.id == .folio ? 10 : 9) {
                accessory(selection)
                Text(currentLabel)
                    .textRole(.control)
                    .foregroundStyle(chipForeground)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(chevronForeground)
                    .rotationEffect(.degrees(open ? 180 : 0))
            }
            .padding(.leading, theme.id == .folio ? 16 : 14)
            .padding(.trailing, theme.id == .folio ? 14 : 11)
            .frame(minWidth: minWidth ?? (theme.id == .folio ? 172 : 164), minHeight: theme.metrics.popupHeight)
            .fixedSize(horizontal: true, vertical: false)
            .background { chipBackground(shape: shape) }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .controlProbe(
            label: rowLabel.isEmpty ? currentLabel : rowLabel,
            role: .popUpButton,
            value: currentLabel
        )
        .opacity(isEnabled ? 1 : 0.42)
        .pointerOnHover { hovering = $0 }
        .animation(theme.motion.animation(.quick, reduceMotion: reduceMotion), value: hovering)
        .animation(theme.motion.animation(.quick, reduceMotion: reduceMotion), value: open)
        .popover(isPresented: $open, arrowEdge: .bottom) {
            popoverContent
                .environment(\.theme, theme)
                .environment(\.colorScheme, colorScheme)
                .presentationBackground(theme.color(.menu, for: colorScheme))
        }
        .onPageHidden {
            open = false
        }
    }

    private var chipForeground: Color {
        switch theme.id {
        case .folio: theme.color(.accent, for: colorScheme)
        case .prism: theme.color(.title, for: colorScheme)
        }
    }

    private var chevronForeground: Color {
        switch theme.id {
        case .folio: theme.color(.accent, for: colorScheme)
        case .prism: theme.color(.label, for: colorScheme)
        }
    }

    @ViewBuilder
    private func chipBackground(shape: RoundedRectangle) -> some View {
        switch theme.id {
        case .folio:
            let fillRole: FillRole = open ? .controlHover : (hovering ? .controlHover : .control)
            shape
                .fill(.fill(fillRole))
                .shadow(
                    color: open ? .clear : theme.color(.shadow, for: colorScheme).opacity(0.85),
                    radius: open ? 0 : 4.5,
                    x: 0,
                    y: open ? 0 : 2.5
                )
                .overlay {
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [
                                theme.color(open ? .bottomEdge : .topHighlight, for: colorScheme),
                                theme.color(open ? .topHighlight : .bottomEdge, for: colorScheme),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 1
                    )
                }
        case .prism:
            let fillRole: FillRole = open ? .selected : (hovering ? .controlHover : .control)
            shape
                .fill(.fill(fillRole))
                .overlay { shape.strokeBorder(.fill(.divider), lineWidth: 1) }
                .overlay(alignment: .top) {
                    shape
                        .strokeBorder(
                            LinearGradient(
                                colors: [theme.color(.topHighlight, for: colorScheme), .clear],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 1
                        )
                        .mask(LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .center))
                }
        }
    }

    private var popoverContent: some View {
        let list = VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                SelectMenuRow(
                    label: option.0,
                    selected: option.1 == selection,
                    accessory: { accessory(option.1) }
                ) {
                    selection = option.1
                    open = false
                }
            }
        }
        .padding(7)

        return ViewThatFits(in: .vertical) {
            list
            ScrollView { list }
        }
        .frame(minWidth: 184, maxHeight: 320)
        .background {
            if theme.id == .folio {
                PaperGrainOverlay(opacity: 0.72)
            }
        }
    }
}

extension SelectControl where Accessory == EmptyView {
    init(options: [(String, Value)], selection: Binding<Value>, minWidth: CGFloat? = nil) {
        self.init(options: options, selection: selection, minWidth: minWidth) { _ in EmptyView() }
    }
}

private struct SelectMenuRow<Accessory: View>: View {
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.settingRowLabel) private var rowLabel
    let label: String
    let selected: Bool
    @ViewBuilder let accessory: () -> Accessory
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let cornerRadius: CGFloat = theme.id == .folio ? 13 : 10
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        Button(action: action) {
            HStack(spacing: 10) {
                accessory()
                Text(label)
                    .textRole(.control)
                    .foregroundStyle(foreground)
                    .lineLimit(1)
                Spacer(minLength: 12)
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(checkmarkColor)
                    .opacity(selected ? 1 : 0)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: theme.id == .folio ? 38 : 34)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(background))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .controlProbe(label: label, role: .menuItem, value: selected ? "Selected" : nil)
        .pointerOnHover { hovering = $0 }
        .animation(theme.motion.animation(.quick, reduceMotion: reduceMotion), value: hovering)
    }

    private var foreground: Color {
        if selected && theme.id == .folio {
            return theme.color(.onAccent, for: colorScheme)
        }
        return theme.color(.title, for: colorScheme)
    }

    private var checkmarkColor: Color {
        if theme.id == .folio { return theme.color(.onAccent, for: colorScheme) }
        return theme.color(.accent, for: colorScheme)
    }

    private var background: Color {
        if selected { return theme.color(.selected, for: colorScheme) }
        if hovering {
            return theme.color(.controlHover, for: colorScheme)
        }
        return .clear
    }
}

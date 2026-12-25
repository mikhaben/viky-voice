import SwiftUI

struct ThemeColorPicker: View {
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let options: [ThemeColors]
    @Binding var selection: ThemeColors

    var body: some View {
        HStack(spacing: 10) {
            ForEach(options) { option in
                ThemeColorSwatch(
                    option: option,
                    isSelected: option == selection
                ) {
                    withAnimation(theme.motion.animation(.toggle, reduceMotion: reduceMotion)) {
                        selection = option
                    }
                }
            }
        }
        .onMoveCommand { direction in
            guard let index = options.firstIndex(of: selection) else { return }
            let target: Int? =
                switch direction {
                case .left: index > 0 ? index - 1 : nil
                case .right: index + 1 < options.count ? index + 1 : nil
                default: nil
                }
            guard let target else { return }
            withAnimation(theme.motion.animation(.toggle, reduceMotion: reduceMotion)) {
                selection = options[target]
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Colors")
    }
}

private struct ThemeColorSwatch: View {
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let option: ThemeColors
    let isSelected: Bool
    let action: () -> Void

    @State private var hovering = false

    private var previewPalette: ThemePalette { ThemePalette.named(option) }

    var body: some View {
        let radius: CGFloat = theme.id == .folio ? 15 : 11
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)

        Button(action: action) {
            VStack(spacing: 8) {
                previewChip
                HStack(spacing: 5) {
                    Text(option.label)
                        .textRole(.caption)
                        .fontWeight(isSelected ? .semibold : .medium)
                        .foregroundStyle(isSelected ? .ink(.title) : .ink(.label))
                        .lineLimit(1)
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.ink(.accent))
                            .accessibilityHidden(true)
                    }
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity)
            .background { tileBackground(shape: shape) }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .controlProbe(
            identifier: "color-\(option.rawValue)",
            label: option.label,
            role: .radioButton,
            value: isSelected ? "Selected" : nil
        )
        .pointerOnHover { hovering = $0 }
        .animation(theme.motion.animation(.quick, reduceMotion: reduceMotion), value: hovering)
        .animation(theme.motion.animation(.quick, reduceMotion: reduceMotion), value: isSelected)
        .accessibilityLabel(option.label)
        .accessibilityValue(isSelected ? "Selected" : "")
        .accessibilityIdentifier("color-\(option.rawValue)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var previewChip: some View {
        let chipRadius: CGFloat = theme.id == .folio ? 10 : 7
        let chipShape = RoundedRectangle(cornerRadius: chipRadius, style: .continuous)
        let windowColor = Color(previewPalette.fill(.window, for: colorScheme).opaqueColor)
        let pageColor = Color(previewPalette.fill(.page, for: colorScheme))
        let cardColor = Color(previewPalette.fill(.card, for: colorScheme))
        let accentColor = Color(previewPalette.fill(.accentFill, for: colorScheme))
        let sidebarPill = Color(previewPalette.fill(.sidebarSelected, for: colorScheme))
        let dividerColor = Color(previewPalette.fill(.divider, for: colorScheme))

        return ZStack {
            windowColor
            HStack(spacing: 3) {
                VStack(alignment: .leading, spacing: 3) {
                    Capsule()
                        .fill(sidebarPill)
                        .frame(width: 14, height: 4)
                    Capsule()
                        .fill(Color(previewPalette.ink(.sidebarLabel, for: colorScheme)).opacity(0.45))
                        .frame(width: 11, height: 3)
                    Spacer(minLength: 0)
                }
                .padding(.top, 7)
                .padding(.leading, 6)
                .frame(width: 24, alignment: .leading)

                ZStack {
                    RoundedRectangle(cornerRadius: chipRadius - 3, style: .continuous)
                        .fill(pageColor)
                    VStack(spacing: 4) {
                        HStack {
                            Capsule()
                                .fill(Color(previewPalette.ink(.heading, for: colorScheme)))
                                .frame(width: 22, height: 3.5)
                            Spacer(minLength: 0)
                        }
                        HStack {
                            Capsule()
                                .fill(Color(previewPalette.ink(.label, for: colorScheme)).opacity(0.45))
                                .frame(width: 18, height: 3)
                            Spacer(minLength: 0)
                            Capsule()
                                .fill(accentColor)
                                .frame(width: 14, height: 8)
                        }
                        .padding(.horizontal, 5)
                        .padding(.vertical, 4)
                        .background {
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(cardColor)
                                .overlay {
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .strokeBorder(dividerColor, lineWidth: 0.75)
                                }
                        }
                    }
                    .padding(5)
                }
                .padding(3)
            }
        }
        .frame(height: 44)
        .clipShape(chipShape)
        .overlay {
            chipShape.strokeBorder(dividerColor, lineWidth: 1)
        }
    }

    @ViewBuilder
    private func tileBackground(shape: RoundedRectangle) -> some View {
        let fillRole: FillRole? =
            if isSelected {
                theme.id == .folio ? .control : .selected
            } else if hovering {
                .well
            } else {
                nil
            }

        Group {
            if let fillRole {
                shape.fill(.fill(fillRole))
            } else {
                Color.clear
            }
        }
        .overlay {
            if isSelected {
                shape.strokeBorder(.fill(.accentFill), lineWidth: 2)
            } else {
                shape.strokeBorder(.fill(.divider), lineWidth: 1)
            }
        }
    }
}

extension Color.Resolved {
    fileprivate var opaqueColor: Color.Resolved {
        Color.Resolved(colorSpace: .sRGB, red: red, green: green, blue: blue, opacity: 1)
    }
}

import SwiftUI

struct SettingsPane<Content: View>: View {
    @Environment(\.theme) private var theme
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.sectionGap) {
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct SettingsSection<Content: View>: View {
    @Environment(\.theme) private var theme
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.contentGap) {
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct RowDivider: View {
    var body: some View {
        Rectangle()
            .fill(.fill(.divider))
            .frame(height: 1)
    }
}

struct SectionHeading: View {
    let text: String
    var body: some View {
        Text(text)
            .textRole(.sectionTitle)
            .foregroundStyle(.ink(.heading))
            .padding(.leading, 4)
    }
}

struct HelperText: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .textRole(.detail)
            .foregroundStyle(.ink(.faint))
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct SettingsCard<Content: View>: View {
    @Environment(\.theme) private var theme
    let title: String?
    @ViewBuilder var content: () -> Content

    init(_ title: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.contentGap) {
            if let title {
                SectionHeading(text: title)
            }
            VStack(spacing: 0) {
                content()
            }
            .padding(.horizontal, theme.metrics.cardHorizontalPadding)
            .padding(.vertical, theme.metrics.cardVerticalPadding)
            .background { Surface(kind: .card) }
            .clipShape(RoundedRectangle(cornerRadius: theme.metrics.cardRadius, style: .continuous))
        }
    }
}

struct SettingRow<Control: View>: View {
    @Environment(\.theme) private var theme
    let label: String
    var subtitle: String?
    var alert = false
    var compactBottom = false
    @ViewBuilder var control: () -> Control

    init(
        _ label: String,
        subtitle: String? = nil,
        alert: Bool = false,
        compactBottom: Bool = false,
        @ViewBuilder control: @escaping () -> Control
    ) {
        self.label = label
        self.subtitle = subtitle
        self.alert = alert
        self.compactBottom = compactBottom
        self.control = control
    }

    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(label)
                    .textRole(.row)
                    .foregroundStyle(.ink(.title))
                if let subtitle, !subtitle.isEmpty {
                    if alert {
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.ink(.danger))
                            Text(subtitle)
                                .textRole(.detail)
                                .foregroundStyle(.ink(.danger))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    } else {
                        Text(subtitle)
                            .textRole(.detail)
                            .foregroundStyle(.ink(.faint))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            control()
                .layoutPriority(1)
                .environment(\.settingRowLabel, label)
                .accessibilityLabel(label)
        }
        .padding(.top, theme.metrics.rowVerticalPadding)
        .padding(.bottom, compactBottom ? 5 : theme.metrics.rowVerticalPadding)
        .frame(minHeight: compactBottom ? theme.metrics.controlHeight + 12 : theme.metrics.rowMinHeight)
    }
}

struct PermissionBadge: View {
    @Environment(\.theme) private var theme
    let label: String

    var body: some View {
        Group {
            switch theme.id {
            case .folio:
                Circle()
                    .fill(.fill(.badgeFill))
                    .frame(width: 34, height: 34)
                    .overlay {
                        Image(systemName: "checkmark.circle")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(.ink(.accent))
                    }
            case .prism:
                Image(systemName: "checkmark.circle")
                    .font(.system(size: 20, weight: .regular))
                    .foregroundStyle(.ink(.accent))
                    .frame(width: 34, height: 34)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label): Granted")
    }
}

struct SelectionRadioControl: View {
    @Environment(\.theme) private var theme
    @Environment(\.isEnabled) private var isEnabled
    let isSelected: Bool
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .strokeBorder(isSelected ? .ink(.accent) : .ink(.label), lineWidth: 1.5)
                    .frame(width: 19, height: 19)
                if isSelected {
                    Circle()
                        .fill(.fill(.accentFill))
                        .frame(width: 19, height: 19)
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.ink(.onAccent))
                }
            }
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .pointerOnHover()
        .opacity(isEnabled ? 1 : 0.38)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

struct DisclosureCountButton: View {
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let title: String
    let subject: String
    @Binding var isExpanded: Bool
    @State private var hovering = false

    var body: some View {
        Button {
            withAnimation(theme.motion.animation(.reveal, reduceMotion: reduceMotion)) {
                isExpanded.toggle()
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                Text(title)
                    .textRole(.caption)
                    .monospacedDigit()
            }
            .foregroundStyle(hovering ? .ink(.title) : .ink(.label))
            .fixedSize()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .controlProbe(
            label: title,
            role: .disclosureTriangle,
            value: isExpanded ? "Expanded" : "Collapsed"
        )
        .pointerOnHover { hovering = $0 }
        .help(isExpanded ? "Hide \(subject)" : "Show \(subject)")
        .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
    }
}

struct ProgressLine: View {
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let progress: Double

    private var clamped: Double { min(1, max(0, progress)) }

    var body: some View {
        HStack(spacing: 8) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.fill(.well))
                    Capsule().fill(.fill(.accentFill))
                        .frame(width: max(4, geo.size.width * clamped))
                }
            }
            .frame(height: 5)
            Text("\(Int(clamped * 100))%")
                .textRole(.mono)
                .foregroundStyle(.ink(.label))
                .frame(width: 38, alignment: .trailing)
        }
        .animation(theme.motion.animation(.reveal, reduceMotion: reduceMotion), value: clamped)
    }
}

struct WidgetStyleSwatch: View {
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    let style: WidgetStyle

    var body: some View {
        let widgetTheme = WidgetTheme.resolved(colors: theme.colors, colorScheme: colorScheme)
        let preview = WidgetStylePreviewCache.shared.image(
            for: style, colors: widgetTheme.colors, isDark: widgetTheme.isDark)
        ZStack {
            if widgetTheme.usesVibrancy && style == .ember {
                Circle()
                    .fill(WidgetTheme.color(widgetTheme.chrome.emberSurface))
                    .frame(width: 22, height: 22)
            }
            Image(nsImage: preview)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: 46, maxHeight: 22)
        }
        .frame(width: 46, height: 22)
        .accessibilityHidden(true)
    }
}

import SwiftUI

enum ActionButtonRole: Sendable {
    case standard
    case primary
    case destructive
    case selected
}

struct ActionButton: View {
    let title: String
    var systemImage: String?
    var role: ActionButtonRole = .standard
    var expands = false
    let action: () -> Void

    init(
        _ title: String,
        systemImage: String? = nil,
        role: ActionButtonRole = .standard,
        expands: Bool = false,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.role = role
        self.expands = expands
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 12.5, weight: .semibold))
                }
                if !title.isEmpty {
                    Text(title)
                        .textRole(.control)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: expands ? .infinity : nil)
        }
        .buttonStyle(ThemedActionButtonStyle(role: role, expands: expands))
        .controlProbe(label: title, role: .button)
    }
}

private struct ThemedActionButtonStyle: ButtonStyle {
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let role: ActionButtonRole
    let expands: Bool
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        let radius = theme.metrics.controlRadius
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let horizontalPadding: CGFloat = theme.id == .folio ? 16 : 13

        configuration.label
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, horizontalPadding)
            .frame(minHeight: theme.metrics.controlHeight)
            .fixedSize(horizontal: !expands, vertical: false)
            .background {
                background(shape: shape, pressed: pressed)
            }
            .contentShape(shape)
            .offset(y: theme.id == .folio && pressed && !reduceMotion ? 1 : 0)
            .opacity(isEnabled ? (theme.id == .prism && pressed ? 0.84 : 1) : 0.42)
            .pointerOnHover { hovering = $0 }
            .animation(theme.motion.animation(.quick, reduceMotion: reduceMotion), value: hovering)
            .animation(theme.motion.animation(.quick, reduceMotion: reduceMotion), value: pressed)
    }

    private var foregroundColor: Color {
        switch role {
        case .standard:
            switch theme.id {
            case .folio: theme.color(.accent, for: colorScheme)
            case .prism: theme.color(.title, for: colorScheme)
            }
        case .primary, .selected:
            theme.color(.onAccent, for: colorScheme)
        case .destructive:
            theme.color(.danger, for: colorScheme)
        }
    }

    @ViewBuilder
    private func background(shape: RoundedRectangle, pressed: Bool) -> some View {
        switch theme.id {
        case .folio:
            let fillRole: FillRole =
                switch role {
                case .standard: hovering ? .controlHover : .control
                case .primary, .selected: hovering ? .selectedHover : .selected
                case .destructive: hovering ? .dangerHover : .dangerFill
                }
            shape
                .fill(.fill(fillRole))
                .shadow(
                    color: pressed ? .clear : theme.color(.shadow, for: colorScheme).opacity(0.85),
                    radius: pressed ? 0 : 4.5,
                    x: 0,
                    y: pressed ? 0 : 2.5
                )
                .overlay {
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [
                                theme.color(pressed ? .bottomEdge : .topHighlight, for: colorScheme),
                                theme.color(pressed ? .topHighlight : .bottomEdge, for: colorScheme),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 1
                    )
                }
        case .prism:
            let fillRole: FillRole =
                switch role {
                case .standard: hovering ? .controlHover : .control
                case .primary, .selected: hovering ? .selectedHover : .accentFill
                case .destructive: hovering ? .dangerHover : .dangerFill
                }
            shape
                .fill(.fill(fillRole))
                .overlay {
                    shape.strokeBorder(
                        theme.color(role == .primary || role == .selected ? .topHighlight : .divider, for: colorScheme),
                        lineWidth: 1
                    )
                }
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
}

struct IconButton: View {
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let systemName: String
    let accessibilityLabel: String
    var filled = false
    var size: CGFloat?
    var iconSize: CGFloat = 13
    var tint: InkRole?
    var hoverTint: InkRole?
    let action: () -> Void
    @State private var hovering = false

    private var resolvedSize: CGFloat {
        size ?? (filled ? theme.metrics.closeButtonSize : 32)
    }

    private var activeHover: Bool { isEnabled && hovering }

    private var foreground: Color {
        if let tint { return theme.color(tint, for: colorScheme) }
        if activeHover, let hoverTint { return theme.color(hoverTint, for: colorScheme) }
        switch theme.id {
        case .folio:
            if filled {
                return activeHover ? theme.color(.accent, for: colorScheme) : theme.color(.label, for: colorScheme)
            }
            return theme.color(.accent, for: colorScheme)
        case .prism:
            return activeHover ? theme.color(.title, for: colorScheme) : theme.color(.label, for: colorScheme)
        }
    }

    private var backgroundFill: Color {
        if activeHover {
            if let hoverTint, hoverTint == .danger {
                return theme.color(.dangerHover, for: colorScheme)
            }
            return theme.color(.controlHover, for: colorScheme)
        }
        return filled ? theme.color(.closeFill, for: colorScheme) : .clear
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(foreground)
                .frame(width: resolvedSize, height: resolvedSize)
                .background(Circle().fill(backgroundFill))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .controlProbe(label: accessibilityLabel, role: .button)
        .opacity(isEnabled ? 1 : 0.42)
        .pointerStyle(isEnabled ? .link : nil)
        .onHover { hovering = $0 }
        .animation(theme.motion.animation(.quick, reduceMotion: reduceMotion), value: activeHover)
        .accessibilityLabel(accessibilityLabel)
    }
}

struct CopyActionButton: View {
    let accessibilityLabel: String
    var systemName = "doc.on.doc"
    let action: () -> Void
    @State private var copied = false
    @State private var resetTask: Task<Void, Never>?

    var body: some View {
        IconButton(
            systemName: copied ? "checkmark" : systemName,
            accessibilityLabel: copied ? "Copied" : accessibilityLabel,
            tint: copied ? .success : nil
        ) {
            action()
            copied = true
            resetTask?.cancel()
            resetTask = Task {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                copied = false
                resetTask = nil
            }
        }
        .onPageHidden {
            resetTask?.cancel()
            resetTask = nil
            if copied { copied = false }
        }
        .onDisappear {
            resetTask?.cancel()
            resetTask = nil
            copied = false
        }
    }
}

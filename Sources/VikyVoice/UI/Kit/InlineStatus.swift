import SwiftUI

enum InlineStatusKind: Equatable, Sendable {
    case working
    case progress(Double)
    case info
    case success
    case warning
    case error
}

struct InlineStatus: View {
    @Environment(\.theme) private var theme
    let kind: InlineStatusKind
    let message: String
    var actionTitle: String?
    var action: (() -> Void)?

    init(
        _ kind: InlineStatusKind,
        _ message: String,
        actionTitle: String? = nil,
        action: (() -> Void)? = nil
    ) {
        self.kind = kind
        self.message = message
        self.actionTitle = actionTitle
        self.action = action
    }

    var body: some View {
        let radius: CGFloat = theme.id == .folio ? 14 : 10
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)

        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .center, spacing: 9) {
                leadingIndicator
                Text(message)
                    .textRole(.detail)
                    .foregroundStyle(textRole)
                    .fixedSize(horizontal: false, vertical: true)
                    .layoutPriority(1)
                Spacer(minLength: 0)
                if let actionTitle, let action {
                    StatusActionButton(
                        title: actionTitle,
                        tint: kind == .error ? .danger : .accent,
                        action: action
                    )
                }
            }
            if case .progress(let fraction) = kind {
                ProgressLine(progress: fraction)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background { shape.fill(.fill(fillRole)) }
        .overlay { shape.strokeBorder(.fill(.divider), lineWidth: 1) }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var leadingIndicator: some View {
        switch kind {
        case .working, .progress:
            ProgressView()
                .controlSize(.small)
                .frame(width: 16, height: 16)
        case .info:
            Image(systemName: "info.circle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.ink(.accent))
                .accessibilityLabel("Information")
        case .success:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.ink(.success))
                .accessibilityLabel("Success")
        case .warning:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.ink(.warning))
                .accessibilityLabel("Warning")
        case .error:
            Image(systemName: "xmark.octagon.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.ink(.danger))
                .accessibilityLabel("Error")
        }
    }

    private var textRole: ThemeInk {
        switch kind {
        case .working, .progress, .info: .ink(.title)
        case .success: .ink(.success)
        case .warning: .ink(.warning)
        case .error: .ink(.danger)
        }
    }

    private var fillRole: FillRole {
        switch kind {
        case .working, .progress, .info: .well
        case .success: .successFill
        case .warning: .warningFill
        case .error: .errorFill
        }
    }
}

struct StatusActionButton: View {
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let title: String
    let tint: InkRole
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let radius: CGFloat = theme.id == .folio ? 11 : 9
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)

        Button(action: action) {
            Text(title)
                .textRole(.control)
                .lineLimit(1)
                .foregroundStyle(foreground)
                .padding(.horizontal, 12)
                .frame(minHeight: theme.id == .folio ? 31 : 29)
                .fixedSize(horizontal: true, vertical: false)
                .background { buttonBackground(shape: shape) }
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.45)
        .pointerOnHover { hovering = $0 }
        .animation(theme.motion.animation(.quick, reduceMotion: reduceMotion), value: hovering)
    }

    private var foreground: Color {
        switch theme.id {
        case .folio:
            theme.color(tint, for: colorScheme)
        case .prism:
            tint == .danger ? theme.color(.danger, for: colorScheme) : theme.color(.title, for: colorScheme)
        }
    }

    @ViewBuilder
    private func buttonBackground(shape: RoundedRectangle) -> some View {
        switch theme.id {
        case .folio:
            shape
                .fill(hovering ? .fill(.page) : .fill(.card))
                .shadow(color: theme.color(.shadow, for: colorScheme).opacity(0.65), radius: 3.5, x: 0, y: 1.5)
                .overlay { shape.strokeBorder(.fill(.rim), lineWidth: 1) }
        case .prism:
            shape
                .fill(hovering ? .fill(.controlHover) : .fill(.sheet))
                .overlay { shape.strokeBorder(.fill(.rim), lineWidth: 1) }
        }
    }
}

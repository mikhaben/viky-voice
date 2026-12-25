import AppKit
import Observation
import SwiftUI

@MainActor
@Observable
final class ToastCenter {
    enum Kind: Equatable, Sendable {
        case confirmation
        case info
        case warning
        case error

        var isPersistent: Bool { self == .error }
    }

    struct Toast: Identifiable, Equatable {
        let id: UUID
        let kind: Kind
        let message: String
        let actionTitle: String?
        let action: (@MainActor () -> Void)?

        init(
            id: UUID = UUID(),
            kind: Kind,
            message: String,
            actionTitle: String? = nil,
            action: (@MainActor () -> Void)? = nil
        ) {
            self.id = id
            self.kind = kind
            self.message = message
            self.actionTitle = actionTitle
            self.action = action
        }

        static func == (lhs: Toast, rhs: Toast) -> Bool {
            lhs.id == rhs.id
                && lhs.kind == rhs.kind
                && lhs.message == rhs.message
                && lhs.actionTitle == rhs.actionTitle
        }
    }

    static let shared = ToastCenter()

    private(set) var current: Toast?
    @ObservationIgnored private var dismissTask: Task<Void, Never>?
    @ObservationIgnored private let autoDismissDelay: Duration
    @ObservationIgnored private let announce: @MainActor (String) -> Void

    init(
        autoDismissDelay: Duration = .seconds(3),
        announce: @escaping @MainActor (String) -> Void = ToastCenter.postVoiceOverAnnouncement
    ) {
        self.autoDismissDelay = autoDismissDelay
        self.announce = announce
    }

    @discardableResult
    func show(
        _ kind: Kind,
        _ message: String,
        actionTitle: String? = nil,
        action: (@MainActor () -> Void)? = nil
    ) -> Toast? {
        if let existing = current, existing.kind.isPersistent, !kind.isPersistent {
            return nil
        }
        dismissTask?.cancel()
        dismissTask = nil
        let toast = Toast(kind: kind, message: message, actionTitle: actionTitle, action: action)
        current = toast
        announce(message)
        if !kind.isPersistent {
            let id = toast.id
            let delay = autoDismissDelay
            dismissTask = Task { [weak self] in
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
                self?.dismiss(id: id)
            }
        }
        return toast
    }

    func dismiss(id: UUID? = nil) {
        guard let current else { return }
        if let id, current.id != id { return }
        dismissTask?.cancel()
        dismissTask = nil
        self.current = nil
    }

    private static func postVoiceOverAnnouncement(_ message: String) {
        guard let app = NSApp else { return }
        NSAccessibility.post(
            element: app,
            notification: .announcementRequested,
            userInfo: [
                .announcement: message,
                .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ]
        )
    }
}

struct ToastOverlay: View {
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let center: ToastCenter

    var body: some View {
        Group {
            if let toast = center.current {
                toastCard(toast)
                    .transition(reduceMotion ? .identity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .padding(.bottom, 18)
        .padding(.horizontal, 24)
        .animation(theme.motion.animation(.reveal, reduceMotion: reduceMotion), value: center.current?.id)
    }

    private func toastCard(_ toast: ToastCenter.Toast) -> some View {
        let radius: CGFloat = theme.id == .folio ? 18 : 13
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let usesAccentFill = theme.id == .folio && toast.kind != .error

        return HStack(spacing: 10) {
            toastIcon(toast.kind, inverted: usesAccentFill)
            Text(toast.message)
                .textRole(.control)
                .foregroundStyle(textColor(for: toast.kind, inverted: usesAccentFill))
                .fixedSize(horizontal: false, vertical: true)
            if let actionTitle = toast.actionTitle, let action = toast.action {
                StatusActionButton(
                    title: actionTitle,
                    tint: toast.kind == .error ? .danger : .accent
                ) {
                    action()
                    center.dismiss(id: toast.id)
                }
            }
            if toast.kind.isPersistent {
                IconButton(
                    systemName: "xmark",
                    accessibilityLabel: "Dismiss message",
                    size: 26,
                    iconSize: 11,
                    tint: .danger
                ) {
                    center.dismiss(id: toast.id)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background {
            let baseFill: FillRole =
                if usesAccentFill {
                    .selected
                } else if toast.kind == .error && theme.id == .folio {
                    .errorFill
                } else {
                    .menu
                }
            shape
                .fill(.fill(baseFill))
                .shadow(color: theme.color(.shadow, for: colorScheme), radius: 12, x: 0, y: 6)
                .overlay {
                    if toast.kind == .error && theme.id == .prism {
                        shape.fill(.fill(.errorFill))
                    }
                }
        }
        .overlay {
            shape.strokeBorder(
                .fill(toast.kind == .error ? .divider : .rim),
                lineWidth: 1
            )
        }
    }

    private func toastIcon(_ kind: ToastCenter.Kind, inverted: Bool) -> some View {
        let (symbol, ink): (String, InkRole) =
            switch kind {
            case .confirmation: ("checkmark.circle.fill", inverted ? .onAccent : .success)
            case .info: ("info.circle.fill", inverted ? .onAccent : .accent)
            case .warning: ("exclamationmark.triangle.fill", inverted ? .onAccent : .warning)
            case .error: ("xmark.octagon.fill", .danger)
            }
        return Image(systemName: symbol)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.ink(ink))
    }

    private func textColor(for kind: ToastCenter.Kind, inverted: Bool) -> ThemeInk {
        if inverted { return .ink(.onAccent) }
        return kind == .error ? .ink(.danger) : .ink(.title)
    }
}

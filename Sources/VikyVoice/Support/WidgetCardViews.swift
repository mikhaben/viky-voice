import AppKit
import SwiftUI

enum WidgetCardMetrics {
    static let cardRadius: CGFloat = 17
    static let transcriptRadius: CGFloat = 18
    static let downloadRadius: CGFloat = 16
    static let requestWidth: CGFloat = 288
    static let errorWidth: CGFloat = 320
    static let descriptionMaxHeight: CGFloat = 116
    static let transcriptWidth: CGFloat = 268
    static let transcriptLineHeight: CGFloat = 20
    static let sidePadding: CGFloat = 15
    static let compactHoverRadius: CGFloat = 16
    static let smallControlRadius: CGFloat = 6

    static let stop = WidgetTheme.prismStop
    static let alert = WidgetTheme.prismAlert
}

final class WidgetInteractiveRegionView: NSView {
    var activate: (@MainActor () -> Void)?
}

private struct WidgetInteractiveRegion: NSViewRepresentable {
    let action: @MainActor () -> Void

    func makeNSView(context: Context) -> WidgetInteractiveRegionView { WidgetInteractiveRegionView() }
    func updateNSView(_ nsView: WidgetInteractiveRegionView, context: Context) { nsView.activate = action }
}

extension View {
    func widgetControl(_ action: @escaping @MainActor () -> Void) -> some View {
        background(WidgetInteractiveRegion(action: action)).panelPointerOnHover()
    }
}

struct WidgetPressStyle: ButtonStyle {
    var isReady = true

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(isReady && configuration.isPressed ? 0.97 : 1)
            .opacity(isReady ? (configuration.isPressed ? 0.84 : 1) : 0.55)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
            .animation(.easeOut(duration: 0.08), value: isReady)
    }
}

struct WidgetCardButton: View {
    @Environment(\.widgetTheme) private var widgetTheme
    @Environment(\.widgetControlsReady) private var controlsReady
    let title: String
    var icon: String?
    var role: WidgetCard.Action.Role = .ghost
    var foregroundOverride: Color?
    var expands = false
    let action: @MainActor () -> Void
    @State private var isHovering = false

    private var hovered: Bool { isHovering && controlsReady }

    private var effectiveFill: Color {
        let chrome = widgetTheme.chrome
        return switch role {
        case .accent:
            WidgetTheme.color(hovered ? chrome.primaryHoverFill : chrome.primaryFill)
        case .destructive:
            WidgetTheme.color(hovered ? chrome.destructiveHoverFill : chrome.destructiveFill)
        case .stop:
            WidgetTheme.color(hovered ? chrome.stopHoverFill : chrome.stopFill)
        case .ghost:
            WidgetTheme.color(hovered ? chrome.ghostHoverFill : chrome.ghostFill)
        }
    }

    private var effectiveForeground: Color {
        if let foregroundOverride { return foregroundOverride }
        let chrome = widgetTheme.chrome
        return switch role {
        case .accent: WidgetTheme.color(chrome.onPrimary)
        case .destructive: WidgetTheme.color(chrome.onDestructive)
        case .stop: WidgetTheme.color(chrome.onStop)
        case .ghost: WidgetTheme.color(chrome.ghostForeground)
        }
    }

    private var showsBorder: Bool { role == .ghost }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let icon { Image(systemName: icon).widgetFont(.buttonIcon) }
                Text(title).widgetFont(.buttonLabel(bold: widgetTheme.buttonBold)).lineLimit(1)
            }
            .foregroundStyle(effectiveForeground)
            .frame(maxWidth: expands ? .infinity : nil)
            .padding(.horizontal, 11)
            .frame(height: 29)
            .background {
                RoundedRectangle(cornerRadius: widgetTheme.buttonCornerRadius, style: .continuous)
                    .fill(effectiveFill)
                    .brightness(widgetTheme.brightensOnHover && hovered ? 0.06 : 0)
            }
            .overlay {
                if showsBorder {
                    RoundedRectangle(cornerRadius: widgetTheme.buttonCornerRadius, style: .continuous)
                        .strokeBorder(
                            WidgetTheme.color(widgetTheme.chrome.border),
                            lineWidth: widgetTheme.buttonBorderWidth)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(WidgetPressStyle(isReady: controlsReady))
        .onHover { isHovering = $0 }
        .widgetControl(action)
    }
}

struct WidgetStopButton: View {
    @Environment(\.widgetTheme) private var widgetTheme
    @Environment(\.widgetControlsReady) private var controlsReady
    let action: WidgetCard.Action
    @State private var isHovering = false

    var body: some View {
        let hovered = isHovering && controlsReady
        Button(action: action.handler) {
            Image(systemName: "stop.fill")
                .widgetFont(.stopGlyph)
                .foregroundStyle(WidgetTheme.color(widgetTheme.chrome.onStop))
                .frame(width: 26, height: 26)
                .background {
                    Circle()
                        .fill(
                            WidgetTheme.color(hovered ? widgetTheme.chrome.stopHoverFill : widgetTheme.chrome.stopFill)
                        )
                        .brightness(widgetTheme.brightensOnHover && hovered ? 0.08 : 0)
                }
                .contentShape(Circle())
        }
        .buttonStyle(WidgetPressStyle(isReady: controlsReady))
        .onHover { isHovering = $0 }
        .widgetControl(action.handler)
        .help(action.label)
        .accessibilityLabel(action.label)
    }
}

struct WidgetReadoutText: View {
    let readout: WidgetReadout
    var size: CGFloat = 13
    var color: Color = WidgetTheme.prismTitle

    var body: some View {
        TimelineView(.periodic(from: scheduleStart, by: 1)) { context in
            Text(Self.label(for: readout, at: context.date))
                .widgetFont(.readout(size: size))
                .monospacedDigit()
                .foregroundStyle(color)
                .fixedSize()
        }
    }

    private var scheduleStart: Date {
        switch readout {
        case .elapsed(let date, _): date
        case .countdown(let date, _): Self.countdownStart(stopsAt: date)
        }
    }

    static func countdownStart(stopsAt: Date) -> Date {
        stopsAt.addingTimeInterval(-TimeInterval(AppState.maximumTakeWarningLead.components.seconds))
    }

    static func label(for readout: WidgetReadout, at now: Date) -> String {
        switch readout {
        case .elapsed(let start, let pause):
            return elapsedLabel((pause ?? now).timeIntervalSince(start))
        case .countdown(let end, let pause):
            let total = max(0, Int(end.timeIntervalSince(pause ?? now).rounded(.up)))
            return String(format: "%d:%02d", total / 60, total % 60)
        }
    }

    static func elapsedLabel(_ interval: TimeInterval) -> String {
        let total = max(0, Int(interval))
        return total >= 3600
            ? String(format: "%d:%02d:%02d", total / 3600, total % 3600 / 60, total % 60)
            : String(format: "%02d:%02d", total / 60, total % 60)
    }
}

struct WidgetReadingRow: View {
    @Environment(\.widgetTheme) private var widgetTheme
    let card: WidgetCard
    var onResize: () -> Void = {}

    var body: some View {
        let titleColor = WidgetTheme.color(widgetTheme.chrome.title)
        let warningColor = WidgetTheme.color(widgetTheme.chrome.alert)
        HStack(spacing: 9) {
            if !card.message.isEmpty, card.kind != .meeting || card.readout == nil {
                Text(card.message).foregroundStyle(titleColor).fixedSize()
            }
            if let readout = card.readout { WidgetReadoutText(readout: readout, color: titleColor) }
            ForEach(card.warnings, id: \.self) { warning in
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .labelStyle(.titleAndIcon)
                    .widgetFont(.warningLabel)
                    .foregroundStyle(warningColor)
                    .fixedSize()
            }
            if let stop = card.stop { WidgetStopButton(action: stop).padding(.trailing, -7) }
        }
        .widgetFont(.rowBody)
        .padding(.leading, 6)
        .padding(.trailing, WidgetCardMetrics.sidePadding)
        .frame(minHeight: 42)
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: { _, _ in
            onResize()
        }
    }
}

struct WidgetMessageRow: View {
    @Environment(\.widgetTheme) private var widgetTheme
    let card: WidgetCard
    let followsAnimation: Bool

    private var isMicrophoneStatus: Bool {
        if case .status(.microphoneUnavailable) = card.kind { return true }
        return false
    }

    private var iconColor: Color {
        if !widgetTheme.usesVibrancy {
            return WidgetTheme.color(isMicrophoneStatus ? widgetTheme.chrome.errorIcon : widgetTheme.chrome.accent)
        }
        return WidgetTheme.color(widgetTheme.chrome.label)
    }

    var body: some View {
        let titleColor = WidgetTheme.color(widgetTheme.chrome.title)
        let detailColor = WidgetTheme.color(widgetTheme.chrome.label)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                if card.isWorking {
                    ProgressView().controlSize(.small).scaleEffect(0.85).frame(width: 15, height: 15)
                } else if let icon = card.icon {
                    Image(systemName: icon)
                        .widgetFont(.buttonLabel(bold: false))
                        .foregroundStyle(iconColor)
                        .frame(width: 15, height: 15)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(card.message).foregroundStyle(titleColor).fixedSize()
                    if let detail = card.detail, !detail.isEmpty {
                        Text(detail)
                            .widgetFont(.detail)
                            .foregroundStyle(detailColor)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: 250, alignment: .leading)
                    }
                }
                if card.kind == .download, let id = card.identitySuffix { WidgetDownloadPercent(id: id) }
                if let fix = card.actions.first {
                    WidgetCardButton(title: fix.label, role: .accent, action: fix.handler)
                        .padding(.trailing, isMicrophoneStatus ? 0 : -9)
                }
            }
            .padding(.vertical, isMicrophoneStatus ? 11 : 0)
            .frame(minHeight: 40)
            if card.kind == .download, let id = card.identitySuffix {
                WidgetDownloadMeter(id: id).padding(.bottom, 11)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .widgetFont(.rowBody)
        .padding(.leading, followsAnimation ? 6 : WidgetCardMetrics.sidePadding)
        .padding(.trailing, isMicrophoneStatus ? 12 : WidgetCardMetrics.sidePadding)
    }
}

private struct WidgetDownloadPercent: View {
    @Environment(\.widgetTheme) private var widgetTheme
    let id: String

    var body: some View {
        Text(LocalModelStore.shared.downloadProgress[id].map { "\(Int($0 * 100))%" } ?? "")
            .widgetFont(.percent)
            .monospacedDigit()
            .foregroundStyle(WidgetTheme.color(widgetTheme.chrome.downloadPercent))
            .frame(width: 38, alignment: .trailing)
    }
}

private struct WidgetDownloadMeter: View {
    @Environment(\.widgetTheme) private var widgetTheme
    let id: String

    var body: some View {
        Capsule().fill(WidgetTheme.color(widgetTheme.chrome.meterTrack))
            .frame(height: 3)
            .overlay {
                Capsule().fill(WidgetTheme.color(widgetTheme.chrome.success))
                    .scaleEffect(x: LocalModelStore.shared.downloadProgress[id] ?? 0, anchor: .leading)
            }
            .clipShape(Capsule())
            .accessibilityHidden(true)
    }
}

struct WidgetApprovalCard: View {
    @Environment(\.widgetTheme) private var widgetTheme
    let card: WidgetCard

    var body: some View {
        let titleColor = WidgetTheme.color(widgetTheme.chrome.title)
        let labelColor = WidgetTheme.color(widgetTheme.chrome.label)
        let accentColor = WidgetTheme.color(
            widgetTheme.usesVibrancy ? widgetTheme.chrome.voice : widgetTheme.chrome.accent)
        VStack(alignment: .leading, spacing: 0) {
            if let claim = card.claim {
                Text(claim)
                    .widgetFont(.claim)
                    .foregroundStyle(labelColor)
                    .padding(.bottom, 2)
            }
            HStack(spacing: 7) {
                Image(systemName: card.icon ?? "checkmark.shield")
                    .widgetFont(.approvalIcon)
                    .foregroundStyle(accentColor)
                Text(card.message)
                    .widgetFont(.cardTitle)
                    .foregroundStyle(titleColor)
                    .lineLimit(2)
            }
            if let detail = card.detail {
                Text(detail)
                    .widgetFont(.description)
                    .foregroundStyle(labelColor)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 5)
            }
            HStack(spacing: 7) {
                ForEach(card.actions, id: \.label) { action in
                    WidgetCardButton(title: action.label, role: action.role, expands: true, action: action.handler)
                }
            }
            .padding(.top, 13)
        }
        .padding(.init(top: 14, leading: 14, bottom: 12, trailing: 14))
        .frame(width: WidgetCardMetrics.requestWidth, alignment: .leading)
    }
}

struct WidgetErrorCard: View {
    @Environment(\.widgetTheme) private var widgetTheme
    @Environment(\.widgetControlsReady) private var controlsReady
    let card: WidgetCard
    @State private var isHeaderHovering = false
    @State private var isCompactHovering = false

    private var titleColor: Color { WidgetTheme.color(widgetTheme.chrome.title) }

    var body: some View {
        if card.isExpanded { expanded } else { compact }
    }

    private var compact: some View {
        Button {
            card.setExpanded?(true)
        } label: {
            HStack(spacing: 8) {
                errorIcon(size: 14)
                Text(card.message).widgetFont(.compactTitle).foregroundStyle(titleColor)
            }
            .fixedSize()
            .padding(.horizontal, WidgetCardMetrics.sidePadding)
            .frame(minHeight: 40)
            .background {
                if isCompactHovering && controlsReady {
                    RoundedRectangle(cornerRadius: WidgetCardMetrics.compactHoverRadius, style: .continuous)
                        .fill(
                            widgetTheme.usesVibrancy
                                ? WidgetTheme.color(widgetTheme.chrome.ghostHoverFill)
                                : WidgetTheme.color(widgetTheme.chrome.ghostFill).opacity(0.65))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(WidgetPressStyle(isReady: controlsReady))
        .onHover { isCompactHovering = $0 }
        .panelPointerOnHover()
        .help("Show error details")
        .accessibilityHint("Show error details")
    }

    private var expandedHeaderLabel: some View {
        HStack(spacing: 7) {
            errorIcon(size: 13.5)
            Text(card.message)
                .widgetFont(.cardTitle)
                .foregroundStyle(titleColor)
                .multilineTextAlignment(.leading)
                .lineLimit(2)
        }
    }

    private var expanded: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                if let setExpanded = card.setExpanded {
                    Button {
                        setExpanded(false)
                    } label: {
                        expandedHeaderLabel
                            .padding(.vertical, 2)
                            .padding(.horizontal, 4)
                            .background {
                                if isHeaderHovering && controlsReady {
                                    RoundedRectangle(
                                        cornerRadius: WidgetCardMetrics.smallControlRadius, style: .continuous
                                    )
                                    .fill(
                                        widgetTheme.usesVibrancy
                                            ? WidgetTheme.color(widgetTheme.chrome.ghostHoverFill)
                                            : WidgetTheme.color(widgetTheme.chrome.ghostFill))
                                }
                            }
                            .padding(.vertical, -2)
                            .padding(.horizontal, -4)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(WidgetPressStyle(isReady: controlsReady))
                    .onHover { isHeaderHovering = $0 }
                    .widgetControl { setExpanded(false) }
                    .help("Collapse error")
                    .accessibilityHint("Collapse error")
                } else {
                    expandedHeaderLabel
                }
                Spacer(minLength: 0)
                if let dismiss = card.dismiss {
                    WidgetDismissButton(action: dismiss)
                        .padding(.trailing, -5)
                }
            }
            if let detail = card.detail { WidgetErrorDescription(text: detail).padding(.top, 6) }
            HStack(spacing: 7) {
                if let copyText = card.copyText { copyButton(copyText) }
                Spacer(minLength: 0)
                ForEach(card.actions, id: \.label) { action in
                    WidgetCardButton(title: action.label, role: .accent, action: action.handler)
                }
            }
            .padding(.top, 13)
        }
        .padding(.init(top: 14, leading: 14, bottom: 12, trailing: 14))
        .frame(width: WidgetCardMetrics.errorWidth, alignment: .leading)
    }

    private func errorIcon(size: CGFloat) -> some View {
        Image(systemName: card.icon ?? "exclamationmark.circle")
            .widgetFont(.errorIcon(size: size))
            .foregroundStyle(WidgetTheme.color(widgetTheme.chrome.errorIcon))
            .accessibilityHidden(true)
    }

    private func copyButton(_ text: String) -> some View {
        WidgetCopyConfirmingButton { isConfirming, trigger in
            WidgetCardButton(
                title: "Copy error", icon: isConfirming ? "checkmark" : "doc.on.doc", role: .ghost,
                foregroundOverride: isConfirming ? WidgetTheme.color(widgetTheme.chrome.success) : nil
            ) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                trigger()
            }
        }
    }
}

private struct WidgetDismissButton: View {
    @Environment(\.widgetTheme) private var widgetTheme
    @Environment(\.widgetControlsReady) private var controlsReady
    let action: @MainActor () -> Void
    @State private var isHovering = false

    var body: some View {
        if !widgetTheme.usesVibrancy {
            let hovered = isHovering && controlsReady
            Button(action: action) {
                Image(systemName: "xmark")
                    .widgetFont(.dismissGlyph)
                    .foregroundStyle(
                        WidgetTheme.color(
                            hovered ? widgetTheme.chrome.dismissHoverForeground : widgetTheme.chrome.dismissForeground)
                    )
                    .frame(width: 22, height: 22)
                    .background(
                        RoundedRectangle(cornerRadius: WidgetCardMetrics.smallControlRadius, style: .continuous)
                            .fill(hovered ? WidgetTheme.color(widgetTheme.chrome.dismissHoverFill) : .clear)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(WidgetPressStyle(isReady: controlsReady))
            .onHover { isHovering = $0 }
            .widgetControl(action)
            .help("Dismiss")
            .accessibilityLabel("Dismiss")
        } else {
            WidgetGhostIconButton(systemName: "xmark", action: action)
                .opacity(controlsReady ? 1 : 0.55)
                .widgetControl(action)
                .help("Dismiss")
                .accessibilityLabel("Dismiss")
        }
    }
}

private struct WidgetErrorDescription: View {
    @Environment(\.widgetTheme) private var widgetTheme
    let text: String

    var body: some View {
        description
            .hidden()
            .frame(maxHeight: WidgetCardMetrics.descriptionMaxHeight, alignment: .top)
            .clipped()
            .accessibilityHidden(true)
            .overlay {
                ScrollView { description }
                    .scrollBounceBehavior(.basedOnSize)
            }
    }

    private var description: some View {
        Text(text)
            .widgetFont(.description)
            .foregroundStyle(WidgetTheme.color(widgetTheme.chrome.label))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.trailing, 7)
    }
}

struct WidgetTranscriptCard: View {
    @Environment(\.widgetTheme) private var widgetTheme
    let card: WidgetCard
    let onResize: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let readout = card.readout {
                WidgetTranscriptCounter(
                    message: card.message, readout: readout, stop: card.stop,
                    labelColor: WidgetTheme.color(widgetTheme.chrome.label),
                    timeColor: WidgetTheme.color(widgetTheme.chrome.title),
                    alertColor: WidgetTheme.color(widgetTheme.chrome.alert),
                    widgetTheme: widgetTheme)
            }
            TranscriptRoll(widgetTheme: widgetTheme, showsFullHeight: card.readout != nil, onResize: onResize)
        }
        .padding(.init(top: 10, leading: 8, bottom: 10, trailing: WidgetCardMetrics.sidePadding))
        .frame(width: WidgetCardMetrics.transcriptWidth, alignment: .leading)
    }
}

struct WidgetTranscriptCounter: View {
    let message: String
    let readout: WidgetReadout
    let stop: WidgetCard.Action?
    var labelColor: Color = WidgetTheme.prismLabel
    var timeColor: Color = WidgetTheme.prismTitle
    var alertColor: Color = WidgetCardMetrics.alert
    var widgetTheme: WidgetTheme = .prism

    private var isCountdown: Bool { if case .countdown = readout { true } else { false } }

    var body: some View {
        HStack(spacing: 9) {
            Text(message).widgetFont(.warningLabel).foregroundStyle(labelColor)
            Spacer(minLength: 0)
            WidgetReadoutText(readout: readout, size: 12, color: isCountdown ? alertColor : timeColor)
            if let stop { WidgetStopButton(action: stop) }
        }
        .environment(\.widgetTheme, widgetTheme)
    }
}

private struct TranscriptRoll: NSViewRepresentable {
    let widgetTheme: WidgetTheme
    let showsFullHeight: Bool
    let onResize: () -> Void

    private var scrollerStyle: TranscriptScroller.Style {
        TranscriptScroller.Style(
            axis: .vertical, font: .systemFont(ofSize: 14), lineHeight: WidgetCardMetrics.transcriptLineHeight,
            past: WidgetTheme.nsColor(widgetTheme.chrome.transcriptPast),
            fresh: WidgetTheme.nsColor(widgetTheme.chrome.transcriptFresh),
            correction: WidgetTheme.nsColor(widgetTheme.chrome.transcriptCorrection),
            fadeLength: 18)
    }

    @MainActor
    final class Coordinator {
        var height: CGFloat = 0
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> TranscriptScroller {
        let scroller = TranscriptScroller(style: scrollerStyle)
        let coordinator = context.coordinator
        coordinator.height = scroller.viewportHeight
        scroller.onContentSizeChange = { [weak scroller] _ in
            guard let scroller, coordinator.height != scroller.viewportHeight else { return }
            coordinator.height = scroller.viewportHeight
            scroller.invalidateIntrinsicContentSize()
            onResize()
        }
        return scroller
    }

    func updateNSView(_ nsView: TranscriptScroller, context: Context) {
        nsView.update(style: scrollerStyle)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: TranscriptScroller, context: Context) -> CGSize? {
        let limit = CGFloat(TranscriptScroller.visibleLines) * WidgetCardMetrics.transcriptLineHeight
        return CGSize(
            width: proposal.width ?? WidgetCardMetrics.transcriptWidth,
            height: showsFullHeight ? limit : nsView.viewportHeight)
    }
}

struct WidgetQueueBadge: View {
    let badge: WidgetBadge
    var widgetTheme: WidgetTheme = .prism

    var body: some View {
        if widgetTheme.usesVibrancy {
            prismBadge
        } else {
            folioBadge
        }
    }

    private var folioBadge: some View {
        let chrome = widgetTheme.chrome
        let shape = Capsule(style: .circular)
        let fill = WidgetTheme.color(badge.failed ? chrome.badgeFailureFill : chrome.badgeSuccessFill)
        let rim = WidgetTheme.color(badge.failed ? chrome.badgeFailureRim : chrome.badgeSuccessRim)
        return Text("\(badge.count)")
            .widgetFont(.badgeCount)
            .monospacedDigit()
            .foregroundStyle(WidgetTheme.color(chrome.badgeForeground))
            .padding(.horizontal, 4)
            .frame(minWidth: 17, minHeight: 17)
            .background(shape.fill(fill))
            .overlay { shape.strokeBorder(rim, lineWidth: 1.2) }
            .shadow(color: WidgetTheme.color(chrome.badgeShadow), radius: 2, y: 1)
            .fixedSize()
            .allowsHitTesting(false)
            .help(badge.summary)
            .accessibilityLabel(badge.summary)
    }

    private var prismBadge: some View {
        let chrome = widgetTheme.chrome
        let tint = WidgetTheme.color(badge.failed ? chrome.badgeFailureFill : chrome.badgeSuccessFill)
        let rim = WidgetTheme.color(badge.failed ? chrome.badgeFailureRim : chrome.badgeSuccessRim)
        let shape = Capsule(style: .circular)
        return Text("\(badge.count)")
            .widgetFont(.badgeCount)
            .monospacedDigit()
            .foregroundStyle(WidgetTheme.color(chrome.badgeForeground))
            .shadow(color: .black.opacity(0.4), radius: 1, y: 1)
            .padding(.horizontal, 4)
            .frame(minWidth: 17, minHeight: 17)
            .background {
                shape.fill(.thinMaterial)
                    .environment(\.colorScheme, .dark)
                    .overlay { shape.fill(tint) }
                    .overlay {
                        shape.fill(
                            RadialGradient(
                                colors: [.white.opacity(0.32), .clear], center: .init(x: 0.33, y: 0),
                                startRadius: 0, endRadius: 11))
                    }
            }
            .overlay { shape.strokeBorder(rim, lineWidth: 0.8) }
            .shadow(color: WidgetTheme.color(chrome.badgeShadow), radius: 2, y: 1)
            .fixedSize()
            .allowsHitTesting(false)
            .help(badge.summary)
            .accessibilityLabel(badge.summary)
    }
}

struct WidgetRouteTag: View {
    let label: String
    var widgetTheme: WidgetTheme = .prism

    static let maxWidth: CGFloat = 220
    private static let fontSize: CGFloat = 11

    static func width(for label: String) -> CGFloat {
        let text = (label as NSString).size(withAttributes: [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .medium)
        ])
        return min(maxWidth, ceil(text.width) + 34)
    }

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "arrow.up.right").widgetFont(.routeArrow)
            Text(label).widgetFont(.routeLabel).lineLimit(1).truncationMode(.tail)
        }
        .foregroundStyle(WidgetTheme.color(widgetTheme.chrome.routeTagForeground))
        .padding(.horizontal, 9)
        .frame(height: WidgetPanelGeometry.routeTagHeight)
        .background(Capsule().fill(WidgetTheme.color(widgetTheme.chrome.routeTagBackground)))
        .frame(width: Self.width(for: label))
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Dictation goes to a client identifying itself as \(label)")
    }
}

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

    static func rgb(_ hex: UInt32) -> NSColor {
        NSColor(
            srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }

    static let primary = Color(nsColor: rgb(0x7041E9))
    static let danger = Color(nsColor: rgb(0x953C3B))
    static let stop = Color(nsColor: rgb(0xC7413D))
    static let alert = Color(
        nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(.csRed) : rgb(0xB3302C)
        })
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

struct WidgetCardButton: View {
    let title: String
    var icon: String?
    var fill: Color?
    var foreground: Color = .csTitle
    var expands = false
    let action: @MainActor () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let icon { Image(systemName: icon).font(.system(size: 11, weight: .medium)) }
                Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1)
            }
            .foregroundStyle(fill == nil ? foreground : .white)
            .frame(maxWidth: expands ? .infinity : nil)
            .padding(.horizontal, 11)
            .frame(height: 29)
            .background {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(fill ?? .csWell)
                    .brightness(isHovering ? 0.06 : 0)
            }
            .overlay {
                if fill == nil {
                    RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.csBorder, lineWidth: 0.6)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .widgetControl(action)
    }
}

struct WidgetStopButton: View {
    let action: WidgetCard.Action

    var body: some View {
        Button(action: action.handler) {
            Image(systemName: "stop.fill")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(Circle().fill(WidgetCardMetrics.stop))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .widgetControl(action.handler)
        .help(action.label)
        .accessibilityLabel(action.label)
    }
}

struct WidgetReadoutText: View {
    let readout: WidgetReadout
    var size: CGFloat = 13
    var color: Color = .csTitle

    var body: some View {
        TimelineView(.periodic(from: scheduleStart, by: 1)) { context in
            Text(Self.label(for: readout, at: context.date))
                .font(.system(size: size, weight: .semibold))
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
    let card: WidgetCard
    var onResize: () -> Void = {}

    var body: some View {
        HStack(spacing: 9) {
            if !card.message.isEmpty, card.kind != .meeting || card.readout == nil {
                Text(card.message).foregroundStyle(Color.csTitle).fixedSize()
            }
            if let readout = card.readout { WidgetReadoutText(readout: readout) }
            ForEach(card.warnings, id: \.self) { warning in
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .labelStyle(.titleAndIcon)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(WidgetCardMetrics.alert)
                    .fixedSize()
            }
            if let stop = card.stop { WidgetStopButton(action: stop).padding(.trailing, -7) }
        }
        .font(.system(size: 12.5, weight: .medium))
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
    let card: WidgetCard
    let followsAnimation: Bool

    private var isMicrophoneStatus: Bool {
        if case .status(.microphoneUnavailable) = card.kind { return true }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                if card.isWorking {
                    ProgressView().controlSize(.small).scaleEffect(0.85).frame(width: 15, height: 15)
                } else if let icon = card.icon {
                    Image(systemName: icon)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.csLabel)
                        .frame(width: 15, height: 15)
                }
                Text(card.message).foregroundStyle(Color.csTitle).fixedSize()
                if card.kind == .download, let id = card.identitySuffix { WidgetDownloadPercent(id: id) }
                if let fix = card.actions.first {
                    WidgetCardButton(title: fix.label, fill: WidgetCardMetrics.primary, action: fix.handler)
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
        .font(.system(size: 12.5, weight: .medium))
        .padding(.leading, followsAnimation ? 6 : WidgetCardMetrics.sidePadding)
        .padding(.trailing, isMicrophoneStatus ? 12 : WidgetCardMetrics.sidePadding)
    }
}

private struct WidgetDownloadPercent: View {
    let id: String

    var body: some View {
        Text(LocalModelStore.shared.downloadProgress[id].map { "\(Int($0 * 100))%" } ?? "")
            .font(.system(size: 12.5, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(Color.csTitle)
            .frame(width: 38, alignment: .trailing)
    }
}

private struct WidgetDownloadMeter: View {
    let id: String

    var body: some View {
        Capsule().fill(Color.csWell)
            .frame(height: 3)
            .overlay {
                Capsule().fill(Color.csOk)
                    .scaleEffect(x: LocalModelStore.shared.downloadProgress[id] ?? 0, anchor: .leading)
            }
            .clipShape(Capsule())
            .accessibilityHidden(true)
    }
}

struct WidgetApprovalCard: View {
    let card: WidgetCard

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let claim = card.claim {
                Text(claim)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.csLabel)
                    .padding(.bottom, 2)
            }
            HStack(spacing: 7) {
                Image(systemName: card.icon ?? "checkmark.shield")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.csVoice)
                Text(card.message)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Color.csTitle)
                    .lineLimit(2)
            }
            if let detail = card.detail {
                Text(detail)
                    .font(.system(size: 13))
                    .foregroundStyle(Color.csLabel)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 5)
            }
            HStack(spacing: 7) {
                ForEach(card.actions, id: \.label) { action in
                    WidgetCardButton(
                        title: action.label, fill: fill(action.role), expands: true, action: action.handler)
                }
            }
            .padding(.top, 13)
        }
        .padding(.init(top: 14, leading: 14, bottom: 12, trailing: 14))
        .frame(width: WidgetCardMetrics.requestWidth, alignment: .leading)
    }

    private func fill(_ role: WidgetCard.Action.Role) -> Color? {
        switch role {
        case .accent: WidgetCardMetrics.primary
        case .destructive, .stop: WidgetCardMetrics.danger
        case .ghost: nil
        }
    }
}

struct WidgetErrorCard: View {
    let card: WidgetCard

    var body: some View {
        if card.isExpanded { expanded } else { compact }
    }

    private var compact: some View {
        Button {
            card.setExpanded?(true)
        } label: {
            HStack(spacing: 8) {
                errorIcon(size: 14)
                Text(card.message).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.csTitle)
            }
            .fixedSize()
            .padding(.horizontal, WidgetCardMetrics.sidePadding)
            .frame(minHeight: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .panelPointerOnHover()
        .help("Show error details")
        .accessibilityHint("Show error details")
    }

    private var expanded: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Button {
                    card.setExpanded?(false)
                } label: {
                    HStack(spacing: 7) {
                        errorIcon(size: 13.5)
                        Text(card.message)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(Color.csTitle)
                            .multilineTextAlignment(.leading)
                            .lineLimit(2)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .widgetControl { card.setExpanded?(false) }
                .help("Collapse error")
                .accessibilityHint("Collapse error")
                Spacer(minLength: 0)
                if let dismiss = card.dismiss {
                    GhostIconButton(systemName: "xmark", action: dismiss)
                        .widgetControl(dismiss)
                        .help("Dismiss")
                        .accessibilityLabel("Dismiss")
                        .padding(.trailing, -5)
                }
            }
            if let detail = card.detail { WidgetErrorDescription(text: detail).padding(.top, 6) }
            HStack(spacing: 7) {
                if let copyText = card.copyText { copyButton(copyText) }
                Spacer(minLength: 0)
                ForEach(card.actions, id: \.label) { action in
                    WidgetCardButton(title: action.label, fill: WidgetCardMetrics.primary, action: action.handler)
                }
            }
            .padding(.top, 13)
        }
        .padding(.init(top: 14, leading: 14, bottom: 12, trailing: 14))
        .frame(width: WidgetCardMetrics.errorWidth, alignment: .leading)
    }

    private func errorIcon(size: CGFloat) -> some View {
        Image(systemName: card.icon ?? "exclamationmark.circle")
            .font(.system(size: size, weight: .medium))
            .foregroundStyle(Color.csRed)
            .accessibilityHidden(true)
    }

    private func copyButton(_ text: String) -> some View {
        CopyConfirmingButton { isConfirming, trigger in
            WidgetCardButton(
                title: "Copy error", icon: isConfirming ? "checkmark" : "doc.on.doc",
                foreground: isConfirming ? .csOk : .csTitle
            ) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                trigger()
            }
        }
    }
}

private struct WidgetErrorDescription: View {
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
            .font(.system(size: 13))
            .foregroundStyle(Color.csLabel)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.trailing, 7)
    }
}

struct WidgetTranscriptCard: View {
    let card: WidgetCard
    let onResize: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let readout = card.readout {
                WidgetTranscriptCounter(message: card.message, readout: readout, stop: card.stop)
            }
            TranscriptRoll(showsFullHeight: card.readout != nil, onResize: onResize)
        }
        .padding(.init(top: 10, leading: 8, bottom: 10, trailing: WidgetCardMetrics.sidePadding))
        .frame(width: WidgetCardMetrics.transcriptWidth, alignment: .leading)
    }
}

struct WidgetTranscriptCounter: View {
    let message: String
    let readout: WidgetReadout
    let stop: WidgetCard.Action?
    var labelColor: Color = .csLabel
    var timeColor: Color = .csTitle

    private var isCountdown: Bool { if case .countdown = readout { true } else { false } }

    var body: some View {
        HStack(spacing: 9) {
            Text(message).font(.system(size: 11.5, weight: .medium)).foregroundStyle(labelColor)
            Spacer(minLength: 0)
            WidgetReadoutText(readout: readout, size: 12, color: isCountdown ? WidgetCardMetrics.alert : timeColor)
            if let stop { WidgetStopButton(action: stop) }
        }
    }
}

private struct TranscriptRoll: NSViewRepresentable {
    let showsFullHeight: Bool
    let onResize: () -> Void

    private static let style = TranscriptScroller.Style(
        axis: .vertical, font: .systemFont(ofSize: 14), lineHeight: WidgetCardMetrics.transcriptLineHeight,
        past: NSColor(Color.csLabel), fresh: NSColor(Color.csTitle), correction: .csVoice, fadeLength: 18)

    @MainActor
    final class Coordinator {
        var height: CGFloat = 0
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> TranscriptScroller {
        let scroller = TranscriptScroller(style: Self.style)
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

    func updateNSView(_ nsView: TranscriptScroller, context: Context) {}

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: TranscriptScroller, context: Context) -> CGSize? {
        let limit = CGFloat(TranscriptScroller.visibleLines) * WidgetCardMetrics.transcriptLineHeight
        return CGSize(
            width: proposal.width ?? WidgetCardMetrics.transcriptWidth,
            height: showsFullHeight ? limit : nsView.viewportHeight)
    }
}

struct WidgetQueueBadge: View {
    let badge: WidgetBadge

    var body: some View {
        let tint = badge.failed ? WidgetCardMetrics.rgb(0xC62035) : WidgetCardMetrics.rgb(0x00834E)
        let rim = badge.failed ? WidgetCardMetrics.rgb(0xFFAFBB) : WidgetCardMetrics.rgb(0xA1FFCE)
        let shape = Capsule(style: .circular)
        Text("\(badge.count)")
            .font(.system(size: 11, weight: .bold))
            .monospacedDigit()
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.4), radius: 1, y: 1)
            .padding(.horizontal, 4)
            .frame(minWidth: 17, minHeight: 17)
            .background {
                shape.fill(.thinMaterial)
                    .environment(\.colorScheme, .dark)
                    .overlay { shape.fill(Color(nsColor: tint).opacity(0.84)) }
                    .overlay {
                        shape.fill(
                            RadialGradient(
                                colors: [.white.opacity(0.32), .clear], center: .init(x: 0.33, y: 0),
                                startRadius: 0, endRadius: 11))
                    }
            }
            .overlay { shape.strokeBorder(Color(nsColor: rim).opacity(0.82), lineWidth: 0.8) }
            .shadow(color: .black.opacity(0.22), radius: 2, y: 1)
            .fixedSize()
            .allowsHitTesting(false)
            .help(badge.summary)
            .accessibilityLabel(badge.summary)
    }
}

struct WidgetRouteTag: View {
    let label: String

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
            Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .semibold))
            Text(label).font(.system(size: Self.fontSize, weight: .medium)).lineLimit(1).truncationMode(.tail)
        }
        .foregroundStyle(Color(nsColor: WidgetCardMetrics.rgb(0xDFD3FF)))
        .padding(.horizontal, 9)
        .frame(height: WidgetPanelGeometry.routeTagHeight)
        .background(Capsule().fill(Color(nsColor: WidgetCardMetrics.rgb(0x24202E))))
        .frame(width: Self.width(for: label))
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Dictation goes to a client identifying itself as \(label)")
    }
}

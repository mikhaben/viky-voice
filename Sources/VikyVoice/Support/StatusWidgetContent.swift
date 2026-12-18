import AppKit
import SwiftUI

@MainActor
struct StatusWidgetContent: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    let style: WidgetStyle
    let componentView: NSView
    var card: WidgetCard?
    var showsAnimation = true
    var keepsLeading = false
    var caption: EmberCaptionView?
    var badge: WidgetBadge?
    var routeLabel: String?
    var recording: WidgetRecordingControls?
    var outsets = WidgetPanelGeometry.Outsets()
    var onResize: () -> Void = {}

    var body: some View {
        Group {
            if let caption {
                EmberCaptionRepresentable(caption: caption)
                    .frame(width: EmberCaptionView.surfaceSize(isTimed: card?.readout != nil).width)
                    .frame(height: EmberCaptionView.surfaceSize(isTimed: card?.readout != nil).height)
            } else {
                glass.overlay(alignment: .topTrailing) {
                    if let badge {
                        WidgetQueueBadge(badge: badge)
                            .offset(x: WidgetPanelGeometry.badgeOverhang, y: -WidgetPanelGeometry.badgeOverhang)
                            .modifier(WidgetFadeIn())
                    }
                }
            }
        }
        .overlay(alignment: .top) {
            if let routeLabel {
                WidgetRouteTag(label: routeLabel)
                    .fixedSize()
                    .offset(y: -WidgetPanelGeometry.routeTagHeight - WidgetPanelGeometry.routeTagGap)
                    .modifier(WidgetFadeIn())
            }
        }
        .padding(.init(top: outsets.top, leading: outsets.side, bottom: outsets.bottom, trailing: outsets.side))
        .panelBaseCursor()
    }

    private var glass: some View {
        HStack(spacing: 0) {
            if showsAnimation {
                WidgetAnimationRepresentable(componentView: componentView)
                    .frame(width: style.widgetSize.width, height: style.widgetSize.height)
                    .modifier(WidgetFadeIn())
            }
            if let recording, recording.isVisible {
                recording
                    .environment(\.colorScheme, isDark ? .dark : colorScheme)
                    .onGeometryChange(for: CGFloat.self) {
                        $0.size.width
                    } action: { _, _ in
                        onResize()
                    }
            }
            if let card { content(for: card).modifier(WidgetFadeIn()).id(card.fadeIdentity) }
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: alignment)
        .background {
            Color(nsColor: EmberCaptionView.surfaceColor)
                .opacity(isDark ? 1 : 0)
                .animation(WidgetFadeIn.curve, value: isDark)
        }
        .background {
            Self.warmingTint
                .overlay {
                    Capsule().strokeBorder(Color(.sRGB, red: 178 / 255, green: 132 / 255, blue: 1, opacity: 0.4))
                }
                .opacity(warming ? 1 : 0)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.28), value: warming)
        }
        .glassChrome(radius: radius, radiusForSize: { [radius] in min(radius, min($0.width, $0.height) / 2) })
    }

    private var warming: Bool { card?.kind == .status(.warming) }

    private static let warmingTint = LinearGradient(
        colors: [
            Color(.sRGB, red: 46 / 255, green: 32 / 255, blue: 76 / 255, opacity: 0.72),
            Color(.sRGB, red: 28 / 255, green: 18 / 255, blue: 50 / 255, opacity: 0.78),
        ], startPoint: .top, endPoint: .bottom)

    private var isDark: Bool { style == .ember && card == nil }

    private var alignment: Alignment {
        if card?.kind == .error { return .topLeading }
        return keepsLeading ? .leading : .top
    }

    private var radius: CGFloat {
        guard let card else { return style.cornerRadius }
        return switch card.kind {
        case .approval: WidgetCardMetrics.cardRadius
        case .error: card.isExpanded ? WidgetCardMetrics.cardRadius : 20
        case .transcript: WidgetCardMetrics.transcriptRadius
        case .download: WidgetCardMetrics.downloadRadius
        case .status(.microphoneUnavailable): 26
        case .meeting, .timedTake, .status, .preparingModel: 21
        }
    }

    @ViewBuilder
    private func content(for card: WidgetCard) -> some View {
        switch card.kind {
        case .approval: WidgetApprovalCard(card: card)
        case .error: WidgetErrorCard(card: card)
        case .transcript: WidgetTranscriptCard(card: card, onResize: onResize)
        case .meeting, .timedTake: WidgetReadingRow(card: card, onResize: onResize)
        case .status(.warming): EmptyView()
        case .status(.paused), .status(.cancelled):
            let paused = card.kind == .status(.paused)
            Text(card.message)
                .font(.system(size: paused ? 10.5 : 12, weight: .semibold))
                .tracking(paused ? 1.12 : -0.12)
                .foregroundStyle(feedbackColor(paused: paused))
                .lineLimit(1)
                .padding(.leading, 3)
                .frame(width: card.compactLabelWidth, alignment: .leading)
                .clipped()
        case .status where card.keepsAnimation: WidgetReadingRow(card: card, onResize: onResize)
        case .status, .preparingModel, .download: WidgetMessageRow(card: card, followsAnimation: showsAnimation)
        }
    }

    private func feedbackColor(paused: Bool) -> Color {
        guard colorScheme == .dark else { return paused ? .csTitle : WidgetCardMetrics.alert }
        return Color(nsColor: WidgetCardMetrics.rgb(paused ? 0xE0E0EA : 0xFFB3AF))
    }
}

struct WidgetRecordingControls: View {
    let isPaused: Bool
    let isMicMuted: Bool
    let elapsed: (@MainActor (Date) -> TimeInterval)?
    let pause: WidgetCard.Action
    let mute: WidgetCard.Action

    var feedback: String? { isPaused ? "PAUSED" : (isMicMuted ? "MIC MUTED" : nil) }
    var isVisible: Bool { feedback != nil || elapsed != nil }

    var body: some View {
        HStack(spacing: 5) {
            if let feedback {
                Text(feedback)
                    .font(.system(size: 10.5, weight: .semibold))
                    .tracking(1.12)
                    .foregroundStyle(isPaused ? Color.csTitle : WidgetCardMetrics.alert)
                    .fixedSize()
            }
            if let elapsed {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(WidgetReadoutText.elapsedLabel(elapsed(context.date)))
                        .font(.system(size: 13, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(Color.csTitle)
                        .padding(.horizontal, 4)
                        .fixedSize()
                }
                Rectangle().fill(Color.csDivider).frame(width: 1, height: 14)
                control(mute, icon: isMicMuted ? "mic.slash.fill" : "mic", muted: isMicMuted)
                control(pause, icon: isPaused ? "play.fill" : "pause.fill")
            }
        }
        .padding(.leading, 3)
        .padding(.trailing, 6)
    }

    private func control(_ action: WidgetCard.Action, icon: String, muted: Bool = false) -> some View {
        Button(action: action.handler) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(muted ? Color.white : .csTitle)
                .frame(width: 26, height: 26)
                .background(muted ? WidgetCardMetrics.stop : Color.csWell, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .widgetControl(action.handler)
        .help(action.label)
        .accessibilityLabel(action.label)
    }
}

struct WidgetFadeIn: ViewModifier {
    static let duration = 0.18
    static let curve = Animation.easeOut(duration: duration)

    @State private var isShown = false

    func body(content: Content) -> some View {
        content
            .opacity(isShown ? 1 : 0)
            .animation(Self.curve, value: isShown)
            .onAppear { isShown = true }
    }
}

extension WidgetCard {
    var compactLabelWidth: CGFloat? {
        switch kind {
        case .status(.paused): 75
        case .status(.cancelled): 78
        case .status(.warming): 0
        default: nil
        }
    }

    var fadeIdentity: String {
        kind == .transcript ? "\(kind)" : "\(kind)|\(message)|\(isExpanded)|\(identitySuffix ?? "")"
    }

    var controlIdentity: String? {
        hasActions ? "\(kind)|\(identitySuffix ?? message)|\(isExpanded)" : nil
    }
}

struct WidgetAnimationRepresentable: NSViewRepresentable {
    let componentView: NSView

    func makeNSView(context: Context) -> WidgetAnimationHostView {
        let host = WidgetAnimationHostView()
        host.mount(componentView)
        return host
    }

    func updateNSView(_ nsView: WidgetAnimationHostView, context: Context) {
        nsView.mount(componentView)
    }
}

private struct EmberCaptionRepresentable: NSViewRepresentable {
    let caption: EmberCaptionView

    func makeNSView(context: Context) -> WidgetAnimationHostView {
        let host = WidgetAnimationHostView()
        host.mount(caption)
        return host
    }

    func updateNSView(_ nsView: WidgetAnimationHostView, context: Context) {
        nsView.mount(caption)
    }
}

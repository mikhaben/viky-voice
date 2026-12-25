import AppKit
import SwiftUI

@MainActor
struct StatusWidgetContent: View {
    var widgetTheme: WidgetTheme = .prism
    var rim: WidgetCapsuleRim = .resting
    let style: WidgetStyle
    let componentView: NSView
    var card: WidgetCard?
    var showsAnimation = true
    var keepsLeading = false
    var caption: EmberCaptionView?
    var badge: WidgetBadge?
    var routeLabel: String?
    var recording: WidgetRecordingControls?
    var controlsGate: WidgetControlsGate?
    var outsets = WidgetPanelGeometry.Outsets()
    var onResize: () -> Void = {}

    var theme: AppTheme { widgetTheme.id }

    var body: some View {
        Group {
            if let caption {
                EmberCaptionRepresentable(caption: caption)
                    .frame(width: EmberCaptionView.surfaceSize(isTimed: card?.readout != nil).width)
                    .frame(height: EmberCaptionView.surfaceSize(isTimed: card?.readout != nil).height)
            } else {
                surface.overlay(alignment: .topTrailing) {
                    if let badge {
                        WidgetQueueBadge(badge: badge, widgetTheme: widgetTheme)
                            .offset(x: WidgetPanelGeometry.badgeOverhang, y: -WidgetPanelGeometry.badgeOverhang)
                            .modifier(WidgetFadeIn())
                    }
                }
            }
        }
        .overlay(alignment: .top) {
            if let routeLabel {
                WidgetRouteTag(label: routeLabel, widgetTheme: widgetTheme)
                    .fixedSize()
                    .offset(y: -WidgetPanelGeometry.routeTagHeight - WidgetPanelGeometry.routeTagGap)
                    .modifier(WidgetFadeIn())
            }
        }
        .padding(.init(top: outsets.top, leading: outsets.side, bottom: outsets.bottom, trailing: outsets.side))
        .environment(\.theme, Theme.named(widgetTheme.colors))
        .environment(\.widgetTheme, widgetTheme)
        .environment(\.colorScheme, widgetTheme.colorScheme)
        .environment(\.widgetControlsReady, controlsGate?.isReady ?? true)
        .panelBaseCursor()
    }

    @ViewBuilder
    private var surface: some View {
        if widgetTheme.usesVibrancy {
            glass
        } else {
            paper
        }
    }

    private var paper: some View {
        let stroke = widgetTheme.rimStroke(for: rim)
        let shape = WidgetChromeShape(fixed: radius, live: { [radius] in min(radius, min($0.width, $0.height) / 2) })
        return chromeContent(darkOverride: false)
            .background {
                WidgetTheme.color(widgetTheme.chrome.paperFill)
                    .overlay { paperGrain }
            }
            .overlay {
                shape.stroke(WidgetTheme.color(stroke.color), lineWidth: stroke.width * 2)
            }
            .overlay(alignment: .top) {
                shape.stroke(
                    LinearGradient(
                        colors: [WidgetTheme.color(widgetTheme.chrome.topHighlight), .clear],
                        startPoint: .top, endPoint: .bottom),
                    lineWidth: 2
                )
                .mask(LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .center))
            }
            .overlay(alignment: .bottom) {
                shape.stroke(
                    LinearGradient(
                        colors: [.clear, WidgetTheme.color(widgetTheme.chrome.bottomEdge)],
                        startPoint: .top, endPoint: .bottom),
                    lineWidth: 2
                )
                .mask(LinearGradient(colors: [.clear, .black], startPoint: .center, endPoint: .bottom))
            }
            .clipShape(shape)
    }

    @ViewBuilder
    private var paperGrain: some View {
        if widgetTheme.isDark, let tile = widgetTheme.darkPaperGrainTile {
            Rectangle()
                .fill(.image(tile, scale: 1))
                .allowsHitTesting(false)
        } else {
            PaperGrainOverlay(opacity: 1)
        }
    }

    private var glass: some View {
        let stroke = widgetTheme.rimStroke(for: rim)
        return chromeContent(darkOverride: isEmberDarkSurface)
            .background {
                WidgetTheme.color(widgetTheme.chrome.emberSurface)
                    .opacity(isEmberDarkSurface ? 1 : 0)
                    .animation(WidgetFadeIn.curve, value: isEmberDarkSurface)
            }
            .widgetGlassChrome(
                radius: radius,
                borderColor: WidgetTheme.color(stroke.color),
                borderLineWidth: stroke.width * 2,
                widgetTheme: widgetTheme,
                radiusForSize: { [radius] in min(radius, min($0.width, $0.height) / 2) }
            )
    }

    private var stacksLiveHeaderOverCard: Bool {
        guard let card else { return false }
        let isBlockCard = card.kind == .approval || (card.kind == .error && card.isExpanded)
        return isBlockCard && (showsAnimation || recording?.isVisible == true)
    }

    private func chromeContent(darkOverride: Bool) -> some View {
        let controlTheme = darkOverride ? widgetTheme.darkVariant : widgetTheme
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                if showsAnimation {
                    WidgetAnimationRepresentable(componentView: componentView)
                        .frame(width: style.widgetSize.width, height: style.widgetSize.height)
                        .modifier(WidgetFadeIn())
                }
                if let recording, recording.isVisible {
                    recording
                        .environment(\.widgetTheme, controlTheme)
                        .environment(\.colorScheme, controlTheme.colorScheme)
                        .onGeometryChange(for: CGFloat.self) {
                            $0.size.width
                        } action: { _, _ in
                            onResize()
                        }
                }
                if let card, !stacksLiveHeaderOverCard {
                    content(for: card).modifier(WidgetFadeIn()).id(card.fadeIdentity)
                }
            }
            if let card, stacksLiveHeaderOverCard {
                Rectangle()
                    .fill(WidgetTheme.color(widgetTheme.chrome.divider))
                    .frame(height: 1)
                content(for: card).modifier(WidgetFadeIn()).id(card.fadeIdentity)
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: alignment)
    }

    private var isEmberDarkSurface: Bool { style == .ember && card == nil }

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
        case .status(.warming):
            Text(card.message)
                .widgetFont(.compactLabel)
                .tracking(-0.12)
                .foregroundStyle(WidgetTheme.color(widgetTheme.chrome.title))
                .lineLimit(1)
                .padding(.leading, 3)
                .frame(width: card.compactLabelWidth, alignment: .leading)
                .clipped()
        case .status(.paused), .status(.cancelled), .status(.noSpeech):
            let paused = card.kind == .status(.paused)
            let labelColor: Color.Resolved =
                switch card.kind {
                case .status(.paused): widgetTheme.chrome.pausedLabel
                case .status(.cancelled): widgetTheme.chrome.cancelledLabel
                default: widgetTheme.chrome.noSpeechLabel
                }
            Text(card.message)
                .widgetFont(paused ? .compactCaps : .compactLabel)
                .tracking(paused ? 1.12 : -0.12)
                .foregroundStyle(WidgetTheme.color(labelColor))
                .lineLimit(1)
                .padding(.leading, 3)
                .frame(width: card.compactLabelWidth, alignment: .leading)
                .clipped()
        case .status where card.keepsAnimation: WidgetReadingRow(card: card, onResize: onResize)
        case .status, .preparingModel, .download: WidgetMessageRow(card: card, followsAnimation: showsAnimation)
        }
    }
}

struct WidgetRecordingControls: View {
    @Environment(\.widgetTheme) private var widgetTheme
    @Environment(\.widgetControlsReady) private var controlsReady
    let isPaused: Bool
    let isMicMuted: Bool
    let elapsed: (@MainActor (Date) -> TimeInterval)?
    let pause: WidgetCard.Action
    let mute: WidgetCard.Action

    var feedback: String? { isPaused ? "PAUSED" : (isMicMuted ? "MIC MUTED" : nil) }
    var isVisible: Bool { feedback != nil || elapsed != nil }

    var body: some View {
        let chrome = widgetTheme.chrome
        let readoutColor = widgetTheme.usesVibrancy ? chrome.title : chrome.accent
        HStack(spacing: 5) {
            if let feedback {
                Text(feedback)
                    .widgetFont(.compactCaps)
                    .tracking(1.12)
                    .foregroundStyle(WidgetTheme.color(isPaused ? chrome.pausedLabel : chrome.alert))
                    .fixedSize()
            }
            if let elapsed {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(WidgetReadoutText.elapsedLabel(elapsed(context.date)))
                        .widgetFont(.readout(size: 13))
                        .monospacedDigit()
                        .foregroundStyle(WidgetTheme.color(readoutColor))
                        .padding(.horizontal, 4)
                        .fixedSize()
                }
                Rectangle()
                    .fill(WidgetTheme.color(chrome.divider))
                    .frame(width: 1, height: 14)
                WidgetRoundControlButton(
                    action: mute, icon: isMicMuted ? "mic.slash.fill" : "mic", muted: isMicMuted,
                    widgetTheme: widgetTheme, controlsReady: controlsReady)
                WidgetRoundControlButton(
                    action: pause, icon: isPaused ? "play.fill" : "pause.fill", muted: false,
                    widgetTheme: widgetTheme, controlsReady: controlsReady)
            }
        }
        .padding(.leading, 3)
        .padding(.trailing, 6)
    }
}

private struct WidgetRoundControlButton: View {
    let action: WidgetCard.Action
    let icon: String
    let muted: Bool
    let widgetTheme: WidgetTheme
    let controlsReady: Bool
    @State private var isHovering = false

    private var foreground: Color {
        if muted { return WidgetTheme.color(widgetTheme.chrome.onStop) }
        return WidgetTheme.color(widgetTheme.chrome.roundControlForeground)
    }

    private var fill: Color {
        if muted {
            return WidgetTheme.color(
                isHovering && controlsReady ? widgetTheme.chrome.stopHoverFill : widgetTheme.chrome.stopFill)
        }
        return WidgetTheme.color(
            isHovering && controlsReady
                ? widgetTheme.chrome.roundControlHoverFill : widgetTheme.chrome.roundControlFill)
    }

    var body: some View {
        Button(action: action.handler) {
            Image(systemName: icon)
                .widgetFont(.controlGlyph)
                .foregroundStyle(foreground)
                .frame(width: 26, height: 26)
                .background {
                    Circle()
                        .fill(fill)
                        .brightness(muted && widgetTheme.brightensOnHover && isHovering && controlsReady ? 0.08 : 0)
                }
                .overlay {
                    if !muted, widgetTheme.chrome.roundControlBorder.opacity > 0 {
                        Circle().strokeBorder(WidgetTheme.color(widgetTheme.chrome.roundControlBorder), lineWidth: 0.7)
                    }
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
        case .status(.cancelled), .status(.noSpeech): 78
        case .status(.warming): 86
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

import AppKit
import QuartzCore
import SwiftUI

struct WidgetPreview: NSViewRepresentable {
    let style: WidgetStyle
    let state: WidgetVisualState
    var microphoneLevel: (@MainActor () -> Float)?

    func makeCoordinator() -> Coordinator { Coordinator() }

    private func resolvedTheme(in environment: EnvironmentValues) -> WidgetTheme {
        WidgetTheme.resolved(colors: environment.theme.colors, colorScheme: environment.colorScheme)
    }

    func makeNSView(context: Context) -> WidgetAnimationHostView {
        let host = WidgetAnimationHostView()
        context.coordinator.reconcile(
            style: style, state: state, microphoneLevel: microphoneLevel,
            widgetTheme: resolvedTheme(in: context.environment), host: host)
        return host
    }

    func updateNSView(_ host: WidgetAnimationHostView, context: Context) {
        context.coordinator.reconcile(
            style: style, state: state, microphoneLevel: microphoneLevel,
            widgetTheme: resolvedTheme(in: context.environment), host: host)
    }

    static func dismantleNSView(_ host: WidgetAnimationHostView, coordinator: Coordinator) {
        coordinator.park()
    }

    @MainActor
    final class Coordinator {
        private var style: WidgetStyle?
        private var widgetTheme: WidgetTheme?
        private var component: WidgetMotionView?
        private let started = CACurrentMediaTime()

        func park() { component?.update(.parked) }

        func reconcile(
            style: WidgetStyle,
            state: WidgetVisualState,
            microphoneLevel: (@MainActor () -> Float)?,
            widgetTheme: WidgetTheme,
            host: WidgetAnimationHostView
        ) {
            if style != self.style || component == nil {
                component?.update(.parked)
                self.style = style
                self.widgetTheme = widgetTheme
                let created = Self.makeComponent(style, widgetTheme: widgetTheme)
                component = created
                host.mount(created.contentView)
            } else if widgetTheme != self.widgetTheme {
                self.widgetTheme = widgetTheme
                component?.setTheme(widgetTheme)
            }
            var provider: (() -> Float)?
            if state.isVoiceReactive {
                if let microphoneLevel {
                    provider = { MainActor.assumeIsolated { microphoneLevel() } }
                } else {
                    provider = { [started] in
                        Coordinator.synthLevel(for: state, at: CACurrentMediaTime() - started)
                    }
                }
            }
            component?.update(WidgetAnimationInput(state: state, levelProvider: provider))
        }

        private static func makeComponent(_ style: WidgetStyle, widgetTheme: WidgetTheme) -> WidgetMotionView {
            let frame = NSRect(origin: .zero, size: style.widgetSize)
            switch style {
            case .fluid: return FluidWidgetView(frame: frame, theme: widgetTheme)
            case .matrix: return MatrixDotView(frame: frame, theme: widgetTheme)
            case .voiceBars: return VoiceBarsWidgetView(frame: frame, theme: widgetTheme)
            case .voiceWave: return VoiceWaveWidgetView(frame: frame, theme: widgetTheme)
            case .ember: return EmberWidgetView(frame: frame, theme: widgetTheme)
            }
        }

        static func synthLevel(for state: WidgetVisualState, at t: Double) -> Float {
            let loudness = Float(min(1, max(0, 0.5 + 0.4 * abs(sin(t * 3.1)) + 0.1 * sin(t * 7.7))))
            return state == .speaking ? loudness : -40 + 28 * loudness
        }
    }
}

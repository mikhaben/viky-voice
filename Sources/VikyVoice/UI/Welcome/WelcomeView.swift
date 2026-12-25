import SwiftUI

@MainActor
@Observable
final class WelcomeStageState {
    var isVisible = true
}

struct WelcomeLayout {
    static let designSize = CGSize(width: 1100, height: 880)

    let size: CGSize

    var unit: CGFloat {
        let fitted = min(size.width / Self.designSize.width, size.height / Self.designSize.height)
        return min(1.25, max(0.62, fitted))
    }

    func x(_ fraction: CGFloat) -> CGFloat { size.width * fraction }
    func y(_ fraction: CGFloat) -> CGFloat { size.height * fraction }

    func bubble(for step: WelcomeStep) -> (center: CGPoint, diameter: CGFloat) {
        let spot: (x: CGFloat, y: CGFloat, diameter: CGFloat) =
            switch step {
            case .hello: (0.5, 0.3, 290)
            case .microphone: (0.5, 0.36, 370)
            case .firstWords: (0.5, 0.21, 170)
            case .typing: (0.18, 0.27, 190)
            case .rewrite, .more: (0.5, 0.16, 120)
            case .look: (0.5, 0.45, 260)
            }
        return (CGPoint(x: size.width * spot.x, y: size.height * spot.y), spot.diameter * unit)
    }
}

struct WelcomeView: View {
    @Bindable var model: WelcomeModel
    let stageState: WelcomeStageState
    var animates = true
    let defaults: UserDefaults

    var body: some View {
        WelcomeStage(model: model, stageState: stageState, animates: animates)
            .themed()
            .defaultAppStorage(defaults)
    }
}

struct WelcomeStage: View {
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(SettingsKeys.widgetStyle) private var widgetStyle = SettingsDefaults.widgetStyle
    @Bindable var model: WelcomeModel
    let stageState: WelcomeStageState
    let animates: Bool
    @State private var recolorOrigin: CGPoint?

    private var moves: Bool { animates && !reduceMotion }

    var body: some View {
        let palette = StagePalette(theme: theme, scheme: colorScheme)
        GeometryReader { geometry in
            let layout = WelcomeLayout(size: geometry.size)
            ZStack(alignment: .topLeading) {
                WelcomeBackdrop(color: palette[.stage], origin: recolorOrigin, animates: moves)
                if theme.id == .folio { PaperGrainOverlay() }
                WindowDragHandle().frame(height: 60)
                bubble(layout)
                step(layout)
                    .id(model.step)
                    .transition(.opacity)
                    .disabled(model.sheet != nil)
                    .accessibilityHidden(model.sheet != nil)
                tools()
                if let sheet = model.sheet {
                    palette[.stage].opacity(0.72)
                        .contentShape(Rectangle())
                        .onTapGesture { model.sheet = nil }
                        .accessibilityHidden(true)
                    WelcomeSheetView(model: model, sheet: sheet)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .environment(\.stage, palette)
            .environment(\.stageUnit, layout.unit)
            .environment(\.welcomeAnimates, moves)
            .coordinateSpace(.named(WelcomeBackdrop.space))
        }
        .clipShape(RoundedRectangle(cornerRadius: theme.metrics.windowRadius, style: .continuous))
        .animation(moves ? .easeOut(duration: 0.25) : nil, value: model.step)
        .animation(moves ? .easeOut(duration: 0.2) : nil, value: model.sheet)
        .ignoresSafeArea()
        .onChange(of: model.captureNeed, initial: true) { model.meetCaptureNeed() }
        .onChange(of: model.appState.practice.outcome) { _, outcome in model.receive(outcome) }
        .task(id: model.isTalking) { await model.followVoice() }
        .task { await model.watchPermissions() }
        .onDisappear { model.releaseCapture() }
    }

    private func bubble(_ layout: WelcomeLayout) -> some View {
        let spot = layout.bubble(for: model.step)
        let state = WelcomePose.state(of: model)
        let hearsUser = model.isTalking || model.isCheckingMicrophone || model.appState.activeTake != nil
        let level: @MainActor () -> Float = { [appState = model.appState] in appState.currentMicrophoneLevelDB }
        let glide: Animation? = moves ? .timingCurve(0.5, 0, 0.1, 1.12, duration: 0.9) : nil
        return VikyBubble(
            style: widgetStyle,
            state: stageState.isVisible && animates ? state : .idle,
            diameter: spot.diameter,
            litParts: WelcomePose.litParts(of: model),
            microphoneLevel: hearsUser ? level : nil
        )
        .position(spot.center)
        .animation(glide, value: model.step)
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func step(_ layout: WelcomeLayout) -> some View {
        switch model.step {
        case .hello: WelcomeHello(model: model, layout: layout)
        case .microphone: WelcomeMicrophone(model: model, layout: layout)
        case .firstWords: WelcomeFirstWords(model: model, layout: layout)
        case .typing: WelcomeTyping(model: model, layout: layout)
        case .rewrite: WelcomeRewriteStep(model: model, layout: layout)
        case .more: WelcomeMore(model: model, layout: layout)
        case .look: WelcomeLook(model: model, layout: layout, recolorOrigin: $recolorOrigin)
        }
    }

    private func tools() -> some View {
        HStack(spacing: 16) {
            if model.canGoBack { StageButton("Back", kind: .link) { model.back() } }
            StageButton("Skip", kind: .link) { model.finish() }
            StageCloseButton { model.dismiss() }
        }
        .padding(.top, 18)
        .padding(.trailing, 18)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

@MainActor
enum WelcomePose {
    static func state(of model: WelcomeModel) -> WidgetVisualState {
        if model.appState.activeTake != nil { return .recording }
        if model.isTyping { return .processing }
        switch model.step {
        case .hello: return .speaking
        case .microphone: return model.isCheckingMicrophone ? .recording : .idle
        case .look: return .recording
        case .firstWords, .typing, .rewrite, .more: return .idle
        }
    }

    static func litParts(of model: WelcomeModel) -> Int? {
        model.step == .hello ? nil : model.step.index
    }
}

private struct WelcomeBackdrop: View {
    static let space = "welcome.stage"

    let color: Color
    let origin: CGPoint?
    let animates: Bool
    @State private var settled: Color?
    @State private var spread: CGFloat = 1

    var body: some View {
        GeometryReader { geometry in
            let reach = hypot(geometry.size.width, geometry.size.height) * 2
            let center = origin ?? CGPoint(x: geometry.size.width / 2, y: geometry.size.height / 2)
            (settled ?? color)
                .overlay {
                    if settled != nil {
                        Circle()
                            .fill(color)
                            .frame(width: reach, height: reach)
                            .scaleEffect(spread)
                            .position(center)
                    }
                }
                .clipped()
        }
        .onChange(of: color) { previous, _ in
            guard animates, origin != nil else { return }
            settled = previous
            spread = 0
            withAnimation(.timingCurve(0.45, 0, 0.2, 1, duration: 0.62)) {
                spread = 1
            } completion: {
                settled = nil
            }
        }
    }
}

private struct WelcomeEntrance: ViewModifier {
    @Environment(\.welcomeAnimates) private var animates
    let order: Int
    @State private var hasEntered = false

    func body(content: Content) -> some View {
        let isShown = hasEntered || !animates
        content
            .opacity(isShown ? 1 : 0)
            .offset(y: isShown ? 0 : 14)
            .onAppear {
                withAnimation(.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.5).delay(Double(order) * 0.06)) {
                    hasEntered = true
                }
            }
    }
}

extension View {
    func welcomeEntrance(_ order: Int) -> some View { modifier(WelcomeEntrance(order: order)) }
}

extension EnvironmentValues {
    @Entry var welcomeAnimates = true
}

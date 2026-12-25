import AppKit
import Testing
import VikyEngineCore

@testable import VikyVoice

@MainActor
final class MountedWidget {
    let store = IsolatedStore()
    let settings = SettingsScratch()
    let appState: AppState
    let controller: StatusWidgetController
    let panel: WidgetPanel
    let interaction: WidgetInteractionView

    init(
        style: WidgetStyle = .matrix,
        theme: AppTheme = .prism,
        screens: @escaping @MainActor () -> [WidgetPanelPlacement.Screen] = WidgetPanelPlacement.connectedScreens
    ) throws {
        controller = StatusWidgetController(screens: screens, presentPanel: { $0.orderFrontImperceptibly() })
        settings.useStubTranscriptionProvider()
        settings.set(theme.rawValue, for: SettingsKeys.appTheme)
        settings.set(style.rawValue, for: SettingsKeys.widgetStyle)
        settings.set(true, for: SettingsKeys.widgetOverFullScreen)
        WidgetCardCenter.shared.clearOnPreflightPass()
        LiveTranscriptCenter.shared.endTakeNow()
        appState = AppState(
            makeDictationSession: { _ in IdleDictationSession() }, playSystemSound: { _ in },
            captureDeliveryOrigin: { nil }, dictationRouter: DictationRouter(), store: store.store)
        let existing = NSApplication.shared.windows.map(ObjectIdentifier.init)
        controller.configure(appState: appState)
        panel = try #require(
            NSApplication.shared.windows.lazy.compactMap { $0 as? WidgetPanel }
                .first { !existing.contains(ObjectIdentifier($0)) })
        panel.alphaValue = 0.01
        interaction = try #require(panel.contentView as? WidgetInteractionView)
        #expect(panel.isVisible)
    }

    func show(_ card: WidgetCard?, state: WidgetVisualState = .idle, badge: WidgetBadge? = nil) async {
        controller.testVisualState = state
        controller.testCard = card
        controller.testBadge = badge
        controller.render()
        await settle()
    }

    func settle() async {
        try? await Task.sleep(for: .milliseconds(300))
        for _ in 0..<200 where controller.isPanelMoving || interaction.controlsReadyAt == .infinity {
            try? await Task.sleep(for: .milliseconds(10))
        }
        interaction.layoutSubtreeIfNeeded()
    }

    func views<View: NSView>(of type: View.Type, in root: NSView? = nil) -> [View] {
        (root ?? interaction).subviews.flatMap { view in
            ((view as? View).map { [$0] } ?? []) + views(of: type, in: view)
        }
    }

    func tearDown() {
        controller.clearAllTestOverrides()
        WidgetCardCenter.shared.clearOnPreflightPass()
        LiveTranscriptCenter.shared.endTakeNow()
        panel.close()
        settings.restore()
        store.removeFiles()
    }
}

@MainActor
private final class IdleDictationSession: DictationSessionProtocol {
    let events: AsyncStream<EngineEvent>
    private let continuation: AsyncStream<EngineEvent>.Continuation

    init() { (events, continuation) = AsyncStream<EngineEvent>.makeStream() }

    func setCapturePaused(_ paused: Bool) -> Bool { true }

    func send(_ command: EngineCommand) async {
        switch command {
        case .startTurn:
            continuation.yield(.turnStarted(turn: 1, origin: .human))
            continuation.yield(.audioLevel(rms: 0.1, peak: 0.2, source: .capture))
        case .cancelTurn(let reason):
            continuation.yield(.turnCancelled(turn: 1, reason: reason, verdict: nil))
        default: break
        }
    }
    func takeAudio(for turn: TurnID) async -> [Float]? { nil }
    func shutdown() async { continuation.finish() }
}

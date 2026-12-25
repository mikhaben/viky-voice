import AppKit
import SwiftUI

@MainActor
final class WelcomeWindowController {
    enum Destination: Equatable {
        case whereItStopped
        case tour
    }

    struct Surroundings {
        var defaults: @MainActor () -> UserDefaults = { SettingsPreferences.defaults }
        var place: @MainActor (NSWindow) -> Void = { WindowManager.shared.place($0) }
        var rememberFrame: @MainActor (NSRect) -> Void = { WindowManager.shared.rememberFrame($0) }
        var show: @MainActor (NSWindow) -> Void = { window in
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            window.invalidateShadow()
        }
        var localSpeech: @MainActor () -> WelcomeModel.LocalSpeech = { .live(.shared) }
        var mainPane: @MainActor () -> Pane? = { WindowManager.shared.visiblePane }
        var closeMainWindow: @MainActor () -> Void = { WindowManager.shared.close() }
        var openMainWindow: @MainActor (Pane?) -> Void = { WindowManager.shared.show(pane: $0) }
        var leaveDock: @MainActor () -> Void = { NSApp.setActivationPolicy(.accessory) }
    }

    static let shared = WelcomeWindowController()

    private let surroundings: Surroundings
    private let stage = WelcomeStageState()
    private weak var appState: AppState?
    private var window: GlassWindow?
    private(set) var model: WelcomeModel?
    private var pane: Pane?
    private var observers: [any NSObjectProtocol] = []

    init(surroundings: Surroundings = Surroundings()) {
        self.surroundings = surroundings
    }

    var isWindowVisible: Bool { window?.isVisible == true }
    var windowForTesting: NSWindow? { window }

    func configure(appState: AppState) { self.appState = appState }

    func presentAtLaunch() {
        guard !WelcomeModel.isTourCompleted(in: surroundings.defaults()) else { return }
        present(.whereItStopped)
    }

    func presentAtReopen() -> Bool {
        guard isWindowVisible || !WelcomeModel.isTourCompleted(in: surroundings.defaults()) else { return false }
        present(.whereItStopped)
        return true
    }

    func present(_ destination: Destination) {
        guard let appState else { return }
        if let window {
            surroundings.show(window)
            return
        }
        let defaults = surroundings.defaults()
        let step: WelcomeStep =
            switch destination {
            case .whereItStopped: WelcomeModel.savedStep(in: defaults)
            case .tour: .hello
            }
        let model = WelcomeModel(
            appState: appState, step: step, localSpeech: surroundings.localSpeech(), defaults: defaults
        ) { [weak self] in self?.close(opensApp: $0) }
        self.model = model
        open(model, defaults: defaults)
    }

    func close(opensApp: Bool = false) {
        guard let window, let model else { return }
        self.window = nil
        self.model = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        model.retire()
        window.ignoresMouseEvents = true
        let returnPane = pane
        pane = nil
        surroundings.rememberFrame(window.frame)
        Task { [weak self] in
            window.contentView = nil
            window.orderOut(nil)
            window.close()
            self?.finishClosing(opensApp: opensApp || returnPane != nil, pane: returnPane)
        }
    }

    private func finishClosing(opensApp: Bool, pane: Pane?) {
        guard window == nil else { return }
        if opensApp {
            surroundings.openMainWindow(pane)
        } else if surroundings.mainPane() == nil {
            surroundings.leaveDock()
        }
    }

    private func open(_ model: WelcomeModel, defaults: UserDefaults) {
        let window = WindowManager.makeWindow()
        window.animationBehavior = .none
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenNone]
        window.title = "Welcome to Viky Voice"
        window.onCancel = { [weak model] in model?.dismiss() }
        window.contentView = WindowManager.makeHostingView(
            rootView: WelcomeView(model: model, stageState: stage, defaults: defaults))
        self.window = window
        surroundings.place(window)
        observe(window, model: model)
        stage.isVisible = true
        surroundings.show(window)
        if let mainPane = surroundings.mainPane() {
            pane = mainPane
            surroundings.closeMainWindow()
        }
    }

    private func observe(_ window: NSWindow, model: WelcomeModel) {
        let center = NotificationCenter.default
        observers = [
            center.addObserver(
                forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
            ) { [weak model] _ in
                MainActor.assumeIsolated { model?.isInFront = true }
            },
            center.addObserver(
                forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
            ) { [weak model] _ in
                MainActor.assumeIsolated { model?.isInFront = false }
            },
            center.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: nil
            ) { [weak self, weak window] _ in
                Task { @MainActor [weak self, weak window] in
                    guard let self, let window, window === self.window else { return }
                    self.stage.isVisible = window.occlusionState.contains(.visible)
                }
            },
        ]
    }
}

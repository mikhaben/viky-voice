import AppKit
import SwiftUI
import Testing

@testable import VikyVoice

@Suite("Welcome window", .serialized, .timeLimit(.minutes(2)), IsolatedSettings())
@MainActor
struct WelcomeWindowTests {
    @MainActor
    private final class Stage {
        var shown = 0
        var closings = 0
        var frame = NSRect(x: 120, y: 140, width: 940, height: 750)
        var opened: [Pane?] = []
        var leftDock = 0
        var downloads = 0
        var mainPane: Pane?
        let isolated = IsolatedStore()
        let controller: WelcomeWindowController
        let appState: AppState

        init(tourDone: Bool = false) {
            _ = NSApplication.shared
            if tourDone { SettingsPreferences.defaults.set(true, forKey: SettingsKeys.onboardingCompleted) }
            appState = AppState(store: isolated.store)
            var surroundings = WelcomeWindowController.Surroundings()
            let relay = Relay()
            surroundings.place = { window in
                if let frame = relay.stage?.frame { window.setFrame(frame, display: false) }
            }
            surroundings.rememberFrame = {
                relay.stage?.frame = $0
                relay.stage?.closings += 1
            }
            surroundings.show = { window in
                relay.stage?.shown += 1
                window.ignoresMouseEvents = true
                window.orderFrontImperceptibly()
            }
            surroundings.localSpeech = {
                WelcomeModel.LocalSpeech(
                    readiness: { _ in .downloading(0) }, download: { _ in relay.stage?.downloads += 1 })
            }
            surroundings.mainPane = { relay.stage?.mainPane }
            surroundings.closeMainWindow = { relay.stage?.mainPane = nil }
            surroundings.openMainWindow = { relay.stage?.opened.append($0) }
            surroundings.leaveDock = { relay.stage?.leftDock += 1 }
            controller = WelcomeWindowController(surroundings: surroundings)
            relay.stage = self
            controller.configure(appState: appState)
        }

        func finishClosing() async {
            let closed = await pollUntil { self.opened.count + self.leftDock == self.closings }
            #expect(closed && closings > 0, "the welcome window never finished closing")
        }

        func press(_ label: String, until hasWorked: @MainActor () -> Bool) async throws {
            let window = try #require(controller.windowForTesting)
            let root = try #require(window.contentView)
            root.layoutSubtreeIfNeeded()
            #expect(
                await pollUntil { AccessibilityTestSupport.find(in: root, label: label) != nil }, "no \(label) button")
            let worked = await pollUntil {
                if let button = AccessibilityTestSupport.find(in: root, label: label) {
                    _ = AccessibilityTestSupport.press(button, in: window)
                }
                try? await Task.sleep(for: .milliseconds(200))
                return hasWorked()
            }
            #expect(worked, "\(label) did nothing")
        }
    }

    @MainActor
    private final class Relay {
        weak var stage: Stage?
    }

    @Test("the tour resumes where it was closed, in one window")
    func opensWhereItStopped() async throws {
        let stage = Stage()
        stage.controller.present(.whereItStopped)
        #expect(stage.controller.model?.step == .hello)
        let window = try #require(stage.controller.windowForTesting)
        stage.controller.model?.next()
        stage.controller.present(.whereItStopped)
        #expect(stage.controller.windowForTesting === window)
        #expect(stage.controller.model?.step == .microphone)
        #expect(await pollUntil { stage.downloads == 1 })
        #expect(stage.shown == 2)
        stage.controller.close()
        await stage.finishClosing()
        #expect(stage.opened.isEmpty)
        #expect(stage.leftDock == 1)
        stage.controller.present(.whereItStopped)
        #expect(stage.controller.model?.step == .microphone)
        stage.controller.close()
        await stage.finishClosing()
    }

    @Test("Skip on the first screen ends in the app and stays skipped after a relaunch")
    func skipsFromTheFirstScreen() async throws {
        let stage = Stage()
        stage.controller.presentAtLaunch()
        #expect(stage.controller.model?.step == .hello)
        try await stage.press("Skip") { stage.controller.model == nil }
        await stage.finishClosing()
        #expect(stage.opened == [nil])
        #expect(stage.leftDock == 0)

        let relaunched = Stage()
        relaunched.controller.presentAtLaunch()
        #expect(!relaunched.controller.presentAtReopen())
        #expect(relaunched.shown == 0)
    }

    @Test("the last step ends in the app")
    func lastStepEndsInTheApp() async throws {
        SettingsPreferences.defaults.set(WelcomeStep.look.rawValue, forKey: SettingsKeys.onboardingStep)
        let stage = Stage()
        stage.controller.presentAtLaunch()
        #expect(stage.controller.model?.step == .look)
        try await stage.press("Perfect") { stage.controller.model == nil }
        await stage.finishClosing()
        #expect(stage.opened == [nil])
        #expect(!stage.controller.presentAtReopen())
    }

    @Test("a Mac that finished the tour with the removed offer step opens straight into the app")
    func finishedTourWithTheRemovedStep() {
        SettingsPreferences.defaults.set("offer", forKey: SettingsKeys.onboardingStep)
        let finished = Stage(tourDone: true)
        finished.controller.presentAtLaunch()
        #expect(!finished.controller.presentAtReopen())
        #expect(finished.shown == 0)
    }

    @Test("a Mac left on the removed offer step gets a tour it can leave")
    func unfinishedTourOnTheRemovedStep() async throws {
        SettingsPreferences.defaults.set("offer", forKey: SettingsKeys.onboardingStep)
        let stage = Stage()
        stage.controller.presentAtLaunch()
        #expect(stage.controller.model?.step == .hello)
        try await stage.press("Skip") { stage.controller.model == nil }
        await stage.finishClosing()
        #expect(stage.opened == [nil])
        #expect(!stage.controller.presentAtReopen())
    }

    @Test("skipping a replay returns to the page it was started from")
    func skippedReplayReturns() async throws {
        let stage = Stage(tourDone: true)
        stage.mainPane = .general
        stage.controller.present(.tour)
        #expect(stage.controller.model?.step == .hello)
        try await stage.press("Skip") { stage.controller.model == nil }
        await stage.finishClosing()
        #expect(stage.opened == [.general])
    }

    @Test("the main window opens while the tour is unfinished")
    func tourDoesNotLockTheApp() {
        let stage = Stage()
        let manager = WindowManager(
            defaults: SettingsPreferences.defaults, keychainBackend: InMemoryKeychain(),
            presentWindow: { $0.orderFrontImperceptibly() }, onCloseWindow: {})
        manager.configure(appState: stage.appState)
        manager.show(pane: .general)
        #expect(manager.visiblePane == .general)
        manager.close()
    }

    @Test("the tour takes the settings window's place and size and gives both back")
    func sharesTheSettingsWindow() async throws {
        let stage = Stage(tourDone: true)
        stage.mainPane = .general
        stage.controller.present(.tour)
        let window = try #require(stage.controller.windowForTesting)
        #expect(window.frame == stage.frame)
        #expect(window.minSize == WindowManager.minimumSize)
        #expect(window.styleMask.contains(.resizable))
        #expect(stage.mainPane == nil)
        let moved = NSRect(x: 200, y: 100, width: 1000, height: 700)
        window.setFrame(moved, display: false)
        window.cancelOperation(nil)
        await stage.finishClosing()
        #expect(stage.frame == moved)
        #expect(stage.opened == [.general])
        #expect(stage.leftDock == 0)
    }

    @Test("the settings window opens where the tour was closed")
    func settingsOpenWhereTheTourWas() throws {
        let stage = Stage(tourDone: true)
        let manager = WindowManager(
            defaults: SettingsPreferences.defaults, keychainBackend: InMemoryKeychain(),
            presentWindow: { $0.orderFrontImperceptibly() }, onCloseWindow: {})
        manager.configure(appState: stage.appState)
        let screen = try #require(NSScreen.screens.first).visibleFrame
        let frame = NSRect(x: screen.minX + 30, y: screen.minY + 20, width: 800, height: 640)
        manager.rememberFrame(frame)
        manager.show(pane: .general)
        #expect(manager.activeWindowForTesting?.frame == frame)
        #expect(manager.visiblePane == .general)
        let tour = WindowManager.makeWindow()
        manager.place(tour)
        #expect(tour.frame == frame)
        manager.close()
        #expect(manager.visiblePane == nil)
    }

    @Test("stage text keeps its contrast in every look")
    func stageContrast() {
        for colors in ThemeColors.allCases {
            for scheme in [ColorScheme.light, .dark] {
                let palette = StagePalette(theme: Theme.named(colors), scheme: scheme)
                let pairs: [(StageRole, StageRole, Double)] = [
                    (.ink, .stage, 4.5), (.text, .stage, 4.5), (.label, .stage, 4.5), (.danger, .stage, 4.5),
                    (.onFill, .fill, 4.5), (.cardInk, .card, 4.5), (.cardText, .card, 4.5), (.cardLabel, .card, 4.5),
                    (.fill, .stage, 1.9), (.ink, .control, 4.5),
                ]
                for (front, back, minimum) in pairs {
                    let ratio = palette.resolved(front).contrast(with: palette.resolved(back))
                    #expect(ratio >= minimum, "\(colors.rawValue) \(scheme) \(front) on \(back): \(ratio)")
                }
            }
        }
    }

    @Test("the tour's fonts and agent logos ship with the app")
    func bundledArt() {
        #expect(StageFace.display.isBundled)
        #expect(StageFace.body.isBundled)
        for agent in AgentLogo.Agent.allCases {
            #expect(AgentLogo.image(agent).size.width > 0, "\(agent.name) has no logo")
        }
    }
}

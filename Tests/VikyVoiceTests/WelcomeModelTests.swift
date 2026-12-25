import AppKit
import Foundation
import Testing

@testable import VikyVoice

@Suite("Welcome tour", .serialized, .timeLimit(.minutes(1)), IsolatedSettings())
@MainActor
struct WelcomeModelTests {
    private let defaults = SettingsPreferences.defaults
    private let isolated = IsolatedStore()

    private var appState: AppState { AppState(store: isolated.store) }

    @Test("Continue walks every step in order and the last one ends in the app")
    func walksEveryStep() async {
        await WelcomeFixtures.allow(microphone: .authorized, typing: true)
        defer { PermissionsMonitor.setProbeForTesting(nil) }
        var endings: [Bool] = []
        let model = WelcomeFixtures.model(appState, onClose: { endings.append($0) })
        var visited = [model.step]
        while endings.isEmpty, visited.count < 20 {
            model.next()
            if endings.isEmpty { visited.append(model.step) }
        }
        #expect(visited == WelcomeStep.allCases)
        #expect(endings == [true])
        #expect(model.isTourCompleted)
    }

    @Test("Skip ends the tour in the app from every step", arguments: WelcomeStep.allCases)
    func skipsFromEveryStep(step: WelcomeStep) {
        var endings: [Bool] = []
        defaults.set(step.rawValue, forKey: SettingsKeys.onboardingStep)
        WelcomeFixtures.model(appState, at: step, onClose: { endings.append($0) }).finish()
        #expect(endings == [true])
        #expect(WelcomeModel.isTourCompleted(in: defaults))
        #expect(defaults.string(forKey: SettingsKeys.onboardingStep) == nil)
    }

    @Test("the last step saves the login choice, and Skip leaves the setting alone")
    func savesLoginChoiceOnlyAtTheEnd() async {
        LoginItemStore.setProbeForTesting(status: { (true, .notRegistered) }, update: { $0 ? .enabled : .disabled })
        defer { LoginItemStore.setProbeForTesting(status: nil) }
        LoginItemStore.shared.refresh(defaults: defaults)
        #expect(await waitForObserved(within: .seconds(1)) { LoginItemStore.shared.isInstalled == true })
        let isOn = { defaults.bool(forKey: SettingsKeys.launchAtLogin) }

        WelcomeFixtures.model(appState, at: .look).finish()
        #expect(!isOn())

        defaults.set(false, forKey: SettingsKeys.onboardingCompleted)
        let model = WelcomeFixtures.model(appState, at: .look)
        #expect(model.opensAtLogin)
        model.next()
        #expect(isOn())

        let replay = WelcomeFixtures.model(appState, at: .look)
        #expect(replay.opensAtLogin)
        replay.opensAtLogin = false
        replay.next()
        #expect(!isOn())
        #expect(!WelcomeFixtures.model(appState, at: .look).opensAtLogin)
    }

    @Test("without a microphone the tour skips the step that needs one, both ways")
    func skipsFirstWordsWithoutMicrophone() async {
        await WelcomeFixtures.allow(microphone: .denied, typing: false)
        defer { PermissionsMonitor.setProbeForTesting(nil) }
        let model = WelcomeFixtures.model(appState, at: .microphone)
        #expect(model.isMicrophoneBlocked)
        model.next()
        #expect(model.step == .typing)
        model.back()
        #expect(model.step == .microphone)
    }

    @Test("the tour resumes where it was closed and starts the download on the way in")
    func resumesWhereItStopped() async {
        let appState = self.appState
        var downloads = 0
        let model = WelcomeFixtures.model(appState, speech: .downloading(0), download: { downloads += 1 })
        #expect(downloads == 0)
        model.start()
        #expect(await pollUntil { downloads == 1 })
        model.next()
        #expect(WelcomeModel.savedStep(in: defaults) == model.step)
        #expect(!model.isTourCompleted)
    }

    @Test("replaying a finished tour does not send the next launch back into it")
    func replayKeepsTheTourFinished() {
        defaults.set(true, forKey: SettingsKeys.onboardingCompleted)
        let model = WelcomeFixtures.model(appState)
        model.next()
        #expect(model.step == .microphone)
        #expect(model.isTourCompleted)
        #expect(defaults.string(forKey: SettingsKeys.onboardingStep) == nil)
    }

    @Test("a saved step this version does not have starts the tour over")
    func unknownSavedStep() {
        defaults.set("offer", forKey: SettingsKeys.onboardingStep)
        #expect(WelcomeModel.savedStep(in: defaults) == .hello)
    }

    @Test("the microphone opens only on the steps that listen")
    func listensOnlyWhereItSays() async {
        await WelcomeFixtures.allow(microphone: .authorized, typing: true)
        defer { PermissionsMonitor.setProbeForTesting(nil) }
        let state = appState
        for step in WelcomeStep.allCases {
            let need = WelcomeFixtures.model(state, at: step).captureNeed
            switch step {
            case .microphone: #expect(need == .level)
            case .firstWords, .typing: #expect(need == .practice(step))
            default: #expect(need == .none)
            }
        }
        let waiting = WelcomeFixtures.model(state, at: .firstWords, speech: .downloading(0.4))
        waiting.reloadSpeechSelection()
        #expect(waiting.obstacle == .speech)
        #expect(waiting.captureNeed == .none)
        let listening = WelcomeFixtures.model(state, at: .firstWords)
        listening.sheet = .shortcut
        #expect(listening.captureNeed == .none)
        listening.sheet = nil
        listening.retire()
        #expect(listening.captureNeed == .none)
    }

    @Test("pausing Viky or losing a permission closes the practice")
    func practiceFollowsWhatIsAllowed() async {
        await WelcomeFixtures.allow(microphone: .authorized, typing: true)
        defer { PermissionsMonitor.setProbeForTesting(nil) }
        let state = appState
        let model = WelcomeFixtures.model(state, at: .firstWords)
        model.meetCaptureNeed()
        #expect(state.practice.isOpen)
        state.togglePause()
        #expect(model.obstacle == .paused)
        model.meetCaptureNeed()
        #expect(!state.practice.isOpen)
        state.togglePause()
        await WelcomeFixtures.allow(microphone: .denied, typing: true)
        #expect(model.obstacle == .microphone)
    }

    @Test("working in another app types there, and words already spoken to Viky still arrive")
    func practiceStopsInOtherApps() async {
        await WelcomeFixtures.allow(microphone: .authorized, typing: true)
        defer { PermissionsMonitor.setProbeForTesting(nil) }
        let state = appState
        let model = WelcomeFixtures.model(state, at: .firstWords)
        model.meetCaptureNeed()
        let take = UUID()
        state.practice.admit(take)
        model.isInFront = false
        #expect(model.captureNeed == .practice(.firstWords))
        #expect(state.practice.absorb(URLError(.notConnectedToInternet)))
        #expect(model.captureNeed == .none)
        model.meetCaptureNeed()
        #expect(model.problem != nil)
        let elsewhere = UUID()
        state.practice.admit(elsewhere)
        #expect(!state.practice.owns(elsewhere))
        model.isInFront = true
        model.meetCaptureNeed()
        #expect(state.practice.isOpen)
    }

    @Test("what was heard stays on its own step")
    func hearsPerStep() async {
        await WelcomeFixtures.allow(microphone: .authorized, typing: true)
        defer { PermissionsMonitor.setProbeForTesting(nil) }
        let model = WelcomeFixtures.model(appState, at: .firstWords)
        model.meetCaptureNeed()
        model.receive(.nothingHeard)
        #expect(model.problem?.contains("didn’t catch") == true)
        model.receive(.typed(text: "Hi Viky", seconds: 2))
        #expect(model.problem == nil)
        #expect(model.heard[.firstWords]?.text == "Hi Viky")
        #expect(model.heard[.typing] == nil)
        model.sayAgain()
        #expect(model.heard[.firstWords] == nil)
    }

    @Test("Escape closes an open sheet before the tour")
    func escapeClosesTheSheetFirst() async {
        var endings: [Bool] = []
        let model = WelcomeFixtures.model(appState, at: .firstWords, onClose: { endings.append($0) })
        model.sheet = .cloud
        model.dismiss()
        #expect(model.sheet == nil)
        #expect(endings.isEmpty)
        model.dismiss()
        #expect(endings == [false])
    }

    @Test("the speed line compares with typing only when speaking was faster")
    func speedLine() {
        let quick = HeardWords(text: "one two three four five six seven eight nine ten", seconds: 4)
        #expect(WelcomeScript.speed(of: quick) == "10 words in 4 seconds. Typing them takes most people 15.")
        let slow = HeardWords(text: "hello", seconds: 5)
        #expect(WelcomeScript.speed(of: slow) == "1 word, and you didn’t touch the keyboard.")
    }

    @Test("an account name that is not a person's name is left out")
    func namesOnlyPeople() {
        #expect(WelcomeScript(fullName: "Sam Rivers").firstName == "Sam")
        #expect(WelcomeScript(fullName: "").firstName == nil)
        #expect(WelcomeScript(fullName: "12345").firstName == nil)
        #expect(WelcomeScript(fullName: "administrator-account").firstName == nil)
        #expect(WelcomeScript(fullName: "").words(for: .firstWords).map(\.text).contains("me"))
    }
}

import Foundation
import Testing
import VikyEngineCore

@testable import VikyVoice

@MainActor
@Suite(.serialized, IsolatedSettings())
struct BluetoothMicReuseTests {
    @Test(arguments: [false, true], [false, true])
    func switchingTheDefaultDuringSilenceKeepsBluetoothSettlingQuiet(
        soundsEnabled: Bool, keepWarm: Bool
    ) async throws {
        let defaults = SettingsPreferences.defaults
        defaults.set(keepWarm, forKey: SettingsKeys.keepBluetoothMicWarm)
        defaults.set(soundsEnabled, forKey: SettingsKeys.soundsEnabled)
        let settings = SettingsScratch()
        settings.useStubTranscriptionProvider()
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let session = SwitchingInputSession()
        let hold = FakeBluetoothMicHold()
        let state = AppState(
            makeDictationSession: { _ in session }, playSystemSound: { session.playedSounds.append($0) },
            captureCueRouteForInput: { $0 == "headset-b" ? .bluetooth : .ordinary }, store: fixture.store)
        state.bluetoothMicReuse.install(hold, defaults: defaults)
        let take = try #require(state.startRecording())
        try #require(await pollUntil { state.microphoneState == .ready })
        session.hear(0)
        try #require(await pollUntil { state.captureHearing == .digitalSilence })

        let queriesDuringSilence = session.bindingQueries
        session.uid = "headset-b"
        session.hear(0.00005)
        session.hear(0.00006)
        try #require(await pollUntil { abs(state.currentMicrophoneLevelDB - 20 * log10(0.00006)) < 0.1 })
        #expect(state.presentationState == .starting)

        session.hear(0.25)
        session.hear(0.5)
        try #require(await pollUntil { abs(state.currentMicrophoneLevelDB - 20 * log10(0.5)) < 0.1 })
        #expect(state.captureHearing == .sound)
        let queriesAtReadiness = session.bindingQueries
        #expect(queriesAtReadiness == queriesDuringSilence + 1)
        session.hear(0.4)
        session.hear(0.2)
        try #require(await pollUntil { abs(state.currentMicrophoneLevelDB - 20 * log10(0.2)) < 0.1 })
        #expect(session.bindingQueries == queriesAtReadiness)
        #expect(session.playedSounds.isEmpty)
        #expect(hold.armedUIDs.isEmpty)
        #expect(state.cancelTake(take))
    }

    @Test
    func holdRequiresOptInAndBothLiveSignalsFromTheSameTake() {
        let defaults = SettingsPreferences.defaults
        let hold = FakeBluetoothMicHold()
        let reuse = BluetoothMicReuse()
        reuse.install(hold, defaults: defaults)
        let first = UUID()
        reuse.startManualTake(first)
        reuse.didBind("actual", for: first)
        reuse.confirmAudio(boundUID: "actual", for: first, selection: .systemDefault)
        reuse.stop(for: first)
        #expect(hold.armedUIDs.isEmpty)
        #expect(hold.idleCount == 0)

        defaults.set(true, forKey: SettingsKeys.keepBluetoothMicWarm)
        let stoppedBeforeBinding = UUID()
        reuse.startManualTake(stoppedBeforeBinding)
        reuse.stop(for: stoppedBeforeBinding)
        reuse.didBind("late", for: stoppedBeforeBinding)
        reuse.confirmAudio(boundUID: "late", for: stoppedBeforeBinding, selection: .systemDefault)
        #expect(hold.armedUIDs.isEmpty)

        let next = UUID()
        reuse.startManualTake(next)
        reuse.didBind("actual", for: next)
        reuse.confirmAudio(boundUID: "late", for: stoppedBeforeBinding, selection: .systemDefault)
        #expect(hold.armedUIDs.isEmpty)
        reuse.confirmAudio(boundUID: "actual", for: next, selection: .systemDefault)
        reuse.confirmAudio(boundUID: "actual", for: next, selection: .systemDefault)
        #expect(hold.armedUIDs == ["actual"])
    }

    @Test(arguments: [
        AudioDeviceSelection.systemDefault,
        .device(uid: "missing-pin", modelID: nil),
        .device(uid: "actual", modelID: nil),
    ])
    func warmthRequiresSystemDefaultSelectionOrAnExactPin(selection: AudioDeviceSelection) {
        let defaults = SettingsPreferences.defaults
        defaults.set(true, forKey: SettingsKeys.keepBluetoothMicWarm)
        let hold = FakeBluetoothMicHold()
        let reuse = BluetoothMicReuse()
        reuse.install(hold, defaults: defaults)
        let take = UUID()
        reuse.startManualTake(take)
        reuse.didBind("actual", for: take)
        reuse.confirmAudio(boundUID: "actual", for: take, selection: selection)
        switch selection {
        case .systemDefault:
            #expect(hold.armedUIDs == ["actual"])
            #expect(hold.requiresSystemDefault == true)
        case .device("actual", _):
            #expect(hold.armedUIDs == ["actual"])
            #expect(hold.requiresSystemDefault == false)
        case .device:
            #expect(hold.armedUIDs.isEmpty)
        }
    }

    @Test
    func missingPinAllowsTwoFallbackTakesWithoutKeepingTheFallbackWarm() async throws {
        let defaults = SettingsPreferences.defaults
        defaults.set(true, forKey: SettingsKeys.keepBluetoothMicWarm)
        defaults.set("missing-a", forKey: SettingsKeys.inputDeviceID)
        let host = try await DictationHost(.rust, stt: AmplitudeSTT())
        defer { host.tearDown() }
        let hold = FakeBluetoothMicHold()
        host.appState.bluetoothMicReuse.install(hold, defaults: defaults)

        let first = try await host.start()
        await host.speak(AmplitudeSTT.microphoneAmplitude)
        try #require(await pollUntil { host.appState.captureHearing == .sound })
        await host.stop(first)
        await host.settle()
        #expect(host.appState.isBluetoothMicWarm == false)

        let next = try await host.start()
        await host.speak(AmplitudeSTT.systemAmplitude)
        try #require(await pollUntil { host.appState.captureHearing == .sound })
        await host.stop(next)
        await host.settle()
        #expect(hold.armedUIDs.isEmpty)
        #expect(hold.idleCount == 0)
        #expect(host.history.map(\.transcript) == ["heard remotely", "spoken here"])
    }

    @Test
    func aNewPressKeepsTheOldDeadlineAndAStaleFailureCannotCloseTheNewHold() {
        let defaults = SettingsPreferences.defaults
        defaults.set(true, forKey: SettingsKeys.keepBluetoothMicWarm)
        let hold = FakeBluetoothMicHold()
        let reuse = BluetoothMicReuse()
        reuse.install(hold, defaults: defaults)
        let first = UUID()
        reuse.startManualTake(first)
        reuse.didBind("actual", for: first)
        reuse.confirmAudio(boundUID: "actual", for: first, selection: .systemDefault)
        reuse.stop(for: first)
        #expect(hold.idleCount == 1)

        let next = UUID()
        reuse.startManualTake(next)
        reuse.didBind("actual", for: next)
        #expect(hold.idleCount == 1)
        #expect(hold.armedUIDs == ["actual"])
        #expect(reuse.isHolding)
        reuse.confirmAudio(boundUID: "actual", for: next, selection: .systemDefault)
        reuse.invalidate(takeID: first)
        #expect(hold.armedUIDs == ["actual", "actual"])
        #expect(reuse.isHolding)
        reuse.stop(for: next)
        #expect(hold.idleCount == 2)
    }

    @Test(arguments: [false, true])
    func vikysOwnPlaybackReleasesTheIdleMic(speech: Bool) async throws {
        let defaults = SettingsPreferences.defaults
        defaults.set(true, forKey: SettingsKeys.keepBluetoothMicWarm)
        let host = try await DictationHost(.rust, stt: AmplitudeSTT())
        defer { host.tearDown() }
        let hold = FakeBluetoothMicHold()
        host.appState.bluetoothMicReuse.install(hold, defaults: defaults)
        let take = try await host.start()
        await host.speak(AmplitudeSTT.microphoneAmplitude)
        try #require(await pollUntil { hold.isHolding })
        await host.stop(take)
        await host.settle()
        try #require(host.appState.isBluetoothMicWarm)
        if speech {
            let coordinator = SpeechCoordinator(audioOutput: TestAudioOutput())
            coordinator.handle(.sessionState(.speaking))
            #expect(!hold.isHolding)
            coordinator.handle(.sessionState(.idle))
        } else {
            let url = TestDataRoot.url.appending(path: "\(UUID().uuidString).caf")
            defer { try? FileManager.default.removeItem(at: url) }
            try writeMeetingPlaybackCAF(to: url)
            let playback = LibraryPlaybackController(makePlayer: SilentFileAudioPlayer.init)
            defer { playback.stop() }
            playback.play(id: UUID(), urls: [url])
            #expect(!hold.isHolding)
        }
    }

    @Test
    func idleAudioStaysOutOfTheNextRecordingAndTranscription() async throws {
        let defaults = SettingsPreferences.defaults
        defaults.set(true, forKey: SettingsKeys.keepBluetoothMicWarm)
        let host = try await DictationHost(.rust, stt: AmplitudeSTT())
        defer { host.tearDown() }
        let hold = FakeBluetoothMicHold()
        host.appState.bluetoothMicReuse.install(hold, defaults: defaults)

        let first = try await host.start()
        await host.speak(AmplitudeSTT.microphoneAmplitude)
        try #require(await pollUntil { hold.armedUIDs == [host.microphone.uid] })
        await host.stop(first)
        #expect(hold.idleCount == 1)
        #expect(host.appState.isBluetoothMicWarm)
        await host.settle()
        #expect(host.microphone.isOpen == false)
        #expect(host.microphone.deliver(Array(repeating: 0.9, count: 16_000)) == false)

        let next = try await host.start()
        #expect(host.appState.isBluetoothMicWarm == false)
        await host.speak(AmplitudeSTT.systemAmplitude)
        try #require(await pollUntil { hold.armedUIDs.count == 2 })
        await host.stop(next)
        await host.settle()
        #expect(host.history.map(\.transcript) == ["heard remotely", "spoken here"])
        #expect(
            host.savedTakes == [
                Array(repeating: AmplitudeSTT.microphoneAmplitude, count: 16_000),
                Array(repeating: AmplitudeSTT.systemAmplitude, count: 16_000),
            ])
        host.appState.releaseBluetoothMicWarmth()
        #expect(host.appState.isBluetoothMicWarm == false)
    }

    @Test
    func aCaptureFailureReleasesTheHoldWithoutStartingTheIdlePeriod() async throws {
        let defaults = SettingsPreferences.defaults
        defaults.set(true, forKey: SettingsKeys.keepBluetoothMicWarm)
        let host = try await DictationHost(.rust, stt: AmplitudeSTT())
        defer { host.tearDown() }
        let hold = FakeBluetoothMicHold()
        host.appState.bluetoothMicReuse.install(hold, defaults: defaults)
        _ = try await host.start()
        await host.speak(AmplitudeSTT.microphoneAmplitude)
        try #require(await pollUntil { hold.isHolding })
        host.microphone.fail(
            EngineFailure(module: .audioInput, kind: .recoverable, code: "test-input", message: "Input ended"))
        await host.settle()
        #expect(hold.isHolding == false)
        #expect(hold.idleCount == 0)
    }

    @Test(arguments: LiveInvalidation.allCases)
    func invalidationWhileRecordingPreventsASecondArm(_ invalidation: LiveInvalidation) async throws {
        let defaults = SettingsPreferences.defaults
        defaults.set(true, forKey: SettingsKeys.keepBluetoothMicWarm)
        let host = try await DictationHost(.rust, stt: AmplitudeSTT())
        defer { host.tearDown() }
        let hold = FakeBluetoothMicHold()
        host.appState.bluetoothMicReuse.install(hold, defaults: defaults)
        let take = try await host.start()
        await host.speak(AmplitudeSTT.microphoneAmplitude)
        try #require(await pollUntil { hold.armedUIDs == [host.microphone.uid] })

        switch invalidation {
        case .mute:
            host.appState.toggleRecordingMicMute()
            host.appState.toggleRecordingMicMute()
        case .disable:
            defaults.set(false, forKey: SettingsKeys.keepBluetoothMicWarm)
        case .deviceSelection:
            defaults.set("other-mic", forKey: SettingsKeys.inputDeviceID)
        }
        #expect(await pollUntil { hold.isHolding == false })
        await host.speak(AmplitudeSTT.systemAmplitude)
        await host.stop(take)
        await host.settle()
        #expect(hold.armedUIDs == [host.microphone.uid])
        #expect(hold.idleCount == 0)
        #expect(host.appState.isBluetoothMicWarm == false)
    }

    @Test(arguments: IdleInvalidation.allCases)
    func idleHoldClosesOnCaptureHandoffOrAppLifecycle(_ invalidation: IdleInvalidation) async throws {
        let defaults = SettingsPreferences.defaults
        defaults.set(true, forKey: SettingsKeys.keepBluetoothMicWarm)
        let host = try await DictationHost(.rust, stt: AmplitudeSTT())
        defer { host.tearDown() }
        let hold = FakeBluetoothMicHold()
        host.appState.bluetoothMicReuse.install(hold, defaults: defaults)
        let take = try await host.start()
        await host.speak(AmplitudeSTT.microphoneAmplitude)
        try #require(await pollUntil { hold.isHolding })
        await host.stop(take)
        await host.settle()
        try #require(host.appState.isBluetoothMicWarm)

        switch invalidation {
        case .pauseViky:
            host.appState.togglePause()
        case .cancel:
            await host.appState.cancelDictation()
        case .sleep:
            await host.appState.handleSystemSleep()
        case .quit:
            await host.appState.salvageActiveRecordingForQuit()
        case .meeting:
            let lease = try await host.appState.acquireMeetingCaptureLease()
            await lease.release()
        case .voiceSample:
            let id = UUID()
            #expect(await host.appState.startVoiceSample(id))
            host.appState.cancelVoiceSample(id)
            #expect(await pollUntil { host.microphone.isOpen == false })
        case .voiceActivation:
            host.appState.hotkeyModeDidChange(to: .voiceActivated)
        }
        #expect(hold.isHolding == false)
        #expect(host.appState.isBluetoothMicWarm == false)
    }

    enum LiveInvalidation: CaseIterable {
        case mute, disable, deviceSelection
    }

    enum IdleInvalidation: CaseIterable {
        case pauseViky, cancel, sleep, quit, meeting, voiceSample, voiceActivation
    }
}

@MainActor
private final class SwitchingInputSession: DictationSessionProtocol {
    private let channel = AsyncStream<EngineEvent>.makeStream()
    var events: AsyncStream<EngineEvent> { channel.stream }
    var uid = "headset-a"
    var playedSounds: [String] = []
    private(set) var bindingQueries = 0

    func boundInputDeviceUID() async -> String? {
        bindingQueries += 1
        return uid
    }

    func hear(_ rms: Float) {
        channel.continuation.yield(.audioLevel(rms: rms, peak: rms, source: .capture))
    }

    func send(_ command: EngineCommand) async {
        switch command {
        case .startTurn: channel.continuation.yield(.turnStarted(turn: 1, origin: .human))
        case .cancelTurn: channel.continuation.yield(.turnCancelled(turn: 1, reason: .user, verdict: nil))
        default: break
        }
    }

    func takeAudio(for turn: TurnID) async -> [Float]? { nil }
    func shutdown() async { channel.continuation.finish() }
}

@MainActor
private final class FakeBluetoothMicHold: BluetoothMicHoldDriver {
    private(set) var armedUIDs: [String] = []
    private(set) var requiresSystemDefault: Bool?
    private(set) var idleCount = 0
    private(set) var isHolding = false {
        didSet { if oldValue != isHolding { onChange?(isHolding) } }
    }
    var onChange: (@MainActor (Bool) -> Void)?

    func arm(deviceUID: String, requiresSystemDefault: Bool) {
        armedUIDs.append(deviceUID)
        self.requiresSystemDefault = requiresSystemDefault
        isHolding = true
    }

    func beginIdle() { idleCount += 1 }
    func cancel() { isHolding = false }
}

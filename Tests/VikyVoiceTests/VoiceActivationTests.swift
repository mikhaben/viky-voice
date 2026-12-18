import Darwin
import Synchronization
import Testing
import VikyEngineCore
import VikyRust

@testable import VikyVoice

@Suite("Voice activation on the Rust engine", .serialized, IsolatedSettings())
@MainActor
struct VoiceActivationTests {
    private static let speech: Float = 0.25
    private static let afterAttack = [Float](repeating: speech, count: 12_800)
    private static let hangover = [Float](repeating: 0, count: 24_000)

    @Test("listening keeps the current threshold and timings, with no pre-roll")
    func policy() {
        #expect(
            RustVoiceActivityMonitor.policy
                == ActivationPolicy(
                    speechThresholdDBFS: -40, windowSamples: 800, attackSamples: 3_200, hangoverSamples: 24_000,
                    preRollSamples: 0))
    }

    @Test("each utterance is recorded from the listening microphone, without opening another")
    func utterancesShareOneMicrophone() async throws {
        let fixture = try await Fixture()
        defer { fixture.tearDown() }
        try await fixture.listen()
        for take in 1...2 {
            fixture.say(Self.speech, samples: 16_000)
            fixture.say(0, samples: 24_000)
            #expect(await pollUntil { fixture.host.savedTakes.count == take })
            await fixture.host.settle()
        }

        #expect(fixture.host.savedTakes == Array(repeating: Self.afterAttack + Self.hangover, count: 2))
        #expect(fixture.host.router.queued.map(\.text) == ["first", "second"])
        #expect(fixture.host.microphone.openings == 1)
        #expect(fixture.host.microphone.isOpen)
        #expect(fixture.appState.isListening)
    }

    @Test("switching listening off mid-utterance keeps what was already captured, and a voice sample can follow")
    func switchingOffKeepsTheTail() async throws {
        let fixture = try await Fixture()
        defer { fixture.tearDown() }
        try await fixture.listen()
        fixture.say(Self.speech, samples: 16_000)
        #expect(await fixture.takeIsRecording())
        fixture.say(0.5, samples: 1_600)
        fixture.appState.toggleListening()
        await fixture.host.settle()

        #expect(fixture.host.savedTakes == [Self.afterAttack + Array(repeating: 0.5, count: 1_600)])
        #expect(await pollUntil { fixture.host.microphone.isOpen == false })
        #expect(await fixture.appState.startVoiceSample())
        #expect(fixture.host.microphone.openings == 2)
        _ = await fixture.appState.finishVoiceSample()
        #expect(await pollUntil { fixture.host.microphone.isOpen == false })
    }

    @Test("a paused utterance records nothing until it resumes, and then waits for speech before silence ends it")
    func pausedUtterance() async throws {
        let fixture = try await Fixture()
        defer { fixture.tearDown() }
        try await fixture.listen()
        fixture.say(Self.speech, samples: 16_000)
        #expect(await fixture.takeIsRecording())
        let take = try #require(fixture.appState.activeTake)
        #expect(fixture.appState.pauseTake(take.id))
        fixture.say(0.5, samples: 16_000)
        fixture.say(0, samples: 32_000)
        #expect(fixture.appState.resumeTake(take.id))
        fixture.say(0, samples: 32_000)
        fixture.say(Self.speech, samples: 16_000)
        fixture.say(0, samples: 24_000)
        #expect(await pollUntil { fixture.host.savedTakes.count == 1 })
        await fixture.host.settle()

        let resumed = Array(repeating: Float(0), count: 32_000) + Array(repeating: Self.speech, count: 16_000)
        #expect(fixture.host.savedTakes == [Self.afterAttack + resumed + Self.hangover])
        #expect(fixture.host.microphone.openings == 1)
    }

    @Test("an utterance stopped while paused leaves the microphone listening for the next one")
    func stoppedWhilePaused() async throws {
        let fixture = try await Fixture()
        defer { fixture.tearDown() }
        try await fixture.listen()
        fixture.say(Self.speech, samples: 16_000)
        #expect(await fixture.takeIsRecording())
        let take = try #require(fixture.appState.activeTake)
        #expect(fixture.appState.pauseTake(take.id))
        await fixture.host.stop(take.id)
        await fixture.host.settle()
        #expect(fixture.host.savedTakes == [Self.afterAttack])

        #expect(await fixture.speakUntilATakeStarts())
        fixture.say(Self.speech, samples: Self.afterAttack.count)
        fixture.say(0, samples: 24_000)
        #expect(await pollUntil { fixture.host.savedTakes.count == 2 })
        await fixture.host.settle()
        let expected = Self.afterAttack + Self.hangover
        let second = try #require(fixture.host.savedTakes.last)
        #expect(Array(second.suffix(expected.count)) == expected)
        #expect(fixture.host.microphone.openings == 1)
    }

    @Test("stopping a take mid-sentence does not start another until the speaker has been quiet")
    func stoppedMidSentence() async throws {
        let fixture = try await Fixture()
        defer { fixture.tearDown() }
        try await fixture.listen()
        fixture.say(Self.speech, samples: 16_000)
        #expect(await fixture.takeIsRecording())
        await fixture.host.stop(try #require(fixture.appState.activeTake).id)
        await fixture.host.settle()

        fixture.say(0.5, samples: 16_000)
        #expect(await fixture.hears(0.5))
        try await Task.sleep(for: .milliseconds(100))
        #expect(fixture.appState.captureState == .idle)
        fixture.say(0, samples: 24_000)
        #expect(await fixture.hears(0))

        #expect(await fixture.speakUntilATakeStarts())
        fixture.say(Self.speech, samples: Self.afterAttack.count)
        fixture.say(0, samples: 24_000)
        #expect(await pollUntil { fixture.host.savedTakes.count == 2 })
        await fixture.host.settle()
        #expect(fixture.host.savedTakes.first == Self.afterAttack)
        let expected = Self.afterAttack + Self.hangover
        let second = try #require(fixture.host.savedTakes.last)
        #expect(Array(second.suffix(expected.count)) == expected)
        #expect(fixture.host.router.queued.map(\.text) == ["first", "second"])
        #expect(fixture.host.microphone.openings == 1)
    }

    @Test("leaving Voice Activated closes the microphone")
    func modeChangeStopsListening() async throws {
        let fixture = try await Fixture()
        defer { fixture.tearDown() }
        try await fixture.listen()
        fixture.select(.toggle)

        #expect(fixture.appState.isListening == false)
        #expect(await pollUntil { fixture.host.microphone.isOpen == false })
    }

    @Test("leaving Voice Activated while Viky is paused cancels the resume, even after switching back")
    func modeChangeCancelsTheResume() async throws {
        let fixture = try await Fixture()
        defer { fixture.tearDown() }
        try await fixture.listen()
        fixture.appState.togglePause()
        #expect(await pollUntil { fixture.host.microphone.isOpen == false })
        fixture.select(.hold)
        fixture.select(.voiceActivated)
        fixture.appState.togglePause()

        #expect(fixture.appState.isStartingListening == false)
        #expect(fixture.host.microphone.openings == 1)
    }

    @Test("a meeting gets the microphone only after listening has let go of it, and listening returns afterwards")
    func meetingWaitsForTheMicrophone() async throws {
        let fixture = try await Fixture()
        defer { fixture.tearDown() }
        try await fixture.listen()
        let closing = SettlementLatch()
        defer { closing.settle() }
        fixture.host.microphone.holdNextClosing(until: closing)
        let granted = SettlementLatch()
        let request = Task { @MainActor in
            let lease = try await fixture.appState.acquireMeetingCaptureLease()
            granted.settle()
            return (lease, isMicrophoneOpen: fixture.host.microphone.isOpen)
        }
        #expect(await pollUntil { fixture.appState.isListening == false })
        try await Task.sleep(for: .milliseconds(100))
        #expect(granted.isSettled == false)
        closing.settle()
        let (lease, isMicrophoneOpen) = try await request.value
        #expect(isMicrophoneOpen == false)

        await lease.release()
        #expect(await pollUntil { fixture.host.microphone.openings == 2 })
    }

    @Test(
        "a lost microphone and a full audio buffer are reported as different problems",
        arguments: zip(
            ["input-device-lost", "timestamped-input-overflow"],
            [
                "Microphone disconnected",
                "The recording stopped because the audio buffer filled up. Start a new recording.",
            ]))
    func lostMicrophone(code: String, message: String) async throws {
        let fixture = try await Fixture()
        defer { fixture.tearDown() }
        try await fixture.listen()
        fixture.host.microphone.fail(
            EngineFailure(module: .audioInput, kind: .recoverable, code: code, message: "scripted"))

        #expect(await pollUntil { fixture.appState.isListening == false })
        #expect(fixture.appState.microphoneState == .unavailable(message))
        #expect(await pollUntil { fixture.host.microphone.isOpen == false })
    }

    @Test("a microphone that opens but sends nothing fails and is closed again")
    func silentDevice() async throws {
        let microphone = ScriptedMicrophone()
        let monitor = RustVoiceActivityMonitor(
            runtime: try microphone.rustRuntime(), firstSampleTimeout: { _, _ in .milliseconds(50) })
        await #expect(throws: MicrophoneError.noAudioSamples) {
            try await monitor.start(
                deviceID: nil, modelID: nil, isReady: { true }, onSpeechStart: { { _ in } }, onSpeechEnd: {})
        }
        await monitor.waitUntilClosed()
        #expect(microphone.openings == 1)
        #expect(microphone.isOpen == false)
    }

    @Test("speech is recognized by the provider, endpoint, model and key selected when it began")
    func selectionHoldsFromTheStartOfSpeech() async throws {
        let settingsGate = SettlementLatch()
        defer { settingsGate.settle() }
        let fixture = try await Fixture(settingsGate: settingsGate)
        defer { fixture.tearDown() }
        fixture.selectSelfHostedRecognition()
        try await fixture.listen()
        fixture.say(Self.speech, samples: 16_000)
        try #require(await pollUntil { fixture.appState.captureState == .recording })
        #expect(fixture.recognitions.isEmpty)

        fixture.selectGroq()
        settingsGate.settle()
        #expect(await fixture.takeIsRecording())
        #expect(fixture.recognitions == [.selfHosted])
        fixture.say(0, samples: 24_000)
        #expect(await pollUntil { fixture.host.savedTakes.count == 1 })
        await fixture.host.settle()

        fixture.say(Self.speech, samples: 16_000)
        fixture.say(0, samples: 24_000)
        #expect(await pollUntil { fixture.host.savedTakes.count == 2 })
        await fixture.host.settle()
        #expect(fixture.recognitions == [.selfHosted, .groq])
    }

    @Test("speech that begins while the app is busy is announced at once and starts when the app is ready")
    func busyAppHearsTheStartOfSpeech() async throws {
        let microphone = ScriptedMicrophone()
        let monitor = RustVoiceActivityMonitor(
            runtime: try microphone.rustRuntime(), firstSampleTimeout: { _, _ in .seconds(5) })
        var isReady = false
        var starts: [String] = []
        let listening = Task {
            try await monitor.start(
                deviceID: nil, modelID: nil, isReady: { isReady },
                onSpeechStart: {
                    starts.append("announced")
                    return { _ in starts.append(isReady ? "started" : "started while busy") }
                }, onSpeechEnd: {})
        }
        try #require(await pollUntil { microphone.isOpen })
        microphone.deliver(Array(repeating: 0, count: 1_600))
        try await listening.value

        microphone.deliver(Array(repeating: Self.speech, count: 16_000))
        #expect(await pollUntil { starts == ["announced"] })
        isReady = true
        #expect(await pollUntil { starts == ["announced", "started"] })
        monitor.stop()
        await monitor.waitUntilClosed()
    }

    private struct Recognition: Equatable {
        static let snippetTrigger = "acme signature"
        static let selfHosted = Recognition(
            provider: .custom, endpoint: "http://127.0.0.1:9100/v1", model: "spoken-model", key: "spoken-key")
        static let groq = Recognition(
            provider: .groq, endpoint: "http://127.0.0.1:9200/v1",
            model: TranscriptionCatalog.defaultModel(for: .groq), key: "groq-key")

        let provider: STTProviderKind
        let endpoint: String
        let model: String
        let key: String
        var terms = [snippetTrigger]
    }

    @MainActor
    private final class Fixture {
        let host: DictationHost
        let keychain = InMemoryKeychain()
        private let clock: SampleClock
        private let settings: SettingsScratch
        private let requested: RecognitionLog

        var appState: AppState { host.appState }
        var recognitions: [Recognition] { requested.all }

        init(settingsGate: SettlementLatch? = nil) async throws {
            let requested = RecognitionLog()
            self.requested = requested
            let clock = SampleClock()
            self.clock = clock
            let settings = SettingsScratch()
            self.settings = settings
            settings.set(HotkeyMode.voiceActivated.rawValue, for: SettingsKeys.hotkeyMode)
            host = try await DictationHost(
                .rust, microphone: ScriptedMicrophone(clock: { clock.nanoseconds }),
                stt: GatedStreamingSTT([
                    ScriptedTranscription(finalText: "first"), ScriptedTranscription(finalText: "second"),
                ]),
                makeVoiceMonitor: {
                    RustVoiceActivityMonitor(runtime: $0, firstSampleTimeout: { _, _ in .seconds(5) })
                },
                onMakeSTT: { requested.record($0) },
                snippets: [Snippet(triggers: [Recognition.snippetTrigger], expansion: "Acme Corporation")],
                settingsGate: settingsGate)
        }

        func selectSelfHostedRecognition() {
            select(.selfHosted)
            keychain.seed(Recognition.selfHosted.key, account: STTProviderKind.custom.keychainAccount)
            keychain.seed(Recognition.groq.key, account: STTProviderKind.groq.keychainAccount)
        }

        func selectGroq() {
            select(.groq)
            keychain.seed("replaced-key", account: STTProviderKind.custom.keychainAccount)
        }

        private func select(_ recognition: Recognition) {
            settings.set(recognition.provider.rawValue, for: SettingsKeys.sttProvider)
            settings.set(recognition.endpoint, for: SettingsKeys.customBaseURL)
            settings.set(recognition.model, for: SettingsKeys.customModelID)
            settings.set(recognition.model, for: SettingsKeys.sttModel)
        }

        func listen() async throws {
            Keychain.$backend.withValue(keychain) { appState.toggleListening() }
            try #require(await pollUntil { self.host.microphone.isOpen })
            say(0, samples: 1_600)
            try #require(await pollUntil { self.appState.isListening })
        }

        func say(_ value: Float, samples: Int) {
            let capturedAt = clock.nanoseconds
            clock.advance(samples: samples)
            #expect(host.microphone.deliver(Array(repeating: value, count: samples), capturedAt: capturedAt))
        }

        func hears(_ value: Float) async -> Bool {
            let level = max(AudioLevelMath.unmeteredPeakLevel, 20 * log10(value))
            return await pollUntil { abs(self.appState.currentMicrophoneLevelDB - level) < 0.5 }
        }

        func takeIsRecording() async -> Bool {
            await pollUntil { self.appState.activeTake != nil && self.appState.captureHearing == .sound }
        }

        func speakUntilATakeStarts() async -> Bool {
            await pollUntil {
                guard self.appState.activeTake == nil else { return true }
                self.say(VoiceActivationTests.speech, samples: 1_600)
                return false
            }
        }

        func select(_ mode: HotkeyMode) {
            settings.set(mode.rawValue, for: SettingsKeys.hotkeyMode)
            appState.hotkeyModeDidChange(to: mode)
        }

        func tearDown() {
            appState.stopListening()
            host.tearDown()
            settings.restore()
        }
    }
}

extension VoiceActivationTests {
    private final class RecognitionLog: Sendable {
        private let requests = Mutex<[Recognition]>([])

        var all: [Recognition] { requests.withLock { $0 } }

        func record(_ config: DictationConfig) {
            let recognition = Recognition(
                provider: config.provider, endpoint: config.customBaseURL,
                model: config.provider == .custom ? config.customModelID : config.model,
                key: STTEngineFactory.apiKey(for: config), terms: config.hints.terms)
            requests.withLock { $0.append(recognition) }
        }
    }
}

private final class SampleClock: Sendable {
    private let elapsed = Mutex<UInt64>(1_000_000_000_000)

    var nanoseconds: UInt64 { elapsed.withLock { $0 } }

    func advance(samples: Int) {
        elapsed.withLock { $0 += UInt64(samples) * 62_500 }
    }
}

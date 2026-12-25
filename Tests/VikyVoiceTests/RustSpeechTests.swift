import Foundation
import Testing
import VikyEngineAppleTTS
import VikyEngineCore
import VikyRust

@testable import VikyVoice

@Suite("Rust speech requests")
@MainActor
struct RustSpeechRequestTests {
    private let selection = ResolvedTTSSelection(provider: .system, model: "", voice: "")

    private func enqueue(_ text: String, on coordinator: SpeechCoordinator) async throws -> SpeakResult {
        try await coordinator.speak(selection: selection, instructions: "", text: text, mode: .enqueue)
    }

    private func position(_ result: SpeakResult) -> Int? {
        switch result {
        case .playing: 0
        case .queued(let position): position
        case .queueFull: nil
        }
    }

    @Test("sixteen requests fit, the seventeenth is refused, and a stop makes room", arguments: [false, true])
    func admissionLimit(isCapturing: Bool) async throws {
        let engine = ScriptedTTSEngine(yieldsFirstChunk: false)
        let coordinator = SpeechTestRuntime.rust.coordinator(speakingWith: engine)
        if isCapturing { coordinator.holdForCapture() }

        var positions: [Int?] = []
        for index in 0..<17 {
            positions.append(position(try await enqueue("reply \(index)", on: coordinator)))
        }
        #expect(positions == (isCapturing ? Array(1...16) : Array(0...15)) + [nil])

        if !isCapturing { await engine.waitForSynthesis(count: 1) }
        coordinator.stop()
        #expect(position(try await enqueue("after the stop", on: coordinator)) == (isCapturing ? 1 : 0))
        coordinator.releaseCaptureHold()
        await engine.waitForSynthesis(count: isCapturing ? 1 : 2)
        #expect(engine.synthesizedTexts == (isCapturing ? [] : ["reply 0"]) + ["after the stop"])
        await coordinator.stopAndWait()
    }

    @Test("a reply that arrives after barge-in waits for the take even while the old provider is stopping")
    func bargeInThenReply() async throws {
        let engine = ScriptedTTSEngine(yieldsFirstChunk: false, cancelDelay: .milliseconds(200))
        let coordinator = SpeechTestRuntime.rust.coordinator(speakingWith: engine)
        _ = try await enqueue("interrupted", on: coordinator)
        await engine.waitForSynthesis(count: 1)

        coordinator.stop()
        coordinator.holdForCapture()
        #expect(position(try await enqueue("reply", on: coordinator)) == 1)
        try await Task.sleep(for: .milliseconds(100))
        #expect(engine.synthesizedTexts == ["interrupted"])

        coordinator.releaseCaptureHold()
        await engine.waitForSynthesis(count: 2)
        #expect(engine.synthesizedTexts == ["interrupted", "reply"])
        await coordinator.stopAndWait()
    }

    @Test("a provider that cancels a wanted preview is a failure, not a superseded reply")
    func providerCancellationIsAFailure() async throws {
        let engine = ScriptedTTSEngine(yieldsFirstChunk: false)
        let coordinator = SpeechTestRuntime.rust.coordinator(speakingWith: engine)
        let preview = Task {
            try await coordinator.speak(selection: selection, instructions: "", text: "preview", mode: .interrupt)
        }
        await engine.waitForSynthesis(count: 1)
        engine.fail(with: CancellationError())

        let error = await #expect(throws: EngineFailureError.self) { try await preview.value }
        #expect(error?.failure.code == "tts-cancelled")
        await coordinator.stopAndWait()
    }

    @Test("a second preview supersedes the first and only the second plays on")
    func previewSupersedesPreview() async throws {
        let engine = ScriptedTTSEngine(yieldsFirstChunk: false)
        let coordinator = SpeechTestRuntime.rust.coordinator(speakingWith: engine)
        let first = Task {
            try await coordinator.speak(selection: selection, instructions: "", text: "first", mode: .interrupt)
        }
        await engine.waitForSynthesis(count: 1)
        let second = Task {
            try await coordinator.speak(selection: selection, instructions: "", text: "second", mode: .interrupt)
        }

        await #expect(throws: SpeechPlaybackError.self) { try await first.value }
        await engine.waitForSynthesis(count: 2)
        #expect(engine.synthesizedTexts == ["first", "second"])
        #expect(coordinator.hasLiveSpeechRequest)
        await coordinator.stopAndWait()
        await #expect(throws: SpeechPlaybackError.self) { try await second.value }
    }

    @Test("the speaking state names the client whose reply is playing and clears after the stop")
    func speakingStateNamesTheClient() async throws {
        let engine = ScriptedTTSEngine(yieldsFirstChunk: true, holdsStream: true)
        let coordinator = SpeechTestRuntime.rust.coordinator(speakingWith: engine)
        for client in ["Claude", "Codex"] {
            _ = try await coordinator.speak(
                selection: selection, instructions: "", text: client, sourceLabel: client, mode: .enqueue)
        }

        #expect(
            await waitForObserved(within: .seconds(2)) {
                coordinator.isSpeaking && coordinator.sourceLabel == "Claude"
            })
        await coordinator.stopAndWait()
        #expect(
            await waitForObserved(within: .seconds(2)) {
                coordinator.isSpeaking == false && coordinator.sourceLabel == nil
            })
        #expect(coordinator.hasLiveSpeechRequest == false)
    }

    @Test("a speech session that cannot start reports why to each request instead of crashing the app")
    func failedStartupIsReported() async {
        let refused = SpeechCoordinator.policy(speechQueueLimit: 0)
        let engine = ScriptedTTSEngine(yieldsFirstChunk: false)
        let coordinators = [
            SpeechCoordinator(makeEngine: { _, _ in engine }, audioOutput: TestAudioOutput(), policy: refused),
            SpeechCoordinator(
                makeAdapter: { _, _ in .engine(engine) }, audioOutput: TestAudioOutput(), policy: refused),
        ]
        for coordinator in coordinators {
            let error = await #expect(throws: EngineFailureError.self) {
                try await coordinator.speak(selection: selection, instructions: "", text: "preview", mode: .interrupt)
            }
            #expect(error?.failure.code == "invalid-value")
            coordinator.stop()
            await coordinator.stopAndWait()
            #expect(coordinator.hasLiveSpeechRequest == false)
        }
        #expect(engine.synthesisCount == 0)
    }

    @Test("the MCP speak tool reports queue positions and refuses the seventeenth reply")
    func mcpQueue() async throws {
        try await withIsolatedSettings {
            let engine = ScriptedTTSEngine(yieldsFirstChunk: false)
            let coordinator = SpeechTestRuntime.rust.coordinator(speakingWith: engine)
            let tool = MCPToolCatalog.speakTool(defaults: SettingsPreferences.defaults, speech: { coordinator })
            coordinator.holdForCapture()

            for expected in 1...16 {
                let response = try await tool.run(["text": .string("reply")])
                guard case .text(let body, _, _) = try #require(response.content.first) else {
                    Issue.record("the speak tool answered without text")
                    return
                }
                let status = try JSONDecoder().decode(SpeakQueuedStatus.self, from: Data(body.utf8))
                #expect(status.status == "queued")
                #expect(status.position == expected)
            }
            let refused = try await tool.run(["text": .string("one too many")])
            #expect(refused.isError == true)
            await coordinator.stopAndWait()
            #expect(engine.synthesisCount == 0)
        }
    }
}

@Suite("Rust speech adapters")
struct RustSpeechAdapterTests {
    private static let cloudRoutes: [(TTSProviderKind, CloudSpeech.Provider, String?)] = [
        (.openai, .openAI, "warm"),
        (.google, .google, "warm"),
        (.elevenLabs, .elevenLabs, nil),
        (.xai, .xAI, nil),
        (.openRouter, .openRouter, nil),
    ]

    @Test(
        "each cloud selection keeps its provider, model and voice, and sends style only where it is supported",
        arguments: cloudRoutes)
    func cloudSelection(provider: TTSProviderKind, expected: CloudSpeech.Provider, style: String?) throws {
        let adapter = try TTSEngineFactory.makeAdapter(
            selection: ResolvedTTSSelection(provider: provider, model: "model-1", voice: "voice-1"),
            instructions: "warm", apiKey: "synthetic")
        guard case .cloud(let speech) = adapter else {
            Issue.record("\(provider) left its cloud route")
            return
        }
        #expect(speech.provider == expected)
        #expect(speech.model == "model-1")
        #expect(speech.voice == "voice-1")
        #expect(speech.style == style)
    }

    @Test("only the chosen provider's key is read, and a missing key keeps the chosen provider")
    func readsOnlyTheChosenKey() throws {
        let keychain = InMemoryKeychain()
        keychain.seed("synthetic-openai", account: KeychainAccounts.openai)
        try Keychain.$backend.withValue(keychain) {
            let openAI = try TTSEngineFactory.makeAdapter(
                selection: ResolvedTTSSelection(provider: .openai, model: "m", voice: "v"), instructions: "")
            let google = try TTSEngineFactory.makeAdapter(
                selection: ResolvedTTSSelection(provider: .google, model: "m", voice: "v"), instructions: "")
            let system = try TTSEngineFactory.makeAdapter(
                selection: ResolvedTTSSelection(provider: .system, model: "", voice: ""), instructions: "")

            guard case .cloud(let openAISpeech) = openAI, case .cloud(let googleSpeech) = google,
                case .engine(let systemSpeech) = system
            else {
                Issue.record("a selection moved to another speech route")
                return
            }
            #expect(openAISpeech.provider == .openAI)
            #expect(googleSpeech.provider == .google)
            #expect(systemSpeech is AVSpeechTTSEngine)
        }
        #expect(keychain.calls == ["read \(KeychainAccounts.openai)", "read \(KeychainAccounts.google)"])
    }

    @Test("a local voice whose model is missing asks for the download instead of using another voice")
    func missingLocalModel() {
        #expect(throws: VoiceConfigurationError.self) {
            try TTSEngineFactory.makeAdapter(
                selection: ResolvedTTSSelection(
                    provider: .local, model: LocalTTSBackend.pocketTts.id, voice: "alba"),
                instructions: "", apiKey: "")
        }
    }
}

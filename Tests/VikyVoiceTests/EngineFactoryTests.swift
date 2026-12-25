import Foundation
import Synchronization
import Testing
import VikyEngineAppleSTT
import VikyEngineCore

@testable import VikyVoice

@Suite("Engine factory specifications")
struct EngineFactoryTests {
    private func config(
        provider: STTProviderKind,
        model: String? = nil,
        customBaseURL: String = "",
        customModelID: String = "",
        compressUploads: Bool = true
    ) -> DictationConfig {
        DictationConfig(
            provider: provider,
            model: model ?? TranscriptionCatalog.defaultModel(for: provider),
            customBaseURL: customBaseURL,
            customModelID: customModelID,
            compressUploads: compressUploads)
    }

    @Test("every STT provider keeps its adapter, endpoint, model, key, compression, and hint route")
    func providerSpecifications() throws {
        for provider in STTProviderKind.allCases {
            let current: DictationConfig
            let expected: STTProviderSpecification
            switch provider {
            case .groq:
                current = config(provider: provider, model: "whisper-large-v3")
                expected = STTProviderSpecification(
                    adapter: .openAICompatible,
                    endpoint: URL(string: "https://api.groq.com/openai/v1"),
                    model: "whisper-large-v3",
                    keychainAccount: "groq",
                    compressUploads: true, )
            case .openai:
                current = config(provider: provider, model: "gpt-transcribe")
                expected = STTProviderSpecification(
                    adapter: .openAICompatible,
                    endpoint: URL(string: "https://api.openai.com/v1"),
                    model: "gpt-transcribe",
                    keychainAccount: "openai",
                    compressUploads: true, )
            case .elevenLabs:
                current = config(provider: provider, model: "scribe_v3")
                expected = STTProviderSpecification(
                    adapter: .elevenLabs,
                    endpoint: nil,
                    model: "scribe_v3",
                    keychainAccount: "elevenlabs",
                    compressUploads: false, )
            case .mistral:
                current = config(provider: provider, model: "voxtral-mini-transcribe-3-1")
                expected = STTProviderSpecification(
                    adapter: .openAICompatible,
                    endpoint: URL(string: "https://api.mistral.ai/v1"),
                    model: "voxtral-mini-transcribe-3-1",
                    keychainAccount: "mistral",
                    compressUploads: true, )
            case .fireworks:
                current = config(provider: provider, model: "whisper-v3")
                expected = STTProviderSpecification(
                    adapter: .openAICompatible,
                    endpoint: URL(string: "https://api.fireworks.ai/inference/v1"),
                    model: "whisper-v3",
                    keychainAccount: "fireworks",
                    compressUploads: true, )
            case .xai:
                current = config(provider: provider, model: "grok-stt")
                expected = STTProviderSpecification(
                    adapter: .xai,
                    endpoint: nil,
                    model: "grok-stt",
                    keychainAccount: "xai",
                    compressUploads: true, )
            case .openRouter:
                current = config(provider: provider, model: "deepgram/nova-3")
                expected = STTProviderSpecification(
                    adapter: .openAICompatible,
                    endpoint: URL(string: "https://openrouter.ai/api/v1"),
                    model: "deepgram/nova-3",
                    keychainAccount: "openrouter",
                    compressUploads: true, )
            case .custom:
                current = config(
                    provider: provider,
                    model: "",
                    customBaseURL: " HTTPS://localhost:9000/v1/ ",
                    customModelID: " local-whisper ")
                expected = STTProviderSpecification(
                    adapter: .openAICompatible,
                    endpoint: URL(string: "HTTPS://localhost:9000/v1/"),
                    model: "local-whisper",
                    keychainAccount: "custom",
                    compressUploads: true, )
            case .local:
                current = config(provider: provider, model: LocalModelStore.defaultModelID)
                expected = STTProviderSpecification(
                    adapter: .parakeet,
                    endpoint: nil,
                    model: LocalModelStore.defaultModelID,
                    keychainAccount: "",
                    compressUploads: false, )
            }
            let route = try STTEngineFactory.route(for: current)
            #expect(route.specification == expected)
            switch (expected.adapter, route.construction) {
            case (.openAICompatible, .openAICompatible),
                (.elevenLabs, .elevenLabs), (.xai, .xai),
                (.whisperKit, .whisperKit), (.parakeet, .parakeet), (.cohere, .cohere):
                break
            default:
                Issue.record("route construction disagrees with its exposed adapter")
            }
        }
    }

    @MainActor
    @Test("the selected Scribe model reaches the ElevenLabs adapter", arguments: ["scribe_v2", "scribe_v3"])
    func elevenLabsModelReachesAdapter(model: String) throws {
        let route = try STTEngineFactory.route(for: config(provider: .elevenLabs, model: model))
        #expect(route.construction == .elevenLabs(model: model))
        #expect(TranscriptionCatalog.pickerModels(for: .elevenLabs, selected: model).map(\.id).contains(model))
        #expect(TranscriptionCatalog.resolveModel(for: .elevenLabs, requested: model) == model)
        #expect(AppState.sttModelConfigured(provider: .elevenLabs, model: model, customModelID: ""))
    }

    @Test("factory construction uses the expected adapter identity")
    func adapterIdentity() throws {
        let expected: [(STTProviderKind, String)] = [
            (.groq, "openai-compatible"),
            (.openai, "openai-compatible"),
            (.elevenLabs, "elevenlabs"),
            (.mistral, "openai-compatible"),
            (.fireworks, "openai-compatible"),
            (.xai, "xai"),
            (.openRouter, "openai-compatible"),
            (.custom, "openai-compatible"),
        ]
        for (provider, id) in expected {
            let current =
                provider == .custom
                ? config(provider: provider, customBaseURL: "http://127.0.0.1:9000", customModelID: "model")
                : config(provider: provider)
            let engine = try STTEngineFactory.make(current, apiKey: "test-key")
            #expect(engine.id.rawValue == id)
        }
    }

    @Test("custom endpoints preserve a valid pasted scheme and path")
    func customEndpointValidation() throws {
        let url = try STTEngineFactory.customEndpoint("  HTTPS://box.local/v1/  ")
        #expect(url.host() == "box.local")
        #expect(url.path == "/v1")
        #expect(throws: ConfigurationError.self) {
            _ = try STTEngineFactory.customEndpoint("ftp://box.local/v1")
        }
    }

    @Test("key verification is routed through engine adapters")
    func keyVerificationRouting() async {
        #expect(await STTEngineFactory.verifyKey(provider: .groq, key: "") == .rejected)
        #expect(await STTEngineFactory.verifyKey(provider: .elevenLabs, key: "") == .rejected)
        #expect(await STTEngineFactory.verifyKey(provider: .custom, key: "") == .inconclusive)
        #expect(await STTEngineFactory.verifyKey(provider: .local, key: "") == .inconclusive)
    }

    @Test("claimed input forwards the engine device-event stream")
    func claimedInputForwardsDeviceEvents() async throws {
        let input = FakeAudioInput()
        let claimed = ClaimedAudioInput(input)
        let events = claimed.deviceEvents()
        input.emit(.devicesChanged)
        var iterator = events.makeAsyncIterator()
        #expect(await iterator.next() == .devicesChanged)
        await claimed.stop()
    }

    @Test("a stale claim cannot stop the successor input")
    func staleStopLeavesSuccessorLive() async throws {
        let input = FakeAudioInput()
        let first = ClaimedAudioInput(input)
        let second = ClaimedAudioInput(input)

        _ = try await first.start()
        _ = try await second.start()
        await first.stop()

        #expect(input.stopCount == 0)
        #expect(input.isLive)

        await second.stop()
        #expect(input.stopCount == 1)
        #expect(input.isLive == false)
    }

    /// With the system-default mic only the engine knows which device the take bound, and the
    /// disconnect guards match on that UID. A claim that hid it left a mid-take unplug unhandled.
    @Test("claimed input reports the bound device only while it owns the input")
    func claimedInputForwardsBoundDeviceOnlyToOwner() async throws {
        let input = FakeAudioInput()
        let first = ClaimedAudioInput(input)
        let second = ClaimedAudioInput(input)

        #expect(await first.boundDeviceUID() == nil)
        _ = try await first.start()
        #expect(await first.boundDeviceUID() == FakeAudioInput.boundUID)

        _ = try await second.start()
        #expect(await first.boundDeviceUID() == nil)
        #expect(await second.boundDeviceUID() == FakeAudioInput.boundUID)
        await second.stop()
    }
}

private final class FakeAudioInput: AudioInput, @unchecked Sendable {
    private struct State {
        var continuation: AsyncStream<AudioChunk>.Continuation?
        var deviceContinuation: AsyncStream<AudioDeviceEvent>.Continuation?
        var stopCount = 0
        var isLive = false
    }

    private let state = Mutex(State())

    var stopCount: Int { state.withLock { $0.stopCount } }
    var isLive: Bool { state.withLock { $0.isLive } }

    func devices() async throws(EngineFailure) -> [AudioDevice] { [] }

    func deviceEvents() -> AsyncStream<AudioDeviceEvent> {
        let (stream, continuation) = AsyncStream<AudioDeviceEvent>.makeStream()
        state.withLock { $0.deviceContinuation = continuation }
        return stream
    }

    func emit(_ event: AudioDeviceEvent) {
        _ = state.withLock { $0.deviceContinuation?.yield(event) }
    }

    static let boundUID = "BuiltInMicrophoneDevice"

    func boundDeviceUID() async -> String? {
        state.withLock { $0.isLive } ? Self.boundUID : nil
    }

    func setPreferredDevice(_ selection: AudioDeviceSelection) async {}

    func start() async throws(EngineFailure) -> AsyncStream<AudioChunk> {
        let (stream, continuation) = AsyncStream<AudioChunk>.makeStream()
        state.withLock { state in
            state.continuation?.finish()
            state.continuation = continuation
            state.isLive = true
        }
        return stream
    }

    func stop() async {
        state.withLock { state in
            state.stopCount += 1
            state.isLive = false
            state.continuation?.finish()
            state.continuation = nil
        }
    }

    func push(_ samples: [Float]) async -> Bool {
        state.withLock { state in
            guard state.isLive else { return false }
            state.continuation?.yield(AudioChunk(samples: samples, startSample: 0))
            return true
        }
    }
}

/// The live-transcript toggle reaches the one streaming-capable engine as a constructor flag.
/// Construction is cheap and loads nothing — this pins the wiring, not model behavior.
@Suite("Streaming construction")
struct StreamingConstructionTests {
    @Test("DictationConfig defaults sttStreaming off")
    func defaultIsOff() {
        #expect(DictationConfig(provider: .local, model: "x").sttStreaming == false)
    }

    @Test("the sttStreaming snapshot maps onto Parakeet's streaming capability")
    func flagDrivesCapability() {
        let dir = URL(fileURLWithPath: "/tmp/StreamingConstructionTests-\(UUID().uuidString)")
        #expect(
            ParakeetSTTEngine(modelsDirectory: dir, warmup: false, streaming: true)
                .capabilities.streaming)
        #expect(
            !ParakeetSTTEngine(modelsDirectory: dir, warmup: false, streaming: false)
                .capabilities.streaming)
    }
}

/// The app's retranscription gate is a decode-memory ceiling; each provider's upload ceiling is the
/// engine descriptor's. They used to be conflated in the user-facing message, which quoted 100 MB
/// for a provider that refuses anything over 25 MB.
@Suite("Upload and decode ceilings")
struct UploadCeilingTests {
    @Test("the provider ceilings are the engine's own, not the app constant")
    func providerCeilingsAreIndependent() {
        #expect(STTWireDescriptor.openAI.uploadByteCeiling == 25 * 1024 * 1024)
        #expect(STTWireDescriptor.groq.uploadByteCeiling == 25 * 1024 * 1024)
        #expect(STTWireDescriptor.openAI.uploadByteCeiling != maxRetranscribeFileBytes)
    }

    @Test("the app's own gate says whose limit it is")
    func gateMessageClaimsNoProviderLimit() throws {
        let message = try #require(TranscriptionError.fileTooLarge.errorDescription)
        #expect(message.contains("retranscribe"))
        // The old wording ("too large to upload") read as the provider refusing the file.
        #expect(!message.lowercased().contains("upload"))
    }
}

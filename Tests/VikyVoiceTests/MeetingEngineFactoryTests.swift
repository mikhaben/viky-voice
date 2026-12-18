import Foundation
import Testing
import VikyEngineAppleAudio
import VikyEngineAppleMeeting
import VikyEngineAppleSTT
import VikyEngineCore
import VikyRust

@testable import VikyVoice

@Suite("Meeting engine factory", IsolatedSettings())
struct MeetingEngineFactoryTests {
    @Test("preflight routes missing model and key before capture")
    func preflightRouting() {
        #expect(
            MeetingCoordinator.preflightError(
                provider: .localParakeet, localModelDownloaded: false, openAIKeyConfigured: true)
                == .localModelNotDownloaded)
        #expect(
            MeetingCoordinator.preflightError(
                provider: .openAIRealtime, localModelDownloaded: true, openAIKeyConfigured: false) == .missingOpenAIKey)
        #expect(
            MeetingCoordinator.preflightError(
                provider: .localParakeet, localModelDownloaded: true, openAIKeyConfigured: false) == nil)
    }

    @Test("a saved meeting provider this version does not know is reported, kept, and never defaulted")
    func unknownPersistedProviderIsReported() throws {
        TestDataRoot.activate()
        let suite = TestDataRoot.url.appending(path: "meeting-provider-\(UUID().uuidString)").path
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(MeetingEngineFactory.unsupportedPersistedProvider(in: defaults) == nil)
        defaults.set(MeetingProviderKind.openAIRealtime.rawValue, forKey: SettingsKeys.meetingProvider)
        #expect(MeetingEngineFactory.unsupportedPersistedProvider(in: defaults) == nil)
        defaults.set("future-provider", forKey: SettingsKeys.meetingProvider)
        #expect(MeetingEngineFactory.unsupportedPersistedProvider(in: defaults) == "future-provider")
        #expect(defaults.string(forKey: SettingsKeys.meetingProvider) == "future-provider")
    }

    @MainActor
    @Test("Start is refused for an unknown saved meeting provider instead of using the default")
    func unknownPersistedProviderRefusesStart() {
        let root = TestDataRoot.url.appending(path: "meeting-provider-start-\(UUID().uuidString)")
        TestDataRoot.activate()
        defer { try? FileManager.default.removeItem(at: root) }
        let coordinator = makeTestMeetingCoordinator(
            root: root, store: MeetingStore(rootURL: root.appending(path: "Meetings"))
        ) { _, _, _ in
            throw CancellationError()
        }
        let settings = SettingsScratch()
        settings.set("future-provider", for: SettingsKeys.meetingProvider)
        let refused = Keychain.$backend.withValue(InMemoryKeychain()) { coordinator.preflightStartError() }
        let kept = SettingsPreferences.defaults.string(forKey: SettingsKeys.meetingProvider)
        settings.restore()
        #expect(refused == .unsupportedProvider("future-provider"))
        #expect(kept == "future-provider")
    }

    @Test("passes the cloud receipt deadline and leaves local finalization unbounded")
    func finalizationDeadline() throws {
        let box = DeadlineBox()
        let dependencies = MeetingEngineFactory.Dependencies(
            makeSystem: { FactorySystemInput() },
            makeMicrophone: { FactoryMicrophoneInput() },
            makeSTT: { _ in FactorySTT() },
            makeSession: { _, deadline in
                box.value = deadline
                return FactorySession()
            })
        _ = try MeetingEngineFactory.make(
            snapshot: MeetingProviderSnapshot(provider: .openAIRealtime),
            microphone: .systemDefault, dependencies: dependencies, apiKey: "test-key")
        #expect(box.value == .seconds(330))
        _ = try MeetingEngineFactory.make(
            snapshot: MeetingProviderSnapshot(provider: .localParakeet),
            microphone: .systemDefault, dependencies: dependencies)
        #expect(box.value == nil)
    }

    @Test("pins independent provider model, account, language and measured window")
    func route() {
        let local = MeetingEngineFactory.route(for: MeetingProviderSnapshot(provider: .localParakeet, language: "en"))
        #expect(local.model == LocalModelClassification.parakeetModelID)
        #expect(local.keychainAccount.isEmpty)
        #expect(local.language == "en")
        #expect(local.windowSeconds == MeetingSession.labelGridSeconds)
        let openAI = MeetingEngineFactory.route(for: MeetingProviderSnapshot(provider: .openAIRealtime, language: "de"))
        #expect(openAI.model == "gpt-live-transcribe")
        #expect(openAI.keychainAccount == KeychainAccounts.openai)
        #expect(openAI.language == "de")
    }

    @Test("meeting lanes receive the meeting vocabulary terms")
    func meetingLanesCarryVocabularyTerms() async throws {
        let capture = VocabularyCapture()
        let dependencies = MeetingEngineFactory.Dependencies(
            makeSystem: { FactorySystemInput() },
            makeMicrophone: { FactoryMicrophoneInput() },
            makeSTT: { snapshot in
                capture.values.append(snapshot.vocabulary ?? [])
                return FactorySTT()
            },
            makeSession: { _, _ in FactorySession() })
        let terms = ["Viky", "Acme"]
        let snapshot = MeetingProviderSnapshot(provider: .localParakeet, vocabulary: terms)

        _ = try MeetingEngineFactory.make(
            snapshot: snapshot, microphone: .systemDefault, dependencies: dependencies)

        #expect(capture.values == [terms, terms])
    }

    @Test("OpenAI meetings decode turns with the batch model, not the streaming one")
    func openAIUsesTheBatchModel() {
        #expect(
            MeetingEngineFactory.batchDecoderSpec(for: MeetingProviderSnapshot(provider: .openAIRealtime))
                == .openAI(model: "gpt-transcribe"))
    }

    @Test("Parakeet meetings decode turns with the meeting's local model")
    func parakeetUsesTheLocalModel() {
        let snapshot = MeetingProviderSnapshot(provider: .localParakeet)
        #expect(
            MeetingEngineFactory.batchDecoderSpec(for: snapshot)
                == .parakeet(modelsDirectory: LocalModelPaths.folderURL(for: snapshot.model, engine: .parakeet)))
    }

    @Test("labelling runs only with labels on and the Nemotron model installed")
    func labellingNeedsLabelsAndTheDiarizer() {
        let snapshot = MeetingProviderSnapshot(provider: .localParakeet, vocabulary: ["Viky"])
        #expect(
            MeetingEngineFactory.labellingModules(
                snapshot: snapshot, speakerLabels: true, speakerMemory: true,
                diarizerInstalled: false, embedderInstalled: true) == nil)
        #expect(
            MeetingEngineFactory.labellingModules(
                snapshot: snapshot, speakerLabels: false, speakerMemory: true,
                diarizerInstalled: true, embedderInstalled: true) == nil)

        let labelling = MeetingEngineFactory.labellingModules(
            snapshot: snapshot, speakerLabels: true, speakerMemory: true,
            diarizerInstalled: true, embedderInstalled: true)
        #expect(labelling?.diarizerRootDirectory == AppDataLocations.nemotronDiarizerRootDirectory)
        #expect(labelling?.embedderModelsDirectory == ModelProvisioners.diarizer().root)
        #expect(labelling?.vocabulary == ["Viky"])
    }

    @Test("speaker memory off or a missing embedder labels without voice matching")
    func embedderFollowsMemoryAndInstall() {
        let snapshot = MeetingProviderSnapshot(provider: .localParakeet)
        let memoryOff = MeetingEngineFactory.labellingModules(
            snapshot: snapshot, speakerLabels: true, speakerMemory: false,
            diarizerInstalled: true, embedderInstalled: true)
        #expect(memoryOff != nil)
        #expect(memoryOff?.embedderModelsDirectory == nil)
        let embedderMissing = MeetingEngineFactory.labellingModules(
            snapshot: snapshot, speakerLabels: true, speakerMemory: true,
            diarizerInstalled: true, embedderInstalled: false)
        #expect(embedderMissing?.embedderModelsDirectory == nil)
    }

    @Test("the session receives the labelling modules")
    func sessionReceivesLabelling() throws {
        let box = LabellingBox()
        let dependencies = MeetingEngineFactory.Dependencies(
            makeSystem: { FactorySystemInput() },
            makeMicrophone: { FactoryMicrophoneInput() },
            makeSTT: { _ in FactorySTT() },
            makeSession: { modules, _ in
                box.value = modules.labelling
                return FactorySession()
            })
        let snapshot = MeetingProviderSnapshot(provider: .localParakeet)
        let labelling = MeetingEngineFactory.labellingModules(
            snapshot: snapshot, speakerLabels: true, speakerMemory: false,
            diarizerInstalled: true, embedderInstalled: false)
        _ = try MeetingEngineFactory.make(
            snapshot: snapshot, microphone: .systemDefault, labelling: labelling, dependencies: dependencies)
        #expect(box.value?.diarizerRootDirectory == AppDataLocations.nemotronDiarizerRootDirectory)
        _ = try MeetingEngineFactory.make(
            snapshot: snapshot, microphone: .systemDefault, dependencies: dependencies)
        #expect(box.value == nil)
    }

    @Test("a Rust meeting recognizes both lanes and its speaker turns in Rust for every provider kind")
    func rustRecognizers() throws {
        let keychain = InMemoryKeychain()
        keychain.seed("test-key", account: KeychainAccounts.openai)
        keychain.seed("test-key", account: STTProviderKind.groq.keychainAccount)
        let realtime = MeetingProviderSnapshot(provider: .openAIRealtime)
        let groq = MeetingProviderSnapshot(
            speechProvider: .groq, model: TranscriptionCatalog.defaultModel(for: .groq), modelLabel: "Groq",
            language: nil, vocabulary: [])
        let parakeet = MeetingProviderSnapshot(provider: .localParakeet)
        try Keychain.$backend.withValue(keychain) {
            #expect(try MeetingEngineFactory.rustSpeechEngine(for: realtime) is RustRealtimeSTTEngine)
            #expect(try MeetingEngineFactory.rustSpeechEngine(for: groq) is RustCloudSTTEngine)
            let turns = try [realtime, groq, parakeet].map { snapshot in
                let makeDecoder = try #require(MeetingEngineFactory.rustBatchDecoder(for: snapshot))
                return try makeDecoder()
            }
            #expect(turns[0] is RustCloudSTTEngine)
            #expect(turns[1] is RustCloudSTTEngine)
            #expect((turns[2] as? LeasedSTTEngine)?.engine is RustLocalSTTEngine)
        }
    }

    @Test("a Rust meeting without its provider key is refused before capture")
    func rustMeetingNeedsItsKey() {
        Keychain.$backend.withValue(InMemoryKeychain()) {
            #expect(throws: MeetingProviderError.missingOpenAIKey) {
                try MeetingAssembly.rust().makeSession(
                    MeetingProviderSnapshot(provider: .openAIRealtime), .systemDefault, nil)
            }
        }
    }

    @Test(
        "speaker turns read the provider key once, when the Rust meeting is assembled",
        arguments: [STTProviderKind.groq, .custom])
    func rustTurnsKeepTheStartingKey(provider: STTProviderKind) throws {
        let keychain = InMemoryKeychain()
        keychain.seed("starting-key", account: provider.keychainAccount)
        let snapshot = MeetingProviderSnapshot(
            speechProvider: provider, model: "test-model", modelLabel: "Test", language: nil, vocabulary: [],
            customBaseURL: "http://127.0.0.1:9/v1")
        try Keychain.$backend.withValue(keychain) {
            let makeDecoder = try #require(MeetingEngineFactory.rustBatchDecoder(for: snapshot))
            let callsAtStart = keychain.calls
            #expect(!callsAtStart.isEmpty)
            #expect(try makeDecoder() is RustCloudSTTEngine)
            #expect(keychain.calls == callsAtStart)
        }
    }

    private static let keyedMeetings = [
        MeetingProviderSnapshot(provider: .openAIRealtime),
        MeetingProviderSnapshot(
            speechProvider: .groq, model: "test-model", modelLabel: "Test", language: nil, vocabulary: []),
        MeetingProviderSnapshot(
            speechProvider: .custom, model: "test-model", modelLabel: "Test", language: nil, vocabulary: [],
            customBaseURL: "http://127.0.0.1:9/v1"),
    ]

    @Test(
        "validation, both lanes and speaker turns share one key read, and the next meeting reads again",
        arguments: MeetingRuntime.allCases, keyedMeetings)
    func oneKeyReadPerMeeting(runtime: MeetingRuntime, snapshot: MeetingProviderSnapshot) throws {
        let account = try #require(snapshot.credentialAccount)
        let keychain = InMemoryKeychain()
        keychain.seed("starting-key", account: account)
        try Keychain.$backend.withValue(keychain) {
            for meeting in 1...2 {
                let labelling = MeetingEngineFactory.labellingModules(
                    snapshot: snapshot, speakerLabels: true, speakerMemory: false,
                    diarizerInstalled: true, embedderInstalled: false)
                #expect((labelling == nil) == snapshot.requiresArchive)
                _ = try runtime.defaultAssembly.makeSession(snapshot, .systemDefault, labelling)
                #expect(keychain.calls == Array(repeating: "read \(account)", count: meeting))
            }
        }
    }
}

private final class LabellingBox: @unchecked Sendable {
    var value: MeetingLabellingModules?
}

private final class DeadlineBox: @unchecked Sendable {
    var value: Duration?
}

private final class VocabularyCapture: @unchecked Sendable {
    var values: [[String]] = []
}

private struct FactorySTT: STTEngine {
    let id = ModuleID(rawValue: "factory-test")
    let capabilities = STTCapabilities(streaming: true, wantsSampleRate: 16_000)
    func isAvailable() async -> Bool { true }
    func prepare() async throws(EngineFailure) {}
    func transcribe(_ audio: STTAudioSource) -> AsyncThrowingStream<STTResult, Error> {
        AsyncThrowingStream { $0.finish() }
    }
}

private struct FactorySystemInput: SystemAudioInput {
    func start() async throws -> AsyncThrowingStream<SystemAudioEvent, Error> { AsyncThrowingStream { $0.finish() } }
    func stop() async {}
}

private struct FactoryMicrophoneInput: MeetingMicrophoneInput {
    func startMeetingCapture(device: AudioDeviceSelection) async throws -> AsyncThrowingStream<
        MeetingCapturePacket, Error
    > { AsyncThrowingStream { $0.finish() } }
    func stopMeetingCapture() async {}
}

private struct FactorySession: MeetingSessionProtocol {
    func events() async -> AsyncStream<MeetingEvent> { AsyncStream { $0.finish() } }
    func start(_ request: MeetingStartRequest) async throws {}
    func stop() async -> MeetingResult { .init(state: .completed, durationSeconds: 0, segments: []) }
    func cancel() async -> MeetingResult { .init(state: .cancelled, durationSeconds: 0, segments: []) }
    func replay(_ request: MeetingReplayRequest) async throws -> MeetingResult {
        .init(state: .completed, durationSeconds: 0, segments: [])
    }
}

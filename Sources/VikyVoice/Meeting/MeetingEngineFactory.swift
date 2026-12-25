import Foundation
import VikyEngineAppleAudio
import VikyEngineAppleMeeting
import VikyEngineAppleSTT
import VikyEngineCore

struct MeetingEngineRoute: Equatable, Sendable {
    let provider: MeetingProviderKind
    let model: String
    let keychainAccount: String
    let language: String?
    let windowSeconds: Double
}

final class EngineMeetingSessionAdapter: MeetingSessionProtocol, @unchecked Sendable {
    private let engine: MeetingSession
    init(_ engine: MeetingSession) { self.engine = engine }
    func events() async -> AsyncStream<MeetingEvent> { await engine.events() }
    func start(_ request: MeetingStartRequest) async throws { try await engine.start(request) }
    func stopArchiving() async { await engine.stopArchiving() }
    func stop() async -> MeetingResult { await engine.stop() }
    func cancel() async -> MeetingResult { await engine.cancel() }
    func replay(_ request: MeetingReplayRequest) async throws -> MeetingResult { try await engine.replay(request) }
}

/// Which batch decoder re-decodes one speaker turn for a meeting's provider.
enum MeetingBatchDecoderSpec: Equatable, Sendable {
    case parakeet(modelsDirectory: URL)
    case openAI(model: String)
    case catalog(STTRoute)
}

enum MeetingEngineFactory {
    static func batchDecoderSpec(for snapshot: MeetingProviderSnapshot) -> MeetingBatchDecoderSpec? {
        if snapshot.provider == .catalog {
            guard let config = try? snapshot.speechConfiguration(), let route = try? STTEngineFactory.route(for: config)
            else { return nil }
            return .catalog(route)
        }
        return switch snapshot.provider.enhancementDecoder {
        case .parakeet:
            .parakeet(modelsDirectory: LocalModelPaths.folderURL(for: snapshot.model, engine: .parakeet))
        case .openAIFile:
            .openAI(model: snapshot.provider.batchDecodeModel)
        case nil:
            nil
        }
    }

    /// The one decoder factory the live labeller and the post-meeting passes share.
    static func batchDecoder(
        for snapshot: MeetingProviderSnapshot, apiKey: String? = nil
    ) -> MeetingEnhancer.DecoderFactory? {
        guard let spec = batchDecoderSpec(for: snapshot) else { return nil }
        let hints = STTHintStore(STTHints(language: snapshot.language, terms: snapshot.vocabulary ?? []))
        switch spec {
        case .parakeet(let modelsDirectory):
            return { ParakeetSTTEngine(modelsDirectory: modelsDirectory, hints: hints) }
        case .catalog:
            guard let config = try? snapshot.speechConfiguration() else { return nil }
            let key = apiKey ?? snapshot.storedAPIKey()
            return {
                if config.provider.needsAPIKey, key.isEmpty {
                    throw TranscriptionError.missingAPIKey(config.provider.label)
                }
                return try STTEngineFactory.make(config, apiKey: key)
            }
        case .openAI(let model):
            let key = apiKey ?? snapshot.storedAPIKey()
            return {
                guard !key.isEmpty else { throw MeetingProviderError.missingOpenAIKey }
                return OpenAICompatibleSTTEngine(
                    baseURL: ProviderEndpoints.openAI,
                    apiKey: key,
                    model: model,
                    descriptor: .openAI,
                    hints: hints)
            }
        }
    }

    typealias SessionBuilder = @Sendable (MeetingSession.Modules, Duration?) throws -> any MeetingSessionProtocol
    struct Dependencies: Sendable {
        let makeSystem: @Sendable () -> any SystemAudioInput
        let makeMicrophone: @Sendable () -> any MeetingMicrophoneInput
        let makeSTT: @Sendable (MeetingProviderSnapshot) throws -> any STTEngine
        let makeSession: SessionBuilder
        init(
            makeSystem: @escaping @Sendable () -> any SystemAudioInput = { AppleSystemAudioInput() },
            makeMicrophone: @escaping @Sendable () -> any MeetingMicrophoneInput = { AppleAudioInput() },
            makeSTT: @escaping @Sendable (MeetingProviderSnapshot) throws -> any STTEngine,
            makeSession: @escaping SessionBuilder
        ) {
            self.makeSystem = makeSystem
            self.makeMicrophone = makeMicrophone
            self.makeSTT = makeSTT
            self.makeSession = makeSession
        }
    }

    static func unsupportedPersistedProvider(in defaults: UserDefaults = SettingsPreferences.defaults) -> String? {
        guard let raw = defaults.string(forKey: SettingsKeys.meetingProvider),
            MeetingProviderKind(rawValue: raw).map({ $0 != .catalog }) != true,
            STTProviderKind(rawValue: raw) == nil
        else { return nil }
        return raw
    }

    static func snapshot(
        provider: MeetingProviderKind? = nil,
        languageHint: LanguageHint? = nil,
        defaults: UserDefaults = SettingsPreferences.defaults,
        now: Date = Date()
    ) -> MeetingProviderSnapshot {
        let raw =
            provider?.rawValue ?? defaults.string(forKey: SettingsKeys.meetingProvider)
            ?? SettingsDefaults.meetingProvider.rawValue
        let hint =
            languageHint ?? defaults.string(forKey: SettingsKeys.languageHint).flatMap(LanguageHint.init(rawValue:))
            ?? SettingsDefaults.languageHint
        let terms = VocabularyTerms.parse(SharedVocabulary.read(in: defaults))
        if let legacy = MeetingProviderKind(rawValue: raw), legacy != .catalog {
            return MeetingProviderSnapshot(provider: legacy, language: hint.iso639Code, vocabulary: terms)
        }
        let normal = STTProviderKind(rawValue: raw)
        let rawModel =
            normal == .custom
            ? defaults.string(forKey: SettingsKeys.meetingCustomModelID) ?? ""
            : defaults.string(forKey: SettingsKeys.meetingModel) ?? normal.map {
                TranscriptionCatalog.defaultModel(for: $0)
            } ?? ""
        let model = normal.map { TranscriptionCatalog.migratedModel(for: $0, saved: rawModel, now: now) } ?? rawModel
        let label =
            normal == .local
            ? LocalModelStore.models.first { $0.id == model }?.displayName ?? model
            : normal.map { TranscriptionCatalog.displayName(for: $0, model: model, now: now) } ?? model
        var snapshot = MeetingProviderSnapshot(
            speechProvider: normal ?? .custom, model: model, modelLabel: label,
            language: normal?.effectiveLanguageCode(for: hint, model: model), vocabulary: terms,
            customBaseURL: defaults.string(forKey: SettingsKeys.meetingCustomBaseURL) ?? "",
            compressUploads: defaults.setting(SettingsKeys.compressUploads, default: SettingsDefaults.compressUploads))
        snapshot.speechProviderID = raw
        return snapshot
    }

    static func route(for snapshot: MeetingProviderSnapshot) -> MeetingEngineRoute {
        MeetingEngineRoute(
            provider: snapshot.provider, model: snapshot.model,
            keychainAccount: snapshot.credentialAccount ?? "",
            language: snapshot.language, windowSeconds: MeetingSession.labelGridSeconds)
    }

    /// Live labelling runs only with speaker labels on and the Nemotron model installed; the
    /// WeSpeaker embedder joins only when speaker memory is on and its model is installed.
    static func labellingModules(
        snapshot: MeetingProviderSnapshot,
        speakerLabels: Bool,
        speakerMemory: Bool,
        diarizerInstalled: Bool,
        embedderInstalled: Bool
    ) -> MeetingLabellingModules? {
        guard !snapshot.requiresArchive, speakerLabels, diarizerInstalled, batchDecoderSpec(for: snapshot) != nil
        else { return nil }
        return MeetingLabellingModules(
            diarizerRootDirectory: ModelProvisioners.nemotronDiarizer().root,
            embedderModelsDirectory: speakerMemory && embedderInstalled ? ModelProvisioners.diarizer().root : nil,
            makeDecoder: {
                guard let makeDecoder = batchDecoder(for: snapshot) else {
                    throw MeetingProviderError.invalidRoute("no decoder for speaker turns")
                }
                return try makeDecoder()
            },
            vocabulary: snapshot.vocabulary ?? [])
    }

    /// `labellingModules` from the current settings and the models on disk.
    static func resolveLabelling(
        for snapshot: MeetingProviderSnapshot,
        speakerLabels: Bool = true,
        speakerMemory: Bool = SettingsPreferences.defaults.setting(
            SettingsKeys.meetingSpeakerMemory, default: SettingsDefaults.meetingSpeakerMemory),
        lifecycle: ModelLifecycle = .production
    ) async -> MeetingLabellingModules? {
        guard !snapshot.requiresArchive, speakerLabels else { return nil }
        let diarizerInstalled = await lifecycle.isInstalled(ModelProvisioners.nemotronDiarizer())
        let embedderInstalled = speakerMemory ? await lifecycle.isInstalled(ModelProvisioners.diarizer()) : false
        return labellingModules(
            snapshot: snapshot,
            speakerLabels: speakerLabels,
            speakerMemory: speakerMemory,
            diarizerInstalled: diarizerInstalled,
            embedderInstalled: embedderInstalled)
    }

    static func speechEngine(for snapshot: MeetingProviderSnapshot, apiKey: String? = nil) throws -> any STTEngine {
        switch snapshot.provider {
        case .localParakeet:
            guard LocalModelStore.isDownloaded(snapshot.model) else {
                throw MeetingProviderError.localModelNotDownloaded
            }
            let hints = STTHintStore(STTHints(language: snapshot.language, terms: snapshot.vocabulary ?? []))
            return ParakeetSTTEngine(
                modelsDirectory: LocalModelPaths.folderURL(for: snapshot.model, engine: .parakeet), hints: hints,
                streaming: true)
        case .catalog:
            try snapshot.validateSpeech(apiKey: apiKey)
            let config = try snapshot.speechConfiguration()
            let key = apiKey ?? snapshot.storedAPIKey()
            return try STTEngineFactory.make(config, apiKey: key)
        case .openAIRealtime:
            let key = apiKey ?? snapshot.storedAPIKey()
            guard !key.isEmpty else { throw MeetingProviderError.missingOpenAIKey }
            // OpenAI Realtime has no hints parameter; widening its realtime constructor is outside this task.
            return OpenAIRealtimeSTTEngine(apiKey: key, model: snapshot.model, language: snapshot.language)
        }
    }

    static func make(
        snapshot: MeetingProviderSnapshot, microphone: AudioDeviceSelection,
        labelling: MeetingLabellingModules? = nil,
        dependencies: Dependencies? = nil, apiKey: String? = nil, captureGate: MeetingCaptureGate? = nil
    ) throws -> any MeetingSessionProtocol {
        let deps =
            dependencies
            ?? Dependencies(
                makeSTT: { snapshot in
                    try speechEngine(for: snapshot, apiKey: apiKey)
                },
                makeSession: { modules, finalizationDeadline in
                    EngineMeetingSessionAdapter(
                        MeetingSession(modules: modules, finalizationDeadline: finalizationDeadline))
                })
        let first = try deps.makeSTT(snapshot)
        let second = try deps.makeSTT(snapshot)
        var system = deps.makeSystem()
        var microphoneInput = deps.makeMicrophone()
        if let captureGate {
            system = ControlledMeetingSystemAudio(input: system, gate: captureGate)
            microphoneInput = ControlledMeetingMicrophone(input: microphoneInput, gate: captureGate)
        }
        let window = MeetingSession.labelGridSeconds
        let modules = MeetingSession.Modules(
            system: system, microphone: microphoneInput,
            systemSTT: MeetingSTTLane(engine: first, windowSeconds: window),
            microphoneSTT: MeetingSTTLane(engine: second, windowSeconds: window),
            labelling: snapshot.requiresArchive ? nil : labelling)
        let finalizationDeadline: Duration? = snapshot.processesAudioLocally ? nil : .seconds(330)
        return try deps.makeSession(modules, finalizationDeadline)
    }
}

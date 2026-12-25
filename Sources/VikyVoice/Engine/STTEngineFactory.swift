import Foundation
import VikyEngineAppleSTT
import VikyEngineAppleSupport
import VikyEngineCore
import VikyRust

/// The adapter implementation selected by the app-side factory.
enum STTAdapterType: String, Sendable, Equatable {
    case openAICompatible
    case elevenLabs
    case xai
    case whisperKit
    case parakeet
    case cohere
}

/// The mapping facts that must stay aligned with ``STTEngineFactory.make(_:)``.
struct STTProviderSpecification: Sendable, Equatable {
    let adapter: STTAdapterType
    let endpoint: URL?
    let model: String
    let keychainAccount: String
    let compressUploads: Bool
}

/// The single route value used by both production construction and factory tests. Its
/// specification is the facts exposed to diagnostics; its construction identifies the concrete
/// adapter and carries the exact descriptor/directory that `make` passes to it.
struct STTRoute: Sendable, Equatable {
    enum Construction: Sendable, Equatable {
        case openAICompatible(STTWireDescriptor)
        case elevenLabs(model: String)
        case xai
        case whisperKit(directory: URL)
        case parakeet(directory: URL)
        case cohere(directory: URL)
    }

    let specification: STTProviderSpecification
    let construction: Construction
}

/// Builds one engine adapter for one immutable dictation snapshot.
enum STTEngineFactory {
    struct TakeKey: Sendable {
        let account: String
        let value: String

        init?(provider: STTProviderKind) {
            guard provider.needsAPIKey else { return nil }
            account = provider.keychainAccount
            value = Keychain.get(account: account)
        }
    }

    @TaskLocal static var takeKey: TakeKey?

    private static func openAICompatibleDescriptor(for provider: STTProviderKind) -> STTWireDescriptor? {
        switch provider {
        case .groq: .groq
        case .openai: .openAI
        case .mistral: .mistral
        case .fireworks: .fireworks
        case .openRouter: .openRouter
        default: nil
        }
    }

    /// The engine's own published language coverage for a provider — and, for `.local`, for the
    /// engine that loads `model`. The app keeps no second copy of these sets: every one of them is
    /// the same value the adapter passes the hint through on the wire, so the settings pane, the
    /// MCP echo, and the pipeline cannot disagree with what actually runs.
    ///
    /// `nil`/unknown `model` on `.local` resolves the way `LocalModelStore` resolves an unknown id:
    /// a custom Hugging Face model, which is a WhisperKit variant by construction.
    static func languageSupport(provider: STTProviderKind, model: String? = nil) -> STTLanguageSupport {
        switch provider {
        case .groq, .openai, .mistral, .fireworks, .openRouter:
            openAICompatibleDescriptor(for: provider)?.languageSupport ?? .any
        case .custom: STTWireDescriptor.custom.languageSupport
        case .elevenLabs: ElevenLabsSTTEngine.languageSupport
        case .xai: XAISTTEngine.languageSupport
        case .local:
            switch LocalModelStore.engine(for: model ?? "") {
            case .whisperKit: WhisperKitSTTEngine.languageSupport
            case .parakeet: ParakeetSTTEngine.languageSupport
            case .cohere: CohereSTTEngine.languageSupport
            }
        }
    }

    /// Reads the provider key at take construction. The explicit-key overload below keeps this
    /// mapping testable without touching the user's login keychain.
    static func make(_ config: DictationConfig) throws -> any STTEngine {
        try make(config, apiKey: apiKey(for: config))
    }

    static func apiKey(for config: DictationConfig) -> String {
        if let takeKey, takeKey.account == config.keychainAccount { return takeKey.value }
        return config.keychainAccount.isEmpty ? "" : Keychain.get(account: config.keychainAccount)
    }

    /// Testable construction path. The production path above is the only one that reads Keychain.
    static func make(_ config: DictationConfig, apiKey: String) throws -> any STTEngine {
        let route = try route(for: config)
        let hints = STTHintStore(config.hints)
        switch route.construction {
        case .openAICompatible(let descriptor):
            guard let endpoint = route.specification.endpoint else {
                throw ConfigurationError.invalidCustomBaseURL
            }
            return OpenAICompatibleSTTEngine(
                baseURL: endpoint, apiKey: apiKey, model: route.specification.model,
                descriptor: descriptor, hints: hints, compress: route.specification.compressUploads)
        case .elevenLabs(let model):
            return ElevenLabsSTTEngine(apiKey: apiKey, model: model, hints: hints)
        case .xai:
            return XAISTTEngine(
                apiKey: apiKey, hints: hints, compress: route.specification.compressUploads)
        case .whisperKit(let directory):
            guard config.localModelIsDownloaded else {
                throw ConfigurationError.localModelNotDownloaded
            }
            return WhisperKitSTTEngine(
                modelFolder: directory, tokenizerFolder: AppDataLocations.whisperModelsDirectory,
                hints: hints)
        case .parakeet(let directory):
            guard config.localModelIsDownloaded else {
                throw ConfigurationError.localModelNotDownloaded
            }
            // `sttStreaming` only ever carries the user's live-transcript preference; Parakeet is
            // the sole streaming-capable engine this factory constructs, so the flag is inert for
            // every other route.
            return ParakeetSTTEngine(modelsDirectory: directory, hints: hints, streaming: config.sttStreaming)
        case .cohere(let directory):
            guard config.localModelIsDownloaded else {
                throw ConfigurationError.localModelNotDownloaded
            }
            return CohereSTTEngine(modelDirectory: directory, hints: hints)
        }
    }

    static func makeRust(
        _ config: DictationConfig, speechDetector: RecognitionSpeechDetector? = nil,
        lifecycle: ModelLifecycle = .production
    ) throws -> any STTEngine {
        let apiKey = apiKey(for: config)
        let route = try route(for: config)
        guard config.provider != .local || config.localModelIsDownloaded else {
            throw ConfigurationError.localModelNotDownloaded
        }
        let hints = STTHintStore(config.hints)
        func cloud(_ cloudRoute: RustCloudSTTEngine.Route) -> RustCloudSTTEngine {
            RustCloudSTTEngine(
                route: cloudRoute, apiKey: apiKey, hints: hints,
                compress: route.specification.compressUploads, speechDetector: speechDetector)
        }
        func local(_ model: NativeRecognition.Model, streaming: Bool = false) -> LeasedSTTEngine {
            leasedRust(
                model, modelID: config.model, hints: hints, streaming: streaming, speechDetector: speechDetector,
                lifecycle: lifecycle)
        }
        switch route.construction {
        case .openAICompatible(let descriptor):
            guard let endpoint = route.specification.endpoint else {
                throw ConfigurationError.invalidCustomBaseURL
            }
            return cloud(.openAICompatible(descriptor, baseURL: endpoint, model: route.specification.model))
        case .elevenLabs(let model):
            return cloud(.elevenLabs(model: model))
        case .xai:
            return cloud(.xai)
        case .whisperKit(let directory):
            return local(
                .whisperKit(modelFolder: directory, tokenizerFolder: AppDataLocations.whisperModelsDirectory))
        case .parakeet(let directory):
            return local(.parakeet(modelsDirectory: directory), streaming: config.sttStreaming)
        case .cohere(let directory):
            return local(.cohere(modelDirectory: directory))
        }
    }

    /// The route used by `make`, exposed so tests assert the production construction value rather
    /// than a parallel description table.
    static func route(for config: DictationConfig) throws -> STTRoute {
        let specification = try specification(for: config)
        let construction: STTRoute.Construction
        switch config.provider {
        case .groq, .openai, .mistral, .fireworks, .openRouter:
            guard let descriptor = openAICompatibleDescriptor(for: config.provider) else {
                throw ConfigurationError.invalidModel
            }
            construction = .openAICompatible(descriptor)
        case .elevenLabs: construction = .elevenLabs(model: specification.model)
        case .xai: construction = .xai
        case .custom: construction = .openAICompatible(.custom)
        case .local:
            let directory =
                config.localModelDirectory
                ?? LocalModelPaths.folderURL(for: config.model, engine: config.localEngine)
            switch config.localEngine {
            case .whisperKit: construction = .whisperKit(directory: directory)
            case .parakeet: construction = .parakeet(directory: directory)
            case .cohere: construction = .cohere(directory: directory)
            }
        }
        return STTRoute(specification: specification, construction: construction)
    }

    struct RetranscriptionRoute: Equatable, Sendable {
        let provider: STTProviderKind
        let model: String
        let customBaseURL: String
    }

    static func retranscriptionRoute(defaults: UserDefaults = SettingsPreferences.defaults) -> RetranscriptionRoute {
        let providerRaw = defaults.setting(SettingsKeys.sttProvider, default: SettingsDefaults.sttProvider.rawValue)
        let provider = STTProviderKind(rawValue: providerRaw) ?? SettingsDefaults.sttProvider
        let model =
            provider == .custom
            ? defaults.setting(SettingsKeys.customModelID, default: SettingsDefaults.customModelID)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            : TranscriptionCatalog.migratedModel(
                for: provider,
                saved: defaults.setting(SettingsKeys.sttModel, default: SettingsDefaults.sttModel))
        let baseURL =
            provider == .custom
            ? defaults.setting(SettingsKeys.customBaseURL, default: SettingsDefaults.customBaseURL)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            : ""
        return RetranscriptionRoute(provider: provider, model: model, customBaseURL: baseURL)
    }

    static func retranscriptionRoute(for config: DictationConfig) -> RetranscriptionRoute {
        let model =
            config.provider == .custom
            ? config.customModelID.trimmingCharacters(in: .whitespacesAndNewlines)
            : config.model
        let baseURL =
            config.provider == .custom
            ? config.customBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            : ""
        return RetranscriptionRoute(provider: config.provider, model: model, customBaseURL: baseURL)
    }

    /// Returns the mapping facts used by the factory. It does not touch the keychain or load a model.
    static func specification(for config: DictationConfig) throws -> STTProviderSpecification {
        switch config.provider {
        case .groq, .openai, .mistral, .fireworks, .openRouter:
            guard let descriptor = openAICompatibleDescriptor(for: config.provider),
                let endpoint = descriptor.baseURL
            else { throw ConfigurationError.invalidModel }
            return STTProviderSpecification(
                adapter: .openAICompatible,
                endpoint: endpoint,
                model: config.model,
                keychainAccount: config.keychainAccount,
                compressUploads: config.compressUploads, )
        case .elevenLabs:
            return STTProviderSpecification(
                adapter: .elevenLabs,
                endpoint: nil,
                model: config.model,
                keychainAccount: config.keychainAccount,
                compressUploads: false, )
        case .xai:
            return STTProviderSpecification(
                adapter: .xai,
                endpoint: nil,
                model: config.model,
                keychainAccount: config.keychainAccount,
                compressUploads: config.compressUploads, )
        case .custom:
            return STTProviderSpecification(
                adapter: .openAICompatible,
                endpoint: try customEndpoint(config.customBaseURL),
                model: config.customModelID.trimmingCharacters(in: .whitespacesAndNewlines),
                keychainAccount: config.keychainAccount,
                compressUploads: config.compressUploads, )
        case .local:
            return STTProviderSpecification(
                adapter: config.localEngine == .whisperKit
                    ? .whisperKit
                    : config.localEngine == .parakeet ? .parakeet : .cohere,
                endpoint: nil,
                model: config.model,
                keychainAccount: "",
                compressUploads: false, )
        }
    }

    /// Probes a provider through the engine adapter that owns its authentication wire shape.
    static func verifyKey(provider: STTProviderKind, key: String) async -> KeyVerifyResult {
        guard let verifier = keyVerifier(provider: provider, key: key) else { return .inconclusive }
        switch await verifier.verifyAPIKey() {
        case .valid:
            return .valid
        case .invalid:
            return .rejected
        case .unreachable:
            return .inconclusive
        }
    }

    private static func keyVerifier(
        provider: STTProviderKind, key: String
    ) -> (any APIKeyVerifying)? {
        switch provider {
        case .groq, .openai, .mistral, .fireworks, .openRouter:
            guard let descriptor = openAICompatibleDescriptor(for: provider),
                let endpoint = descriptor.baseURL
            else { return nil }
            return OpenAICompatibleSTTEngine(
                baseURL: endpoint,
                apiKey: key,
                model: TranscriptionCatalog.defaultModel(for: provider),
                descriptor: descriptor)
        case .elevenLabs:
            return ElevenLabsSTTEngine(apiKey: key)
        case .xai:
            return XAISTTEngine(apiKey: key)
        case .custom, .local:
            return nil
        }
    }

    /// Validates only the scheme. Endpoint suffix handling belongs to the engine adapter.
    static func customEndpoint(_ raw: String) throws -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
            scheme == "http" || scheme == "https"
        else {
            throw ConfigurationError.invalidCustomBaseURL
        }
        return url
    }
}

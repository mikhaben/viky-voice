import Foundation
import VikyEngineAppleTTS
import VikyEngineCore
import VikyRust

/// A voice-model precondition phrased for the Voice settings pane.
enum VoiceConfigurationError: LocalizedError {
    case localModelNotDownloaded(String)

    var errorDescription: String? {
        switch self {
        case .localModelNotDownloaded(let model):
            "Download \(model) first in Settings → Voice."
        }
    }
}

/// Builds a concrete TTS adapter for one request snapshot.
enum TTSEngineFactory {
    /// Reads the provider key at the one allowed ambient boundary. Language and cloned-voice
    /// values arrive in `selection`, which the speech coordinator snapshots before admission.
    static func make(
        selection: ResolvedTTSSelection, instructions: String
    ) throws -> any TTSEngine {
        try make(selection: selection, instructions: instructions, apiKey: apiKey(for: selection.provider))
    }

    private static func apiKey(for provider: TTSProviderKind) -> String {
        provider.keychainAccount.isEmpty ? "" : Keychain.get(account: provider.keychainAccount)
    }

    /// Construction with secrets and language supplied by the caller.
    static func make(
        selection: ResolvedTTSSelection,
        instructions: String,
        apiKey: String
    ) throws -> any TTSEngine {
        let style = Self.style(instructions, for: selection.provider)
        switch selection.provider {
        case .system:
            return AVSpeechTTSEngine()
        case .openai:
            return OpenAISpeechTTSEngine(
                apiKey: apiKey,
                model: selection.model,
                voice: selection.voice,
                style: style)
        case .elevenLabs:
            return ElevenLabsTTSEngine(
                apiKey: apiKey,
                model: selection.model,
                voice: selection.voice)
        case .google:
            return GoogleTTSEngine(
                apiKey: apiKey,
                model: selection.model,
                voice: selection.voice,
                style: style)
        case .xai:
            return XAITTSEngine(apiKey: apiKey, voice: selection.voice)
        case .openRouter:
            return OpenRouterTTSEngine(
                apiKey: apiKey,
                model: selection.model,
                voice: selection.voice,
                style: style)
        case .local:
            return try makeLocalEngine(selection: selection)
        }
    }

    static func makeAdapter(
        selection: ResolvedTTSSelection, instructions: String, lifecycle: ModelLifecycle = .production
    ) throws -> SpeechAdapter {
        try makeAdapter(
            selection: selection, instructions: instructions, apiKey: apiKey(for: selection.provider),
            lifecycle: lifecycle)
    }

    static func makeAdapter(
        selection: ResolvedTTSSelection, instructions: String, apiKey: String,
        lifecycle: ModelLifecycle = .production
    ) throws -> SpeechAdapter {
        func cloud(_ provider: CloudSpeech.Provider) -> SpeechAdapter {
            .cloud(
                CloudSpeech(
                    provider: provider, model: selection.model, voice: selection.voice,
                    style: style(instructions, for: selection.provider), apiKey: apiKey))
        }
        switch selection.provider {
        case .system: return .engine(AVSpeechTTSEngine())
        case .openai: return cloud(.openAI)
        case .elevenLabs: return cloud(.elevenLabs)
        case .google: return cloud(.google)
        case .xai: return cloud(.xAI)
        case .openRouter: return cloud(.openRouter)
        case .local:
            let backend = try downloadedBackend(for: selection)
            return .engine(
                LeasedTTSEngine(
                    engine: localEngine(backend, selection: selection), route: ModelProvisioners.tts(for: backend),
                    lifecycle: lifecycle))
        }
    }

    private static func style(_ instructions: String, for provider: TTSProviderKind) -> String? {
        provider.supportsVoiceInstructions && !instructions.isEmpty ? instructions : nil
    }

    private static func downloadedBackend(for selection: ResolvedTTSSelection) throws -> LocalTTSBackend {
        let backend = LocalTTSBackend(rawValue: selection.model) ?? .supertonic3
        guard backend.isDownloaded() else {
            throw VoiceConfigurationError.localModelNotDownloaded(backend.displayName)
        }
        return backend
    }

    private static func makeLocalEngine(
        selection: ResolvedTTSSelection
    ) throws -> any TTSEngine {
        localEngine(try downloadedBackend(for: selection), selection: selection)
    }

    private static func localEngine(
        _ backend: LocalTTSBackend, selection: ResolvedTTSSelection
    ) -> any TTSEngine {
        switch backend {
        case .pocketTts:
            return PocketTTSEngine(
                directory: backend.downloadRoot,
                voice: selection.voice,
                clonedVoiceFile: selection.clonedVoiceURL)
        case .kokoro:
            return KokoroTTSEngine(
                modelsDirectory: backend.downloadRoot,
                voice: selection.voice)
        case .supertonic3:
            return Supertonic3TTSEngine(
                modelsDirectory: backend.downloadRoot,
                voice: selection.voice,
                language: supertonicLanguage(for: selection.languageHint))
        }
    }

    /// Supertonic-3 has no auto-detect. Unsupported app language hints use its documented English
    /// fallback rather than reaching the adapter with a code it cannot decode.
    static func supertonicLanguage(for hint: LanguageHint) -> String {
        guard let code = hint.iso639Code, Supertonic3TTSEngine.languages.contains(code) else {
            return "en"
        }
        return code
    }

    /// Fetches the account-owned ElevenLabs roster through the engine's listing capability.
    @MainActor
    static func elevenLabsVoices(apiKey: String? = nil) async throws -> [TTSVoiceOption] {
        let provider = TTSProviderKind.elevenLabs
        let resolvedKey: String
        if let apiKey {
            resolvedKey = apiKey
        } else {
            resolvedKey = await KeyPresenceStore.currentStore().loadSecret(for: provider.keychainAccount)
        }
        let listing: any TTSVoiceListing = ElevenLabsTTSEngine(
            apiKey: resolvedKey,
            model: TTSCatalog.defaultModel(for: provider))
        return try await listing.listVoices()
    }

    /// Every voice the Google project can use beyond the 30 standard ones: the Extended Voice
    /// Library and the project's designed voices, unfiltered.
    @MainActor
    static func googleVoices(model: String, apiKey: String? = nil) async throws -> [GoogleVoice] {
        try await googleEngine(model: model, apiKey: apiKey).fetchVoices()
    }

    /// Designs and stores a voice for `model` — a designed voice is made with, and listed for, the
    /// model that created it.
    @MainActor
    static func designGoogleVoice(
        model: String, name: String, description: String, apiKey: String? = nil
    ) async throws -> GoogleVoice {
        try await googleEngine(model: model, apiKey: apiKey).designVoice(
            displayName: name, description: description)
    }

    /// Deletes a stored voice from the Google project. The call names no model, so any one serves.
    @MainActor
    static func deleteGoogleVoice(id: String, apiKey: String? = nil) async throws {
        try await googleEngine(model: TTSCatalog.defaultModel(for: .google), apiKey: apiKey).deleteVoice(id: id)
    }

    @MainActor
    private static func googleEngine(model: String, apiKey: String?) async -> GoogleTTSEngine {
        let resolvedKey: String
        if let apiKey {
            resolvedKey = apiKey
        } else {
            resolvedKey = await KeyPresenceStore.currentStore().loadSecret(
                for: TTSProviderKind.google.keychainAccount)
        }
        return GoogleTTSEngine(apiKey: resolvedKey, model: model)
    }
}

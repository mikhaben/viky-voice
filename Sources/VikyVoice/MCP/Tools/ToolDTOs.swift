import Foundation

// The serialized wire types the MCP tools encode into their JSON results. Centralized so the
// whole serialization surface — every field an agent can see — is auditable in one place (a test
// asserts `SettingsSnapshot` never grows a key/token/secret-shaped field).

/// The fixed, non-sensitive settings allowlist `get_settings` and `set_transcription` return, plus an
/// optional advisory `note` (`set_transcription` only, omitted otherwise). The `CodingKeys` are the
/// entire wire contract — nothing key/token/secret shaped ever appears here, and a test asserts it.
struct SettingsSnapshot: Codable {
    let transcriptionProvider: String
    let transcriptionModel: String
    let languageHint: String
    let context: String
    let vocabulary: String
    let activeTransformation: String?
    let ttsProvider: String
    let ttsModel: String
    let ttsVoice: String
    /// A one-off advisory the agent should surface (e.g. Voxtral silently ignoring a Polish or
    /// Ukrainian hint — see `STTProviderKind.droppedLanguageNote`).
    /// `nil` — and so omitted from the JSON — for `get_settings` and the ordinary `set_transcription`.
    let note: String?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case transcriptionProvider
        case transcriptionModel
        case languageHint
        case context
        case vocabulary
        case activeTransformation
        case ttsProvider
        case ttsModel
        case ttsVoice
        case note
    }

    /// Reads the current values from UserDefaults via the `setting(_:default:)` idiom, normalized to
    /// what the pipeline would actually use: the custom provider's model comes from `customModelID`,
    /// and TTS is resolved through `resolveSpeakSelection` (the same path `speak` uses).
    /// `activeTransformation` is the caller's resolved preset name (needs the store's load).
    /// `languageHint` reports the *effective* language, straight off the engine's own coverage:
    /// Voxtral silently drops a hint it has no code for (Ukrainian, Polish, Swedish, Turkish) and
    /// Parakeet does the same outside its 31, so those combinations read back "auto". `defaults` is injectable so a test can
    /// drive `set_transcription` against a private suite.
    @MainActor
    static func current(
        defaults: UserDefaults = .standard, activeTransformation: String?, note: String? = nil
    ) -> SettingsSnapshot {
        let providerRaw = defaults.setting(SettingsKeys.sttProvider, default: SettingsDefaults.sttProvider.rawValue)
        let provider = STTProviderKind(rawValue: providerRaw) ?? SettingsDefaults.sttProvider
        let hint =
            LanguageHint(
                rawValue: defaults.setting(SettingsKeys.languageHint, default: SettingsDefaults.languageHint.rawValue))
            ?? SettingsDefaults.languageHint
        // The custom provider stores its model under `customModelID`, not `sttModel` — mirror the
        // pipeline (`STTEngineFactory` and the persisted `RecordingEntry`) so the echo
        // reports the model that would actually run.
        let transcriptionModel =
            provider == .custom
            ? defaults.setting(SettingsKeys.customModelID, default: SettingsDefaults.customModelID)
            : defaults.setting(SettingsKeys.sttModel, default: SettingsDefaults.sttModel)
        // Resolve TTS through the same path `speak` uses so the echo reports the provider/model/voice
        // that would actually be spoken — a custom voice as its real id (not the "custom" sentinel),
        // a stale model/voice as the fallback speak would substitute.
        let tts = MCPToolCatalog.resolveSpeakSelection(defaults: defaults)
        return SettingsSnapshot(
            transcriptionProvider: providerRaw,
            transcriptionModel: transcriptionModel,
            languageHint: provider.effectiveLanguageCode(for: hint, model: transcriptionModel) ?? "auto",
            context: defaults.setting(SettingsKeys.sttContextPrompt, default: SettingsDefaults.sttContextPrompt),
            vocabulary: SharedVocabulary.read(in: defaults),
            activeTransformation: activeTransformation,
            ttsProvider: tts.provider.rawValue,
            ttsModel: tts.model,
            ttsVoice: tts.voice,
            note: note)
    }
}

/// `speak`'s result when the utterance was queued behind others, distinct from the bare
/// `{"status":"playing"}` so the client can see its position.
struct SpeakQueuedStatus: Codable {
    let status: String
    let position: Int
}

struct TransformationInfo: Codable {
    let id: String
    let name: String
    let provider: String
    let model: String
    let systemPrompt: String
    let isActive: Bool
}

struct SnippetInfo: Codable {
    let id: String
    let triggers: [String]
    let expansion: String
    let enabled: Bool
}

struct DeleteBatchResult: Codable {
    let status: String
    let count: Int
}

struct RecordingSummary: Codable {
    let id: String
    let date: String
    let duration: TimeInterval
    let transcript: String
    let hasError: Bool
}

struct RecordingDetail: Codable {
    let id: String
    let date: String
    let duration: TimeInterval
    let provider: String
    let model: String
    let transcript: String
    let transformedText: String?
    let errorMessage: String?
}

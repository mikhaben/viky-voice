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
    let ttsVoiceInstructions: String
    let appearance: AppearanceSettingsSnapshot
    let meetings: MeetingSettingsSnapshot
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
        case ttsVoiceInstructions
        case appearance
        case meetings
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
        current(defaults: defaults, activeTransformation: activeTransformation, note: note, resolvedTTS: nil)
    }

    @MainActor
    static func current(
        defaults: UserDefaults,
        activeTransformation: String?,
        note: String? = nil,
        resolvedTTS: ResolvedTTSSelection?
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
            : TranscriptionCatalog.migratedModel(
                for: provider,
                saved: defaults.setting(SettingsKeys.sttModel, default: SettingsDefaults.sttModel))
        // Resolve TTS through the same path `speak` uses so the echo reports the provider/model/voice
        // that would actually be spoken — a custom voice as its real id (not the "custom" sentinel),
        // a stale model/voice as the fallback speak would substitute.
        let tts = resolvedTTS ?? MCPToolCatalog.resolveSpeakSelection(defaults: defaults)
        let theme =
            defaults.string(forKey: SettingsKeys.appTheme).flatMap(AppTheme.init(rawValue:))
            ?? SettingsDefaults.appTheme
        let storedColors = defaults.string(forKey: theme.colorsKey).flatMap(ThemeColors.init(rawValue:))
        let colors = (storedColors?.theme == theme ? storedColors : nil) ?? theme.defaultColors
        let mode =
            defaults.string(forKey: SettingsKeys.appearanceMode).flatMap(AppearanceMode.init(rawValue:))
            ?? SettingsDefaults.appearanceMode
        let widgetStyle =
            defaults.string(forKey: SettingsKeys.widgetStyle).flatMap(WidgetStyle.init(rawValue:))
            ?? SettingsDefaults.widgetStyle
        let meetingSnapshot = MeetingEngineFactory.snapshot(defaults: defaults)
        let meetingProvider =
            meetingSnapshot.provider == .catalog
            ? (meetingSnapshot.speechProviderID ?? meetingSnapshot.provider.rawValue)
            : meetingSnapshot.provider.rawValue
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
            ttsVoiceInstructions: defaults.setting(
                SettingsKeys.ttsVoiceInstructions, default: SettingsDefaults.ttsVoiceInstructions),
            appearance: AppearanceSettingsSnapshot(
                theme: theme.rawValue,
                colors: colors.rawValue,
                mode: mode.mcpName,
                widgetStyle: widgetStyle.mcpName),
            meetings: MeetingSettingsSnapshot(
                provider: meetingProvider,
                model: meetingSnapshot.model,
                speakerLabels: defaults.setting(
                    SettingsKeys.meetingSpeakerLabels, default: SettingsDefaults.meetingSpeakerLabels),
                speakerMemory: defaults.setting(
                    SettingsKeys.meetingSpeakerMemory, default: SettingsDefaults.meetingSpeakerMemory),
                cleanupEnabled: defaults.setting(
                    SettingsKeys.meetingCleanupEnabled, default: SettingsDefaults.meetingCleanupEnabled),
                cleanupProvider: defaults.setting(
                    SettingsKeys.meetingCleanupProvider, default: SettingsDefaults.meetingCleanupProvider.rawValue),
                cleanupModel: defaults.setting(
                    SettingsKeys.meetingCleanupModel, default: SettingsDefaults.meetingCleanupModel),
                summaryEnabled: defaults.setting(
                    SettingsKeys.meetingSummaryEnabled, default: SettingsDefaults.meetingSummaryEnabled),
                summaryProvider: defaults.setting(
                    SettingsKeys.meetingSummaryProvider, default: SettingsDefaults.meetingSummaryProvider.rawValue),
                summaryModel: defaults.setting(
                    SettingsKeys.meetingSummaryModel, default: SettingsDefaults.meetingSummaryModel),
                autoDetect: defaults.setting(
                    SettingsKeys.meetingAutoDetect, default: SettingsDefaults.meetingAutoDetect),
                autoStopAsk: defaults.setting(
                    SettingsKeys.meetingAutoStopAsk, default: SettingsDefaults.meetingAutoStopAsk),
                liveWindow: defaults.setting(
                    SettingsKeys.meetingLiveWindow, default: SettingsDefaults.meetingLiveWindow),
                startMuted: defaults.setting(
                    SettingsKeys.meetingStartMuted, default: SettingsDefaults.meetingStartMuted),
                warnSpeakerPickup: defaults.setting(
                    SettingsKeys.meetingWarnSpeakerPickup, default: SettingsDefaults.meetingWarnSpeakerPickup),
                preferLocalRetry: defaults.setting(
                    SettingsKeys.meetingPreferLocalRetry, default: SettingsDefaults.meetingPreferLocalRetry)),
            note: note)
    }
}

struct AppearanceSettingsSnapshot: Codable, Equatable {
    let theme: String
    let colors: String
    let mode: String
    let widgetStyle: String
}

struct MeetingSettingsSnapshot: Codable, Equatable {
    let provider: String
    let model: String
    let speakerLabels: Bool
    let speakerMemory: Bool
    let cleanupEnabled: Bool
    let cleanupProvider: String
    let cleanupModel: String
    let summaryEnabled: Bool
    let summaryProvider: String
    let summaryModel: String
    let autoDetect: Bool
    let autoStopAsk: Bool
    let liveWindow: Bool
    let startMuted: Bool
    let warnSpeakerPickup: Bool
    let preferLocalRetry: Bool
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

struct ModelOptionInfo: Codable, Equatable {
    let id: String
    let displayName: String
    let note: String?
}

struct ProviderModelsInfo: Codable, Equatable {
    let provider: String
    let label: String
    let isLocal: Bool
    let hasKey: Bool
    let allowsCustomModel: Bool
    let isCurrent: Bool
    let models: [ModelOptionInfo]
}

struct TranscriptionModelsSection: Codable, Equatable {
    let currentProvider: String
    let currentModel: String
    let providers: [ProviderModelsInfo]
}

struct TransformationModelsSection: Codable, Equatable {
    let currentPreset: String?
    let currentProvider: String?
    let currentModel: String?
    let providers: [ProviderModelsInfo]
}

struct SpeechModelsSection: Codable, Equatable {
    let currentProvider: String
    let currentModel: String
    let currentVoice: String
    let providers: [ProviderModelsInfo]
}

struct ModelsCatalogResult: Codable, Equatable {
    let transcription: TranscriptionModelsSection?
    let transformations: TransformationModelsSection?
    let speech: SpeechModelsSection?
}

struct VoiceOptionInfo: Codable, Equatable {
    let id: String
    let displayName: String
    let note: String?
    let isCloned: Bool
}

struct VoiceListResult: Codable, Equatable {
    let provider: String
    let model: String
    let currentVoice: String?
    let supportsCustomVoice: Bool
    let note: String?
    let voices: [VoiceOptionInfo]
}

struct VocabularyChangeResult: Codable, Equatable {
    let status: String
    let term: String
    let terms: [String]
}

struct TransformTextResult: Codable, Equatable {
    let presetId: String
    let presetName: String
    let provider: String
    let model: String
    let text: String
}

struct MeetingListItem: Codable, Equatable {
    let id: String
    let startedAt: String
    let durationSeconds: Double
    let status: String
    let speakers: [String]
    let hasSummary: Bool
    let excerpt: String
}

struct MeetingSpeakerInfo: Codable, Equatable {
    let id: String?
    let label: String
    let name: String?
    let isSelf: Bool
    let canRename: Bool
}

struct MeetingSummaryInfo: Codable, Equatable {
    let status: String
    let text: String?
    let model: String?
    let generatedAt: String?
    let errorMessage: String?
}

struct MeetingDetailResult: Codable, Equatable {
    let id: String
    let startedAt: String
    let endedAt: String?
    let durationSeconds: Double
    let status: String
    let provider: String
    let model: String
    let hasPlaybackAudio: Bool
    let errorMessage: String?
    let speakers: [MeetingSpeakerInfo]
    let summary: MeetingSummaryInfo?
    let transcript: String
    let transcriptOffset: Int
    let transcriptCount: Int
    let transcriptTotal: Int
    let hasMoreTranscript: Bool
    let nextOffset: Int?
}

struct CurrentMeetingResult: Codable, Equatable {
    let isRecording: Bool
    let isActive: Bool
    let state: String
    let meetingId: String?
    let durationSeconds: Double
    let isPaused: Bool
    let isMuted: Bool
    let transcript: String
    let preview: String?
    let nextPosition: Int
    let totalLines: Int
    let hasMore: Bool
    let transcriptReindexed: Bool
}

struct MeetingStartResult: Codable, Equatable {
    let status: String
    let id: String?
    let message: String?
}

struct MeetingStopResult: Codable, Equatable {
    let status: String
    let id: String
    let state: String
    let durationSeconds: Double
}

struct MeetingPauseResult: Codable, Equatable {
    let id: String
    let status: String
    let isPaused: Bool
    let durationSeconds: Double
}

struct RenameSpeakerResult: Codable, Equatable {
    let speakerId: String
    let name: String?
}

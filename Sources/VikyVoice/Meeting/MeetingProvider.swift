import Foundation

/// The meeting transcription route is intentionally independent from dictation settings.
enum MeetingEnhancementDecoder: Equatable, Sendable { case parakeet, openAIFile }

enum MeetingProviderKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case localParakeet
    case openAIRealtime
    case catalog

    var id: Self { self }
    var label: String {
        switch self {
        case .localParakeet: "Parakeet (On-Device)"
        case .openAIRealtime: "OpenAI Realtime"
        case .catalog: "Speech transcription"
        }
    }
    var model: String {
        switch self {
        case .localParakeet: LocalModelClassification.parakeetModelID
        case .openAIRealtime: "gpt-live-transcribe"
        case .catalog: ""
        }
    }
    var modelLabel: String {
        switch self {
        case .localParakeet: "Parakeet TDT v3"
        case .openAIRealtime: "GPT Live Transcribe"
        case .catalog: "Selected speech model"
        }
    }
    var processesAudioLocally: Bool { self == .localParakeet }

    /// The model one speaker turn is decoded with. `gpt-live-transcribe` is streaming-only;
    /// `gpt-transcribe` is its batch sibling on `/v1/audio/transcriptions`
    /// (`TranscriptionCatalog.swift:96-100`).
    var batchDecodeModel: String {
        switch self {
        case .localParakeet: model
        case .openAIRealtime: "gpt-transcribe"
        case .catalog: ""
        }
    }

    /// How a finished meeting's speaker turns are re-decoded, or nil when this provider offers no
    /// way to decode one turn on demand.
    var enhancementDecoder: MeetingEnhancementDecoder? {
        switch self {
        case .localParakeet: .parakeet
        case .openAIRealtime: .openAIFile
        case .catalog: nil
        }
    }
}

struct MeetingProviderSnapshot: Codable, Equatable, Sendable {
    let provider: MeetingProviderKind
    let model: String
    let modelLabel: String
    let language: String?
    let vocabulary: [String]?
    let processesAudioLocally: Bool
    var speechProviderID: String? = nil
    var localEngineID: String? = nil
    var customBaseURL: String? = nil
    var keychainAccount: String? = nil
    var compressUploads: Bool? = nil

    init(
        speechProvider: STTProviderKind, model: String, modelLabel: String, language: String?,
        vocabulary: [String], customBaseURL: String = "", compressUploads: Bool = true
    ) {
        provider = .catalog
        self.model = model
        self.modelLabel = modelLabel
        self.language = language
        self.vocabulary = vocabulary.isEmpty ? nil : vocabulary
        processesAudioLocally = speechProvider == .local
        speechProviderID = speechProvider.rawValue
        localEngineID = speechProvider == .local ? LocalModelStore.engine(for: model).rawValue : nil
        self.customBaseURL = customBaseURL
        keychainAccount = speechProvider.keychainAccount
        self.compressUploads = compressUploads
    }

    init(provider: MeetingProviderKind, language: String? = nil, vocabulary: [String] = []) {
        self.provider = provider
        model = provider.model
        modelLabel = provider.modelLabel
        self.language = language
        self.vocabulary = vocabulary.isEmpty ? nil : vocabulary
        processesAudioLocally = provider.processesAudioLocally
    }
}

enum MeetingProviderError: LocalizedError, Equatable {
    case localModelNotDownloaded
    case missingOpenAIKey
    case invalidLanguage
    case unsupportedProvider(String)
    case invalidRoute(String)
    case missingLocalModel(id: String, label: String)
    case archiveRequired

    var errorDescription: String? {
        switch self {
        case .localModelNotDownloaded: "Download the Parakeet TDT v3 model in Settings → Meetings."
        case .missingOpenAIKey: missingAPIKeyMessage(provider: "OpenAI")
        case .invalidRoute(let reason):
            "The saved meeting speech route is invalid: \(reason). Choose its provider and model in Settings → Meetings."
        case .missingLocalModel(_, let label): "Download the selected meeting model \(label) in Settings → Meetings."
        case .archiveRequired:
            "After-Stop transcription needs recorded audio. At least 2 GB free is required to start this meeting."
        case .invalidLanguage: "The meeting language setting is invalid."
        case .unsupportedProvider(let raw):
            "The saved meeting provider “\(raw)” isn't supported by this version. Choose one in Settings → Meetings."
        }
    }
}

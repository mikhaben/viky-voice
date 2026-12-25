import Foundation
import VikyEngineAppleSTT
import VikyEngineCore

enum CaptureIntent: Sendable, Equatable {
    case dictation
    case voiceSample

    var transcribes: Bool { self == .dictation }
}

/// The complete snapshot a dictation turn runs with.
///
/// The value is made at recording start. A settings change after that point belongs to the next
/// take, not to a session that is already capturing or transcribing.
struct DictationConfig: Sendable, Equatable {
    let provider: STTProviderKind
    let model: String
    let customBaseURL: String
    let customModelID: String
    let keychainAccount: String
    let compressUploads: Bool
    let localModelDirectory: URL?
    let localEngine: LocalModelEngine
    let localModelIsDownloaded: Bool
    let inputDevice: AudioDeviceSelection
    let languageHint: LanguageHint
    private(set) var hints: STTHints
    let vocabulary: String
    let contextPrompt: String
    let policy: SessionPolicy
    /// Whether the turn should drive a streaming STT session (partials during capture). Only
    /// meaningful for engines whose capabilities report streaming; the factory decides from
    /// provider+model, so a stale `true` for a non-streaming provider is inert.
    let sttStreaming: Bool
    let intent: CaptureIntent

    init(
        provider: STTProviderKind,
        model: String,
        customBaseURL: String = "",
        customModelID: String = "",
        keychainAccount: String? = nil,
        compressUploads: Bool = true,
        localModelDirectory: URL? = nil,
        localEngine: LocalModelEngine? = nil,
        localModelIsDownloaded: Bool = false,
        inputDevice: AudioDeviceSelection = .systemDefault,
        languageHint: LanguageHint = .auto,
        hints: STTHints? = nil,
        vocabulary: String = "",
        contextPrompt: String? = nil,
        policy: SessionPolicy = SessionPolicy(),
        sttStreaming: Bool = false,
        intent: CaptureIntent = .dictation
    ) {
        self.provider = provider
        self.model = model
        self.customBaseURL = customBaseURL
        self.customModelID = customModelID
        self.keychainAccount = keychainAccount ?? provider.keychainAccount
        self.compressUploads = compressUploads
        self.localModelDirectory = localModelDirectory
        self.localEngine = localEngine ?? LocalModelClassification.engine(for: model)
        self.localModelIsDownloaded = localModelIsDownloaded
        self.inputDevice = inputDevice
        self.languageHint = languageHint
        self.hints = hints ?? STTHints(language: languageHint.iso639Code)
        self.vocabulary = vocabulary
        self.contextPrompt = contextPrompt ?? self.hints.context
        self.policy = policy
        self.sttStreaming = sttStreaming
        self.intent = intent
    }
}

extension DictationConfig {
    func recognizingTriggers(of snippets: [Snippet]) -> DictationConfig {
        var config = self
        config.hints.terms += snippets.filter(\.isEnabled).flatMap(\.triggers).flatMap(VocabularyTerms.parse)
        return config
    }

    static func captureOnly(inputDevice: AudioDeviceSelection, policy: SessionPolicy) -> DictationConfig {
        DictationConfig(
            provider: .local, model: "", localEngine: .whisperKit, inputDevice: inputDevice, policy: policy,
            intent: .voiceSample)
    }

    static var everyBufferMeteredPolicy: SessionPolicy {
        var policy = SessionPolicy()
        policy.levelEventInterval = 0
        return policy
    }
}

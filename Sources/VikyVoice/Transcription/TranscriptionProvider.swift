import Foundation

/// Outcome of the onboarding key probe. Only a definitive rejection blocks the step.
enum KeyVerifyResult: Sendable, Equatable {
    case valid
    case rejected
    case inconclusive
}

enum STTProviderKind: String, CaseIterable, Identifiable, Hashable {
    case groq, openai, elevenLabs, mistral, fireworks, xai, openRouter, custom, local

    var id: Self { self }

    var label: String {
        switch self {
        case .groq: "Groq"
        case .openai: "OpenAI"
        case .elevenLabs: "ElevenLabs"
        case .mistral: "Mistral"
        case .fireworks: "Fireworks"
        case .xai: "xAI Grok"
        case .openRouter: "OpenRouter"
        case .custom: "Custom (OpenAI-compatible)"
        case .local: "Local"
        }
    }

    var keychainAccount: String {
        switch self {
        case .groq: KeychainAccounts.groq
        case .openai: KeychainAccounts.openai
        case .elevenLabs: KeychainAccounts.elevenLabs
        case .mistral: KeychainAccounts.mistral
        case .fireworks: KeychainAccounts.fireworks
        case .xai: KeychainAccounts.xai
        case .openRouter: KeychainAccounts.openRouter
        case .custom: KeychainAccounts.custom
        case .local: ""
        }
    }

    var needsAPIKey: Bool {
        switch self {
        case .groq, .openai, .elevenLabs, .mistral, .fireworks, .xai, .openRouter: true
        case .custom, .local: false
        }
    }

    var allowsCustomModel: Bool { self == .openRouter }

    /// The code the engine will actually put on the wire for `hint`, or `nil` when it resolves to
    /// auto-detect. Delegates to the adapter's own `STTLanguageSupport` — the app hand-coded a
    /// single Voxtral/Ukrainian exception until the engine published the real per-provider sets,
    /// and a hand-kept copy was wrong for Voxtral's other gaps (pl, sv, tr) and for Parakeet.
    ///
    /// Cohere is the one engine where `nil` does not mean auto-detect: it has no detection and
    /// applies its documented English default instead. `droppedLanguageNote(for:model:)` is what
    /// says so to the user.
    func effectiveLanguageCode(for hint: LanguageHint, model: String? = nil) -> String? {
        STTEngineFactory.languageSupport(provider: self, model: model).resolve(hint.iso639Code)
    }

    /// The one-line warning for a hint this provider will silently drop, or `nil` when the hint is
    /// honored (or was never set). One derivation, so the Transcription pane and the MCP
    /// `get_settings`/`set_transcription` echo always say the same thing.
    func droppedLanguageNote(for hint: LanguageHint, model: String? = nil) -> String? {
        guard hint != .auto, effectiveLanguageCode(for: hint, model: model) == nil else { return nil }
        if self == .local {
            let name = model.flatMap { id in
                LocalModelStore.models.first { $0.id == id }?.displayName
            }
            if let model, LocalModelStore.engine(for: model) == .cohere {
                return "\(name ?? "Cohere Transcribe") doesn't cover \(hint.label) — it will transcribe as English. "
                    + "Pick another on-device model to keep the hint."
            }
            return "\(name ?? "This model") doesn't support \(hint.label) — auto-detect is used instead"
        }
        let name = self == .mistral ? "Mistral Voxtral" : label
        return "\(name) doesn't support \(hint.label) — auto-detect is used instead"
    }

    /// Onboarding keeps this method as its existing seam; verification itself lives in the engine
    /// adapter selected by `STTEngineFactory`.
    func verifyAPIKey(_ key: String) async -> KeyVerifyResult {
        guard needsAPIKey, self != .custom else {
            return await STTEngineFactory.verifyKey(provider: self, key: key)
        }
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .rejected }
        return await APIKeyVerifier.verify(account: keychainAccount, key: trimmed)
    }
}

enum LanguageHint: String, CaseIterable, Identifiable, Hashable, Sendable {
    case auto, en, es, fr, de, it, pt, nl, pl, sv, uk, ru, tr, ar, hi, zh, ja, ko

    var id: Self { self }

    var label: String {
        switch self {
        case .auto: "Auto"
        case .en: "English"
        case .es: "Spanish"
        case .fr: "French"
        case .de: "German"
        case .it: "Italian"
        case .pt: "Portuguese"
        case .nl: "Dutch"
        case .pl: "Polish"
        case .sv: "Swedish"
        case .uk: "Ukrainian"
        case .ru: "Russian"
        case .tr: "Turkish"
        case .ar: "Arabic"
        case .hi: "Hindi"
        case .zh: "Chinese"
        case .ja: "Japanese"
        case .ko: "Korean"
        }
    }

    var iso639Code: String? { self == .auto ? nil : rawValue }

}

enum TranscriptionError: LocalizedError {
    case missingAPIKey(String)
    case fileTooLarge

    var errorDescription: String? {
        switch self {
        case .missingAPIKey(let provider): missingAPIKeyMessage(provider: provider)
        case .fileTooLarge:
            "This recording is too long to retranscribe — it's larger than this app can decode in memory "
                + "(over \(maxRetranscribeFileBytes / 1_000_000) MB)."
        }
    }
}

enum ConfigurationError: LocalizedError {
    case invalidCustomBaseURL
    case invalidModel
    case localModelNotDownloaded
    case localModelDownloading(Int)

    var errorDescription: String? {
        switch self {
        case .invalidCustomBaseURL: "Invalid custom base URL. Check Settings → Transcription."
        case .invalidModel: "Select a valid transcription model in Settings → Transcription."
        case .localModelNotDownloaded: "Download the local model first in Settings → Transcription."
        case .localModelDownloading(let percent):
            "The on-device model is still downloading (\(percent)%) — dictation will work when it finishes."
        }
    }
}

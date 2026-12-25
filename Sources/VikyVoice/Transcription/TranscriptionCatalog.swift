import Foundation

/// Base URLs for the cloud providers reached by the transcription factory
/// (`STTEngineFactory`), the voice factories, and the transformation client (`LLMClient`).
enum ProviderEndpoints {
    static let groq = URL(string: "https://api.groq.com/openai/v1")!  // fixed literal, always valid
    static let openAI = URL(string: "https://api.openai.com/v1")!  // fixed literal, always valid
    static let mistral = URL(string: "https://api.mistral.ai/v1")!  // fixed literal, always valid
}

/// Keychain account names for the API keys, shared by every provider kind (STT, transformation,
/// TTS) that bills against the same vendor account — one rename would otherwise have to land in
/// three independent switch statements.
enum KeychainAccounts {
    static let groq = "groq"
    static let openai = "openai"
    static let anthropic = "anthropic"
    static let google = "google"
    static let openRouter = "openrouter"
    static let mistral = "mistral"
    static let elevenLabs = "elevenlabs"
    static let xai = "xai"
    static let fireworks = "fireworks"
    static let custom = "custom"
    static let mcp = "mcp"
}

func missingAPIKeyMessage(provider: String) -> String {
    "No \(provider) API key — add it in Settings → API Keys."
}

/// The app's own memory ceiling on retranscribing a saved recording — **not** any provider's
/// upload limit. `TakeSamples.decode` materializes the whole file as 16 kHz Float32 (~230 MB per
/// hour of audio) before a byte of it is uploaded, so the gate exists to keep that allocation
/// bounded. Each provider's real ceiling lives in its engine descriptor (OpenAI/Groq: 25 MB) and
/// surfaces its own error, which is why this message must not pretend to speak for the server.
let maxRetranscribeFileBytes: Int = 100 * 1024 * 1024

enum TransformProviderKind: String, CaseIterable, Identifiable, Hashable, Codable, Sendable {
    case groq, openai, anthropic, google, openRouter, mistral, local

    var id: Self { self }

    var label: String {
        switch self {
        case .groq: "Groq"
        case .openai: "OpenAI"
        case .anthropic: "Anthropic"
        case .google: "Google"
        case .openRouter: "OpenRouter"
        case .mistral: "Mistral"
        case .local: "Local"
        }
    }

    /// Keychain account name storing this provider's API key (`Storage/Keychain.swift`); nil for
    /// the on-device runtime, which needs no key.
    var keychainAccount: String? {
        switch self {
        case .groq: KeychainAccounts.groq
        case .openai: KeychainAccounts.openai
        case .anthropic: KeychainAccounts.anthropic
        case .google: KeychainAccounts.google
        case .openRouter: KeychainAccounts.openRouter
        case .mistral: KeychainAccounts.mistral
        case .local: nil
        }
    }
}

/// One selectable model within a provider: the id sent to the API (or, for `.local`, the
/// WhisperKit repo variant folder name), a display name for `PopupControl`, and an optional
/// note (cost / accuracy tradeoff) shown as the row's subtitle.
struct STTModelOption: Identifiable, Hashable, Sendable {
    let id: String
    let displayName: String
    var note: String?
}

/// Single source of truth for what's selectable in Settings → Transcription and the
/// transformation editor's model picker. `.custom` has no fixed list (user supplies base URL +
/// model id as free text); `.local` models live in `LocalModelStore` since they also carry
/// download state, not just an id/name.
enum TranscriptionCatalog {
    static let groqModels: [STTModelOption] = [
        STTModelOption(id: "whisper-large-v3-turbo", displayName: "Whisper Large v3 Turbo", note: "Fastest · $0.04/hr"),
        STTModelOption(id: "whisper-large-v3", displayName: "Whisper Large v3", note: "Most accurate · $0.111/hr"),
    ]

    /// `whisper-1` is deliberately absent: OpenAI lists it as legacy — slower and less accurate
    /// than the GPT transcribe line, with prompting capped at the last 224 tokens. The two
    /// `gpt-4o-*-transcribe` models are gone for the same reason: OpenAI now marks both deprecated,
    /// and `gpt-transcribe` supersedes them on the same `/v1/audio/transcriptions` endpoint at a
    /// lower price. `gpt-live-transcribe` is deliberately absent too — it's the streaming sibling,
    /// and this pipeline uploads a finished file rather than holding a socket open.
    static let openAIModels: [STTModelOption] = [
        STTModelOption(id: "gpt-transcribe", displayName: "GPT Transcribe", note: "$0.27/hr")
    ]

    /// Scribe v1 is deliberately absent: ElevenLabs marks it deprecated and outclassed by v2 on
    /// every axis, so offering it only invites a worse transcript.
    static let elevenLabsModels: [STTModelOption] = [
        STTModelOption(id: "scribe_v3", displayName: "Scribe v3", note: "$0.20/hr")
    ]

    static let mistralVoxtral2ShutdownDate = Date(timeIntervalSince1970: 1_809_043_200)

    static let mistralModels: [STTModelOption] = [
        STTModelOption(
            id: "voxtral-mini-transcribe-3-1", displayName: "Voxtral Mini Transcribe 3.1", note: "Fast · $0.21/hr"),
        STTModelOption(
            id: "voxtral-small-transcribe-3-1", displayName: "Voxtral Small Transcribe 3.1",
            note: "Most accurate · $0.24/hr"),
    ]

    private static let retiredOpenAISTTModelIDs: Set<String> = [
        "whisper-1",
        "gpt-4o-transcribe",
        "gpt-4o-mini-transcribe",
        "gpt-4o-mini-transcribe-2025-12-15",
        "gpt-4o-mini-transcribe-2025-03-20",
        "gpt-4o-transcribe-diarize",
    ]

    private static let mistralRetiringSTTModels: [STTModelOption] = [
        STTModelOption(id: "voxtral-mini-latest", displayName: "Voxtral Mini", note: "Ends Apr 30, 2027 · $0.18/hr"),
        STTModelOption(id: "voxtral-mini-2602", displayName: "Voxtral Mini 2", note: "Ends Apr 30, 2027 · $0.18/hr"),
    ]

    private static let preservedElevenLabsSTTModels: [STTModelOption] = [
        STTModelOption(id: "scribe_v2", displayName: "Scribe v2", note: "$0.20/hr")
    ]

    private static let preservedOpenRouterSTTModels: [STTModelOption] = [
        STTModelOption(id: "elevenlabs/scribe-v2", displayName: "Scribe v2")
    ]

    /// Fireworks hosts stock Whisper behind an OpenAI-compatible `/v1/audio/transcriptions` —
    /// the cheapest Whisper of any provider here, with the same language coverage.
    static let fireworksModels: [STTModelOption] = [
        STTModelOption(id: "whisper-v3-turbo", displayName: "Whisper v3 Turbo", note: "Fastest · $0.054/hr"),
        STTModelOption(id: "whisper-v3", displayName: "Whisper v3", note: "Most accurate · $0.09/hr"),
    ]

    /// xAI serves one Grok speech-to-text model behind `/v1/stt` — no model field on the wire,
    /// so this list exists only to give the picker a row and a price.
    static let xaiModels: [STTModelOption] = [
        STTModelOption(id: "grok-stt", displayName: "Grok STT", note: "$0.10/audio-hr")
    ]

    /// OpenRouter routes several vendors' STT behind one OpenAI-compatible endpoint and key.
    /// Ids are provider-prefixed and the roster drifts with whatever's routed that week — this is
    /// a starting point, not exhaustive. Prices are deliberately absent: the models API reports
    /// per-second and per-token rates in the same field, so a single "per hour" rendering would be
    /// wrong for half the list.
    static let openRouterModels: [STTModelOption] = [
        STTModelOption(id: "deepgram/nova-3", displayName: "Deepgram Nova-3"),
        STTModelOption(id: "openai/whisper-large-v3-turbo", displayName: "Whisper Large v3 Turbo"),
        STTModelOption(
            id: "nvidia/parakeet-tdt-0.6b-v3", displayName: "Parakeet TDT v3",
            note: "Same model as the on-device option"),
        STTModelOption(id: "google/chirp-3", displayName: "Google Chirp 3"),
        STTModelOption(id: "openai/gpt-transcribe", displayName: "GPT Transcribe"),
        STTModelOption(id: "elevenlabs/scribe-v3", displayName: "Scribe v3"),
        STTModelOption(id: "cohere/transcribe-2", displayName: "Cohere Transcribe 2"),
        STTModelOption(id: "qwen/qwen-audio-3.1-asr-flash", displayName: "Qwen Audio 3.1 ASR Flash"),
    ]

    static func migratedModel(
        for provider: STTProviderKind, saved: String, now: Date = Date()
    ) -> String {
        let trimmed = saved.trimmingCharacters(in: .whitespacesAndNewlines)
        switch provider {
        case .openai where retiredOpenAISTTModelIDs.contains(trimmed):
            return "gpt-transcribe"
        case .mistral
        where now >= mistralVoxtral2ShutdownDate
            && mistralRetiringSTTModels.contains(where: { $0.id == trimmed }):
            return "voxtral-mini-transcribe-3-1"
        default:
            return trimmed
        }
    }

    static func acceptedModels(for provider: STTProviderKind, now: Date = Date()) -> [STTModelOption] {
        switch provider {
        case .elevenLabs:
            elevenLabsModels + preservedElevenLabsSTTModels
        case .mistral:
            now < mistralVoxtral2ShutdownDate ? mistralModels + mistralRetiringSTTModels : mistralModels
        case .openRouter:
            openRouterModels + preservedOpenRouterSTTModels
        default:
            models(for: provider)
        }
    }

    static func resolveModel(
        for provider: STTProviderKind, requested: String, now: Date = Date()
    ) -> String {
        let migrated = migratedModel(for: provider, saved: requested, now: now)
        if provider == .custom { return migrated }
        if provider.allowsCustomModel {
            return migrated.isEmpty ? defaultModel(for: provider) : migrated
        }
        let validIDs = Set(acceptedModels(for: provider, now: now).map(\.id))
        return validIDs.contains(migrated) ? migrated : defaultModel(for: provider)
    }

    static func pickerModels(
        for provider: STTProviderKind, selected: String, now: Date = Date()
    ) -> [STTModelOption] {
        let base = models(for: provider)
        let effective = migratedModel(for: provider, saved: selected, now: now)
        guard !base.contains(where: { $0.id == effective }) else { return base }
        let preserved = acceptedModels(for: provider, now: now).first { $0.id == effective }
        return preserved.map { [$0] + base } ?? base
    }

    static func displayName(for provider: STTProviderKind, model: String, now: Date = Date()) -> String {
        acceptedModels(for: provider, now: now).first { $0.id == model }?.displayName ?? model
    }

    /// Fixed models for the given provider, or `[]` for `.custom`/`.local` (handled separately).
    static func models(for provider: STTProviderKind) -> [STTModelOption] {
        switch provider {
        case .groq: groqModels
        case .openai: openAIModels
        case .elevenLabs: elevenLabsModels
        case .mistral: mistralModels
        case .fireworks: fireworksModels
        case .xai: xaiModels
        case .openRouter: openRouterModels
        case .custom, .local: []
        }
    }

    /// The model id a provider should fall back to when its currently-stored `sttModel` doesn't
    /// belong to it (e.g. after switching providers). `.custom` has no default id — free text.
    static func defaultModel(for provider: STTProviderKind) -> String {
        switch provider {
        case .groq: groqModels[0].id
        case .openai: openAIModels[0].id
        case .elevenLabs: elevenLabsModels[0].id
        case .mistral: mistralModels[0].id
        case .fireworks: fireworksModels[0].id
        case .xai: xaiModels[0].id
        case .openRouter: openRouterModels[0].id
        case .custom: ""
        case .local: LocalModelStore.defaultModelID
        }
    }

    // MARK: - Transformation LLM models

    /// Curated Groq chat-completion models.
    static let groqTransformModels: [STTModelOption] = [
        STTModelOption(id: "openai/gpt-oss-120b", displayName: "GPT-OSS 120B"),
        STTModelOption(id: "openai/gpt-oss-20b", displayName: "GPT-OSS 20B"),
        STTModelOption(id: "qwen/qwen3.8-27b", displayName: "Qwen3.8 27B"),
    ]

    // Each family's list is ordered most-capable first, which carries the ranking without a note
    // per row. Notes here are reserved for facts the name and ordering can't convey — a price, a
    // context window, a retirement date.
    static let openAITransformModels: [STTModelOption] = [
        STTModelOption(id: "gpt-6.3-astra", displayName: "GPT-6.3 Astra"),
        STTModelOption(id: "gpt-6.2-sol", displayName: "GPT-6.2 Sol"),
        STTModelOption(id: "gpt-6.1-terra", displayName: "GPT-6.1 Terra"),
        STTModelOption(id: "gpt-6-luna", displayName: "GPT-6 Luna"),
    ]

    static let anthropicTransformModels: [STTModelOption] = [
        STTModelOption(id: "claude-opus-5-6", displayName: "Claude Opus 5.6"),
        STTModelOption(id: "claude-sonnet-5-6", displayName: "Claude Sonnet 5.6"),
        STTModelOption(id: "claude-haiku-5-5", displayName: "Claude Haiku 5.5"),
    ]

    static let googleTransformModels: [STTModelOption] = [
        STTModelOption(id: "gemini-4-neon", displayName: "Gemini 4 Neon"),
        STTModelOption(id: "gemini-helium", displayName: "Gemini Helium"),
        STTModelOption(id: "gemini-3.5-flash-lite", displayName: "Gemini 3.5 Flash-Lite"),
    ]

    /// OpenRouter model ids are provider-prefixed (`provider/model`) and drift with whatever's
    /// routed that week — this list is a starting point, not exhaustive; "Custom…" covers the rest.
    static let openRouterTransformModels: [STTModelOption] = [
        STTModelOption(id: "anthropic/claude-sonnet-5.6", displayName: "Claude Sonnet 5.6"),
        STTModelOption(id: "google/gemini-helium", displayName: "Gemini Helium"),
        STTModelOption(id: "openai/gpt-6.2-sol", displayName: "GPT-6.2 Sol"),
    ]

    private static let preservedAnthropicTransformModels: [STTModelOption] = [
        STTModelOption(id: "claude-opus-5-5", displayName: "Claude Opus 5.5"),
        STTModelOption(id: "claude-sonnet-5-5", displayName: "Claude Sonnet 5.5"),
    ]

    private static let preservedGoogleTransformModels: [STTModelOption] = [
        STTModelOption(id: "gemini-4-hydrogen", displayName: "Gemini 4 Hydrogen"),
        STTModelOption(id: "gemini-3.8-flash", displayName: "Gemini 3.8 Flash"),
    ]

    private static let preservedOpenRouterTransformModels: [STTModelOption] = [
        STTModelOption(id: "anthropic/claude-sonnet-5.5", displayName: "Claude Sonnet 5.5"),
        STTModelOption(id: "google/gemini-3.8-flash", displayName: "Gemini 3.8 Flash"),
    ]

    static let mistralTransformModels: [STTModelOption] = [
        STTModelOption(id: "mistral-large-latest", displayName: "Mistral Large", note: "1M context"),
        STTModelOption(id: "mistral-small-latest", displayName: "Mistral Small"),
    ]

    /// Curated models for the given transformation provider. Always paired with the
    /// "Custom…" escape hatch (`transformationCustomModelID`) in the editor UI — model ids
    /// drift faster than any list checked into source.
    static func transformModels(for provider: TransformProviderKind) -> [STTModelOption] {
        switch provider {
        case .groq: groqTransformModels
        case .openai: openAITransformModels
        case .anthropic: anthropicTransformModels
        case .google: googleTransformModels
        case .openRouter: openRouterTransformModels
        case .mistral: mistralTransformModels
        case .local: LocalTextModelCatalog.models.map { STTModelOption(id: $0.id, displayName: $0.displayName) }
        }
    }

    static func transformPickerModels(for provider: TransformProviderKind, selected: String) -> [STTModelOption] {
        let base = transformModels(for: provider)
        guard !base.contains(where: { $0.id == selected }) else { return base }
        let preserved: [STTModelOption] =
            switch provider {
            case .anthropic: preservedAnthropicTransformModels
            case .google: preservedGoogleTransformModels
            case .openRouter: preservedOpenRouterTransformModels
            case .groq, .openai, .mistral, .local: []
            }
        return preserved.first { $0.id == selected }.map { [$0] + base } ?? base
    }

    /// The model id a transformation preset should fall back to when its `model` doesn't belong
    /// to the newly-selected provider — mirrors `defaultModel(for: STTProviderKind)`.
    static func defaultTransformModel(for provider: TransformProviderKind) -> String {
        switch provider {
        case .openai: "gpt-6.2-sol"
        case .google: "gemini-helium"
        case .groq, .anthropic, .openRouter, .mistral, .local:
            transformModels(for: provider).first?.id ?? ""
        }
    }

    /// Sentinel for the "Custom…" model choice, shared by the transformation editor and any
    /// provider whose roster drifts (OpenRouter). Free-text-safe — no real model id is literally
    /// "custom", so it can never collide with a curated or user-typed id.
    static let customModelSentinel = "custom"
}

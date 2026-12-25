import AVFoundation
import FluidAudio
import Observation
import Synchronization
import VikyEngineAppleTTS

/// The text-to-speech providers selectable in Settings → Voice. Distinct from `STTProviderKind`
/// and `TransformProviderKind`: OpenAI/ElevenLabs/Google happen to serve other roles too, but
/// speech synthesis is its own wire protocol per provider, and `.system`
/// (`AVSpeechSynthesizer`) is the keyless offline default that always works.
enum TTSProviderKind: String, CaseIterable, Identifiable, Hashable, Codable, Sendable {
    // Order is the Voice-pane dropdown order: the keyless System default first, the on-device
    // Local option last — mirroring the Transcription pane, where `.local` is the last provider.
    case system, openai, elevenLabs, google, xai, openRouter, local

    var id: Self { self }

    var label: String {
        switch self {
        case .system: "System (Apple)"
        case .local: "Local"
        case .openai: "OpenAI"
        case .elevenLabs: "ElevenLabs"
        case .google: "Google"
        case .xai: "xAI Grok"
        case .openRouter: "OpenRouter"
        }
    }

    /// `.system` and `.local` both run fully on-device — no key.
    var needsAPIKey: Bool {
        switch self {
        case .system, .local: false
        case .openai, .elevenLabs, .google, .xai, .openRouter: true
        }
    }

    /// Keychain account name storing this provider's API key (`Storage/Keychain.swift`) —
    /// the same accounts the transcription/transformation providers already use. `.openRouter`
    /// shares its single key across transcription, transformation, and speech.
    var keychainAccount: String {
        switch self {
        case .system, .local: ""
        case .openai: KeychainAccounts.openai
        case .elevenLabs: KeychainAccounts.elevenLabs
        case .google: KeychainAccounts.google
        case .xai: KeychainAccounts.xai
        case .openRouter: KeychainAccounts.openRouter
        }
    }

    /// Whether this provider's synthesis call accepts a free-text delivery/style steering note.
    /// OpenAI takes it as a dedicated `instructions` field; Google has no separate parameter but
    /// reads style cues out of the spoken text itself (the engine adapter's director-note template).
    /// ElevenLabs' TTS endpoint, OpenRouter's `/audio/speech`, xAI's `/v1/tts`, PocketTTS, and
    /// `AVSpeechSynthesizer` take no style text at all.
    var supportsVoiceInstructions: Bool {
        switch self {
        case .openai: OpenAISpeechTTSEngine.supportsVoiceInstructions
        case .google: GoogleTTSEngine.supportsVoiceInstructions
        case .system, .local, .elevenLabs, .xai, .openRouter: false
        }
    }

    /// Whether the model picker offers a free-text "Custom…" escape hatch. Only OpenRouter, whose
    /// routed TTS roster drifts — the user can paste any model id it exposes.
    var allowsCustomModel: Bool { self == .openRouter }
}

/// Fully-normalized TTS selection ready for the TTS engine factory — never
/// carries a stale or empty model/voice id, so a call from anywhere (the Voice pane's preview, the
/// MCP `speak` tool) can skip its own validation and just call `TTSCatalog.resolve`.
struct ResolvedTTSSelection: Equatable, Sendable {
    let provider: TTSProviderKind
    let model: String
    let voice: String
    let languageHint: LanguageHint
    let clonedVoiceURL: URL?

    init(
        provider: TTSProviderKind,
        model: String,
        voice: String,
        languageHint: LanguageHint = SettingsDefaults.languageHint,
        clonedVoiceURL: URL? = nil
    ) {
        self.provider = provider
        self.model = model
        self.voice = voice
        self.languageHint = languageHint
        self.clonedVoiceURL = clonedVoiceURL
    }
}

/// Single source of truth for what's selectable in Settings → Voice: models and voices per
/// provider, and the load-bearing `resolve` normalizer every synthesis call routes through.
enum TTSCatalog {
    // MARK: - Models

    static let openAISpeechLegacyShutdownDate = Date(timeIntervalSince1970: 1_799_193_600)

    static let openAIModels: [STTModelOption] = [
        STTModelOption(
            id: "gpt-realtime-2.1-mini", displayName: "GPT Realtime 2.1 Mini",
            note: "May not read word for word · ~$0.025/min"),
        STTModelOption(
            id: "gpt-4o-mini-tts", displayName: "GPT-4o Mini TTS",
            note: "Ends Jan 6, 2027 · ~$0.015/min"),
    ]

    static let elevenLabsModels: [STTModelOption] = [
        STTModelOption(id: "eleven_v4_turbo", displayName: "Eleven v4 Turbo", note: "Fastest · $40/1M chars"),
        STTModelOption(id: "eleven_v4", displayName: "Eleven v4", note: "$80/1M chars"),
    ]

    private static let preservedElevenLabsModels: [STTModelOption] = [
        STTModelOption(id: "eleven_flash_v2_5", displayName: "Eleven Flash v2.5", note: "$40/1M chars"),
        STTModelOption(id: "eleven_multilingual_v2", displayName: "Eleven Multilingual v2", note: "$80/1M chars"),
        STTModelOption(id: "eleven_v3", displayName: "Eleven v3", note: "$80/1M chars"),
    ]

    static let googleModels: [STTModelOption] = [
        STTModelOption(id: "gemini-3.8-flash-tts", displayName: "Gemini 3.8 Flash TTS", note: "~$0.027/min"),
        STTModelOption(
            id: "gemini-3.8-flash-lite-tts", displayName: "Gemini 3.8 Flash-Lite TTS",
            note: "Fastest · ~$0.018/min"),
    ]

    /// Whether a Google model takes library and designed voice ids beyond the 30 standard ones.
    /// The Extended Voice Library and voice design are documented for the two 3.8 models only.
    static func googleModelSupportsAccountVoices(_ model: String) -> Bool {
        model == "gemini-3.8-flash-tts" || model == "gemini-3.8-flash-lite-tts"
    }

    /// xAI's `/v1/tts` serves a single model — no model row is offered in the Voice pane, but the
    /// catalog still needs an id for `ResolvedTTSSelection` bookkeeping and MCP echoes.
    static let xaiModels: [STTModelOption] = [
        STTModelOption(id: "grok-tts", displayName: "Grok TTS", note: "$15/1M chars")
    ]

    /// OpenRouter routes several vendors' TTS behind one OpenAI-compatible `/audio/speech`
    /// endpoint and one key. Prices are per 1M input characters, from the live models API; the
    /// roster drifts, so this is a starting point and the custom-voice escape hatch covers the rest.
    static let openRouterModels: [STTModelOption] = [
        STTModelOption(
            id: "minimax/speech-2.8-hd", displayName: "MiniMax Speech 2.8 HD", note: "Highest quality · $100/1M chars"),
        STTModelOption(id: "minimax/speech-2.8-turbo", displayName: "MiniMax Speech 2.8 Turbo", note: "$60/1M chars"),
        STTModelOption(id: "microsoft/mai-voice-2.1", displayName: "Microsoft MAI-Voice-2.1", note: "$22/1M chars"),
        STTModelOption(id: "x-ai/grok-voice-tts-1.0", displayName: "xAI Grok Voice", note: "$15/1M chars"),
        STTModelOption(id: "elevenlabs/eleven-v4", displayName: "Eleven v4", note: "$80/1M chars"),
        STTModelOption(id: "elevenlabs/eleven-v4-turbo", displayName: "Eleven v4 Turbo", note: "$40/1M chars"),
        STTModelOption(id: "hexgrad/kokoro-82m", displayName: "Kokoro 82M", note: "Cheapest · $0.99/1M chars"),
    ]

    /// The three on-device engines, in `LocalTTSBackend`'s own order. Each note names the trade-off
    /// outright — coverage, quality, size, and which one clones a voice — because that is the whole
    /// basis for choosing between them and it shouldn't take a trip to the docs.
    static let localModels: [STTModelOption] = LocalTTSBackend.allCases.map {
        STTModelOption(id: $0.id, displayName: $0.displayName, note: "\($0.sizeLabel) · \($0.note)")
    }

    /// Fixed models for the given provider, or `[]` for `.system` (one built-in engine, nothing to
    /// choose). `.local` does have a model row: it picks between the on-device engines.
    static func models(for provider: TTSProviderKind) -> [STTModelOption] {
        switch provider {
        case .system: []
        case .local: localModels
        case .openai: openAIModels
        case .elevenLabs: elevenLabsModels
        case .google: googleModels
        case .xai: xaiModels
        case .openRouter: openRouterModels
        }
    }

    static func pickerModels(
        for provider: TTSProviderKind, selected: String, now: Date = Date()
    ) -> [STTModelOption] {
        let base = models(for: provider)
        switch provider {
        case .openai where now >= openAISpeechLegacyShutdownDate:
            return base.filter { $0.id != "gpt-4o-mini-tts" }
        case .elevenLabs where !base.contains(where: { $0.id == selected }):
            return preservedElevenLabsModels.first(where: { $0.id == selected }).map { [$0] + base } ?? base
        default:
            return base
        }
    }

    /// The model id a stored `ttsModel` should fall back to once it doesn't belong to the
    /// selected provider — mirrors `TranscriptionCatalog.defaultModel(for:)`. `.local` defaults to
    /// Supertonic-3: it is both the smallest download here and the only one covering the languages
    /// the other two don't, so it is the safest engine to land on without having chosen.
    static func defaultModel(for provider: TTSProviderKind) -> String {
        switch provider {
        case .system: ""
        case .local: LocalTTSBackend.supertonic3.id
        case .openai: openAIModels[0].id
        case .elevenLabs: elevenLabsModels[0].id
        case .google: googleModels[0].id
        case .xai: xaiModels[0].id
        case .openRouter: openRouterModels[0].id
        }
    }

    // MARK: - Voices

    /// OpenAI's fixed voice roster comes from the engine's wire table; the app only adapts it to
    /// the settings picker shape.
    private static let openAILegacyOnlyVoiceIDs: Set<String> = ["fable", "nova", "onyx"]

    private static let openAIRealtimeVoices: [STTModelOption] =
        OpenAISpeechTTSEngine.voices
        .filter { !openAILegacyOnlyVoiceIDs.contains($0.id) }
        .map {
            let note = ($0.id == "marin" || $0.id == "cedar") ? "Recommended" : $0.note
            return STTModelOption(id: $0.id, displayName: $0.displayName, note: note)
        }

    private static let openAILegacySpeechVoices: [STTModelOption] = {
        let base = OpenAISpeechTTSEngine.voices.map {
            STTModelOption(id: $0.id, displayName: $0.displayName, note: $0.note)
        }
        let existing = Set(base.map(\.id))
        let extras = [
            STTModelOption(id: "fable", displayName: "Fable"),
            STTModelOption(id: "nova", displayName: "Nova"),
            STTModelOption(id: "onyx", displayName: "Onyx"),
        ].filter { !existing.contains($0.id) }
        return base + extras
    }()

    static let openAIVoices: [STTModelOption] = openAIRealtimeVoices

    static func openAIVoices(for model: String) -> [STTModelOption] {
        model == "gpt-4o-mini-tts" ? openAILegacySpeechVoices : openAIRealtimeVoices
    }

    /// Gemini's 30 standard voices come from the engine's wire table, in Google's order, each with
    /// its one-word descriptor as the note. Library and designed voices are fetched live on 3.8.
    static let googleVoices: [STTModelOption] = GoogleTTSEngine.voices.map {
        STTModelOption(id: $0.id, displayName: $0.displayName, note: $0.note)
    }

    /// The curated built-in voices offered for `.system` in Settings → Voice. Intentionally a small
    /// allowlist of well-known English voices, not the full `AVSpeechSynthesisVoice.speechVoices()`
    /// roster (dozens of compact/novelty voices) — curated for signal, not exhaustive. Only those of
    /// the allowlist actually installed are returned; if fewer than five are, the list is backfilled
    /// with the highest-quality remaining English voices, and it never comes back empty.
    private static let curatedSystemVoiceNames = ["Samantha", "Alex", "Daniel", "Karen", "Moira"]
    private static let systemVoiceStore = SystemVoiceStore()

    private final class SystemVoiceStore: Sendable {
        private struct State {
            var cached: [STTModelOption]?
            var inFlight: Task<[STTModelOption], Never>?
            var generation: UInt64 = 0
            var observerInstalled = false
            var enumeratorOverride: (@Sendable () -> [STTModelOption])?
            var mainThreadEnumerations = 0
            var backgroundEnumerations = 0
        }

        private let state = Mutex(State())

        var cached: [STTModelOption]? { state.withLock { $0.cached } }

        var countsForTesting: (mainThread: Int, background: Int) {
            state.withLock { ($0.mainThreadEnumerations, $0.backgroundEnumerations) }
        }

        func installObserverIfNeeded() {
            let shouldInstall = state.withLock { state -> Bool in
                guard !state.observerInstalled else { return false }
                state.observerInstalled = true
                return true
            }
            guard shouldInstall else { return }
            NotificationCenter.default.addObserver(
                forName: AVSpeechSynthesizer.availableVoicesDidChangeNotification,
                object: nil,
                queue: nil
            ) { _ in
                Task.detached(priority: .utility) {
                    _ = await TTSCatalog.loadSystemVoices(forceRefresh: true)
                }
            }
        }

        func setTestingEnumerator(_ enumerator: (@Sendable () -> [STTModelOption])?) {
            let cancelled = state.withLock { state -> Task<[STTModelOption], Never>? in
                let task = state.inFlight
                state.inFlight = nil
                state.generation &+= 1
                state.cached = nil
                state.enumeratorOverride = enumerator
                state.mainThreadEnumerations = 0
                state.backgroundEnumerations = 0
                return task
            }
            cancelled?.cancel()
        }

        func syncVoices() -> [STTModelOption] {
            installObserverIfNeeded()
            if let existing = state.withLock({ $0.cached }) { return existing }
            let options = enumerateNow()
            state.withLock { $0.cached = options }
            return options
        }

        func loadVoices(forceRefresh: Bool) async -> [STTModelOption] {
            installObserverIfNeeded()
            if !forceRefresh, let existing = state.withLock({ $0.cached }) { return existing }
            let task = state.withLock { state -> Task<[STTModelOption], Never> in
                if !forceRefresh, let inFlight = state.inFlight { return inFlight }
                state.inFlight?.cancel()
                state.generation &+= 1
                let activeGeneration = state.generation
                let fresh = Task.detached(priority: .utility) { [self] in
                    let options = self.enumerateNow()
                    let applied = self.state.withLock { current -> Bool in
                        guard current.generation == activeGeneration else { return false }
                        current.cached = options
                        current.inFlight = nil
                        return true
                    }
                    if applied {
                        await MainActor.run {
                            VoiceCatalogStore.shared.publishSystemVoices(options)
                        }
                    }
                    return options
                }
                state.inFlight = fresh
                return fresh
            }
            return await task.value
        }

        private func enumerateNow() -> [STTModelOption] {
            let override = state.withLock { state -> (@Sendable () -> [STTModelOption])? in
                if Thread.isMainThread {
                    state.mainThreadEnumerations += 1
                } else {
                    state.backgroundEnumerations += 1
                }
                return state.enumeratorOverride
            }
            if let override { return override() }
            return TTSCatalog.enumerateSystemVoices()
        }
    }

    static func cachedSystemVoices() -> [STTModelOption]? {
        systemVoiceStore.cached
    }

    static func loadSystemVoices(forceRefresh: Bool = false) async -> [STTModelOption] {
        await systemVoiceStore.loadVoices(forceRefresh: forceRefresh)
    }

    static func setSystemVoiceEnumeratorForTesting(_ enumerator: (@Sendable () -> [STTModelOption])?) {
        systemVoiceStore.setTestingEnumerator(enumerator)
        if Thread.isMainThread {
            MainActor.assumeIsolated { VoiceCatalogStore.shared.resetSystemVoices() }
        } else {
            Task { @MainActor in VoiceCatalogStore.shared.resetSystemVoices() }
        }
    }

    static var systemVoiceEnumerationCountsForTesting: (mainThread: Int, background: Int) {
        systemVoiceStore.countsForTesting
    }

    static func systemVoices() -> [STTModelOption] {
        systemVoiceStore.syncVoices()
    }

    private static func enumerateSystemVoices() -> [STTModelOption] {
        let installed = AVSpeechSynthesisVoice.speechVoices()

        // A voice name can ship as several variants (compact/enhanced/premium); keep the best one.
        func best(named name: String) -> AVSpeechSynthesisVoice? {
            installed.filter { $0.name == name }.max { $0.quality.rawValue < $1.quality.rawValue }
        }

        var picked = curatedSystemVoiceNames.compactMap(best)
        if picked.count < 5 {
            var seenNames = Set(picked.map(\.name))
            let backfill =
                installed
                .filter { $0.language.hasPrefix("en") }
                .sorted { $0.quality.rawValue > $1.quality.rawValue }
            for voice in backfill where picked.count < 5 {
                if seenNames.insert(voice.name).inserted { picked.append(voice) }
            }
        }

        let options = picked.prefix(5).map { voice in
            STTModelOption(id: voice.identifier, displayName: "\(voice.name) (\(voice.language))")
        }
        // Never hand the picker an empty list — fall back to the OS default voice (empty id).
        return options.isEmpty ? [STTModelOption(id: "", displayName: "System Default")] : Array(options)
    }

    /// xAI's built-in voice roster comes from the engine's wire table. The picker adds its custom
    /// cloned-voice escape hatch separately.
    static let xaiVoices: [STTModelOption] = XAITTSEngine.voices.map {
        STTModelOption(id: $0.id, displayName: $0.displayName, note: $0.note)
    }

    private static let openRouterCustomModelVoices: [STTModelOption] = [
        STTModelOption(id: "alloy", displayName: "Alloy"),
        STTModelOption(id: "nova", displayName: "Nova"),
    ]

    private static let openRouterMiniMaxVoices: [STTModelOption] = [
        STTModelOption(id: "English_expressive_narrator", displayName: "Expressive Narrator"),
        STTModelOption(id: "English_radiant_girl", displayName: "Radiant Girl"),
        STTModelOption(id: "English_magnetic_voiced_man", displayName: "Magnetic-voiced Man"),
        STTModelOption(id: "English_CalmWoman", displayName: "Calm Woman"),
    ]

    private static let openRouterElevenLabsVoices: [STTModelOption] = [
        STTModelOption(id: "george", displayName: "George"),
        STTModelOption(id: "sarah", displayName: "Sarah"),
        STTModelOption(id: "adam", displayName: "Adam"),
    ]

    private static let openRouterVoicesByModel: [String: [STTModelOption]] = [
        "minimax/speech-2.8-hd": openRouterMiniMaxVoices,
        "minimax/speech-2.8-turbo": openRouterMiniMaxVoices,
        "microsoft/mai-voice-2.1": [
            STTModelOption(id: "en-US-Harper:MAI-Voice-2.1", displayName: "Harper (US)"),
            STTModelOption(id: "en-US-Ethan:MAI-Voice-2.1", displayName: "Ethan (US)"),
            STTModelOption(id: "en-GB-Emily:MAI-Voice-2.1", displayName: "Emily (UK)"),
            STTModelOption(id: "en-GB-Harry:MAI-Voice-2.1", displayName: "Harry (UK)"),
        ],
        "x-ai/grok-voice-tts-1.0": xaiVoices,
        "elevenlabs/eleven-v4": openRouterElevenLabsVoices,
        "elevenlabs/eleven-v4-turbo": openRouterElevenLabsVoices,
        "hexgrad/kokoro-82m": [
            STTModelOption(id: "af_heart", displayName: "Heart", note: "American female"),
            STTModelOption(id: "af_bella", displayName: "Bella", note: "American female"),
            STTModelOption(id: "am_michael", displayName: "Michael", note: "American male"),
            STTModelOption(id: "bf_emma", displayName: "Emma", note: "British female"),
        ],
    ]

    static func openRouterVoices(for model: String) -> [STTModelOption] {
        openRouterVoicesByModel[model] ?? openRouterCustomModelVoices
    }

    static func openRouterVoiceAfterModelChange(_ voice: String, to model: String) -> String {
        let roster = openRouterVoices(for: model)
        if voice == customVoiceSentinel || roster.contains(where: { $0.id == voice }) { return voice }
        let voicesOfOtherModels =
            openAILegacySpeechVoices + openRouterCustomModelVoices + openRouterVoicesByModel.values.joined()
        let isLeftover = voice.isEmpty || voicesOfOtherModels.contains { $0.id == voice }
        return isLeftover ? roster[0].id : voice
    }

    private static func requestedOpenRouterVoice(_ voice: String, model: String, customVoiceID: String) -> String {
        if voice == customVoiceSentinel, !customVoiceID.isEmpty { return customVoiceID }
        let isFormerDefault =
            openRouterVoicesByModel[model] != nil && voice != customVoiceID
            && openRouterCustomModelVoices.contains { $0.id == voice }
        let needsDefault = voice.isEmpty || voice == customVoiceSentinel || isFormerDefault
        return needsDefault ? openRouterVoices(for: model)[0].id : voice
    }

    static func settingsSelection(
        provider: TTSProviderKind, model: String, voice: String, customVoiceID: String,
        systemVoiceIDs: @autoclosure () -> [String] = systemVoices().map(\.id),
        kokoroVoiceIDs: [String]? = nil,
        clonedVoiceIDs: Set<String>? = nil,
        now: Date = Date()
    ) -> (model: String, voice: String) {
        let resolved = resolve(
            provider: provider, model: model, voice: voice, customVoiceID: customVoiceID,
            systemVoiceIDs: systemVoiceIDs(),
            kokoroVoiceIDs: kokoroVoiceIDs,
            clonedVoiceIDs: clonedVoiceIDs,
            now: now)
        let pickerVoices: [STTModelOption]?
        switch provider {
        case .elevenLabs: pickerVoices = nil
        case .xai: pickerVoices = xaiVoices
        case .openRouter: pickerVoices = openRouterVoices(for: resolved.model)
        case .system, .local, .openai, .google: return (resolved.model, resolved.voice)
        }
        let typedVoice = customVoiceID.trimmingCharacters(in: .whitespacesAndNewlines)
        let wasSavedWithoutSentinel =
            !typedVoice.isEmpty && voice == typedVoice && pickerVoices?.contains { $0.id == voice } == false
        let isCustom = voice == customVoiceSentinel || wasSavedWithoutSentinel
        return (resolved.model, isCustom ? customVoiceSentinel : resolved.voice)
    }

    /// PocketTTS's 21 English "literary" voices. Ids are the exact strings the model expects;
    /// display names title-case the underscore-joined ids.
    static let pocketTTSVoices: [STTModelOption] = [
        "alba", "anna", "azelma", "bill_boerst", "caro_davy", "charles", "cosette", "eponine", "eve",
        "fantine", "george", "jane", "javert", "jean", "marius", "mary", "michael", "paul",
        "peter_yearsley", "stuart_bell", "vera",
    ].map { id in
        let display = id.split(separator: "_").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(
            separator: " ")
        return STTModelOption(id: id, displayName: display)
    }

    /// Supertonic's ten built-in styles. The ids are the model's own `F1`…`M5`, which say nothing
    /// on their own, so the rows spell out what they are.
    static let supertonicVoices: [STTModelOption] = Supertonic3Voice.allCases.map { voice in
        let id = voice.rawValue
        let gender = id.hasPrefix("F") ? "Female" : "Male"
        return STTModelOption(id: id, displayName: "\(gender) \(id.dropFirst())", note: id)
    }

    /// Kokoro's voice packs are `<voice>.bin` files sitting at the root of its downloaded bundle,
    /// and FluidAudio publishes no constant listing them — so they're read off disk rather than
    /// hardcoded, the same way `systemVoices()` enumerates installed system voices instead of
    /// guessing. A wrong id here wouldn't fail politely; it fails at model load.
    ///
    /// Empty until the backend is downloaded, which is fine: the Voice pane only offers a voice row
    /// once the selected engine is installed.
    static func kokoroVoices() -> [STTModelOption] {
        kokoroVoiceStore.enumerateNow()
    }

    private static let kokoroVoiceStore = KokoroVoiceStore()

    private final class KokoroVoiceStore: Sendable {
        private struct State {
            var cached: [STTModelOption]?
            var enumeratorOverride: (@Sendable () -> [STTModelOption])?
            var mainThreadEnumerations = 0
            var backgroundEnumerations = 0
        }

        private let state = Mutex(State())

        var cached: [STTModelOption]? { state.withLock { $0.cached } }

        var countsForTesting: (mainThread: Int, background: Int) {
            state.withLock { ($0.mainThreadEnumerations, $0.backgroundEnumerations) }
        }

        func setTestingEnumerator(_ enumerator: (@Sendable () -> [STTModelOption])?) {
            state.withLock { current in
                current.cached = nil
                current.enumeratorOverride = enumerator
                current.mainThreadEnumerations = 0
                current.backgroundEnumerations = 0
            }
        }

        func storeCached(_ voices: [STTModelOption]) {
            state.withLock { $0.cached = voices }
        }

        func enumerateNow() -> [STTModelOption] {
            let override = state.withLock { current -> (@Sendable () -> [STTModelOption])? in
                if Thread.isMainThread {
                    current.mainThreadEnumerations += 1
                } else {
                    current.backgroundEnumerations += 1
                }
                return current.enumeratorOverride
            }
            if let override { return override() }
            return TTSCatalog.enumerateKokoroVoices()
        }
    }

    private static func enumerateKokoroVoices() -> [STTModelOption] {
        let root = LocalTTSBackend.kokoro.repoDirectory
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return
            entries
            .filter { $0.hasSuffix(".bin") }
            .map { String($0.dropLast(4)) }
            // Kokoro names every voice `<accent><gender>_<name>` — "af_heart" is American female.
            // Filtering on that shape keeps any other `.bin` the bundle ships out of the picker.
            .filter { $0.count > 3 && "ab".contains($0.prefix(1)) && "fm".contains($0.dropFirst().prefix(1)) }
            .sorted()
            .map { id in
                let accent = id.hasPrefix("a") ? "American" : "British"
                let gender = id.dropFirst().hasPrefix("f") ? "female" : "male"
                let name = id.dropFirst(3)
                return STTModelOption(
                    id: id, displayName: name.prefix(1).uppercased() + name.dropFirst(),
                    note: "\(accent) \(gender)")
            }
    }

    static func cachedKokoroVoices() -> [STTModelOption]? {
        kokoroVoiceStore.cached
    }

    static func setKokoroVoiceEnumeratorForTesting(_ enumerator: (@Sendable () -> [STTModelOption])?) {
        kokoroVoiceStore.setTestingEnumerator(enumerator)
        if Thread.isMainThread {
            MainActor.assumeIsolated { VoiceCatalogStore.shared.resetKokoroVoices() }
        } else {
            Task { @MainActor in VoiceCatalogStore.shared.resetKokoroVoices() }
        }
    }

    static var kokoroVoiceEnumerationCountsForTesting: (mainThread: Int, background: Int) {
        kokoroVoiceStore.countsForTesting
    }

    static func loadKokoroVoices() async -> [STTModelOption] {
        let voices = await Task.detached(priority: .utility) {
            kokoroVoiceStore.enumerateNow()
        }.value
        kokoroVoiceStore.storeCached(voices)
        await MainActor.run {
            VoiceCatalogStore.shared.publishKokoroVoices(voices)
        }
        return voices
    }

    static func cachedLocalVoices(for backend: LocalTTSBackend) -> [STTModelOption] {
        switch backend {
        case .pocketTts: pocketTTSVoices
        case .supertonic3: supertonicVoices
        case .kokoro: cachedKokoroVoices() ?? []
        }
    }

    /// The voice roster for one on-device engine. Each has its own — they share no voice ids.
    static func localVoices(for backend: LocalTTSBackend) -> [STTModelOption] {
        switch backend {
        case .pocketTts: pocketTTSVoices
        case .supertonic3: supertonicVoices
        case .kokoro: kokoroVoices()
        }
    }

    /// This engine's fallback voice. Kokoro's roster is read off disk and is empty until it's
    /// downloaded, so it falls back to the model's own documented default rather than to nothing —
    /// a `ResolvedTTSSelection` carrying an empty voice would reach synthesis and fail there.
    static func defaultLocalVoice(for backend: LocalTTSBackend) -> String {
        localVoices(for: backend).first?.id ?? KokoroAneConstants.defaultVoice
    }

    static let customVoiceSentinel = "custom"

    /// The voice a stored `ttsVoice` should fall back to once it's empty or doesn't belong to the
    /// selected provider. `.system`'s default is `""` (system default voice) and `.elevenLabs`'
    /// is also `""` — its voice roster is account-specific and fetched live
    /// (the engine's `TTSVoiceListing`), so there is no static id safe to hardcode here; the Voice
    /// pane's own picker fills in a real id once that fetch completes.
    static func defaultVoice(for provider: TTSProviderKind) -> String {
        switch provider {
        case .system: ""
        case .local: defaultLocalVoice(for: LocalTTSBackend.supertonic3)
        case .openai: OpenAISpeechTTSEngine.defaultVoice
        case .elevenLabs: ""
        // Named rather than taken from the roster's head: Google lists Zephyr first, and existing
        // installs have Kore as their default.
        case .google: "Kore"
        case .xai: XAITTSEngine.defaultVoice
        case .openRouter: openRouterVoices(for: defaultModel(for: provider))[0].id
        }
    }

    // MARK: - Normalization

    /// The load-bearing normalizer — called at every synthesis, not just from the Voice pane: a
    /// stored `model`/`voice` can be empty (never configured), stale (switched away from that
    /// provider, or the catalog dropped it), or — for `.system` — a voice identifier for a
    /// language pack the user has since removed. Falls back to each provider's default rather
    /// than sending an invalid id to the wire.
    ///
    /// `systemVoiceIDs` — the curated `.system` voice ids, in list order — is `@autoclosure`d so the
    /// (synchronous, but non-trivial) `systemVoices()` enumeration only runs for `.system` selections
    /// instead of on every call regardless of provider. A test injects its own ordered list.
    static func resolve(
        provider: TTSProviderKind, model: String, voice: String, customVoiceID: String,
        systemVoiceIDs: @autoclosure () -> [String] = systemVoices().map(\.id),
        kokoroVoiceIDs: [String]? = nil,
        clonedVoiceIDs: Set<String>? = nil,
        now: Date = Date()
    ) -> ResolvedTTSSelection {
        switch provider {
        case .system:
            // Valid = the empty "System Default" or one of the curated ids. A stored id we no longer
            // surface (the list was trimmed) — or whose language pack was removed — falls back to the
            // first curated voice so the picker never points at a dead id.
            let curated = systemVoiceIDs()
            let resolvedVoice = voice.isEmpty || curated.contains(voice) ? voice : (curated.first ?? "")
            return ResolvedTTSSelection(provider: provider, model: "", voice: resolvedVoice)
        case .local:
            // The model row selects the engine; the voice must belong to *that* engine, since the
            // three share no voice ids — switching backend with a stale voice would otherwise send
            // e.g. a PocketTTS name to Supertonic and fail at synthesis.
            let backend = LocalTTSBackend(rawValue: model) ?? .supertonic3
            let builtInIDs: [String]
            switch backend {
            case .pocketTts: builtInIDs = pocketTTSVoices.map(\.id)
            case .supertonic3: builtInIDs = supertonicVoices.map(\.id)
            case .kokoro: builtInIDs = kokoroVoiceIDs ?? kokoroVoices().map(\.id)
            }
            let isCloned: Bool
            if backend == .pocketTts {
                isCloned = clonedVoiceIDs?.contains(voice) ?? (ClonedVoiceStore.clonedVoiceURL(forID: voice) != nil)
            } else {
                isCloned = false
            }
            // A cloned voice is valid for PocketTTS alone, and only while its blob is still on
            // disk — checked directly rather than against the store, so a deleted voice can't
            // survive in `ttsVoice` and fail at synthesis.
            let validVoice = builtInIDs.contains(voice) || isCloned
            let fallbackVoice = builtInIDs.first ?? KokoroAneConstants.defaultVoice
            return ResolvedTTSSelection(
                provider: provider, model: backend.id,
                voice: validVoice ? voice : fallbackVoice)
        case .openai:
            let allowedModels =
                now >= openAISpeechLegacyShutdownDate
                ? openAIModels.filter { $0.id != "gpt-4o-mini-tts" }
                : openAIModels
            let resolvedModel = allowedModels.contains { $0.id == model } ? model : defaultModel(for: provider)
            let validVoice = openAIVoices(for: resolvedModel).contains { $0.id == voice }
            return ResolvedTTSSelection(
                provider: provider, model: resolvedModel,
                voice: validVoice ? voice : defaultVoice(for: provider))
        case .google:
            // Library and designed voice ids can't be checked without the network, so a 3.8 model
            // keeps any non-empty id — a bad one fails at synthesis with Google's own message.
            let resolvedModel = models(for: provider).contains { $0.id == model } ? model : defaultModel(for: provider)
            let trimmedVoice = voice.trimmingCharacters(in: .whitespacesAndNewlines)
            return ResolvedTTSSelection(
                provider: provider, model: resolvedModel,
                voice: trimmedVoice.isEmpty ? defaultVoice(for: provider) : trimmedVoice)
        case .xai:
            // Fixed roster + cloned-voice escape hatch: a non-sentinel voice must belong to
            // `xaiVoices` — a cross-provider switch leaves e.g. OpenAI's "marin" behind, and the
            // wire would 400 on it. The sentinel routes to the user's cloned voice id verbatim.
            let trimmedVoice = voice.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedVoice: String
            if trimmedVoice == customVoiceSentinel {
                let trimmedCustom = customVoiceID.trimmingCharacters(in: .whitespacesAndNewlines)
                resolvedVoice = trimmedCustom.isEmpty ? defaultVoice(for: provider) : trimmedCustom
            } else {
                resolvedVoice =
                    xaiVoices.contains { $0.id == trimmedVoice }
                    ? trimmedVoice : defaultVoice(for: provider)
            }
            let validModel = models(for: provider).contains { $0.id == model }
            return ResolvedTTSSelection(
                provider: provider, model: validModel ? model : defaultModel(for: provider),
                voice: resolvedVoice)
        case .elevenLabs:
            let trimmedVoice = voice.trimmingCharacters(in: .whitespacesAndNewlines)
            let requestedVoice =
                trimmedVoice == customVoiceSentinel
                ? customVoiceID.trimmingCharacters(in: .whitespacesAndNewlines) : trimmedVoice
            let accepted = elevenLabsModels + preservedElevenLabsModels
            return ResolvedTTSSelection(
                provider: provider,
                model: accepted.contains { $0.id == model } ? model : defaultModel(for: provider),
                voice: requestedVoice.isEmpty ? defaultVoice(for: provider) : requestedVoice)
        case .openRouter:
            let resolvedModel = model.isEmpty ? defaultModel(for: provider) : model
            let trimmedVoice = voice.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedCustom = customVoiceID.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedVoice = requestedOpenRouterVoice(
                trimmedVoice, model: resolvedModel, customVoiceID: trimmedCustom)
            return ResolvedTTSSelection(provider: provider, model: resolvedModel, voice: resolvedVoice)
        }
    }
}

@MainActor
@Observable
final class VoiceCatalogStore {
    static let shared = VoiceCatalogStore()

    private(set) var systemVoices: [STTModelOption]
    private(set) var kokoroVoices: [STTModelOption]

    private init() {
        self.systemVoices = TTSCatalog.cachedSystemVoices() ?? []
        self.kokoroVoices = TTSCatalog.cachedKokoroVoices() ?? []
    }

    func publishSystemVoices(_ voices: [STTModelOption]) {
        if systemVoices != voices {
            systemVoices = voices
        }
    }

    func resetSystemVoices() {
        if !systemVoices.isEmpty {
            systemVoices = []
        }
    }

    func publishKokoroVoices(_ voices: [STTModelOption]) {
        if kokoroVoices != voices {
            kokoroVoices = voices
        }
    }

    func resetKokoroVoices() {
        if !kokoroVoices.isEmpty {
            kokoroVoices = []
        }
    }
}

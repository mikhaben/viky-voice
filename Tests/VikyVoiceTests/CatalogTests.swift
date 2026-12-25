import Foundation
import Testing

@testable import VikyVoice

/// Invariants over the model catalogs. These lists are hand-maintained data that no compiler
/// checks: a provider whose default model isn't in its own list silently renders an empty picker,
/// and a retired model id lingers until someone notices a 404 mid-dictation.
struct CatalogTests {
    @Test("every cloud provider's default model belongs to its own list")
    func defaultModelIsMember() {
        for provider in STTProviderKind.allCases where provider != .custom && provider != .local {
            let ids = TranscriptionCatalog.models(for: provider).map(\.id)
            #expect(ids.contains(TranscriptionCatalog.defaultModel(for: provider)), "provider: \(provider)")
        }
    }

    @Test("every transformation provider's default model belongs to its own list")
    func defaultTransformModelIsMember() {
        for provider in TransformProviderKind.allCases {
            let ids = TranscriptionCatalog.transformModels(for: provider).map(\.id)
            #expect(ids.contains(TranscriptionCatalog.defaultTransformModel(for: provider)), "provider: \(provider)")
        }
    }

    @Test("every speech provider's default model belongs to its own list")
    func defaultTTSModelIsMember() {
        for provider in TTSProviderKind.allCases where provider != .system {
            let ids = TTSCatalog.models(for: provider).map(\.id)
            #expect(ids.contains(TTSCatalog.defaultModel(for: provider)), "provider: \(provider)")
        }
    }

    @Test("top rows and cost-bounded defaults match the accepted catalog")
    func topRowsAndDefaults() {
        #expect(TranscriptionCatalog.openAITransformModels.first?.id == "gpt-6.3-astra")
        #expect(TranscriptionCatalog.defaultTransformModel(for: .openai) == "gpt-6.2-sol")
        #expect(TranscriptionCatalog.googleTransformModels.first?.id == "gemini-4-neon")
        #expect(TranscriptionCatalog.defaultTransformModel(for: .google) == "gemini-helium")
        #expect(TranscriptionCatalog.defaultTransformModel(for: .anthropic) == "claude-opus-5-6")
        #expect(TranscriptionCatalog.defaultTransformModel(for: .openRouter) == "anthropic/claude-sonnet-5.6")
        #expect(TranscriptionCatalog.defaultModel(for: .elevenLabs) == "scribe_v3")
        #expect(TranscriptionCatalog.defaultModel(for: .mistral) == "voxtral-mini-transcribe-3-1")
    }

    @Test(
        "replaced active speech models leave the picker until saved, then keep working under their real name",
        arguments: [
            (STTProviderKind.elevenLabs, "scribe_v2", "Scribe v2"),
            (.openRouter, "elevenlabs/scribe-v2", "Scribe v2"),
        ])
    func preservedReplacedSTTModels(provider: STTProviderKind, id: String, displayName: String) {
        #expect(!TranscriptionCatalog.models(for: provider).contains { $0.id == id })
        #expect(TranscriptionCatalog.resolveModel(for: provider, requested: id) == id)
        let picked = TranscriptionCatalog.pickerModels(for: provider, selected: id)
        #expect(picked.first?.id == id)
        #expect(picked.first?.displayName == displayName)
        #expect(TranscriptionCatalog.displayName(for: provider, model: id) == displayName)
    }

    @Test(
        "replaced active text models leave the picker until saved, then show their real name",
        arguments: [
            (TransformProviderKind.anthropic, "claude-opus-5-5", "Claude Opus 5.5"),
            (.anthropic, "claude-sonnet-5-5", "Claude Sonnet 5.5"),
            (.google, "gemini-4-hydrogen", "Gemini 4 Hydrogen"),
            (.google, "gemini-3.8-flash", "Gemini 3.8 Flash"),
            (.openRouter, "anthropic/claude-sonnet-5.5", "Claude Sonnet 5.5"),
            (.openRouter, "google/gemini-3.8-flash", "Gemini 3.8 Flash"),
        ])
    func preservedReplacedTransformModels(provider: TransformProviderKind, id: String, displayName: String) {
        #expect(!TranscriptionCatalog.transformModels(for: provider).contains { $0.id == id })
        let picked = TranscriptionCatalog.transformPickerModels(for: provider, selected: id)
        #expect(picked.first?.id == id)
        #expect(picked.first?.displayName == displayName)
        let defaultPicked = TranscriptionCatalog.transformPickerModels(
            for: provider, selected: TranscriptionCatalog.defaultTransformModel(for: provider))
        #expect(!defaultPicked.contains { $0.id == id })
    }

    @Test(
        "retired OpenAI transcription ids migrate to gpt-transcribe",
        arguments: [
            "whisper-1",
            "gpt-4o-transcribe",
            "gpt-4o-mini-transcribe",
            "gpt-4o-mini-transcribe-2025-12-15",
            "gpt-4o-mini-transcribe-2025-03-20",
            "gpt-4o-transcribe-diarize",
        ])
    func retiredOpenAISTTMigration(savedID: String) {
        #expect(TranscriptionCatalog.migratedModel(for: .openai, saved: savedID) == "gpt-transcribe")
        #expect(TranscriptionCatalog.resolveModel(for: .openai, requested: savedID) == "gpt-transcribe")
    }

    @Test(
        "Mistral Voxtral 2 keeps working before 2027-04-30 and moves to Voxtral 3.1 on that date",
        arguments: [
            ("voxtral-mini-latest", "Voxtral Mini"),
            ("voxtral-mini-2602", "Voxtral Mini 2"),
        ])
    func mistralVoxtralShutdownBoundary(savedID: String, displayName: String) {
        let before = TranscriptionCatalog.mistralVoxtral2ShutdownDate.addingTimeInterval(-1)
        let atShutdown = TranscriptionCatalog.mistralVoxtral2ShutdownDate

        #expect(!TranscriptionCatalog.models(for: .mistral).contains { $0.id == savedID })
        #expect(TranscriptionCatalog.migratedModel(for: .mistral, saved: savedID, now: before) == savedID)
        #expect(TranscriptionCatalog.resolveModel(for: .mistral, requested: savedID, now: before) == savedID)
        let beforePicker = TranscriptionCatalog.pickerModels(for: .mistral, selected: savedID, now: before)
        #expect(beforePicker.first?.id == savedID)
        #expect(beforePicker.first?.displayName == displayName)

        #expect(
            TranscriptionCatalog.migratedModel(for: .mistral, saved: savedID, now: atShutdown)
                == "voxtral-mini-transcribe-3-1")
        #expect(
            TranscriptionCatalog.resolveModel(for: .mistral, requested: savedID, now: atShutdown)
                == "voxtral-mini-transcribe-3-1")
        let afterPicker = TranscriptionCatalog.pickerModels(for: .mistral, selected: savedID, now: atShutdown)
        #expect(!afterPicker.contains { $0.id == savedID })
    }

    @Test("new cloud speech models keep the app language limits")
    func newSpeechModelLanguageLimits() {
        let voxtralSupported: [LanguageHint] = [
            .en, .es, .fr, .de, .it, .pt, .nl, .ru, .ar, .hi, .zh, .ja, .ko,
        ]
        let voxtralDropped: [LanguageHint] = [.pl, .sv, .uk, .tr]
        for model in ["voxtral-mini-transcribe-3-1", "voxtral-small-transcribe-3-1"] {
            for hint in voxtralSupported {
                #expect(STTProviderKind.mistral.effectiveLanguageCode(for: hint, model: model) == hint.iso639Code)
                #expect(STTProviderKind.mistral.droppedLanguageNote(for: hint, model: model) == nil)
            }
            for hint in voxtralDropped {
                #expect(STTProviderKind.mistral.effectiveLanguageCode(for: hint, model: model) == nil)
                #expect(STTProviderKind.mistral.droppedLanguageNote(for: hint, model: model) != nil)
            }
        }
        for hint in LanguageHint.allCases where hint != .auto {
            #expect(STTProviderKind.elevenLabs.effectiveLanguageCode(for: hint, model: "scribe_v3") == hint.iso639Code)
            #expect(STTProviderKind.elevenLabs.droppedLanguageNote(for: hint, model: "scribe_v3") == nil)
            #expect(STTProviderKind.openai.effectiveLanguageCode(for: hint, model: "gpt-transcribe") == hint.iso639Code)
            #expect(STTProviderKind.openai.droppedLanguageNote(for: hint, model: "gpt-transcribe") == nil)
        }
    }

    @Test("retired cloud model ids are gone")
    func retiredIDsAbsent() {
        let all = STTProviderKind.allCases.flatMap { TranscriptionCatalog.models(for: $0).map(\.id) }
        #expect(all.contains("scribe_v1") == false)
        #expect(all.contains("voxtral-mini-2602") == false)
        let transform = TransformProviderKind.allCases.flatMap {
            TranscriptionCatalog.transformModels(for: $0).map(\.id)
        }
        #expect(transform.contains("llama-3.3-70b-versatile") == false)
        #expect(transform.contains("llama-3.1-8b-instant") == false)
        #expect(all.contains("qwen/qwen3-asr-flash-2026-02-10") == false)
        #expect(transform.contains("gemini-2.5-pro") == false)
        #expect(transform.contains("gemini-3.5-flash") == false)
        #expect(transform.contains("qwen/qwen3.6-27b") == false)
        let speech = TTSProviderKind.allCases.flatMap { TTSCatalog.models(for: $0).map(\.id) }
        #expect(speech.contains("gemini-3.1-flash-tts-preview") == false)
        #expect(speech.contains("google/gemini-3.1-flash-tts-preview") == false)
        #expect(speech.contains("microsoft/mai-voice-2") == false)
    }

    /// A note is the row subtitle under the model picker, so it has to earn its space: a price, a
    /// rank tied to one, a hard limit, or a date. Bare adjectives say nothing the model name doesn't.
    @Test("no model note is a bare generic adjective")
    func notesAreSpecific() {
        let banned: Set<String> = [
            "Fast", "Fastest", "Efficient", "Preview", "Versatile", "Recommended", "Balanced",
            "Most capable", "Highest quality", "Cheapest", "Transcription-optimized", "Dated snapshot",
        ]
        let sttNotes = STTProviderKind.allCases.flatMap { TranscriptionCatalog.models(for: $0).compactMap(\.note) }
        let transformNotes = TransformProviderKind.allCases.flatMap {
            TranscriptionCatalog.transformModels(for: $0).compactMap(\.note)
        }
        let ttsNotes = TTSProviderKind.allCases.flatMap { TTSCatalog.models(for: $0).compactMap(\.note) }
        for note in sttNotes + transformNotes + ttsNotes {
            #expect(banned.contains(note) == false, "generic note: \(note)")
        }
    }

    @Test("the default local model is a member of the curated list")
    func defaultLocalModelIsMember() {
        #expect(LocalModelStore.models.map(\.id).contains(LocalModelStore.defaultModelID))
    }

    @Test("engine resolves from the curated list, defaulting to WhisperKit for custom ids")
    func engineResolution() {
        for model in LocalModelStore.models {
            #expect(LocalModelStore.engine(for: model.id) == model.engine, "model: \(model.id)")
        }
        #expect(LocalModelStore.engine(for: "someuser/custom-whisper|my-variant") == .whisperKit)
    }

    @Test("old custom-model rows decode with current defaults and one bad row is dropped")
    func oldCustomModelRowsDecode() throws {
        let data = Data(
            #"[{"repoID":"r","variant":"v"},{"repoID":3,"variant":"bad"}]"#.utf8)
        let models = LocalModelStore.decodeCustomModels(data)
        #expect(models.count == 1)
        #expect(models[0].repoID == "r")
        #expect(models[0].variant == "v")
        #expect(models[0].displayName == "v")
        #expect(models[0].downloadBytes == 0)
        #expect(models[0].engine == LocalModelStore.LocalEngine.whisperKit)
    }

    @Test("providers reachable over MCP resolve to a usable model list")
    func mcpProvidersHaveCatalogs() {
        // Mirrors MCPToolCatalog.catalogProviders — every provider an agent may switch to needs a
        // non-empty list, or set_transcription would hand it a model id it can't validate.
        for provider in [STTProviderKind.groq, .openai, .elevenLabs, .mistral, .fireworks, .xai, .openRouter] {
            #expect(TranscriptionCatalog.models(for: provider).isEmpty == false, "provider: \(provider)")
        }
    }
}

/// Deleting the selected on-device model picks the next one. `Set.first` is hash order, so the
/// model the user landed on changed between launches for the same set of downloads.
@Suite("Local model selection fallback")
struct LocalModelSelectionFallbackTests {
    @Test("the replacement is the curated order's first downloaded model, every time")
    func fallbackFollowsCuratedOrder() throws {
        let ids = LocalModelStore.models.map(\.id)
        let later = try #require(ids.last)
        let earlier = try #require(ids.dropFirst().first)
        #expect(LocalModelStore.firstDownloadedInCatalogOrder([later, earlier]) == earlier)
        // Stable across repeated construction of the same set, which `.first` was not.
        for _ in 0..<20 {
            #expect(LocalModelStore.firstDownloadedInCatalogOrder([later, earlier]) == earlier)
        }
    }

    @Test("a user-added model is picked only when no curated one is downloaded")
    func customModelIsTheLastResort() {
        #expect(LocalModelStore.firstDownloadedInCatalogOrder(["z/z|v", "a/a|v"]) == "a/a|v")
    }

    @Test("nothing downloaded falls back to the default model, not an empty selection")
    func emptySetFallsBackToDefault() {
        #expect(LocalModelStore.firstDownloadedInCatalogOrder([]) == LocalModelStore.defaultModelID)
    }
}

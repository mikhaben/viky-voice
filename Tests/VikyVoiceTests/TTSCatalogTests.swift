import Foundation
import Testing

@testable import VikyVoice

@Suite("TTS catalog resolution")
struct TTSCatalogTests {
    @Test("empty model/voice fall back to the provider's defaults")
    func emptyFallsBackToDefaults() {
        let resolved = TTSCatalog.resolve(provider: .openai, model: "", voice: "", customVoiceID: "")
        #expect(resolved.model == TTSCatalog.defaultModel(for: .openai))
        #expect(resolved.voice == TTSCatalog.defaultVoice(for: .openai))
    }

    @Test("a model/voice left over from a different provider falls back")
    func staleValuesFallBack() {
        let resolved = TTSCatalog.resolve(
            provider: .openai, model: "gemini-3.8-flash-tts", voice: "Kore", customVoiceID: "")
        #expect(resolved.model == TTSCatalog.defaultModel(for: .openai))
        #expect(resolved.voice == TTSCatalog.defaultVoice(for: .openai))
    }

    @Test("a stored Gemini 2.5 model resolves to 3.8 Flash")
    func googleRetiredModelFallsBack() {
        let resolved = TTSCatalog.resolve(
            provider: .google, model: "gemini-2.5-pro-preview-tts", voice: "Kore", customVoiceID: "")
        #expect(resolved.model == "gemini-3.8-flash-tts")
    }

    @Test("a 3.8 model keeps a library or designed voice id the roster doesn't list")
    func google38KeepsAccountVoice() {
        let resolved = TTSCatalog.resolve(
            provider: .google, model: "gemini-3.8-flash-lite-tts", voice: "voice_abc", customVoiceID: "")
        #expect(resolved.model == "gemini-3.8-flash-lite-tts")
        #expect(resolved.voice == "voice_abc")
    }

    @Test("a saved 3.1 preview moves to 3.8 Flash before Google shuts it down and keeps its voice")
    func google31MovesTo38() {
        let resolved = TTSCatalog.resolve(
            provider: .google, model: "gemini-3.1-flash-tts-preview", voice: "Sulafat", customVoiceID: "")
        #expect(resolved.model == "gemini-3.8-flash-tts")
        #expect(resolved.voice == "Sulafat")
    }

    @Test("an empty Google voice on 3.8 falls back to Kore")
    func google38EmptyVoiceFallsBack() {
        let resolved = TTSCatalog.resolve(
            provider: .google, model: "gemini-3.8-flash-tts", voice: "", customVoiceID: "")
        #expect(resolved.voice == "Kore")
    }

    @Test("a valid model/voice for the provider passes through unchanged")
    func validValuesPassThrough() {
        let voice = TTSCatalog.openAIVoices[2].id
        let resolved = TTSCatalog.resolve(
            provider: .openai, model: TTSCatalog.openAIModels[0].id, voice: voice, customVoiceID: "")
        #expect(resolved.model == TTSCatalog.openAIModels[0].id)
        #expect(resolved.voice == voice)
    }

    @Test(".system has no model — resolve always clears it")
    func systemHasNoModel() {
        let resolved = TTSCatalog.resolve(
            provider: .system, model: "whatever", voice: "", customVoiceID: "",
            systemVoiceIDs: [])
        #expect(resolved.model == "")
    }

    @Test("an empty system voice stays empty — the System Default")
    func systemEmptyStaysDefault() {
        let resolved = TTSCatalog.resolve(
            provider: .system, model: "", voice: "", customVoiceID: "",
            systemVoiceIDs: ["com.apple.voice.compact.en-US.Samantha"])
        #expect(resolved.voice == "")
    }

    @Test("a system voice no longer in the curated set falls back to the first curated voice")
    func systemFallsBackToFirstCurated() {
        let resolved = TTSCatalog.resolve(
            provider: .system, model: "", voice: "com.apple.voice.nonexistent", customVoiceID: "",
            systemVoiceIDs: ["com.apple.voice.compact.en-US.Samantha", "com.apple.voice.compact.en-US.Alex"])
        #expect(resolved.voice == "com.apple.voice.compact.en-US.Samantha")
    }

    @Test("a curated system voice identifier is kept")
    func systemKeepsCuratedVoice() {
        let resolved = TTSCatalog.resolve(
            provider: .system, model: "", voice: "com.apple.voice.compact.en-US.Samantha", customVoiceID: "",
            systemVoiceIDs: ["com.apple.voice.compact.en-US.Samantha"])
        #expect(resolved.voice == "com.apple.voice.compact.en-US.Samantha")
    }

    @Test("the ElevenLabs custom-voice sentinel resolves to the typed-in id")
    func customVoiceSentinelResolves() {
        let resolved = TTSCatalog.resolve(
            provider: .elevenLabs, model: "", voice: TTSCatalog.customVoiceSentinel, customVoiceID: "abc123")
        #expect(resolved.voice == "abc123")
    }

    @Test("the ElevenLabs custom-voice sentinel with a blank id falls back to the provider default")
    func customVoiceSentinelBlankFallsBack() {
        let resolved = TTSCatalog.resolve(
            provider: .elevenLabs, model: "", voice: TTSCatalog.customVoiceSentinel, customVoiceID: "   ")
        #expect(resolved.voice == TTSCatalog.defaultVoice(for: .elevenLabs))
    }

    @Test("a plain ElevenLabs voice id passes through trimmed")
    func elevenLabsVoiceIDPassesThrough() {
        let resolved = TTSCatalog.resolve(
            provider: .elevenLabs, model: "eleven_v3", voice: "  21m00Tcm4TlvDq8ikWAM  ", customVoiceID: "")
        #expect(resolved.voice == "21m00Tcm4TlvDq8ikWAM")
        #expect(resolved.model == "eleven_v3")
    }

    @Test("the OpenRouter custom-voice sentinel resolves to the typed-in id")
    func openRouterCustomVoiceResolves() {
        let resolved = TTSCatalog.resolve(
            provider: .openRouter, model: "", voice: TTSCatalog.customVoiceSentinel, customVoiceID: "Wise_Woman")
        #expect(resolved.voice == "Wise_Woman")
        // An empty stored model falls back to a real OpenRouter model, never blank.
        #expect(resolved.model == TTSCatalog.defaultModel(for: .openRouter))
        #expect(!resolved.model.isEmpty)
    }

    @Test("an OpenRouter selection with an empty voice falls back to a real default voice")
    func openRouterEmptyVoiceFallsBack() {
        let resolved = TTSCatalog.resolve(provider: .openRouter, model: "", voice: "", customVoiceID: "")
        #expect(resolved.voice == TTSCatalog.defaultVoice(for: .openRouter))
        #expect(!resolved.voice.isEmpty)
    }

    @Test("OpenRouter keeps a custom (non-curated) model id and only falls back when empty")
    func openRouterCustomModelKept() {
        // OpenRouter routes any id, so a non-curated model is a deliberate custom entry, kept as-is.
        let custom = TTSCatalog.resolve(
            provider: .openRouter, model: "elevenlabs/eleven_v3", voice: "nova", customVoiceID: "")
        #expect(custom.model == "elevenlabs/eleven_v3")
        #expect(custom.voice == "nova")
        // An empty model still falls back to the curated default.
        let empty = TTSCatalog.resolve(provider: .openRouter, model: "", voice: "nova", customVoiceID: "")
        #expect(empty.model == TTSCatalog.openRouterModels[0].id)
    }

    @Test(
        "changing the OpenRouter model replaces a voice left over from another model",
        arguments: [
            ("minimax/speech-2.8-hd", "", "English_expressive_narrator"),
            ("minimax/speech-2.8-turbo", "eve", "English_expressive_narrator"),
            ("microsoft/mai-voice-2.1", "nova", "en-US-Harper:MAI-Voice-2.1"),
            ("x-ai/grok-voice-tts-1.0", "English_radiant_girl", "eve"),
            ("hexgrad/kokoro-82m", "marin", "af_heart"),
            ("elevenlabs/eleven-v4", "af_heart", "george"),
            ("vendor/typed-model", "af_heart", "alloy"),
            ("x-ai/grok-voice-tts-1.0", "rex", "rex"),
            ("minimax/speech-2.8-hd", "Wise_Woman", "Wise_Woman"),
            ("minimax/speech-2.8-hd", TTSCatalog.customVoiceSentinel, TTSCatalog.customVoiceSentinel),
        ])
    func openRouterModelChange(model: String, voice: String, expected: String) {
        #expect(TTSCatalog.openRouterVoiceAfterModelChange(voice, to: model) == expected)
    }

    @Test(
        "an OpenRouter request keeps every saved voice except the old defaults no listed model has",
        arguments: [
            ("vendor/typed-model", "af_heart", "af_heart"), ("vendor/typed-model", "marin", "marin"),
            ("vendor/typed-model", "", "alloy"), ("minimax/speech-2.8-hd", "Wise_Woman", "Wise_Woman"),
            ("minimax/speech-2.8-hd", "af_heart", "af_heart"),
            ("minimax/speech-2.8-hd", "alloy", "English_expressive_narrator"),
            ("hexgrad/kokoro-82m", "nova", "af_heart"),
        ])
    func openRouterRequestVoice(model: String, voice: String, expected: String) {
        let resolved = TTSCatalog.resolve(provider: .openRouter, model: model, voice: voice, customVoiceID: "")
        #expect(resolved.model == model)
        #expect(resolved.voice == expected)
    }

    @Test(
        "opening Voice settings repeatedly keeps a typed voice custom and every request sends it",
        arguments: [
            (TTSProviderKind.openRouter, "vendor/typed-model", "af_heart", TTSCatalog.customVoiceSentinel),
            (.openRouter, "vendor/typed-model", "af_heart", "af_heart"),
            (.openRouter, "minimax/speech-2.8-hd", "af_heart", TTSCatalog.customVoiceSentinel),
            (.openRouter, "minimax/speech-2.8-hd", "alloy", "alloy"),
            (.xai, "grok-tts", "nlbqfwie", TTSCatalog.customVoiceSentinel),
            (.elevenLabs, "eleven_v3", "21m00Tcm4TlvDq8ikWAM", TTSCatalog.customVoiceSentinel),
        ])
    func typedVoiceSurvivesSettings(provider: TTSProviderKind, model: String, typed: String, saved: String) {
        var stored = (model: model, voice: saved)
        for _ in 0..<3 {
            stored = TTSCatalog.settingsSelection(
                provider: provider, model: stored.model, voice: stored.voice, customVoiceID: typed)
            #expect(stored.model == model)
            #expect(stored.voice == TTSCatalog.customVoiceSentinel)
            let request = TTSCatalog.resolve(
                provider: provider, model: stored.model, voice: stored.voice, customVoiceID: typed)
            #expect(request.voice == typed)
        }
    }

    @Test("opening Voice settings keeps a picker voice even when the same id was typed before")
    func pickerVoiceStaysPickerVoice() {
        let stored = TTSCatalog.settingsSelection(
            provider: .openRouter, model: "hexgrad/kokoro-82m", voice: "af_heart", customVoiceID: "af_heart")
        #expect(stored.voice == "af_heart")
        let standard = TTSCatalog.settingsSelection(
            provider: .openai, model: "gpt-4o-mini-tts", voice: TTSCatalog.customVoiceSentinel, customVoiceID: "x")
        #expect(standard.voice == TTSCatalog.defaultVoice(for: .openai))
    }

    @Test("OpenRouter offers no speech model that rejects the MP3 its adapter requests")
    func openRouterModelsSupportMP3() {
        let ids = TTSCatalog.openRouterModels.map(\.id)
        #expect(ids.allSatisfy { !$0.hasPrefix("google/gemini") && !$0.hasPrefix("heygen/") })
    }

    @Test("a stale xAI model resets to the default")
    func xaiStaleModelResetsToDefault() {
        let resolved = TTSCatalog.resolve(
            provider: .xai, model: "gpt-4o-mini-tts", voice: "eve", customVoiceID: "")
        #expect(resolved.model == "grok-tts")
    }

    @Test("the xAI custom-voice sentinel resolves to the typed-in id")
    func xaiCustomVoiceSentinelResolves() {
        let resolved = TTSCatalog.resolve(
            provider: .xai, model: "", voice: TTSCatalog.customVoiceSentinel, customVoiceID: "nlbqfwie")
        #expect(resolved.voice == "nlbqfwie")
    }

    @Test("an empty xAI voice falls back to eve")
    func xaiEmptyVoiceFallsBack() {
        let resolved = TTSCatalog.resolve(provider: .xai, model: "", voice: "", customVoiceID: "")
        #expect(resolved.voice == "eve")
    }

    @Test("a stale cross-provider xAI voice resets to eve")
    func xaiStaleCrossProviderVoiceResetsToDefault() {
        let resolved = TTSCatalog.resolve(provider: .xai, model: "", voice: "marin", customVoiceID: "")
        #expect(resolved.voice == "eve")
    }

    @Test("a roster xAI voice survives untouched")
    func xaiRosterVoicePassesThrough() {
        let resolved = TTSCatalog.resolve(provider: .xai, model: "", voice: "rex", customVoiceID: "")
        #expect(resolved.voice == "rex")
    }

    @Test("an unset local selection resolves to the default engine and its first voice")
    func localEmptyVoiceFallsBack() {
        // An install predating the second on-device engine arrives with `ttsModel` empty, so this
        // is the upgrade path, not a hypothetical.
        let resolved = TTSCatalog.resolve(provider: .local, model: "", voice: "", customVoiceID: "")
        #expect(resolved.model == LocalTTSBackend.supertonic3.id)
        #expect(resolved.voice == TTSCatalog.defaultLocalVoice(for: .supertonic3))
        #expect(resolved.voice == "F1")
    }

    @Test("a local voice is validated against the selected engine, not the whole roster")
    func localVoiceValidation() {
        let valid = TTSCatalog.resolve(
            provider: .local, model: LocalTTSBackend.pocketTts.id, voice: "george", customVoiceID: "")
        #expect(valid.voice == "george")
        #expect(valid.model == LocalTTSBackend.pocketTts.id)

        let unknown = TTSCatalog.resolve(
            provider: .local, model: LocalTTSBackend.pocketTts.id, voice: "not_a_voice", customVoiceID: "")
        #expect(unknown.voice == "alba")
    }

    @Test("a voice belonging to another engine is dropped when the engine changes")
    func localVoiceDoesNotSurviveBackendSwitch() {
        // The three engines share no voice ids, so carrying "george" (PocketTTS) into Supertonic
        // would reach synthesis and fail there — it has to be caught at resolve.
        let resolved = TTSCatalog.resolve(
            provider: .local, model: LocalTTSBackend.supertonic3.id, voice: "george", customVoiceID: "")
        #expect(resolved.voice == "F1")
        #expect(resolved.model == LocalTTSBackend.supertonic3.id)
    }

    // Only the rejecting cases are asserted: a positive test would have to write a `.bin` into the
    // real Application Support directory, which is the app's own live data.
    @Test("a cloned-voice id is rejected unless it is well-formed and present")
    func clonedVoiceIDRejection() {
        #expect(ClonedVoiceStore.clonedVoiceURL(forID: "alba") == nil)  // a built-in voice
        #expect(ClonedVoiceStore.clonedVoiceURL(forID: "") == nil)
        #expect(ClonedVoiceStore.clonedVoiceURL(forID: "cloned:not-a-uuid") == nil)
        // Well-formed but absent — the blob was deleted out from under the setting.
        #expect(ClonedVoiceStore.clonedVoiceURL(forID: "cloned:\(UUID().uuidString)") == nil)
    }

    @Test("a stale cloned voice does not survive resolution")
    func clonedVoiceFallsBackWhenMissing() {
        let resolved = TTSCatalog.resolve(
            provider: .local, model: LocalTTSBackend.pocketTts.id,
            voice: "cloned:\(UUID().uuidString)", customVoiceID: "")
        #expect(resolved.voice == "alba")
    }

    @Test("an unrecognized local engine id falls back rather than resolving to nothing")
    func localUnknownBackendFallsBack() {
        let resolved = TTSCatalog.resolve(
            provider: .local, model: "not_an_engine", voice: "", customVoiceID: "")
        #expect(resolved.model == LocalTTSBackend.supertonic3.id)
        #expect(!resolved.voice.isEmpty)
    }

    @Test("neither on-device provider needs an API key")
    func onDeviceProvidersAreKeyless() {
        #expect(!TTSProviderKind.system.needsAPIKey)
        #expect(!TTSProviderKind.local.needsAPIKey)
        #expect(TTSProviderKind.openai.needsAPIKey)
    }

    @Test("voice instructions are supported only where the provider's wire protocol has a slot for them")
    func voiceInstructionCapability() {
        #expect(TTSProviderKind.openai.supportsVoiceInstructions)
        #expect(TTSProviderKind.google.supportsVoiceInstructions)
        #expect(!TTSProviderKind.system.supportsVoiceInstructions)
        #expect(!TTSProviderKind.local.supportsVoiceInstructions)
        #expect(!TTSProviderKind.elevenLabs.supportsVoiceInstructions)
        #expect(!TTSProviderKind.openRouter.supportsVoiceInstructions)
    }

    @Test("only system has no selectable models; local and the cloud providers do")
    func modelListsPerProvider() {
        // `.system` is the one provider with a single built-in engine and nothing to choose.
        // `.local` used to be the other; it now picks between the on-device engines.
        #expect(TTSCatalog.models(for: .system).isEmpty)
        #expect(!TTSCatalog.models(for: .local).isEmpty)
        #expect(!TTSCatalog.models(for: .openai).isEmpty)
        #expect(!TTSCatalog.models(for: .elevenLabs).isEmpty)
        #expect(!TTSCatalog.models(for: .google).isEmpty)
        #expect(!TTSCatalog.models(for: .openRouter).isEmpty)
    }

    @Test("PocketTTS exposes all 21 English voices")
    func localVoiceRoster() {
        let voices = TTSCatalog.localVoices(for: .pocketTts)
        #expect(voices.count == 21)
        #expect(voices.contains { $0.id == "peter_yearsley" && $0.displayName == "Peter Yearsley" })
    }

    @Test("Supertonic exposes its ten built-in styles under readable names")
    func supertonicVoiceRoster() {
        let voices = TTSCatalog.localVoices(for: .supertonic3)
        #expect(voices.count == 10)
        #expect(voices.contains { $0.id == "F1" && $0.displayName == "Female 1" })
        #expect(voices.contains { $0.id == "M5" && $0.displayName == "Male 5" })
    }

    // Kokoro's roster is deliberately not asserted: it is read off disk and is empty until the
    // engine is downloaded, so any count here would encode the runner's cache state.

    @Test("every on-device engine is offered with a size and a trade-off note")
    func localModelRoster() {
        let models = TTSCatalog.models(for: .local)
        #expect(models.count == LocalTTSBackend.allCases.count)
        #expect(models.allSatisfy { $0.note?.isEmpty == false })
        #expect(models.first?.id == LocalTTSBackend.supertonic3.id)  // default leads the list
    }
}

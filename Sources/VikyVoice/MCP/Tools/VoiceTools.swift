import Foundation
import MCP

// The `voice` group: the always-on `speak` tool and its settings→selection/description helpers.
// This group is unconditionally enabled while the server runs and is the one write the approval
// gate exempts (speech is audible, queued, and the whole point of the connection).

extension MCPToolCatalog {
    /// `speak`'s text cap. WhisperKit-style providers and the cloud TTS endpoints all tolerate far
    /// more, but a reply longer than this is almost always a mistake, not a spoken message.
    static let maxSpeakCharacters = 4000

    @MainActor
    static func speakTool(
        defaults: UserDefaults, speech: @escaping @MainActor () -> SpeechCoordinator?
    ) -> MCPTool {
        MCPTool(
            name: "speak",
            group: .voice,
            tier: .write,
            annotations: annotations(for: .write),
            inputSchema: [
                "type": "object",
                "properties": [
                    "text": ["type": "string", "description": "The text to speak aloud."]
                ],
                "required": ["text"],
            ],
            describe: { instructions in speakDescription(responseInstructions: instructions) },
            run: { args in
                guard let text = stringArg(args, "text") else {
                    return failure("Missing required 'text' argument.")
                }
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    return failure("'text' is empty — there is nothing to speak.")
                }
                guard text.count <= maxSpeakCharacters else {
                    return failure(
                        "Text is \(text.count) characters, over the \(maxSpeakCharacters)-character limit. Send a shorter message."
                    )
                }
                guard let coordinator = speech() else { return failure("App state is unavailable.") }
                let selection = await loadResolvedSpeakSelection(defaults: defaults)
                let instructions = defaults.setting(
                    SettingsKeys.ttsVoiceInstructions, default: SettingsDefaults.ttsVoiceInstructions)
                // `.enqueue`: append behind any current/queued speech and return at once. It never cuts
                // off a reply already playing, and reports whether this one plays now or its position.
                // Pass the connecting client's advertised name (the same seam approvals use) so the
                // widget/menu can label who is speaking. A synthesis/playback failure can't be returned
                // here (enqueue doesn't wait for the round-trip) — the speech coordinator surfaces it to the
                // user as a notification instead.
                let result = try await coordinator.speak(
                    selection: selection, instructions: instructions, text: text,
                    sourceLabel: MCPServerController.shared.lastClientName, mode: .enqueue)
                switch result {
                case .playing:
                    return json(["status": "playing"])
                case .queued(let position):
                    return json(SpeakQueuedStatus(status: "queued", position: position))
                case .queueFull:
                    return failure(
                        "The speech queue is full — wait for the queued replies to finish before speaking more.")
                }
            }
        )
    }

    /// The pure settings→selection resolution behind `speak`: reads the Voice-pane provider/model/voice
    /// from `defaults` and normalizes them through `TTSCatalog.resolve`, with no playback side effects,
    /// so a test can drive provider/model/voice resolution against a private suite.
    static func resolveSpeakSelection(
        defaults: UserDefaults,
        systemVoiceIDs: [String]? = nil,
        kokoroVoiceIDs: [String]? = nil,
        clonedVoiceIDs: Set<String>? = nil
    ) -> ResolvedTTSSelection {
        let providerRaw = defaults.setting(SettingsKeys.ttsProvider, default: SettingsDefaults.ttsProvider.rawValue)
        let provider = TTSProviderKind(rawValue: providerRaw) ?? SettingsDefaults.ttsProvider
        let model = defaults.setting(SettingsKeys.ttsModel, default: SettingsDefaults.ttsModel)
        let voice = defaults.setting(SettingsKeys.ttsVoice, default: SettingsDefaults.ttsVoice)
        let customVoiceID = defaults.setting(SettingsKeys.ttsCustomVoiceID, default: SettingsDefaults.ttsCustomVoiceID)
        if let systemVoiceIDs {
            return TTSCatalog.resolve(
                provider: provider, model: model, voice: voice, customVoiceID: customVoiceID,
                systemVoiceIDs: systemVoiceIDs, kokoroVoiceIDs: kokoroVoiceIDs, clonedVoiceIDs: clonedVoiceIDs)
        }
        return TTSCatalog.resolve(
            provider: provider, model: model, voice: voice, customVoiceID: customVoiceID,
            kokoroVoiceIDs: kokoroVoiceIDs, clonedVoiceIDs: clonedVoiceIDs)
    }

    @MainActor
    static func loadResolvedSpeakSelection(defaults: UserDefaults) async -> ResolvedTTSSelection {
        let providerRaw = defaults.setting(SettingsKeys.ttsProvider, default: SettingsDefaults.ttsProvider.rawValue)
        let provider = TTSProviderKind(rawValue: providerRaw) ?? SettingsDefaults.ttsProvider
        let model = defaults.setting(SettingsKeys.ttsModel, default: SettingsDefaults.ttsModel)
        let voice = defaults.setting(SettingsKeys.ttsVoice, default: SettingsDefaults.ttsVoice)
        let customVoiceID = defaults.setting(SettingsKeys.ttsCustomVoiceID, default: SettingsDefaults.ttsCustomVoiceID)
        switch provider {
        case .system:
            let systemIDs = await TTSCatalog.loadSystemVoices().map(\.id)
            return TTSCatalog.resolve(
                provider: provider, model: model, voice: voice, customVoiceID: customVoiceID,
                systemVoiceIDs: systemIDs)
        case .local:
            let backend = LocalTTSBackend(rawValue: model) ?? .supertonic3
            if backend == .kokoro {
                let kokoroIDs = await TTSCatalog.loadKokoroVoices().map(\.id)
                return TTSCatalog.resolve(
                    provider: provider, model: model, voice: voice, customVoiceID: customVoiceID,
                    kokoroVoiceIDs: kokoroIDs)
            }
            if backend == .pocketTts {
                let clonedURL = await Task.detached(priority: .userInitiated) {
                    ClonedVoiceStore.clonedVoiceURL(forID: voice)
                }.value
                let clonedIDs: Set<String> = clonedURL != nil ? [voice] : []
                let resolved = TTSCatalog.resolve(
                    provider: provider, model: model, voice: voice, customVoiceID: customVoiceID,
                    clonedVoiceIDs: clonedIDs)
                return ResolvedTTSSelection(
                    provider: resolved.provider, model: resolved.model, voice: resolved.voice,
                    languageHint: resolved.languageHint, clonedVoiceURL: clonedURL)
            }
            return TTSCatalog.resolve(
                provider: provider, model: model, voice: voice, customVoiceID: customVoiceID)
        default:
            return TTSCatalog.resolve(
                provider: provider, model: model, voice: voice, customVoiceID: customVoiceID)
        }
    }

    /// The `speak` description names the audible side effect, states the cap, and — when the user has
    /// authored response instructions — threads them in verbatim so every client that lists the tool
    /// sees them, cached or fresh.
    static func speakDescription(responseInstructions: String) -> String {
        var text =
            "Play the given text aloud as speech through the speakers on the user's Mac. Use this to reply to the user by voice. Text is capped at \(maxSpeakCharacters) characters."
        if !responseInstructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            text +=
                " IMPORTANT — the user requires: \(responseInstructions). Follow them for every reply you send here."
        }
        return text
    }
}

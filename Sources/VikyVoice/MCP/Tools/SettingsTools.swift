import Foundation
import MCP

// The `settings` group: `get_settings` (the non-sensitive allowlist echo) and `set_transcription`
// (validate-then-commit provider/model/language/context/vocabulary changes). The cloud-provider
// parsing helpers stay private here — no other group touches the STT provider catalog.

extension MCPToolCatalog {
    static func getSettingsTool(appState: AppState?) -> MCPTool {
        MCPTool(
            name: "get_settings",
            group: .settings,
            tier: .read,
            annotations: annotations(for: .read),
            inputSchema: ["type": "object", "properties": [:]],
            describe: { _ in
                "Return the user's current non-sensitive Viky Voice settings: transcription provider/model/language, context, vocabulary, the active transformation preset, and voice output. Never includes API keys."
            },
            run: { [weak appState] _ in
                await appState?.store.whenLoaded()
                return json(SettingsSnapshot.current(activeTransformation: appState?.store.activeTransformation?.name))
            }
        )
    }

    @MainActor
    static func setTranscriptionTool(appState: AppState?, defaults: UserDefaults) -> MCPTool {
        MCPTool(
            name: "set_transcription",
            group: .settings,
            tier: .write,
            annotations: annotations(for: .write),
            inputSchema: [
                "type": "object",
                "properties": [
                    "provider": [
                        "type": "string",
                        "description": "One of: \(catalogProviderNames).",
                    ],
                    "model": [
                        "type": "string",
                        "description": "A model id for the provider; invalid ids fall back to its default.",
                    ],
                    "language": ["type": "string", "description": "A language hint, e.g. en, ru, uk, or auto."],
                    "context": [
                        "type": "string", "description": "Free-text context prompt biasing the transcription.",
                    ],
                    "vocabulary": ["type": "string", "description": "Comma- or newline-separated vocabulary terms."],
                ],
            ],
            describe: { _ in
                "Change the transcription settings. Providers are limited to the cloud catalog (\(catalogProviderNames)); the Custom and Local providers are configurable only in the app. Returns the resulting settings."
            },
            approvalSummary: { args in
                if let providerRaw = stringArg(args, "provider"), case .ok(let parsed) = parseSTTProvider(providerRaw) {
                    return "set the transcription provider to \(parsed.label)"
                }
                return "change the transcription settings"
            },
            run: { [weak appState] args in
                let currentProvider =
                    STTProviderKind(
                        rawValue: defaults.setting(
                            SettingsKeys.sttProvider, default: SettingsDefaults.sttProvider.rawValue))
                    ?? SettingsDefaults.sttProvider

                // Validate every argument into a prospective value first; commit to UserDefaults only
                // once all of them pass, so an invalid later argument (e.g. a bad language) can never
                // leave an earlier one (e.g. the provider) half-applied.
                let effectiveProvider: STTProviderKind
                let commitProvider: Bool
                if let providerRaw = stringArg(args, "provider") {
                    switch parseSTTProvider(providerRaw) {
                    case .ok(let parsed):
                        effectiveProvider = parsed
                        commitProvider = true
                    case .invalid(let message):
                        return failure(message)
                    }
                } else {
                    effectiveProvider = currentProvider
                    commitProvider = false
                }

                let requestedModel = stringArg(args, "model")
                guard requestedModel == nil || catalogProviders.contains(effectiveProvider) else {
                    return failure(
                        "The \(effectiveProvider.label) provider's model is configurable only in the Viky Voice app, not over MCP. Pass 'provider' to switch to one of: \(catalogProviderNames)."
                    )
                }

                var prospectiveLanguage: String?
                if let languageRaw = stringArg(args, "language") {
                    guard let language = LanguageHint(rawValue: languageRaw.lowercased()) else {
                        let valid = LanguageHint.allCases.map(\.rawValue).joined(separator: ", ")
                        return failure("Unknown language '\(languageRaw)'. Valid languages: \(valid).")
                    }
                    prospectiveLanguage = language.rawValue
                }

                // Everything validated — commit through the same selection writer as Settings and
                // onboarding. An omitted model on a provider switch gets that provider's default;
                // a non-empty OpenRouter id is retained even when it is outside the curated roster.
                if commitProvider || requestedModel != nil {
                    if let appState {
                        _ = appState.commitTranscriptionSelection(
                            provider: effectiveProvider, model: requestedModel)
                    } else {
                        _ = AppState.commitTranscriptionSelection(
                            provider: effectiveProvider, model: requestedModel, defaults: defaults)
                    }
                }
                if let prospectiveLanguage { defaults.set(prospectiveLanguage, forKey: SettingsKeys.languageHint) }
                if let context = stringArg(args, "context") {
                    defaults.set(context, forKey: SettingsKeys.sttContextPrompt)
                }
                if let vocabulary = stringArg(args, "vocabulary") {
                    SharedVocabulary.write(vocabulary, in: defaults)
                }

                // An engine that can't honor the committed hint drops it silently, so tell the
                // agent. Same derivation as the Settings pane (`droppedLanguageNote`), so the two
                // always say the same thing about the same setting.
                let committedLanguage =
                    LanguageHint(
                        rawValue: defaults.setting(
                            SettingsKeys.languageHint, default: SettingsDefaults.languageHint.rawValue))
                    ?? SettingsDefaults.languageHint
                let committedModel = defaults.setting(
                    SettingsKeys.sttModel, default: SettingsDefaults.sttModel)
                let note = effectiveProvider.droppedLanguageNote(
                    for: committedLanguage, model: committedModel)

                await appState?.store.whenLoaded()
                return json(
                    SettingsSnapshot.current(
                        defaults: defaults, activeTransformation: appState?.store.activeTransformation?.name, note: note
                    ))
            }
        )
    }

    // MARK: - Provider parsing

    private static let catalogProviders: [STTProviderKind] = [
        .groq, .openai, .elevenLabs, .mistral, .fireworks, .xai, .openRouter,
    ]

    /// The provider names quoted in `set_transcription`'s schema, its prose, and its error text.
    /// Derived rather than hand-written — those three used to be separate literals and drifted
    /// from `catalogProviders` as soon as it changed. Lowercased to keep the documented spelling
    /// (`elevenlabs`, not the enum's `elevenLabs`); `parseSTTProvider` matches case-insensitively.
    private static var catalogProviderNames: String {
        catalogProviders.map { $0.rawValue.lowercased() }.joined(separator: ", ")
    }

    private enum ProviderParse {
        case ok(STTProviderKind)
        case invalid(String)
    }

    /// Parses a `set_transcription` provider argument, tolerating case (the enum's raw value for
    /// ElevenLabs is `elevenLabs`, but the documented value is `elevenlabs`). Custom/Local are
    /// rejected with a UI-only explanation; anything else lists the valid providers.
    private static func parseSTTProvider(_ raw: String) -> ProviderParse {
        let lower = raw.lowercased()
        if let match = catalogProviders.first(where: { $0.rawValue.lowercased() == lower }) {
            return .ok(match)
        }
        if lower == "custom" || lower == "local" {
            return .invalid("Provider '\(raw)' is configurable only in the Viky Voice app, not over MCP.")
        }
        return .invalid("Unknown provider '\(raw)'. Valid providers: \(catalogProviderNames).")
    }
}

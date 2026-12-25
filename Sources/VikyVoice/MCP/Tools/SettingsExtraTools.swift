import Foundation
import MCP

extension AppearanceMode {
    var mcpName: String {
        switch self {
        case .light: "light"
        case .dark: "dark"
        case .system: "auto"
        }
    }

    static func parseMCP(_ raw: String) -> AppearanceMode? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "light": .light
        case "dark": .dark
        case "auto", "system": .system
        default: nil
        }
    }
}

extension WidgetStyle {
    var mcpName: String {
        switch self {
        case .fluid: "fluid"
        case .matrix: "matrix"
        case .voiceBars: "voice_bars"
        case .voiceWave: "voice_wave"
        case .ember: "ember"
        }
    }

    static func parseMCP(_ raw: String) -> WidgetStyle? {
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch normalized {
        case "fluid", "pulse": return .fluid
        case "matrix": return .matrix
        case "voice_bars", "voicebars", "voice bars", "verticalequalizer": return .voiceBars
        case "voice_wave", "voicewave", "voice wave", "equalizer": return .voiceWave
        case "ember": return .ember
        default: return nil
        }
    }
}

extension MCPToolCatalog {
    @MainActor
    static func listVoicesTool(defaults: UserDefaults) -> MCPTool {
        MCPTool(
            name: "list_voices",
            group: .settings,
            tier: .read,
            annotations: annotations(for: .read),
            inputSchema: [
                "type": "object",
                "properties": [
                    "provider": [
                        "type": "string",
                        "description":
                            "Optional speech provider (\(ttsProviderNames)). Defaults to the currently selected provider.",
                    ],
                    "model": [
                        "type": "string",
                        "description":
                            "Optional model id for providers whose voice list depends on the model (openai, openrouter, local).",
                    ],
                ],
            ],
            describe: { _ in
                "List available speech voices for the current or requested TTS provider and model, including cloned local voices for PocketTTS."
            },
            run: { args in
                let currentTTS = await loadResolvedSpeakSelection(defaults: defaults)
                let provider: TTSProviderKind
                if let rawValue = args["provider"] {
                    guard let raw = rawValue.stringValue else {
                        return failure("'provider' must be a string. Valid providers: \(ttsProviderNames).")
                    }
                    guard let parsed = parseTTSProvider(raw) else {
                        return failure("Unknown provider '\(raw)'. Valid providers: \(ttsProviderNames).")
                    }
                    provider = parsed
                } else {
                    provider = currentTTS.provider
                }

                let requestedModel: String?
                if let rawValue = args["model"] {
                    guard let raw = rawValue.stringValue else {
                        return failure("'model' must be a string.")
                    }
                    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    requestedModel = trimmed.isEmpty ? nil : trimmed
                } else {
                    requestedModel = nil
                }

                let model: String
                if let requestedModel {
                    if let modelError = validateTTSModel(requestedModel, for: provider) {
                        return failure(modelError)
                    }
                    model = requestedModel
                } else if provider == currentTTS.provider {
                    model = currentTTS.model
                } else {
                    model = TTSCatalog.defaultModel(for: provider)
                }

                let result = await buildVoiceList(provider: provider, model: model, currentTTS: currentTTS)
                return json(result)
            }
        )
    }

    @MainActor
    static func setVoiceTool(appState: AppState?, defaults: UserDefaults) -> MCPTool {
        MCPTool(
            name: "set_voice",
            group: .settings,
            tier: .write,
            annotations: annotations(for: .write),
            inputSchema: [
                "type": "object",
                "properties": [
                    "provider": [
                        "type": "string",
                        "description": "Speech provider: \(ttsProviderNames).",
                    ],
                    "model": [
                        "type": "string",
                        "description": "Model id for the provider (not used by system).",
                    ],
                    "voice": [
                        "type": "string",
                        "description": "Voice id from list_voices (empty string selects System Default for system).",
                    ],
                    "instructions": [
                        "type": "string",
                        "description": "Voice style or delivery instructions (used by openai and google).",
                    ],
                ],
            ],
            describe: { _ in
                "Change the text-to-speech provider, model, voice, or voice style instructions. Validates every field before applying changes and returns the updated settings."
            },
            prepare: { [weak appState] args in
                let preparedTTS = await loadResolvedSpeakSelection(defaults: defaults)
                let summary: String
                if let raw = stringArg(args, "provider"), let parsed = parseTTSProvider(raw) {
                    summary = "set the speech provider to \(parsed.label)"
                } else if let voice = stringArg(args, "voice"), !voice.isEmpty {
                    summary = "set the speech voice to \"\(voice)\""
                } else {
                    summary = "change the voice settings"
                }
                return MCPPreparedAction.staged(
                    summary: summary,
                    gather: { [weak appState] in
                        await appState?.store.whenLoaded()
                        let requestedProvider = stringArg(args, "provider").flatMap(parseTTSProvider)
                        let targetProvider = requestedProvider ?? preparedTTS.provider
                        let requestedModel = stringArg(args, "model")?
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        let targetModel: String
                        if let requestedModel, !requestedModel.isEmpty {
                            targetModel = requestedModel
                        } else if targetProvider != preparedTTS.provider {
                            targetModel = TTSCatalog.defaultModel(for: targetProvider)
                        } else {
                            targetModel = preparedTTS.model
                        }
                        let needsSystem = targetProvider == .system || preparedTTS.provider == .system
                        let needsKokoro =
                            (targetProvider == .local && targetModel == LocalTTSBackend.kokoro.id)
                            || (preparedTTS.provider == .local && preparedTTS.model == LocalTTSBackend.kokoro.id)
                        let systemVoices = needsSystem ? await TTSCatalog.loadSystemVoices() : nil
                        let kokoroVoices = needsKokoro ? await TTSCatalog.loadKokoroVoices() : nil
                        let requestedVoice = stringArg(args, "voice")?
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        var clonedVoiceIDs = Set(ClonedVoiceStore.shared.voices.map(\.voiceID))
                        if targetProvider == .local, targetModel == LocalTTSBackend.pocketTts.id {
                            let candidateVoice =
                                requestedVoice
                                ?? defaults.setting(SettingsKeys.ttsVoice, default: SettingsDefaults.ttsVoice)
                            if !candidateVoice.isEmpty {
                                let existsOnDisk = await Task.detached(priority: .userInitiated) {
                                    ClonedVoiceStore.clonedVoiceURL(forID: candidateVoice) != nil
                                }.value
                                if existsOnDisk {
                                    clonedVoiceIDs.insert(candidateVoice)
                                } else {
                                    clonedVoiceIDs.remove(candidateVoice)
                                }
                            }
                        }
                        return SetVoiceGathered(
                            systemVoices: systemVoices,
                            kokoroVoices: kokoroVoices,
                            clonedVoiceIDs: clonedVoiceIDs)
                    }
                ) { [weak appState] gathered in
                    let hasProvider = args["provider"] != nil
                    let hasModel = args["model"] != nil
                    let hasVoice = args["voice"] != nil
                    let hasInstructions = args["instructions"] != nil
                    guard hasProvider || hasModel || hasVoice || hasInstructions else {
                        return failure("Provide at least one of 'provider', 'model', 'voice', or 'instructions'.")
                    }

                    let currentProviderRaw = defaults.setting(
                        SettingsKeys.ttsProvider, default: SettingsDefaults.ttsProvider.rawValue)
                    let currentProvider = TTSProviderKind(rawValue: currentProviderRaw) ?? SettingsDefaults.ttsProvider
                    if !hasProvider, currentProvider != preparedTTS.provider {
                        return failure("Speech provider changed while approval was pending. Retry the request.")
                    }
                    if gathered.kokoroVoices == nil, currentProvider == .local,
                        defaults.setting(SettingsKeys.ttsModel, default: SettingsDefaults.ttsModel)
                            == LocalTTSBackend.kokoro.id
                    {
                        return failure("Speech model changed while approval was pending. Retry the request.")
                    }

                    let systemVoiceIDs = gathered.systemVoices?.map(\.id)
                    let kokoroVoiceIDs = gathered.kokoroVoices?.map(\.id)
                    let currentTTS = resolveSpeakSelection(
                        defaults: defaults,
                        systemVoiceIDs: systemVoiceIDs ?? [],
                        kokoroVoiceIDs: kokoroVoiceIDs,
                        clonedVoiceIDs: gathered.clonedVoiceIDs)
                    if !hasProvider, !hasModel, hasVoice, currentTTS.model != preparedTTS.model {
                        return failure("Speech model changed while approval was pending. Retry the request.")
                    }

                    let effectiveProvider: TTSProviderKind
                    if hasProvider {
                        guard let raw = stringArg(args, "provider") else {
                            return failure("'provider' must be a string. Valid providers: \(ttsProviderNames).")
                        }
                        guard let parsed = parseTTSProvider(raw) else {
                            return failure("Unknown provider '\(raw)'. Valid providers: \(ttsProviderNames).")
                        }
                        effectiveProvider = parsed
                    } else {
                        effectiveProvider = currentTTS.provider
                    }

                    let providerChanged = effectiveProvider != currentTTS.provider
                    let effectiveModel: String
                    if hasModel {
                        guard let raw = stringArg(args, "model") else {
                            return failure("'model' must be a string.")
                        }
                        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                        if effectiveProvider == .system {
                            guard trimmed.isEmpty else {
                                return failure("Provider 'system' does not take a model id. Omit 'model'.")
                            }
                            effectiveModel = ""
                        } else {
                            if let modelError = validateTTSModel(trimmed, for: effectiveProvider) {
                                return failure(modelError)
                            }
                            effectiveModel = trimmed
                        }
                    } else if providerChanged {
                        effectiveModel = TTSCatalog.defaultModel(for: effectiveProvider)
                    } else {
                        effectiveModel = currentTTS.model
                    }

                    var storedVoice: String?
                    var storedCustomVoiceID: String?
                    if hasVoice {
                        guard let raw = stringArg(args, "voice") else {
                            return failure("'voice' must be a string.")
                        }
                        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                        switch validateAndMapTTSVoice(
                            trimmed,
                            provider: effectiveProvider,
                            model: effectiveModel,
                            systemVoices: gathered.systemVoices ?? [],
                            kokoroVoices: gathered.kokoroVoices ?? [],
                            clonedVoiceIDs: gathered.clonedVoiceIDs)
                        {
                        case .valid(let voiceValue, let customValue):
                            storedVoice = voiceValue
                            storedCustomVoiceID = customValue
                        case .invalid(let message):
                            return failure(message)
                        }
                    } else if providerChanged || effectiveModel != currentTTS.model {
                        let existingVoice = defaults.setting(SettingsKeys.ttsVoice, default: SettingsDefaults.ttsVoice)
                        let existingCustom = defaults.setting(
                            SettingsKeys.ttsCustomVoiceID, default: SettingsDefaults.ttsCustomVoiceID)
                        if effectiveProvider == .openRouter, !providerChanged {
                            storedVoice = TTSCatalog.openRouterVoiceAfterModelChange(existingVoice, to: effectiveModel)
                        } else {
                            let normalized = TTSCatalog.settingsSelection(
                                provider: effectiveProvider,
                                model: effectiveModel,
                                voice: providerChanged ? "" : existingVoice,
                                customVoiceID: providerChanged ? "" : existingCustom,
                                systemVoiceIDs: systemVoiceIDs ?? [],
                                kokoroVoiceIDs: kokoroVoiceIDs,
                                clonedVoiceIDs: gathered.clonedVoiceIDs)
                            storedVoice = normalized.voice
                        }
                    }

                    let instructionsValue: String?
                    if hasInstructions {
                        guard let raw = stringArg(args, "instructions") else {
                            return failure("'instructions' must be a string.")
                        }
                        instructionsValue = raw
                    } else {
                        instructionsValue = nil
                    }

                    defaults.set(effectiveProvider.rawValue, forKey: SettingsKeys.ttsProvider)
                    defaults.set(effectiveModel, forKey: SettingsKeys.ttsModel)
                    if let storedVoice {
                        defaults.set(storedVoice, forKey: SettingsKeys.ttsVoice)
                    }
                    if let storedCustomVoiceID {
                        defaults.set(storedCustomVoiceID, forKey: SettingsKeys.ttsCustomVoiceID)
                    }
                    if let instructionsValue {
                        defaults.set(instructionsValue, forKey: SettingsKeys.ttsVoiceInstructions)
                    }

                    var note: String?
                    if let instructionsValue,
                        !instructionsValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                        !effectiveProvider.supportsVoiceInstructions
                    {
                        note =
                            "\(effectiveProvider.label) does not use voice instructions; saved for providers that support them (openai, google)."
                    }

                    let finalTTS = resolveSpeakSelection(
                        defaults: defaults,
                        systemVoiceIDs: systemVoiceIDs ?? [],
                        kokoroVoiceIDs: kokoroVoiceIDs,
                        clonedVoiceIDs: gathered.clonedVoiceIDs)
                    return json(
                        SettingsSnapshot.current(
                            defaults: defaults,
                            activeTransformation: appState?.store.activeTransformation?.name,
                            note: note,
                            resolvedTTS: finalTTS))
                }
            }
        )
    }

    @MainActor
    static func setAppearanceTool(
        appState: AppState?,
        defaults: UserDefaults,
        applyAppearance: @escaping @MainActor (_ mode: AppearanceMode?, _ styleChanged: Bool) -> Void
    ) -> MCPTool {
        MCPTool(
            name: "set_appearance",
            group: .settings,
            tier: .write,
            annotations: annotations(for: .write),
            inputSchema: [
                "type": "object",
                "properties": [
                    "theme": [
                        "type": "string",
                        "description": "App theme: \"folio\" or \"prism\".",
                    ],
                    "colors": [
                        "type": "string",
                        "description":
                            "Color set for the active theme. Folio: lilac, herbarium, carbon, quince. Prism: dusk, lagoon, flare, laser.",
                    ],
                    "mode": [
                        "type": "string",
                        "description": "Appearance mode: \"light\", \"dark\", or \"auto\".",
                    ],
                    "widget_style": [
                        "type": "string",
                        "description": "Widget animation: fluid, matrix, voice_bars, voice_wave, or ember.",
                    ],
                ],
            ],
            describe: { _ in
                "Change Viky Voice's theme, color set, light/dark/auto mode, or floating widget animation. Updates open windows and the widget immediately."
            },
            prepare: { [weak appState] args in
                let preparedTheme =
                    defaults.string(forKey: SettingsKeys.appTheme).flatMap(AppTheme.init(rawValue:))
                    ?? SettingsDefaults.appTheme
                var parts: [String] = []
                if let theme = stringArg(args, "theme"), let parsed = AppTheme(rawValue: theme.lowercased()) {
                    parts.append("theme \(parsed.label)")
                }
                if let colors = stringArg(args, "colors"), let parsed = ThemeColors(rawValue: colors.lowercased()) {
                    parts.append("colors \(parsed.label)")
                }
                if let mode = stringArg(args, "mode"), let parsed = AppearanceMode.parseMCP(mode) {
                    parts.append("\(parsed.label.lowercased()) mode")
                }
                if let style = stringArg(args, "widget_style"), let parsed = WidgetStyle.parseMCP(style) {
                    parts.append("\(parsed.label) widget")
                }
                let summary =
                    parts.isEmpty
                    ? "change the appearance settings" : "set appearance to \(parts.joined(separator: ", "))"
                return MCPPreparedAction.staged(
                    summary: summary,
                    gather: { [weak appState] in
                        await appState?.store.whenLoaded()
                        return await loadResolvedSpeakSelection(defaults: defaults)
                    }
                ) { [weak appState] resolvedTTS in
                    let hasTheme = args["theme"] != nil
                    let hasColors = args["colors"] != nil
                    let hasMode = args["mode"] != nil
                    let hasWidgetStyle = args["widget_style"] != nil
                    guard hasTheme || hasColors || hasMode || hasWidgetStyle else {
                        return failure("Provide at least one of 'theme', 'colors', 'mode', or 'widget_style'.")
                    }

                    let currentTheme =
                        defaults.string(forKey: SettingsKeys.appTheme).flatMap(AppTheme.init(rawValue:))
                        ?? SettingsDefaults.appTheme
                    if !hasTheme, hasColors, currentTheme != preparedTheme {
                        return failure("The app theme changed while approval was pending. Retry the request.")
                    }
                    let parsedTheme: AppTheme?
                    if hasTheme {
                        guard let raw = stringArg(args, "theme") else {
                            return failure("'theme' must be a string. Valid themes: folio, prism.")
                        }
                        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                        guard let matched = AppTheme(rawValue: lower) else {
                            let valid = AppTheme.allCases.map(\.rawValue).joined(separator: ", ")
                            return failure("Unknown theme '\(raw)'. Valid themes: \(valid).")
                        }
                        parsedTheme = matched
                    } else {
                        parsedTheme = nil
                    }
                    let effectiveTheme = parsedTheme ?? currentTheme

                    let parsedColors: ThemeColors?
                    if hasColors {
                        guard let raw = stringArg(args, "colors") else {
                            let valid = effectiveTheme.colorOptions.map(\.rawValue).joined(separator: ", ")
                            return failure(
                                "'colors' must be a string. Valid colors for \(effectiveTheme.rawValue): \(valid).")
                        }
                        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                        guard let matched = ThemeColors(rawValue: lower) else {
                            let valid = effectiveTheme.colorOptions.map(\.rawValue).joined(separator: ", ")
                            return failure(
                                "Unknown color set '\(raw)'. Valid colors for \(effectiveTheme.rawValue): \(valid).")
                        }
                        guard matched.theme == effectiveTheme else {
                            let valid = effectiveTheme.colorOptions.map(\.rawValue).joined(separator: ", ")
                            return failure(
                                "Color set '\(matched.rawValue)' belongs to theme '\(matched.theme.rawValue)', not '\(effectiveTheme.rawValue)'. Valid colors for \(effectiveTheme.rawValue): \(valid)."
                            )
                        }
                        parsedColors = matched
                    } else {
                        parsedColors = nil
                    }

                    let parsedMode: AppearanceMode?
                    if hasMode {
                        guard let raw = stringArg(args, "mode") else {
                            return failure("'mode' must be a string: light, dark, or auto.")
                        }
                        guard let matched = AppearanceMode.parseMCP(raw) else {
                            return failure("Unknown appearance mode '\(raw)'. Valid modes: light, dark, auto.")
                        }
                        parsedMode = matched
                    } else {
                        parsedMode = nil
                    }

                    let parsedWidgetStyle: WidgetStyle?
                    if hasWidgetStyle {
                        guard let raw = stringArg(args, "widget_style") else {
                            let valid = WidgetStyle.allCases.map(\.mcpName).joined(separator: ", ")
                            return failure("'widget_style' must be a string. Valid styles: \(valid).")
                        }
                        guard let matched = WidgetStyle.parseMCP(raw) else {
                            let valid = WidgetStyle.allCases.map(\.mcpName).joined(separator: ", ")
                            return failure("Unknown widget style '\(raw)'. Valid styles: \(valid).")
                        }
                        parsedWidgetStyle = matched
                    } else {
                        parsedWidgetStyle = nil
                    }

                    if let parsedTheme {
                        defaults.set(parsedTheme.rawValue, forKey: SettingsKeys.appTheme)
                    }
                    if let parsedColors {
                        defaults.set(parsedColors.rawValue, forKey: effectiveTheme.colorsKey)
                    }
                    if let parsedMode {
                        defaults.set(parsedMode.rawValue, forKey: SettingsKeys.appearanceMode)
                    }
                    if let parsedWidgetStyle {
                        defaults.set(parsedWidgetStyle.rawValue, forKey: SettingsKeys.widgetStyle)
                    }

                    let effectiveMode =
                        parsedMode
                        ?? defaults.string(forKey: SettingsKeys.appearanceMode).flatMap(AppearanceMode.init(rawValue:))
                        ?? SettingsDefaults.appearanceMode
                    let needsThemeRefresh = parsedTheme != nil || parsedColors != nil || parsedMode != nil
                    applyAppearance(needsThemeRefresh ? effectiveMode : nil, parsedWidgetStyle != nil)

                    return json(
                        SettingsSnapshot.current(
                            defaults: defaults,
                            activeTransformation: appState?.store.activeTransformation?.name,
                            resolvedTTS: resolvedTTS))
                }
            }
        )
    }

    @MainActor
    static func addVocabularyTool(defaults: UserDefaults) -> MCPTool {
        MCPTool(
            name: "add_vocabulary",
            group: .settings,
            tier: .write,
            annotations: annotations(for: .write),
            inputSchema: [
                "type": "object",
                "properties": [
                    "term": [
                        "type": "string",
                        "description":
                            "A single vocabulary term (name, acronym, or jargon) without commas or line breaks.",
                    ]
                ],
                "required": ["term"],
            ],
            describe: { _ in
                "Add a single term to the shared vocabulary used by dictation and meetings."
            },
            prepare: { args in
                let term = stringArg(args, "term")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let summary = term.isEmpty ? "add a vocabulary term" : "add \"\(term)\" to vocabulary"
                return MCPPreparedAction(summary: summary) {
                    guard case .valid(let term) = parseSingleVocabularyTerm(args) else {
                        if case .invalid(let message) = parseSingleVocabularyTerm(args) { return failure(message) }
                        return failure("'term' must be a single non-empty vocabulary term.")
                    }
                    var terms = VocabularyTerms.parse(SharedVocabulary.read(in: defaults))
                    let key = term.lowercased()
                    if let existing = terms.first(where: { $0.lowercased() == key }) {
                        return json(VocabularyChangeResult(status: "already_present", term: existing, terms: terms))
                    }
                    terms.append(term)
                    SharedVocabulary.write(terms.joined(separator: "\n"), in: defaults)
                    return json(VocabularyChangeResult(status: "added", term: term, terms: terms))
                }
            }
        )
    }

    @MainActor
    static func removeVocabularyTool(defaults: UserDefaults) -> MCPTool {
        MCPTool(
            name: "remove_vocabulary",
            group: .settings,
            tier: .write,
            annotations: annotations(for: .write),
            inputSchema: [
                "type": "object",
                "properties": [
                    "term": [
                        "type": "string",
                        "description": "The single vocabulary term to remove.",
                    ]
                ],
                "required": ["term"],
            ],
            describe: { _ in
                "Remove a single term from the shared vocabulary used by dictation and meetings."
            },
            prepare: { args in
                let term = stringArg(args, "term")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let summary = term.isEmpty ? "remove a vocabulary term" : "remove \"\(term)\" from vocabulary"
                return MCPPreparedAction(summary: summary) {
                    guard case .valid(let term) = parseSingleVocabularyTerm(args) else {
                        if case .invalid(let message) = parseSingleVocabularyTerm(args) { return failure(message) }
                        return failure("'term' must be a single non-empty vocabulary term.")
                    }
                    let terms = VocabularyTerms.parse(SharedVocabulary.read(in: defaults))
                    let key = term.lowercased()
                    guard let matched = terms.first(where: { $0.lowercased() == key }) else {
                        return failure("Vocabulary term '\(term)' was not found.")
                    }
                    let remaining = terms.filter { $0.lowercased() != key }
                    SharedVocabulary.write(remaining.joined(separator: "\n"), in: defaults)
                    return json(VocabularyChangeResult(status: "removed", term: matched, terms: remaining))
                }
            }
        )
    }

    private static var ttsProviderNames: String {
        TTSProviderKind.allCases.map { $0.rawValue.lowercased() }.joined(separator: ", ")
    }

    private static func parseTTSProvider(_ raw: String) -> TTSProviderKind? {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return TTSProviderKind.allCases.first { $0.rawValue.lowercased() == lower }
    }

    private static func validateTTSModel(_ model: String, for provider: TTSProviderKind) -> String? {
        switch provider {
        case .system:
            return model.isEmpty ? nil : "Provider 'system' does not take a model id. Omit 'model'."
        case .local:
            guard LocalTTSBackend(rawValue: model) != nil else {
                let valid = LocalTTSBackend.allCases.map(\.id).joined(separator: ", ")
                return "Unknown local speech model '\(model)'. Valid models: \(valid)."
            }
            return nil
        case .openRouter:
            return model.isEmpty ? "'model' must be a non-empty OpenRouter TTS model id." : nil
        case .openai:
            let valid = TTSCatalog.pickerModels(for: .openai, selected: model).map(\.id)
            guard valid.contains(model) else {
                return "Unknown OpenAI speech model '\(model)'. Valid models: \(valid.joined(separator: ", "))."
            }
            return nil
        case .elevenLabs:
            let valid = TTSCatalog.pickerModels(for: .elevenLabs, selected: model).map(\.id)
            guard valid.contains(model) else {
                return "Unknown ElevenLabs speech model '\(model)'. Valid models: \(valid.joined(separator: ", "))."
            }
            return nil
        case .google:
            let valid = TTSCatalog.googleModels.map(\.id)
            guard valid.contains(model) else {
                return "Unknown Google speech model '\(model)'. Valid models: \(valid.joined(separator: ", "))."
            }
            return nil
        case .xai:
            let valid = TTSCatalog.xaiModels.map(\.id)
            guard valid.contains(model) else {
                return "Unknown xAI speech model '\(model)'. Valid models: \(valid.joined(separator: ", "))."
            }
            return nil
        }
    }

    private struct SetVoiceGathered {
        let systemVoices: [STTModelOption]?
        let kokoroVoices: [STTModelOption]?
        let clonedVoiceIDs: Set<String>
    }

    private enum VoiceValidation {
        case valid(voice: String, customVoiceID: String?)
        case invalid(String)
    }

    @MainActor
    private static func validateAndMapTTSVoice(
        _ voice: String,
        provider: TTSProviderKind,
        model: String,
        systemVoices: [STTModelOption],
        kokoroVoices: [STTModelOption],
        clonedVoiceIDs: Set<String>
    ) -> VoiceValidation {
        switch provider {
        case .system:
            if voice.isEmpty { return .valid(voice: "", customVoiceID: nil) }
            guard systemVoices.contains(where: { $0.id == voice }) else {
                let valid = ([""] + systemVoices.map(\.id)).map { $0.isEmpty ? "\"\" (System Default)" : $0 }.joined(
                    separator: ", ")
                return .invalid("Unknown system voice '\(voice)'. Valid voices: \(valid).")
            }
            return .valid(voice: voice, customVoiceID: nil)
        case .openai:
            let options = TTSCatalog.openAIVoices(for: model)
            guard options.contains(where: { $0.id == voice }) else {
                let valid = options.map(\.id).joined(separator: ", ")
                return .invalid("Unknown OpenAI voice '\(voice)' for model '\(model)'. Valid voices: \(valid).")
            }
            return .valid(voice: voice, customVoiceID: nil)
        case .local:
            let backend = LocalTTSBackend(rawValue: model) ?? .supertonic3
            let builtIn: [STTModelOption]
            switch backend {
            case .pocketTts: builtIn = TTSCatalog.pocketTTSVoices
            case .supertonic3: builtIn = TTSCatalog.supertonicVoices
            case .kokoro: builtIn = kokoroVoices
            }
            if builtIn.contains(where: { $0.id == voice }) {
                return .valid(voice: voice, customVoiceID: nil)
            }
            if backend == .pocketTts, clonedVoiceIDs.contains(voice) {
                return .valid(voice: voice, customVoiceID: nil)
            }
            let valid = builtIn.map(\.id).joined(separator: ", ")
            return .invalid(
                "Unknown voice '\(voice)' for \(backend.displayName). Valid built-in voices: \(valid).")
        case .google:
            guard !voice.isEmpty else {
                return .invalid("'voice' must be a non-empty Google voice id.")
            }
            if TTSCatalog.googleModelSupportsAccountVoices(model) {
                return .valid(voice: voice, customVoiceID: nil)
            }
            guard TTSCatalog.googleVoices.contains(where: { $0.id == voice }) else {
                let valid = TTSCatalog.googleVoices.map(\.id).joined(separator: ", ")
                return .invalid("Unknown Google voice '\(voice)'. Valid voices: \(valid).")
            }
            return .valid(voice: voice, customVoiceID: nil)
        case .xai:
            guard !voice.isEmpty else {
                return .invalid("'voice' must be a non-empty xAI voice id.")
            }
            if TTSCatalog.xaiVoices.contains(where: { $0.id == voice }) {
                return .valid(voice: voice, customVoiceID: nil)
            }
            return .valid(voice: TTSCatalog.customVoiceSentinel, customVoiceID: voice)
        case .elevenLabs:
            guard !voice.isEmpty else {
                return .invalid("'voice' must be a non-empty ElevenLabs voice id.")
            }
            return .valid(voice: TTSCatalog.customVoiceSentinel, customVoiceID: voice)
        case .openRouter:
            guard !voice.isEmpty else {
                return .invalid("'voice' must be a non-empty OpenRouter voice id.")
            }
            if TTSCatalog.openRouterVoices(for: model).contains(where: { $0.id == voice }) {
                return .valid(voice: voice, customVoiceID: nil)
            }
            return .valid(voice: TTSCatalog.customVoiceSentinel, customVoiceID: voice)
        }
    }

    @MainActor
    private static func buildVoiceList(
        provider: TTSProviderKind, model: String, currentTTS: ResolvedTTSSelection
    ) async -> VoiceListResult {
        let currentVoice = (provider == currentTTS.provider && model == currentTTS.model) ? currentTTS.voice : nil
        switch provider {
        case .system:
            let loaded = await TTSCatalog.loadSystemVoices()
            let voices =
                [VoiceOptionInfo(id: "", displayName: "System Default", note: nil, isCloned: false)]
                + loaded.map { VoiceOptionInfo(id: $0.id, displayName: $0.displayName, note: $0.note, isCloned: false) }
            return VoiceListResult(
                provider: provider.rawValue, model: "", currentVoice: currentVoice,
                supportsCustomVoice: false, note: nil, voices: voices)
        case .openai:
            let voices = TTSCatalog.openAIVoices(for: model).map {
                VoiceOptionInfo(id: $0.id, displayName: $0.displayName, note: $0.note, isCloned: false)
            }
            return VoiceListResult(
                provider: provider.rawValue, model: model, currentVoice: currentVoice,
                supportsCustomVoice: false, note: nil, voices: voices)
        case .google:
            let voices = TTSCatalog.googleVoices.map {
                VoiceOptionInfo(id: $0.id, displayName: $0.displayName, note: $0.note, isCloned: false)
            }
            let supportsAccount = TTSCatalog.googleModelSupportsAccountVoices(model)
            return VoiceListResult(
                provider: provider.rawValue, model: model, currentVoice: currentVoice,
                supportsCustomVoice: supportsAccount,
                note: supportsAccount ? "Library and designed Google voice ids are also accepted by set_voice." : nil,
                voices: voices)
        case .xai:
            let voices = TTSCatalog.xaiVoices.map {
                VoiceOptionInfo(id: $0.id, displayName: $0.displayName, note: $0.note, isCloned: false)
            }
            return VoiceListResult(
                provider: provider.rawValue, model: model, currentVoice: currentVoice,
                supportsCustomVoice: true,
                note: "Custom xAI cloned voice ids are also accepted by set_voice.",
                voices: voices)
        case .elevenLabs:
            return VoiceListResult(
                provider: provider.rawValue, model: model, currentVoice: currentVoice,
                supportsCustomVoice: true,
                note: "ElevenLabs voices are account-specific; pass any ElevenLabs voice id to set_voice.",
                voices: [])
        case .openRouter:
            let voices = TTSCatalog.openRouterVoices(for: model).map {
                VoiceOptionInfo(id: $0.id, displayName: $0.displayName, note: $0.note, isCloned: false)
            }
            return VoiceListResult(
                provider: provider.rawValue, model: model, currentVoice: currentVoice,
                supportsCustomVoice: true,
                note: "Custom voice ids supported by the selected OpenRouter model are also accepted.",
                voices: voices)
        case .local:
            let backend = LocalTTSBackend(rawValue: model) ?? .supertonic3
            let builtIn =
                backend == .kokoro
                ? await TTSCatalog.loadKokoroVoices()
                : TTSCatalog.localVoices(for: backend)
            var voices = builtIn.map {
                VoiceOptionInfo(id: $0.id, displayName: $0.displayName, note: $0.note, isCloned: false)
            }
            if backend.clonesVoices {
                voices += ClonedVoiceStore.shared.voices.map {
                    VoiceOptionInfo(id: $0.voiceID, displayName: $0.name, note: "Cloned voice", isCloned: true)
                }
            }
            return VoiceListResult(
                provider: provider.rawValue, model: backend.id, currentVoice: currentVoice,
                supportsCustomVoice: false, note: nil, voices: voices)
        }
    }

    private enum TermValidation {
        case valid(String)
        case invalid(String)
    }

    private static func parseSingleVocabularyTerm(_ args: [String: Value]) -> TermValidation {
        guard let raw = stringArg(args, "term") else {
            return .invalid("'term' must be a non-empty string.")
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .invalid("'term' must be a non-empty string.")
        }
        let separators = CharacterSet(charactersIn: ",").union(.newlines)
        guard trimmed.rangeOfCharacter(from: separators) == nil else {
            return .invalid("Pass a single vocabulary term without commas or line breaks.")
        }
        return .valid(trimmed)
    }
}

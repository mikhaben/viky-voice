import Foundation
import MCP
import Synchronization

extension MCPToolCatalog {
    private final class LocalModelFileChecks: Sendable {
        private struct State {
            var sttOverride: (@Sendable (String) -> Bool)?
            var ttsOverride: (@Sendable (LocalTTSBackend) -> Bool)?
            var sttMainThread = 0
            var sttBackground = 0
            var ttsMainThread = 0
            var ttsBackground = 0
        }

        private let state = Mutex(State())

        var countsForTesting: (sttMainThread: Int, sttBackground: Int, ttsMainThread: Int, ttsBackground: Int) {
            state.withLock { ($0.sttMainThread, $0.sttBackground, $0.ttsMainThread, $0.ttsBackground) }
        }

        func setTestingOverrides(
            stt: (@Sendable (String) -> Bool)?,
            tts: (@Sendable (LocalTTSBackend) -> Bool)?
        ) {
            state.withLock { current in
                current.sttOverride = stt
                current.ttsOverride = tts
                current.sttMainThread = 0
                current.sttBackground = 0
                current.ttsMainThread = 0
                current.ttsBackground = 0
            }
        }

        func isSTTDownloaded(_ id: String) -> Bool {
            let override = state.withLock { current -> (@Sendable (String) -> Bool)? in
                if Thread.isMainThread {
                    current.sttMainThread += 1
                } else {
                    current.sttBackground += 1
                }
                return current.sttOverride
            }
            if let override { return override(id) }
            return LocalModelStore.isDownloaded(id)
        }

        func isTTSDownloaded(_ backend: LocalTTSBackend) -> Bool {
            let override = state.withLock { current -> (@Sendable (LocalTTSBackend) -> Bool)? in
                if Thread.isMainThread {
                    current.ttsMainThread += 1
                } else {
                    current.ttsBackground += 1
                }
                return current.ttsOverride
            }
            if let override { return override(backend) }
            return backend.isDownloaded()
        }
    }

    private static let localModelFileChecks = LocalModelFileChecks()

    static func setLocalModelFileChecksForTesting(
        stt: (@Sendable (String) -> Bool)?,
        tts: (@Sendable (LocalTTSBackend) -> Bool)?
    ) {
        localModelFileChecks.setTestingOverrides(stt: stt, tts: tts)
    }

    static var localModelFileCheckCountsForTesting:
        (sttMainThread: Int, sttBackground: Int, ttsMainThread: Int, ttsBackground: Int)
    {
        localModelFileChecks.countsForTesting
    }
    @MainActor
    static func listModelsTool(
        appState: AppState?,
        defaults: UserDefaults,
        hasAPIKey: @escaping @MainActor (_ account: String) async -> Bool
    ) -> MCPTool {
        MCPTool(
            name: "list_models",
            group: .settings,
            tier: .read,
            annotations: annotations(for: .read),
            inputSchema: [
                "type": "object",
                "properties": [
                    "category": [
                        "type": "string",
                        "description":
                            "Optional category filter: \"transcription\", \"transformations\", or \"speech\". Omit for all three.",
                    ]
                ],
            ],
            describe: { _ in
                "List available models across providers that have a saved API key or are installed locally, for transcription, transformations, and speech, along with the current selection. Reports whether a key exists, never the key."
            },
            run: { [weak appState] args in
                let category: String?
                if let rawValue = args["category"] {
                    guard let raw = rawValue.stringValue else {
                        return failure(
                            "'category' must be a string: \"transcription\", \"transformations\", or \"speech\".")
                    }
                    let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    guard ["transcription", "transformations", "speech"].contains(lower) else {
                        return failure(
                            "Unknown category '\(raw)'. Valid categories: transcription, transformations, speech.")
                    }
                    category = lower
                } else {
                    category = nil
                }

                await appState?.store.whenLoaded()
                let includeTranscription = category == nil || category == "transcription"
                let includeTransformations = category == nil || category == "transformations"
                let includeSpeech = category == nil || category == "speech"

                let accounts = modelCatalogAccounts(
                    includeTranscription: includeTranscription,
                    includeTransformations: includeTransformations,
                    includeSpeech: includeSpeech,
                    defaults: defaults)
                var keyPresence: [String: Bool] = [:]
                for account in accounts {
                    keyPresence[account] = await hasAPIKey(account)
                }
                let lookupKey: @MainActor (String) -> Bool = { keyPresence[$0] ?? false }

                let transcriptionSection =
                    includeTranscription
                    ? await buildTranscriptionModels(defaults: defaults, hasAPIKey: lookupKey)
                    : nil
                let transformationSection =
                    includeTransformations
                    ? await buildTransformationModels(appState: appState, hasAPIKey: lookupKey)
                    : nil
                let speechSection =
                    includeSpeech
                    ? await buildSpeechModels(defaults: defaults, hasAPIKey: lookupKey)
                    : nil

                return json(
                    ModelsCatalogResult(
                        transcription: transcriptionSection,
                        transformations: transformationSection,
                        speech: speechSection))
            }
        )
    }

    @MainActor
    private static func modelCatalogAccounts(
        includeTranscription: Bool,
        includeTransformations: Bool,
        includeSpeech: Bool,
        defaults: UserDefaults
    ) -> [String] {
        var accounts: Set<String> = []
        if includeTranscription {
            let sttProviders: [STTProviderKind] = [
                .groq, .openai, .elevenLabs, .mistral, .fireworks, .xai, .openRouter,
            ]
            for provider in sttProviders where !provider.keychainAccount.isEmpty {
                accounts.insert(provider.keychainAccount)
            }
            let customBaseURL = defaults.setting(
                SettingsKeys.customBaseURL, default: SettingsDefaults.customBaseURL
            ).trimmingCharacters(in: .whitespacesAndNewlines)
            if !customBaseURL.isEmpty, !STTProviderKind.custom.keychainAccount.isEmpty {
                accounts.insert(STTProviderKind.custom.keychainAccount)
            }
        }
        if includeTransformations {
            let transformProviders: [TransformProviderKind] = [
                .groq, .openai, .anthropic, .google, .openRouter, .mistral,
            ]
            for provider in transformProviders {
                if let account = provider.keychainAccount, !account.isEmpty {
                    accounts.insert(account)
                }
            }
        }
        if includeSpeech {
            let speechProviders: [TTSProviderKind] = [.openai, .elevenLabs, .google, .xai, .openRouter]
            for provider in speechProviders where !provider.keychainAccount.isEmpty {
                accounts.insert(provider.keychainAccount)
            }
        }
        return accounts.sorted()
    }

    @MainActor
    private static func buildTranscriptionModels(
        defaults: UserDefaults,
        hasAPIKey: @MainActor (_ account: String) -> Bool
    ) async -> TranscriptionModelsSection {
        let currentProviderRaw = defaults.setting(
            SettingsKeys.sttProvider, default: SettingsDefaults.sttProvider.rawValue)
        let currentProvider = STTProviderKind(rawValue: currentProviderRaw) ?? SettingsDefaults.sttProvider
        let currentModel =
            currentProvider == .custom
            ? defaults.setting(SettingsKeys.customModelID, default: SettingsDefaults.customModelID)
            : TranscriptionCatalog.migratedModel(
                for: currentProvider,
                saved: defaults.setting(SettingsKeys.sttModel, default: SettingsDefaults.sttModel))

        var providers: [ProviderModelsInfo] = []
        let cloudProviders: [STTProviderKind] = [.groq, .openai, .elevenLabs, .mistral, .fireworks, .xai, .openRouter]
        for provider in cloudProviders {
            let hasKey = hasAPIKey(provider.keychainAccount)
            guard hasKey else { continue }
            let models = TranscriptionCatalog.models(for: provider).map {
                ModelOptionInfo(id: $0.id, displayName: $0.displayName, note: $0.note)
            }
            providers.append(
                ProviderModelsInfo(
                    provider: provider.rawValue,
                    label: provider.label,
                    isLocal: false,
                    hasKey: true,
                    allowsCustomModel: provider.allowsCustomModel,
                    isCurrent: provider == currentProvider,
                    models: models))
        }

        let customBaseURL = defaults.setting(
            SettingsKeys.customBaseURL, default: SettingsDefaults.customBaseURL
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        if !customBaseURL.isEmpty {
            let customModel = defaults.setting(
                SettingsKeys.customModelID, default: SettingsDefaults.customModelID
            ).trimmingCharacters(in: .whitespacesAndNewlines)
            let models =
                customModel.isEmpty
                ? [] : [ModelOptionInfo(id: customModel, displayName: customModel, note: nil)]
            providers.append(
                ProviderModelsInfo(
                    provider: STTProviderKind.custom.rawValue,
                    label: STTProviderKind.custom.label,
                    isLocal: false,
                    hasKey: hasAPIKey(STTProviderKind.custom.keychainAccount),
                    allowsCustomModel: true,
                    isCurrent: currentProvider == .custom,
                    models: models))
        }

        let localCandidates = LocalModelStore.models + LocalModelStore.shared.customModels
        let checks = localModelFileChecks
        let downloadedLocal = await Task.detached(priority: .userInitiated) {
            localCandidates.filter { checks.isSTTDownloaded($0.id) }.map {
                ModelOptionInfo(id: $0.id, displayName: $0.displayName, note: $0.sizeLabel)
            }
        }.value
        if !downloadedLocal.isEmpty {
            providers.append(
                ProviderModelsInfo(
                    provider: STTProviderKind.local.rawValue,
                    label: STTProviderKind.local.label,
                    isLocal: true,
                    hasKey: false,
                    allowsCustomModel: false,
                    isCurrent: currentProvider == .local,
                    models: downloadedLocal))
        }

        return TranscriptionModelsSection(
            currentProvider: currentProvider.rawValue,
            currentModel: currentModel,
            providers: providers)
    }

    @MainActor
    private static func buildTransformationModels(
        appState: AppState?,
        hasAPIKey: @MainActor (_ account: String) -> Bool
    ) async -> TransformationModelsSection {
        let active = appState?.store.activeTransformation
        var providers: [ProviderModelsInfo] = []
        let cloudProviders: [TransformProviderKind] = [.groq, .openai, .anthropic, .google, .openRouter, .mistral]
        for provider in cloudProviders {
            guard let account = provider.keychainAccount, hasAPIKey(account) else { continue }
            let models = TranscriptionCatalog.transformModels(for: provider).map {
                ModelOptionInfo(id: $0.id, displayName: $0.displayName, note: $0.note)
            }
            providers.append(
                ProviderModelsInfo(
                    provider: provider.rawValue,
                    label: provider.label,
                    isLocal: false,
                    hasKey: true,
                    allowsCustomModel: true,
                    isCurrent: active?.provider == provider,
                    models: models))
        }

        await LocalTextModelStore.shared.whenScanned()
        let installedLocal = LocalTextModelCatalog.models.filter { LocalTextModelStore.shared.isInstalled($0.id) }.map {
            ModelOptionInfo(id: $0.id, displayName: $0.displayName, note: nil)
        }
        if !installedLocal.isEmpty {
            providers.append(
                ProviderModelsInfo(
                    provider: TransformProviderKind.local.rawValue,
                    label: TransformProviderKind.local.label,
                    isLocal: true,
                    hasKey: false,
                    allowsCustomModel: false,
                    isCurrent: active?.provider == .local,
                    models: installedLocal))
        }

        return TransformationModelsSection(
            currentPreset: active?.name,
            currentProvider: active.map { $0.unsupportedProviderID ?? $0.provider.rawValue },
            currentModel: active?.model,
            providers: providers)
    }

    @MainActor
    private static func buildSpeechModels(
        defaults: UserDefaults,
        hasAPIKey: @MainActor (_ account: String) -> Bool
    ) async -> SpeechModelsSection {
        let current = await loadResolvedSpeakSelection(defaults: defaults)
        var providers: [ProviderModelsInfo] = [
            ProviderModelsInfo(
                provider: TTSProviderKind.system.rawValue,
                label: TTSProviderKind.system.label,
                isLocal: true,
                hasKey: false,
                allowsCustomModel: false,
                isCurrent: current.provider == .system,
                models: [])
        ]

        let cloudProviders: [TTSProviderKind] = [.openai, .elevenLabs, .google, .xai, .openRouter]
        for provider in cloudProviders {
            guard hasAPIKey(provider.keychainAccount) else { continue }
            let models = TTSCatalog.models(for: provider).map {
                ModelOptionInfo(id: $0.id, displayName: $0.displayName, note: $0.note)
            }
            providers.append(
                ProviderModelsInfo(
                    provider: provider.rawValue,
                    label: provider.label,
                    isLocal: false,
                    hasKey: true,
                    allowsCustomModel: provider.allowsCustomModel,
                    isCurrent: current.provider == provider,
                    models: models))
        }

        let checks = localModelFileChecks
        let downloadedLocal = await Task.detached(priority: .userInitiated) {
            LocalTTSBackend.allCases.filter { checks.isTTSDownloaded($0) }.map {
                ModelOptionInfo(id: $0.id, displayName: $0.displayName, note: "\($0.sizeLabel) · \($0.note)")
            }
        }.value
        if !downloadedLocal.isEmpty {
            providers.append(
                ProviderModelsInfo(
                    provider: TTSProviderKind.local.rawValue,
                    label: TTSProviderKind.local.label,
                    isLocal: true,
                    hasKey: false,
                    allowsCustomModel: false,
                    isCurrent: current.provider == .local,
                    models: downloadedLocal))
        }

        return SpeechModelsSection(
            currentProvider: current.provider.rawValue,
            currentModel: current.model,
            currentVoice: current.voice,
            providers: providers)
    }
}

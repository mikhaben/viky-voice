import Foundation
import VikyEngineAppleSTT
import VikyEngineCore

extension MeetingProviderSnapshot {
    var normalProvider: STTProviderKind? {
        if provider == .localParakeet { return .local }
        return speechProviderID.flatMap(STTProviderKind.init(rawValue:))
    }

    var requiresArchive: Bool {
        guard provider == .catalog else { return false }
        return normalProvider != .local || localEngineID != LocalModelEngine.parakeet.rawValue
    }

    var providerLabel: String { normalProvider?.label ?? provider.label }

    var credentialAccount: String? {
        switch provider {
        case .localParakeet: nil
        case .openAIRealtime: KeychainAccounts.openai
        case .catalog: keychainAccount?.isEmpty == true ? nil : keychainAccount
        }
    }

    func storedAPIKey() -> String {
        guard let credentialAccount else { return "" }
        if let key = STTEngineFactory.takeKey, key.account == credentialAccount { return key.value }
        return Keychain.get(account: credentialAccount)
    }

    func readingKeyOnce<Value>(_ body: () throws -> Value) rethrows -> Value {
        guard let credentialAccount, STTEngineFactory.takeKey?.account != credentialAccount else { return try body() }
        let key = STTEngineFactory.TakeKey(reading: credentialAccount)
        return try STTEngineFactory.$takeKey.withValue(key, operation: body)
    }

    func speechConfiguration() throws -> DictationConfig {
        guard provider == .catalog, let normalProvider, let account = keychainAccount,
            let compressUploads, !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            processesAudioLocally == (normalProvider == .local)
        else {
            throw MeetingProviderError.invalidRoute(speechProviderID ?? "missing speech provider identity")
        }
        let engine: LocalModelEngine
        if normalProvider == .local {
            guard let localEngineID, let captured = LocalModelEngine(rawValue: localEngineID),
                captured == LocalModelStore.engine(for: model)
            else {
                throw MeetingProviderError.invalidRoute("missing or unsupported local engine identity")
            }
            engine = captured
        } else {
            engine = .whisperKit
        }
        if normalProvider == .custom {
            guard let customBaseURL else { throw MeetingProviderError.invalidRoute("missing custom endpoint") }
            _ = try STTEngineFactory.customEndpoint(customBaseURL)
        }
        return DictationConfig(
            provider: normalProvider, model: model,
            customBaseURL: customBaseURL ?? "", customModelID: model,
            keychainAccount: account, compressUploads: compressUploads,
            localModelDirectory: normalProvider == .local ? LocalModelPaths.folderURL(for: model, engine: engine) : nil,
            localEngine: engine,
            localModelIsDownloaded: normalProvider == .local && LocalModelStore.isDownloaded(model),
            hints: STTHints(language: language, terms: vocabulary ?? []),
            vocabulary: (vocabulary ?? []).joined(separator: ", "),
            contextPrompt: "", sttStreaming: !requiresArchive)
    }

    func validateSpeech(apiKey: String? = nil) throws {
        if provider == .localParakeet {
            guard LocalModelStore.isDownloaded(model) else { throw MeetingProviderError.localModelNotDownloaded }
        } else if provider == .openAIRealtime {
            guard !(apiKey ?? storedAPIKey()).isEmpty else {
                throw MeetingProviderError.missingOpenAIKey
            }
        } else {
            let config = try speechConfiguration()
            if config.provider == .local, !config.localModelIsDownloaded {
                throw MeetingProviderError.missingLocalModel(id: model, label: modelLabel)
            }
            if config.provider.needsAPIKey, (apiKey ?? storedAPIKey()).isEmpty {
                throw TranscriptionError.missingAPIKey(config.provider.label)
            }
            _ = try STTEngineFactory.route(for: config)
        }
    }
}

extension STTEngineFactory.TakeKey {
    init(reading account: String) {
        self.account = account
        value = Keychain.get(account: account)
    }
}

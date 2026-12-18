import Foundation

struct TakeSelection {
    let config: DictationConfig
    let key: STTEngineFactory.TakeKey?

    init(config: DictationConfig, key: STTEngineFactory.TakeKey?) {
        self.config = config
        self.key = key
    }

    init(forSpeechBeginningNow config: DictationConfig) {
        let account = config.keychainAccount
        self.init(config: config, key: account.isEmpty ? nil : STTEngineFactory.TakeKey(reading: account))
    }

    var modelLabel: String { config.provider == .custom ? config.customModelID : config.model }

    @MainActor
    var preflightError: (any Error)? {
        if config.provider.needsAPIKey, key?.value.isEmpty != false {
            return TranscriptionError.missingAPIKey(config.provider.label)
        }
        switch config.provider {
        case .local where !LocalModelStore.isDownloaded(config.model):
            if let progress = LocalModelStore.shared.downloadProgress[config.model] {
                return ConfigurationError.localModelDownloading(Int(progress * 100))
            }
            return ConfigurationError.localModelNotDownloaded
        case .custom:
            let base = URL(string: config.customBaseURL.trimmingCharacters(in: .whitespacesAndNewlines))
            guard let scheme = base?.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
                return ConfigurationError.invalidCustomBaseURL
            }
        default:
            break
        }
        guard
            AppState.sttModelConfigured(
                provider: config.provider, model: config.model, customModelID: config.customModelID)
        else { return ConfigurationError.invalidModel }
        return nil
    }
}

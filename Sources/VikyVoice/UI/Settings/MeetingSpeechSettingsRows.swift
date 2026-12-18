import SwiftUI

struct MeetingSpeechSettingsRows: View {
    var keychainBackend: (any KeychainBackend)? = nil
    @AppStorage(SettingsKeys.meetingProvider) private var providerRaw = SettingsDefaults.meetingProvider.rawValue
    @AppStorage(SettingsKeys.meetingModel) private var model = SettingsDefaults.meetingModel
    @AppStorage(SettingsKeys.meetingCustomBaseURL) private var customBaseURL = SettingsDefaults.meetingCustomBaseURL
    @AppStorage(SettingsKeys.meetingCustomModelID) private var customModelID = SettingsDefaults.meetingCustomModelID
    @AppStorage(SettingsKeys.languageHint) private var languageHint = SettingsDefaults.languageHint
    @State private var keyMissing = false
    private let store = LocalModelStore.shared

    private var normalProvider: STTProviderKind? {
        STTProviderKind(
            rawValue: providerRaw == MeetingProviderKind.localParakeet.rawValue
                ? STTProviderKind.local.rawValue : providerRaw)
    }

    private var effectiveModel: String {
        if providerRaw == MeetingProviderKind.localParakeet.rawValue { return MeetingProviderKind.localParakeet.model }
        if providerRaw == MeetingProviderKind.openAIRealtime.rawValue {
            return MeetingProviderKind.openAIRealtime.model
        }
        if normalProvider == .custom { return customModelID }
        return model.isEmpty ? normalProvider.map { TranscriptionCatalog.defaultModel(for: $0) } ?? "" : model
    }

    private var selection: Binding<String> {
        Binding(
            get: { normalProvider?.rawValue ?? providerRaw },
            set: { raw in
                providerRaw = raw
                if let provider = STTProviderKind(rawValue: raw) {
                    model = TranscriptionCatalog.defaultModel(for: provider)
                }
            })
    }

    private var modelSelection: Binding<String> {
        Binding(
            get: { effectiveModel },
            set: { value in
                if providerRaw == MeetingProviderKind.localParakeet.rawValue {
                    providerRaw = STTProviderKind.local.rawValue
                }
                model = value
            })
    }

    private var models: [STTModelOption] {
        if providerRaw == MeetingProviderKind.openAIRealtime.rawValue {
            return [
                STTModelOption(
                    id: MeetingProviderKind.openAIRealtime.model,
                    displayName: MeetingProviderKind.openAIRealtime.modelLabel)
            ]
        }
        if normalProvider == .local {
            return (LocalModelStore.models + store.customModels + store.orphanedModels).map {
                STTModelOption(id: $0.id, displayName: $0.displayName)
            }
        }
        return normalProvider.map { TranscriptionCatalog.models(for: $0) } ?? []
    }

    private var keyAccount: String? {
        if providerRaw == MeetingProviderKind.openAIRealtime.rawValue { return KeychainAccounts.openai }
        guard normalProvider?.needsAPIKey == true else { return nil }
        return normalProvider?.keychainAccount
    }

    var body: some View {
        SettingsGroup("Meetings") {
            ProviderModelRows(
                providers: STTProviderKind.pickerOrder.map { ($0.label, $0.rawValue) }
                    + [(MeetingProviderKind.openAIRealtime.label, MeetingProviderKind.openAIRealtime.rawValue)],
                provider: selection, models: models, model: modelSelection,
                subtitle: isLive ? "Live transcription" : "Transcription after Stop — audio must be retained",
                showsModel: normalProvider != .custom,
                customHint: normalProvider?.allowsCustomModel == true
                    ? "Any speech model id supported by this provider" : nil)
            if normalProvider == .custom {
                SettingsRow("Model") { GlassTextField(placeholder: "Speech model id", text: $customModelID) }
                SettingsRow("Base URL") {
                    VStack(alignment: .trailing, spacing: 3) {
                        GlassTextField(placeholder: "https://server.example/v1", text: $customBaseURL)
                        if isPlaintextRemoteEndpoint(customBaseURL) {
                            AlertHint(text: "Plaintext HTTP off this machine sends audio and key unencrypted")
                        }
                    }
                }
            }
            if let normalProvider {
                if let note = normalProvider.droppedLanguageNote(for: languageHint, model: effectiveModel) {
                    AlertHint(text: note)
                } else if normalProvider == .local, LocalModelStore.engine(for: effectiveModel) == .cohere,
                    languageHint == .auto
                {
                    AlertHint(text: "Cohere has no auto-detect; Auto transcribes as English.")
                }
            } else if providerRaw != MeetingProviderKind.openAIRealtime.rawValue {
                AlertHint(text: "The saved speech provider is unsupported. Choose a provider and model.")
            }
            if keyMissing { AlertHint(text: missingAPIKeyMessage(provider: normalProvider?.label ?? "OpenAI")) }
        }
        .providerKeyProbe(account: keyAccount, missing: $keyMissing, backend: keychainBackend)
        if normalProvider == .local {
            LocalModelsSection(selection: modelSelection, store: store, substitutesDeletedSelection: false)
        }
    }

    private var isLive: Bool {
        providerRaw == MeetingProviderKind.openAIRealtime.rawValue
            || (normalProvider == .local && LocalModelStore.engine(for: effectiveModel) == .parakeet)
    }
}

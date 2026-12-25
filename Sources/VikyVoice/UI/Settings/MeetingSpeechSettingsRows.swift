import SwiftUI

struct MeetingSpeechSettingsRows: View {
    @Environment(\.theme) private var theme
    @Environment(\.pageVisibility) private var pageVisibility

    var keychainBackend: (any KeychainBackend)?
    private let store: LocalModelStore

    @AppStorage private var providerRaw: String
    @AppStorage private var model: String
    @AppStorage private var customBaseURL: String
    @AppStorage private var customModelID: String
    @AppStorage private var languageHint: LanguageHint

    @State private var keyMissing = false
    @State private var inventoryChecked: Bool
    @State private var taskRunner = PageTaskRunner()

    init(
        keychainBackend: (any KeychainBackend)? = nil,
        defaults: UserDefaults? = nil,
        store: LocalModelStore = .shared
    ) {
        self.keychainBackend = keychainBackend
        self.store = store
        _inventoryChecked = State(initialValue: store.hasCheckedInventory)
        _providerRaw = AppStorage(
            wrappedValue: SettingsDefaults.meetingProvider.rawValue,
            SettingsKeys.meetingProvider,
            store: defaults
        )
        _model = AppStorage(wrappedValue: SettingsDefaults.meetingModel, SettingsKeys.meetingModel, store: defaults)
        _customBaseURL = AppStorage(
            wrappedValue: SettingsDefaults.meetingCustomBaseURL,
            SettingsKeys.meetingCustomBaseURL,
            store: defaults
        )
        _customModelID = AppStorage(
            wrappedValue: SettingsDefaults.meetingCustomModelID,
            SettingsKeys.meetingCustomModelID,
            store: defaults
        )
        _languageHint = AppStorage(
            wrappedValue: SettingsDefaults.languageHint,
            SettingsKeys.languageHint,
            store: defaults
        )
    }

    private var normalProvider: STTProviderKind? {
        STTProviderKind(
            rawValue: providerRaw == MeetingProviderKind.localParakeet.rawValue
                ? STTProviderKind.local.rawValue : providerRaw
        )
    }

    private var isSupportedProvider: Bool {
        normalProvider != nil || providerRaw == MeetingProviderKind.openAIRealtime.rawValue
    }

    private var providerOptions: [(String, String)] {
        var options =
            STTProviderKind.pickerOrder.map { ($0.label, $0.rawValue) }
            + [(MeetingProviderKind.openAIRealtime.label, MeetingProviderKind.openAIRealtime.rawValue)]
        if !isSupportedProvider {
            options.insert(("Unsupported (\(providerRaw))", providerRaw), at: 0)
        }
        return options
    }

    private var effectiveModel: String {
        if providerRaw == MeetingProviderKind.localParakeet.rawValue { return MeetingProviderKind.localParakeet.model }
        if providerRaw == MeetingProviderKind.openAIRealtime.rawValue {
            return MeetingProviderKind.openAIRealtime.model
        }
        if normalProvider == .custom { return customModelID }
        guard let normalProvider else { return model }
        let raw = model.isEmpty ? TranscriptionCatalog.defaultModel(for: normalProvider) : model
        return TranscriptionCatalog.migratedModel(for: normalProvider, saved: raw)
    }

    private var selection: Binding<String> {
        Binding(
            get: { normalProvider?.rawValue ?? providerRaw },
            set: { raw in
                providerRaw = raw
                if let provider = STTProviderKind(rawValue: raw) {
                    model = TranscriptionCatalog.defaultModel(for: provider)
                }
            }
        )
    }

    private var modelSelection: Binding<String> {
        Binding(
            get: { effectiveModel },
            set: { value in
                if providerRaw == MeetingProviderKind.localParakeet.rawValue {
                    providerRaw = STTProviderKind.local.rawValue
                }
                model = value
            }
        )
    }

    private var models: [STTModelOption] {
        if providerRaw == MeetingProviderKind.openAIRealtime.rawValue {
            return [
                STTModelOption(
                    id: MeetingProviderKind.openAIRealtime.model,
                    displayName: MeetingProviderKind.openAIRealtime.modelLabel
                )
            ]
        }
        if normalProvider == .local {
            return (LocalModelStore.models + store.customModels + store.orphanedModels)
                .filter { store.downloadedModelIDs.contains($0.id) || $0.id == effectiveModel }
                .map { STTModelOption(id: $0.id, displayName: $0.displayName) }
        }
        return normalProvider.map { TranscriptionCatalog.pickerModels(for: $0, selected: effectiveModel) } ?? []
    }

    private var keyAccount: String? {
        if providerRaw == MeetingProviderKind.openAIRealtime.rawValue { return KeychainAccounts.openai }
        guard normalProvider?.needsAPIKey == true else { return nil }
        return normalProvider?.keychainAccount
    }

    private var localModelMissing: Bool {
        normalProvider == .local && inventoryChecked && !store.downloadedModelIDs.contains(effectiveModel)
    }

    var body: some View {
        SettingsSection {
            SettingsCard("Meetings") {
                ProviderModelRows(
                    providers: providerOptions,
                    provider: selection,
                    models: models,
                    model: modelSelection,
                    subtitle: isLive ? "Live transcription" : "Transcription after Stop — audio must be retained",
                    showsModel: isSupportedProvider && normalProvider != .custom,
                    customHint: normalProvider?.allowsCustomModel == true
                        ? "Any speech model id supported by this provider" : nil
                )
                if normalProvider == .custom {
                    RowDivider()
                    SettingRow("Model") {
                        EntryField(placeholder: "Speech model id", text: $customModelID, width: 220)
                    }
                    RowDivider()
                    let plaintext = isPlaintextRemoteEndpoint(customBaseURL)
                    SettingRow("Base URL", compactBottom: plaintext) {
                        EntryField(placeholder: "https://server.example/v1", text: $customBaseURL, width: 220)
                    }
                    if plaintext {
                        InlineStatus(
                            .warning,
                            "Plaintext HTTP off this machine sends audio and key unencrypted."
                        )
                        .padding(.top, 2)
                        .padding(.bottom, theme.metrics.rowVerticalPadding)
                    }
                }
                if let normalProvider {
                    if let note = normalProvider.droppedLanguageNote(for: languageHint, model: effectiveModel) {
                        InlineStatus(.warning, note)
                            .padding(.top, 2)
                            .padding(.bottom, theme.metrics.rowVerticalPadding)
                    } else if normalProvider == .local, LocalModelStore.engine(for: effectiveModel) == .cohere,
                        languageHint == .auto
                    {
                        InlineStatus(.info, "Cohere has no auto-detect; Auto transcribes as English.")
                            .padding(.top, 2)
                            .padding(.bottom, theme.metrics.rowVerticalPadding)
                    }
                } else if !isSupportedProvider {
                    InlineStatus(.warning, "The saved speech provider is unsupported. Choose a provider and model.")
                        .padding(.top, 2)
                        .padding(.bottom, theme.metrics.rowVerticalPadding)
                }
                if keyMissing, let account = keyAccount {
                    InlineStatus(
                        .warning,
                        missingAPIKeyMessage(provider: normalProvider?.label ?? "OpenAI"),
                        actionTitle: "Open API Keys"
                    ) {
                        WindowManager.shared.show(pane: .apiKeys, focus: .apiKey(account))
                    }
                    .padding(.top, 2)
                    .padding(.bottom, theme.metrics.rowVerticalPadding)
                }
            }
            if localModelMissing {
                InlineStatus(.warning, "Download the selected on-device model below to transcribe meetings.")
            }
        }
        .onPageAppear {
            guard let normalProvider, normalProvider != .local, normalProvider != .custom, !model.isEmpty else {
                return
            }
            let migrated = TranscriptionCatalog.migratedModel(for: normalProvider, saved: model)
            if migrated != model {
                model = migrated
            }
        }
        .pageTask {
            startRefresh()
        }
        .onPageHidden { taskRunner.cancelAll() }
        .onDisappear { taskRunner.cancelAll() }
        .providerKeyProbe(
            account: keyAccount,
            missing: $keyMissing,
            backend: keychainBackend
        )
        if normalProvider == .local {
            LocalModelsSection(selection: modelSelection, store: store, substitutesDeletedSelection: false)
        }
    }

    private func startRefresh() {
        taskRunner.cancelAll()
        taskRunner.start {
            store.refresh()
            await store.whenInventoryChecked()
            guard !Task.isCancelled else { return }
            if !inventoryChecked { inventoryChecked = true }
        }
    }

    private var isLive: Bool {
        providerRaw == MeetingProviderKind.openAIRealtime.rawValue
            || (normalProvider == .local && LocalModelStore.engine(for: effectiveModel) == .parakeet)
    }
}

import SwiftUI

struct LocalModelsSnapshot: Equatable {
    let downloadedModelIDs: Set<String>
    let downloadProgress: [String: Double]
    let downloadErrors: [String: String]
    let customModels: [LocalModelStore.LocalModel]
    let orphanedModels: [LocalModelStore.LocalModel]
    let hasCheckedInventory: Bool

    @MainActor
    static func capture(from store: LocalModelStore, tracked: Bool = true) -> Self {
        if tracked {
            return Self(
                downloadedModelIDs: store.downloadedModelIDs,
                downloadProgress: store.downloadProgress,
                downloadErrors: store.downloadErrors,
                customModels: store.customModels,
                orphanedModels: store.orphanedModels,
                hasCheckedInventory: store.hasCheckedInventory
            )
        }
        return Self(
            downloadedModelIDs: store.untrackedDownloadedModelIDs,
            downloadProgress: store.untrackedDownloadProgress,
            downloadErrors: store.untrackedDownloadErrors,
            customModels: store.untrackedCustomModels,
            orphanedModels: store.untrackedOrphanedModels,
            hasCheckedInventory: store.untrackedHasCheckedInventory
        )
    }
}

struct TranscriptionSettingsView: MainWindowPage {
    static var pane: Pane { .transcription }

    private struct LiveData: Equatable {
        let statusToken: String
        let highlighted: SettingFocus?
        let models: LocalModelsSnapshot
    }

    @Environment(\.theme) private var theme
    @Environment(\.pageVisibility) var pageVisibility
    @Environment(\.windowManager) private var injectedWindowManager

    let appState: AppState
    var keychainBackend: (any KeychainBackend)?
    var selectionDefaults: UserDefaults?

    @AppStorage private var provider: STTProviderKind
    @AppStorage private var model: String
    @AppStorage private var customBaseURL: String
    @AppStorage private var customModelID: String
    @AppStorage private var languageHint: LanguageHint
    @AppStorage private var contextUseSelectedText: Bool
    @AppStorage private var contextUseClipboard: Bool
    @AppStorage private var removeFillerWords: Bool

    private let localModels: LocalModelStore
    private let hooks: MainWindowPageHooks?
    @State private var providerKeyMissing = false
    @State private var inventoryChecked: Bool
    @State private var focusedModelID: String?
    @State private var removingFocusedIDs: Set<String> = []
    @State private var feedHolder = PageDataFeedHolder<LiveData>()
    @State private var taskRunner = PageTaskRunner()

    private var activeWindowManager: WindowManager { injectedWindowManager ?? .shared }

    func handlePageShown() {}

    private func migrateRetiredModel() {
        guard provider != .local, provider != .custom else { return }
        let migrated = TranscriptionCatalog.migratedModel(for: provider, saved: model)
        if migrated != model { model = migrated }
    }

    private func startModelRefresh() {
        taskRunner.cancelAll()
        hooks?.onTranscriptionModelRefresh?()
        localModels.refresh()
        taskRunner.start {
            await localModels.whenInventoryChecked()
            guard !Task.isCancelled else { return }
            if !inventoryChecked { inventoryChecked = true }
        }
    }

    init(
        appState: AppState,
        keychainBackend: (any KeychainBackend)? = nil,
        selectionDefaults: UserDefaults? = nil,
        localModels: LocalModelStore = .shared,
        hooks: MainWindowPageHooks? = nil
    ) {
        self.appState = appState
        self.keychainBackend = keychainBackend
        self.selectionDefaults = selectionDefaults
        self.localModels = localModels
        self.hooks = hooks
        _inventoryChecked = State(initialValue: localModels.untrackedHasCheckedInventory)
        let defaults = selectionDefaults
        _provider = AppStorage(wrappedValue: SettingsDefaults.sttProvider, SettingsKeys.sttProvider, store: defaults)
        _model = AppStorage(wrappedValue: SettingsDefaults.sttModel, SettingsKeys.sttModel, store: defaults)
        _customBaseURL = AppStorage(
            wrappedValue: SettingsDefaults.customBaseURL,
            SettingsKeys.customBaseURL,
            store: defaults
        )
        _customModelID = AppStorage(
            wrappedValue: SettingsDefaults.customModelID,
            SettingsKeys.customModelID,
            store: defaults
        )
        _languageHint = AppStorage(
            wrappedValue: SettingsDefaults.languageHint,
            SettingsKeys.languageHint,
            store: defaults
        )
        _contextUseSelectedText = AppStorage(
            wrappedValue: SettingsDefaults.contextUseSelectedText,
            SettingsKeys.contextUseSelectedText,
            store: defaults
        )
        _contextUseClipboard = AppStorage(
            wrappedValue: SettingsDefaults.contextUseClipboard,
            SettingsKeys.contextUseClipboard,
            store: defaults
        )
        _removeFillerWords = AppStorage(
            wrappedValue: SettingsDefaults.removeFillerWords,
            SettingsKeys.removeFillerWords,
            store: defaults
        )
    }

    private enum BlockedConfig: Equatable {
        case missingKey(providerLabel: String, account: String)
        case localModelNotDownloaded
    }

    private func blockedConfig(models: LocalModelsSnapshot) -> BlockedConfig? {
        if provider.needsAPIKey && providerKeyMissing {
            return .missingKey(providerLabel: provider.label, account: provider.keychainAccount)
        }
        if provider == .local, inventoryChecked || models.hasCheckedInventory,
            !models.downloadedModelIDs.contains(model)
        {
            return .localModelNotDownloaded
        }
        return nil
    }

    private var languageWarning: String? {
        if let uncoveredModel = uncoveredLocalModel {
            return
                "\(uncoveredModel.displayName) covers \(uncoveredModel.languages?.summary ?? "fewer languages") and this isn't one — a Whisper model covers ~99."
        }
        return provider.droppedLanguageNote(for: languageHint, model: model)
    }

    private func readLiveData(tracked: Bool = true) -> LiveData {
        LiveData(
            statusToken: String(describing: appState.status),
            highlighted: activeWindowManager.highlightedSetting,
            models: LocalModelsSnapshot.capture(from: localModels, tracked: tracked)
        )
    }

    private func activeFocusedModelID(for highlighted: SettingFocus?) -> String? {
        if case .localModel(let id) = highlighted { return id }
        return focusedModelID
    }

    var pageContent: some View {
        let _ = hooks?.onTranscriptionBodyEvaluated?()
        let feed = feedHolder.resolve(
            visibility: pageVisibility,
            pane: .transcription,
            hooks: hooks,
            initialRead: { readLiveData(tracked: false) },
            read: { readLiveData(tracked: true) }
        )
        let live = feed.value
        let activeFocused = activeFocusedModelID(for: live.highlighted)
        return SettingsPane {
            SettingsSection {
                SettingsCard("Provider") {
                    ProviderModelRows(
                        providers: STTProviderKind.pickerOrder.map { ($0.label, $0) },
                        provider: $provider,
                        models: provider == .local
                            ? localModelOptions(models: live.models)
                            : TranscriptionCatalog.pickerModels(for: provider, selected: model),
                        model: $model,
                        showsModel: provider != .custom,
                        customHint: provider.allowsCustomModel ? "Any OpenRouter model id" : nil
                    )
                    if provider == .custom {
                        RowDivider()
                        SettingRow("Model", subtitle: "Model id your server expects") {
                            EntryField(placeholder: "Model id", text: $customModelID, width: 220)
                        }
                        RowDivider()
                        let plaintext = isPlaintextRemoteEndpoint(customBaseURL)
                        SettingRow(
                            "Base URL",
                            subtitle:
                                "Your OpenAI-compatible server — a base URL (…/v1) or the full …/audio/transcriptions endpoint",
                            compactBottom: plaintext
                        ) {
                            EntryField(placeholder: "https://…", text: $customBaseURL, width: 220)
                        }
                        if plaintext {
                            InlineStatus(
                                .warning,
                                "Plaintext http:// off this machine sends audio and key unencrypted."
                            )
                            .padding(.top, 2)
                            .padding(.bottom, theme.metrics.rowVerticalPadding)
                        }
                    }
                }
                if let blocked = blockedConfig(models: live.models) {
                    switch blocked {
                    case .missingKey(let label, let account):
                        InlineStatus(
                            .warning,
                            missingAPIKeyMessage(provider: label),
                            actionTitle: "Open API Keys"
                        ) {
                            activeWindowManager.show(pane: .apiKeys, focus: .apiKey(account))
                        }
                    case .localModelNotDownloaded:
                        InlineStatus(.warning, "Download a model below to transcribe on-device.")
                    }
                }
            }
            if provider == .local {
                LocalModelsSection(
                    selection: $model,
                    store: localModels,
                    deletionRefreshToken: live.statusToken,
                    snapshot: live.models,
                    onBodyEvaluated: hooks?.onTranscriptionBodyEvaluated
                )
            } else {
                let extraModels = Self.extraLocalModels(
                    provider: provider, focusedModelID: activeFocused, models: live.models)
                if !extraModels.isEmpty {
                    SettingsSection {
                        SettingsCard("On-Device Models") {
                            ForEach(Array(extraModels.enumerated()), id: \.element.id) { index, localModel in
                                if index > 0 { RowDivider() }
                                LocalModelRow(
                                    model: localModel,
                                    isSelected: false,
                                    isDownloaded: live.models.downloadedModelIDs.contains(localModel.id),
                                    isCustom: live.models.customModels.contains { $0.id == localModel.id },
                                    isOrphan: live.models.orphanedModels.contains { $0.id == localModel.id },
                                    isRemoving: removingFocusedIDs.contains(localModel.id),
                                    showsSelection: false,
                                    progress: live.models.downloadProgress[localModel.id],
                                    errorMessage: live.models.downloadErrors[localModel.id],
                                    onSelect: {},
                                    onDownload: { Task { await localModels.download(localModel.id) } },
                                    onDelete: {
                                        Task {
                                            removingFocusedIDs.insert(localModel.id)
                                            defer { removingFocusedIDs.remove(localModel.id) }
                                            await localModels.delete(localModel.id)
                                        }
                                    },
                                    onCancel: { localModels.cancelDownload(localModel.id) },
                                    deleteBlockedReason: localModels.deletionBlockedReason(for: localModel.id)
                                )
                                .settingFocus(.localModel(localModel.id))
                            }
                        }
                    }
                }
            }
            SettingsCard("Language") {
                SettingRow(
                    "Language hint",
                    subtitle: languageWarning == nil ? "Improves accuracy when the language is known" : nil,
                    compactBottom: languageWarning != nil
                ) {
                    SelectControl(options: LanguageHint.allCases.map { ($0.label, $0) }, selection: $languageHint)
                }
                if let warning = languageWarning {
                    InlineStatus(.warning, warning)
                        .padding(.top, 2)
                        .padding(.bottom, theme.metrics.rowVerticalPadding)
                }
            }
            ContextSection(useSelectedText: $contextUseSelectedText, useClipboard: $contextUseClipboard)
            SettingsCard("Cleanup") {
                SettingRow(
                    "Remove filler words",
                    subtitle: "Strip common filler words (um, uh, ну, эм…) from the transcript before delivery"
                ) {
                    ThemeToggle(isOn: $removeFillerWords)
                }
            }
        }
        .onPageAppear {
            if case .localModel(let id) = activeWindowManager.highlightedSetting, focusedModelID != id {
                focusedModelID = id
            }
            migrateRetiredModel()
            startModelRefresh()
        }
        .onPageHidden {
            taskRunner.cancelAll()
            if focusedModelID != nil { focusedModelID = nil }
        }
        .onDisappear {
            taskRunner.cancelAll()
            feedHolder.stop()
        }
        .onChange(of: live.highlighted) { _, newValue in
            if case .localModel(let id) = newValue {
                focusedModelID = id
            }
        }
        .onChange(of: provider) { oldProvider, newProvider in
            let requested = newProvider == .custom ? customModelID : oldProvider == newProvider ? model : nil
            let normalized = commitSelection(provider: newProvider, model: requested)
            if newProvider == .custom {
                customModelID = normalized
            } else {
                model = normalized
            }
        }
        .onChange(of: model) { _, newModel in
            guard provider != .custom else { return }
            let normalized = commitSelection(provider: provider, model: newModel)
            if normalized != newModel { model = normalized }
        }
        .providerKeyProbe(
            account: provider.keychainAccount,
            missing: $providerKeyMissing,
            backend: keychainBackend
        )
    }

    private func commitSelection(provider: STTProviderKind, model: String?) -> String {
        if let selectionDefaults {
            return AppState.commitTranscriptionSelection(provider: provider, model: model, defaults: selectionDefaults)
        }
        return appState.commitTranscriptionSelection(provider: provider, model: model)
    }

    private func localModelOptions(models: LocalModelsSnapshot) -> [STTModelOption] {
        (LocalModelStore.models + models.customModels + models.orphanedModels)
            .filter { models.downloadedModelIDs.contains($0.id) || $0.id == model }
            .map { STTModelOption(id: $0.id, displayName: $0.displayName) }
    }

    static func extraLocalModels(
        provider: STTProviderKind, focusedModelID: String?, store: LocalModelStore
    ) -> [LocalModelStore.LocalModel] {
        extraLocalModels(
            provider: provider,
            focusedModelID: focusedModelID,
            models: LocalModelsSnapshot.capture(from: store)
        )
    }

    static func extraLocalModels(
        provider: STTProviderKind, focusedModelID: String?, models: LocalModelsSnapshot
    ) -> [LocalModelStore.LocalModel] {
        guard provider != .local else { return [] }
        let catalog = LocalModelStore.models + models.customModels + models.orphanedModels
        var seen: Set<String> = []
        var ids: [String] = []
        if let focusedModelID, seen.insert(focusedModelID).inserted {
            ids.append(focusedModelID)
        }
        for id in models.downloadErrors.keys.sorted() where seen.insert(id).inserted {
            ids.append(id)
        }
        return ids.compactMap { id in catalog.first { $0.id == id } }
    }

    private var uncoveredLocalModel: LocalModelStore.LocalModel? {
        guard provider == .local, LocalModelStore.engine(for: model) != .cohere,
            let code = languageHint.iso639Code,
            let selected = LocalModelStore.models.first(where: { $0.id == model }),
            selected.languages?.excludes(code) == true
        else { return nil }
        return selected
    }
}

private struct ContextSection: View {
    @Binding var useSelectedText: Bool
    @Binding var useClipboard: Bool

    var body: some View {
        SettingsCard("Context") {
            SettingRow(
                "Use selected text",
                subtitle: "When a transformation runs, include whatever text was selected as you started speaking"
            ) {
                ThemeToggle(isOn: $useSelectedText)
            }
            RowDivider()
            SettingRow(
                "Use clipboard",
                subtitle: "Also include the current clipboard — off by default, since it can hold passwords"
            ) {
                ThemeToggle(isOn: $useClipboard)
            }
        }
    }
}

struct LocalModelsSection: View {
    @Environment(\.pageVisibility) private var pageVisibility
    @Binding var selection: String
    let store: LocalModelStore
    var substitutesDeletedSelection = true
    var deletionRefreshToken = ""
    var snapshot: LocalModelsSnapshot?
    var onBodyEvaluated: (@MainActor () -> Void)?

    @State private var removingIDs: Set<String> = []
    @State private var feedHolder = PageDataFeedHolder<LocalModelsSnapshot>()

    private var tiers: [(tier: LocalModelStore.SizeTier, models: [LocalModelStore.LocalModel])] {
        LocalModelStore.SizeTier.allCases.compactMap { tier in
            let models = LocalModelStore.models.filter { $0.tier == tier }
            return models.isEmpty ? nil : (tier, models)
        }
    }

    var body: some View {
        let _ = deletionRefreshToken
        let _ = onBodyEvaluated?()
        let activeSnapshot: LocalModelsSnapshot =
            if let snapshot {
                snapshot
            } else {
                feedHolder.resolve(
                    visibility: pageVisibility,
                    initialRead: { LocalModelsSnapshot.capture(from: store, tracked: false) },
                    read: { LocalModelsSnapshot.capture(from: store, tracked: true) }
                ).value
            }
        let untiered = activeSnapshot.customModels + activeSnapshot.orphanedModels
        SettingsSection {
            SettingsCard("On-Device Models") {
                ForEach(Array(tiers.enumerated()), id: \.element.tier) { index, group in
                    if index > 0 { RowDivider() }
                    TierHeader(tier: group.tier)
                    ForEach(group.models) { model in
                        RowDivider()
                        row(for: model, snapshot: activeSnapshot)
                    }
                }
            }
            SettingsCard("Your Own Models") {
                ForEach(Array(untiered.enumerated()), id: \.element.id) { index, model in
                    if index > 0 { RowDivider() }
                    row(for: model, snapshot: activeSnapshot)
                }
                if !untiered.isEmpty { RowDivider() }
                HFAddModelRow(store: store)
            }
            HelperText(
                "Curated models download from Hugging Face and run fully offline. Speed is relative to the others here — all of them transcribe faster than realtime on Apple Silicon. Models no longer offered stay listed while they're still on disk, so you can keep using them or delete them to free space."
            )
            .padding(.horizontal, 4)
        }
        .onDisappear { feedHolder.stop() }
    }

    private func row(for model: LocalModelStore.LocalModel, snapshot: LocalModelsSnapshot) -> some View {
        LocalModelRow(
            model: model,
            isSelected: selection == model.id,
            isDownloaded: snapshot.downloadedModelIDs.contains(model.id),
            isCustom: snapshot.customModels.contains { $0.id == model.id },
            isOrphan: snapshot.orphanedModels.contains { $0.id == model.id },
            isRemoving: removingIDs.contains(model.id),
            progress: snapshot.downloadProgress[model.id],
            errorMessage: snapshot.downloadErrors[model.id],
            onSelect: { selection = model.id },
            onDownload: { Task { await store.download(model.id) } },
            onDelete: {
                Task {
                    removingIDs.insert(model.id)
                    defer { removingIDs.remove(model.id) }
                    await store.delete(model.id)
                    if substitutesDeletedSelection,
                        selection == model.id && !store.downloadedModelIDs.contains(model.id)
                    {
                        selection = LocalModelStore.firstDownloadedInCatalogOrder(store.downloadedModelIDs)
                    }
                }
            },
            onCancel: { store.cancelDownload(model.id) },
            deleteBlockedReason: store.deletionBlockedReason(for: model.id)
        )
        .settingFocus(.localModel(model.id))
    }
}

private struct TierHeader: View {
    @Environment(\.theme) private var theme
    let tier: LocalModelStore.SizeTier

    var body: some View {
        HStack(spacing: 8) {
            Text(tier.rawValue)
                .textRole(.caption)
                .monospacedDigit()
                .foregroundStyle(.ink(.accent))
                .frame(minWidth: 22)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    RoundedRectangle(cornerRadius: theme.metrics.badgeRadius, style: .continuous)
                        .fill(.fill(.badgeFill))
                )
            Text(tier.caption)
                .textRole(.detail)
                .foregroundStyle(.ink(.faint))
            Spacer(minLength: 0)
        }
        .padding(.vertical, 8)
    }
}

struct LocalModelRow: View {
    let model: LocalModelStore.LocalModel
    let isSelected: Bool
    let isDownloaded: Bool
    let isCustom: Bool
    var isOrphan = false
    var isRemoving = false
    var showsSelection = true
    let progress: Double?
    let errorMessage: String?
    let onSelect: () -> Void
    let onDownload: () -> Void
    let onDelete: () -> Void
    let onCancel: () -> Void
    var deleteBlockedReason: String?

    var body: some View {
        ModelDownloadRow(
            title: model.displayName,
            badge: isCustom ? .init(text: "HF", help: model.repoID) : nil,
            selection: showsSelection ? .init(isSelected: isSelected, isEnabled: isDownloaded, action: onSelect) : nil,
            progress: progress,
            errorMessage: errorMessage,
            onRetry: onDownload
        ) {
            if isOrphan {
                Text("No longer offered — delete to free space")
                    .textRole(.detail)
                    .foregroundStyle(.ink(.faint))
            } else {
                if let blurb = model.blurb {
                    Text(blurb)
                        .textRole(.detail)
                        .foregroundStyle(.ink(.label))
                        .fixedSize(horizontal: false, vertical: true)
                }
                LocalModelMetaLine(model: model)
            }
        } trailing: {
            trailingControl
        }
    }

    @ViewBuilder
    private var trailingControl: some View {
        if !isRemoving && progress == nil && !isDownloaded && isCustom {
            HStack(spacing: 6) {
                IconButton(
                    systemName: "trash",
                    accessibilityLabel: "Remove model",
                    hoverTint: .danger,
                    action: onDelete
                )
                .help("Remove model")
                ActionButton("Download", action: onDownload)
            }
        } else {
            DownloadStateControl(
                progress: progress,
                isDownloaded: isDownloaded,
                onDownload: onDownload,
                onDelete: onDelete,
                onCancel: onCancel,
                deleteBlockedReason: deleteBlockedReason,
                isRemoving: isRemoving
            )
        }
    }
}

struct HFAddModelRow: View {
    @Environment(\.theme) private var theme
    @Environment(\.windowManager) private var injectedWindowManager
    let store: LocalModelStore
    var validateRepo: @Sendable (HFModelRef) async throws -> HFValidator.Outcome = {
        try await HFValidator.validate($0)
    }
    var validateVariant: @Sendable (String, String) async throws -> HFValidator.ValidatedModel = {
        try await HFValidator.validateChosenVariant(repoID: $0, variant: $1)
    }
    @State private var isExpanded = false
    @State private var linkText = ""
    @State private var chosenVariant = ""
    @State private var phase: Phase = .idle
    @State private var validationGeneration: UInt64 = 0
    @State private var validationTask: Task<Void, Never>?

    private var activeWindowManager: WindowManager? { injectedWindowManager }

    private enum Phase: Equatable {
        case idle
        case checking
        case chooseVariant(repoID: String, candidates: [String])
        case validatingVariant
        case failed(String)
        case success(name: String, size: String, tokenizerNote: String?)
    }

    private var isBusy: Bool {
        switch phase {
        case .checking, .validatingVariant: true
        default: false
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if isExpanded {
                expandedContent
            } else {
                SettingRow("Hugging Face", subtitle: "Add a WhisperKit-compatible model from Hugging Face") {
                    ActionButton("Add from Hugging Face…") { isExpanded = true }
                        .libraryControlID("hf-add-open")
                }
            }
        }
        .padding(.vertical, isExpanded ? theme.metrics.rowVerticalPadding : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onPageAppear {
            if !isExpanded, activeWindowManager?.savedHFAddExpanded == true {
                isExpanded = true
            }
            if linkText.isEmpty, let saved = activeWindowManager?.savedHFAddLinkText, !saved.isEmpty {
                linkText = saved
            }
        }
        .onChange(of: isExpanded) { _, updated in
            activeWindowManager?.savedHFAddExpanded = updated
        }
        .onChange(of: linkText) { _, updated in
            activeWindowManager?.savedHFAddLinkText = updated
        }
        .onPageHidden {
            if isExpanded || !linkText.isEmpty || phase != .idle || validationTask != nil {
                collapse()
            }
        }
        .onDisappear {
            validationGeneration &+= 1
            validationTask?.cancel()
            validationTask = nil
        }
    }

    @ViewBuilder
    private var expandedContent: some View {
        HStack(spacing: 8) {
            EntryField(placeholder: "org/repo or a huggingface.co link", text: $linkText)
                .disabled(isBusy)
            ActionButton(isBusy ? "Validating…" : "Validate") { validate() }
                .disabled(isBusy || linkText.trimmingCharacters(in: .whitespaces).isEmpty)
                .libraryControlID("hf-add-validate")
            IconButton(
                systemName: "xmark",
                accessibilityLabel: "Cancel adding model",
                action: collapse
            )
            .disabled(isBusy)
            .help("Cancel")
        }
        phaseContent
    }

    @ViewBuilder
    private var phaseContent: some View {
        switch phase {
        case .idle:
            EmptyView()
        case .checking, .validatingVariant:
            InlineStatus(.working, "Checking repository on Hugging Face…")
        case .chooseVariant(let repoID, let candidates):
            VStack(alignment: .leading, spacing: 8) {
                HelperText("This repo has more than one model — choose one:")
                HStack(spacing: 8) {
                    SelectControl(options: candidates.map { ($0, $0) }, selection: $chosenVariant)
                    ActionButton("Use this model", role: .primary) { validateChosen(repoID: repoID) }
                }
            }
        case .failed(let message):
            InlineStatus(.error, message)
        case .success(let name, let size, let tokenizerNote):
            VStack(alignment: .leading, spacing: 6) {
                InlineStatus(.success, "Added \"\(name)\" (\(size)) — download it above.")
                if let tokenizerNote {
                    HelperText(tokenizerNote)
                }
            }
        }
    }

    private func validate() {
        validationTask?.cancel()
        validationGeneration &+= 1
        let activeGeneration = validationGeneration
        phase = .checking
        let text = linkText
        let validateRepo = self.validateRepo
        validationTask = Task {
            do {
                let ref = try HFModelRefParser.parse(text)
                let outcome = try await validateRepo(ref)
                guard !Task.isCancelled, validationGeneration == activeGeneration else { return }
                validationTask = nil
                switch outcome {
                case .validated(let model):
                    commit(model)
                case .chooseVariant(let repoID, let candidates):
                    guard !candidates.isEmpty else {
                        phase = .failed("No model-variant folders found in this repo.")
                        return
                    }
                    chosenVariant = candidates[0]
                    phase = .chooseVariant(repoID: repoID, candidates: candidates)
                }
            } catch {
                guard !Task.isCancelled, validationGeneration == activeGeneration else { return }
                validationTask = nil
                phase = .failed(error.localizedDescription)
            }
        }
    }

    private func validateChosen(repoID: String) {
        validationTask?.cancel()
        validationGeneration &+= 1
        let activeGeneration = validationGeneration
        phase = .validatingVariant
        let variant = chosenVariant
        let validateVariant = self.validateVariant
        validationTask = Task {
            do {
                let model = try await validateVariant(repoID, variant)
                guard !Task.isCancelled, validationGeneration == activeGeneration else { return }
                validationTask = nil
                commit(model)
            } catch {
                guard !Task.isCancelled, validationGeneration == activeGeneration else { return }
                validationTask = nil
                phase = .failed(error.localizedDescription)
            }
        }
    }

    private func commit(_ model: HFValidator.ValidatedModel) {
        store.addCustomModel(
            LocalModelStore.LocalModel(
                repoID: model.repoID,
                variant: model.variant,
                displayName: model.displayName,
                sizeLabel: model.sizeLabel
            )
        )
        phase = .success(name: model.displayName, size: model.sizeLabel, tokenizerNote: model.tokenizerNote)
    }

    private func collapse() {
        validationGeneration &+= 1
        validationTask?.cancel()
        validationTask = nil
        isExpanded = false
        linkText = ""
        chosenVariant = ""
        phase = .idle
        activeWindowManager?.savedHFAddExpanded = false
        activeWindowManager?.savedHFAddLinkText = ""
    }
}

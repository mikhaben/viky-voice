import SwiftUI

struct TranscriptionSettingsView: View {
    let appState: AppState
    var keychainBackend: (any KeychainBackend)? = nil
    var selectionDefaults: UserDefaults? = nil
    @AppStorage(SettingsKeys.sttProvider) private var provider: STTProviderKind = SettingsDefaults.sttProvider
    @AppStorage(SettingsKeys.sttModel) private var model = SettingsDefaults.sttModel
    @AppStorage(SettingsKeys.customBaseURL) private var customBaseURL = SettingsDefaults.customBaseURL
    @AppStorage(SettingsKeys.customModelID) private var customModelID = SettingsDefaults.customModelID
    @AppStorage(SettingsKeys.languageHint) private var languageHint: LanguageHint = SettingsDefaults.languageHint
    @AppStorage(SettingsKeys.contextUseSelectedText) private var contextUseSelectedText = SettingsDefaults
        .contextUseSelectedText
    @AppStorage(SettingsKeys.contextUseClipboard) private var contextUseClipboard = SettingsDefaults.contextUseClipboard
    @AppStorage(SettingsKeys.removeFillerWords) private var removeFillerWords = SettingsDefaults.removeFillerWords
    // Shared, not view-local: download progress must survive pane navigation.
    private let localModels = LocalModelStore.shared
    /// Whether the Keychain has no key for the current provider's account — driven by
    /// `providerKeyProbe`, not read in `body` (`Keychain.get` is synchronous SecItem IPC). The
    /// `needsAPIKey` gate lives at the read sites, since the probe reads the raw slot.
    @State private var providerKeyMissing = false

    /// Why this provider can't transcribe yet, or `nil` when it's ready — a missing cloud key, or a
    /// local provider whose selected model isn't downloaded. Surfaced as a single hint, mirroring
    /// the Voice pane.
    private var configBlockedReason: String? {
        if provider.needsAPIKey && providerKeyMissing {
            return missingAPIKeyMessage(provider: provider.label)
        }
        if provider == .local && !localModels.downloadedModelIDs.contains(model) {
            return "Download a model below to transcribe on-device."
        }
        return nil
    }

    var body: some View {
        SettingsPane {
            SettingsGroup("Provider") {
                ProviderModelRows(
                    providers: STTProviderKind.pickerOrder.map { ($0.label, $0) }, provider: $provider,
                    models: provider == .local ? localModelOptions : TranscriptionCatalog.models(for: provider),
                    model: $model, showsModel: provider != .custom,
                    customHint: provider.allowsCustomModel ? "Any OpenRouter model id" : nil)
                if provider == .custom {
                    GlassDivider()
                    SettingsRow("Model", subtitle: "Model id your server expects") {
                        GlassTextField(placeholder: "Model id", text: $customModelID)
                    }
                    GlassDivider()
                    SettingsRow(
                        "Base URL",
                        subtitle:
                            "Your OpenAI-compatible server — a base URL (…/v1) or the full …/audio/transcriptions endpoint"
                    ) {
                        VStack(alignment: .trailing, spacing: 3) {
                            GlassTextField(placeholder: "https://…", text: $customBaseURL)
                            if isPlaintextRemoteEndpoint(customBaseURL) {
                                Text("Plaintext http:// off this machine sends audio and key unencrypted")
                                    .font(.system(size: 10))
                                    .foregroundStyle(Color.secondary)
                            }
                        }
                    }
                }
            }
            if provider == .local {
                LocalModelsSection(selection: $model, store: localModels)
            }
            if let reason = configBlockedReason {
                AlertHint(text: reason).padding(.horizontal, 2)
            }
            SettingsGroup("Language") {
                // A hint the selected engine can't honor is dropped silently — the row has to say
                // so, or the selection looks honored when it isn't. `droppedLanguageNote` reads the
                // engine's own coverage (Voxtral's 13, Parakeet's 31, Cohere's 14) and is the same
                // derivation the pipeline and the MCP echo use, so the three can't drift.
                let droppedNote = provider.droppedLanguageNote(for: languageHint, model: model)
                // Any on-device model whose curated language list is exhaustive gets the friendlier
                // wording, which names the model and points at a Whisper. The Whispers list a
                // sample of their ~99 for the tooltip, so `excludes` declines to answer for them.
                let uncoveredModel = uncoveredLocalModel
                let languageSubtitle =
                    if let uncoveredModel {
                        "\(uncoveredModel.displayName) covers \(uncoveredModel.languages?.summary ?? "fewer languages") and this isn't one — a Whisper model covers ~99."
                    } else if let droppedNote {
                        droppedNote
                    } else {
                        "Improves accuracy when the language is known"
                    }
                SettingsRow(
                    "Language hint",
                    subtitle: languageSubtitle,
                    alert: droppedNote != nil || uncoveredModel != nil
                ) {
                    PopupControl(options: LanguageHint.allCases.map { ($0.label, $0) }, selection: $languageHint)
                }
            }
            ContextSection(useSelectedText: $contextUseSelectedText, useClipboard: $contextUseClipboard)
            SettingsGroup("Cleanup") {
                SettingsRow(
                    "Remove filler words",
                    subtitle: "Strip common filler words (um, uh, ну, эм…) from the transcript before delivery"
                ) {
                    SettingsToggle(isOn: $removeFillerWords)
                }
            }
        }
        // Re-scans disk for downloaded on-device models every time this pane appears — cheap,
        // and the download/delete affordances below need to reflect anything that changed while
        // the pane was off-screen.
        .task {
            localModels.refresh()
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
        .providerKeyProbe(account: provider.keychainAccount, missing: $providerKeyMissing, backend: keychainBackend)
    }

    private func commitSelection(provider: STTProviderKind, model: String?) -> String {
        if let selectionDefaults {
            return AppState.commitTranscriptionSelection(provider: provider, model: model, defaults: selectionDefaults)
        }
        return appState.commitTranscriptionSelection(provider: provider, model: model)
    }

    private var localModelOptions: [STTModelOption] {
        (LocalModelStore.models + localModels.customModels + localModels.orphanedModels)
            .filter { localModels.downloadedModelIDs.contains($0.id) || $0.id == model }
            .map { STTModelOption(id: $0.id, displayName: $0.displayName) }
    }

    /// The selected on-device model when it is known not to cover the chosen language, or `nil`.
    /// Cohere has its own wording — its failure is worse (no auto-detect, so the audio decodes as
    /// English rather than being mistranscribed in the right script) — so it is excluded here.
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
        SettingsSection {
            SettingsGroup("Context") {
                SettingsRow(
                    "Use selected text",
                    subtitle: "When a transformation runs, include whatever text was selected as you started speaking"
                ) {
                    SettingsToggle(isOn: $useSelectedText)
                }
                GlassDivider()
                SettingsRow(
                    "Use clipboard",
                    subtitle: "Also include the current clipboard — off by default, since it can hold passwords"
                ) {
                    SettingsToggle(isOn: $useClipboard)
                }
            }

        }
    }
}

/// The on-device model list for `.local`: download / progress / delete per curated WhisperKit
/// variant, custom Hugging Face models the user added, and the radio selection that feeds
/// `sttModel`.
struct LocalModelsSection: View {
    @Binding var selection: String
    let store: LocalModelStore
    var substitutesDeletedSelection = true

    /// Curated models bucketed by tier, in tier order. A tier with nothing in it is dropped, so
    /// the ladder always describes what's actually on offer. Grouping beats a per-row badge here
    /// because tiers hold more than one model: the two mid-size options differ by what they cover,
    /// not by which is better, and a header is the honest place to say so once.
    private var tiers: [(tier: LocalModelStore.SizeTier, models: [LocalModelStore.LocalModel])] {
        LocalModelStore.SizeTier.allCases.compactMap { tier in
            let models = LocalModelStore.models.filter { $0.tier == tier }
            return models.isEmpty ? nil : (tier, models)
        }
    }

    /// Models with no tier: the ones the user added from Hugging Face, plus downloads the catalog
    /// no longer offers. They get their own group — filing an arbitrary HF repo under a size tier
    /// would be inventing a fact about it.
    private var untiered: [LocalModelStore.LocalModel] {
        store.customModels + store.orphanedModels
    }

    var body: some View {
        SettingsSection {
            SettingsGroup("On-Device Models") {
                ForEach(Array(tiers.enumerated()), id: \.element.tier) { index, group in
                    if index > 0 { GlassDivider() }
                    TierHeader(tier: group.tier)
                    ForEach(group.models) { model in
                        GlassDivider()
                        row(for: model)
                    }
                }
            }
            SettingsGroup("Your Own Models") {
                ForEach(Array(untiered.enumerated()), id: \.element.id) { index, model in
                    if index > 0 { GlassDivider() }
                    row(for: model)
                }
                if !untiered.isEmpty { GlassDivider() }
                HFAddModelRow(store: store)
            }
            Footnote(
                "Curated models download from Hugging Face and run fully offline. Speed is relative to the others here — all of them transcribe faster than realtime on Apple Silicon. Models no longer offered stay listed while they're still on disk, so you can keep using them or delete them to free space."
            )
            .padding(.horizontal, 2)
        }
    }

    private func row(for model: LocalModelStore.LocalModel) -> some View {
        LocalModelRow(
            model: model, isSelected: selection == model.id,
            isDownloaded: store.downloadedModelIDs.contains(model.id),
            // "Custom" = a user-added Hugging Face model (deletable even before download),
            // not merely a non-curated repo — the curated Parakeet lives in its own repo
            // but is not user-added, so it must not get the HF badge or the delete button.
            isCustom: store.customModels.contains { $0.id == model.id },
            isOrphan: store.orphanedModels.contains { $0.id == model.id },
            progress: store.downloadProgress[model.id], errorMessage: store.downloadErrors[model.id],
            onSelect: { selection = model.id },
            onDownload: { Task { await store.download(model.id) } },
            onDelete: {
                Task {
                    await store.delete(model.id)
                    if substitutesDeletedSelection,
                        selection == model.id && !store.downloadedModelIDs.contains(model.id)
                    {
                        // `downloadedModelIDs` is a Set — picking `.first` handed the user a
                        // different model per launch. Fall back in the curated order instead.
                        selection = LocalModelStore.firstDownloadedInCatalogOrder(
                            store.downloadedModelIDs)
                    }
                }
            },
            onCancel: { store.cancelDownload(model.id) },
            deleteBlockedReason: store.deletionBlockedReason(for: model.id)
        )
        .settingFocus(.localModel(model.id))
    }
}

/// The size-tier divider inside the models card: the badge plus one line on what that tier buys.
private struct TierHeader: View {
    let tier: LocalModelStore.SizeTier

    var body: some View {
        HStack(spacing: 8) {
            Text(tier.rawValue)
                .font(.system(size: 9.5, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(Color.csTitle)
                .frame(minWidth: 18)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .chipBackground(radius: 5)
            Text(tier.caption)
                .font(.system(size: 10.5))
                .foregroundStyle(Color.csFaint)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 14)
        .background(Color.csWell.opacity(0.4))
    }
}

struct LocalModelRow: View {
    let model: LocalModelStore.LocalModel
    let isSelected: Bool
    let isDownloaded: Bool
    let isCustom: Bool
    /// Downloaded but no longer in the curated list. Still selectable and still works — dropping a
    /// model from the catalog must not break a setup that was running on it.
    var isOrphan: Bool = false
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
            selection: .init(isSelected: isSelected, isEnabled: isDownloaded, action: onSelect),
            progress: progress, errorMessage: errorMessage
        ) {
            if isOrphan {
                Text("No longer offered — delete to free space")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color.csFaint)
            } else {
                if let blurb = model.blurb {
                    Text(blurb)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color.csLabel)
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
        // A user-added Hugging Face model is deletable even before it's downloaded, so it pairs a
        // trash button with Download — the one state the shared control doesn't cover.
        if progress == nil && !isDownloaded && isCustom {
            HStack(spacing: 6) {
                GhostIconButton(systemName: "trash", hoverTint: .csRed, action: onDelete)
                    .accessibilityLabel("Remove model")
                GlassButton("Download", action: onDownload)
            }
        } else {
            DownloadStateControl(
                progress: progress, isDownloaded: isDownloaded, onDownload: onDownload,
                onDelete: onDelete, onCancel: onCancel, deleteBlockedReason: deleteBlockedReason)
        }
    }
}

/// "Add from Hugging Face…" affordance at the bottom of the on-device models list: a link/id
/// field behind a disclosure button, validated against the Hugging Face API (`HFValidator`)
/// before the resulting model is added to `LocalModelStore.customModels`.
private struct HFAddModelRow: View {
    let store: LocalModelStore
    @State private var isExpanded = false
    @State private var linkText = ""
    @State private var chosenVariant = ""
    @State private var phase: Phase = .idle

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
                GlassButton("Add from Hugging Face…") { isExpanded = true }
            }
        }
        .padding(.vertical, 11)
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var expandedContent: some View {
        HStack(spacing: 8) {
            GlassTextField(placeholder: "org/repo or a huggingface.co link", text: $linkText)
                .disabled(isBusy)
            GlassButton(isBusy ? "Validating…" : "Validate") { validate() }
                .disabled(isBusy || linkText.trimmingCharacters(in: .whitespaces).isEmpty)
            GhostIconButton(systemName: "xmark", action: collapse)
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
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Checking…").font(.system(size: 10.5)).foregroundStyle(Color.csFaint)
            }
        case .chooseVariant(let repoID, let candidates):
            VStack(alignment: .leading, spacing: 6) {
                Text("This repo has more than one model — choose one:")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color.csFaint)
                HStack(spacing: 8) {
                    PopupControl(options: candidates.map { ($0, $0) }, selection: $chosenVariant)
                    GlassButton("Use this model") { validateChosen(repoID: repoID) }
                }
            }
        case .failed(let message):
            Text(message)
                .font(.system(size: 10.5))
                .foregroundStyle(Color.csRed)
                .fixedSize(horizontal: false, vertical: true)
        case .success(let name, let size, let tokenizerNote):
            VStack(alignment: .leading, spacing: 3) {
                Text("Added \"\(name)\" (\(size)) — download it above.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color.csOk)
                if let tokenizerNote {
                    Text(tokenizerNote)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color.csFaint)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func validate() {
        phase = .checking
        let text = linkText
        Task {
            do {
                let ref = try HFModelRefParser.parse(text)
                switch try await HFValidator.validate(ref) {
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
                phase = .failed(error.localizedDescription)
            }
        }
    }

    private func validateChosen(repoID: String) {
        phase = .validatingVariant
        let variant = chosenVariant
        Task {
            do {
                let model = try await HFValidator.validateChosenVariant(repoID: repoID, variant: variant)
                commit(model)
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    private func commit(_ model: HFValidator.ValidatedModel) {
        store.addCustomModel(
            LocalModelStore.LocalModel(
                repoID: model.repoID, variant: model.variant, displayName: model.displayName,
                sizeLabel: model.sizeLabel))
        phase = .success(name: model.displayName, size: model.sizeLabel, tokenizerNote: model.tokenizerNote)
    }

    private func collapse() {
        isExpanded = false
        linkText = ""
        chosenVariant = ""
        phase = .idle
    }
}

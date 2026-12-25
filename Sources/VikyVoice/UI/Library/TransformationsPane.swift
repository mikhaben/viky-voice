import AppKit
import Foundation
import SwiftUI

struct TransformationsListView: MainWindowPage {
    static var pane: Pane { .transformations }

    private struct LiveData: Equatable {
        let transformations: [TransformationPreset]
        let activeTransformationID: UUID?
        let settingsLoadFailure: StoreLoadFailure?
        let transformationsRecovery: StoreFileRecovery?

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.activeTransformationID == rhs.activeTransformationID
                && lhs.settingsLoadFailure == rhs.settingsLoadFailure
                && lhs.transformationsRecovery == rhs.transformationsRecovery
                && lhs.transformations.count == rhs.transformations.count
                && zip(lhs.transformations, rhs.transformations).allSatisfy { left, right in
                    left.id == right.id
                        && left.name == right.name
                        && left.provider == right.provider
                        && left.unsupportedProviderID == right.unsupportedProviderID
                        && left.model == right.model
                        && left.systemPrompt == right.systemPrompt
                        && left.dateAdded == right.dateAdded
                }
        }
    }

    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.pageVisibility) var pageVisibility
    @Environment(\.windowManager) private var injectedWindowManager
    @Bindable var store: Store
    var keychainBackend: (any KeychainBackend)? = nil
    var verifyAPIKey: APIKeyVerifier.VerifyClosure? = nil
    var hooks: MainWindowPageHooks? = nil
    @State private var feedHolder = PageDataFeedHolder<LiveData>()
    @State private var editingTransformation: TransformationPreset?
    @State private var isPresentingNew = false
    @State private var keyProbeRevision = 0
    @State private var searchText: String
    @State private var showDeletedWhileEditingAlert = false
    @AppStorage(SettingsKeys.transformationsViewMode) private var viewMode = SettingsDefaults.transformationsViewMode

    init(
        store: Store,
        keychainBackend: (any KeychainBackend)? = nil,
        verifyAPIKey: APIKeyVerifier.VerifyClosure? = nil,
        hooks: MainWindowPageHooks? = nil,
        initialSearchText: String = ""
    ) {
        self.store = store
        self.keychainBackend = keychainBackend
        self.verifyAPIKey = verifyAPIKey
        self.hooks = hooks
        self._searchText = State(initialValue: initialSearchText)
    }

    private var activeWindowManager: WindowManager { injectedWindowManager ?? .shared }

    func handlePageShown() {
        KeyPresenceStore.store(for: keychainBackend).refreshAllKnown()
    }

    private func filteredTransformations(from items: [TransformationPreset]) -> [TransformationPreset] {
        guard !searchText.isEmpty else { return items }
        return items.filter { preset in
            preset.name.localizedStandardContains(searchText)
                || preset.model.localizedStandardContains(searchText)
                || preset.systemPrompt.localizedStandardContains(searchText)
        }
    }

    var pageContent: some View {
        let feed = feedHolder.resolve(
            visibility: pageVisibility,
            pane: .transformations,
            hooks: hooks,
            read: {
                LiveData(
                    transformations: store.transformations,
                    activeTransformationID: store.activeTransformationID,
                    settingsLoadFailure: store.settingsLoadFailure,
                    transformationsRecovery: store.transformationsRecovery
                )
            }
        )
        let live = feed.value
        LibraryPane(
            items: filteredTransformations(from: live.transformations),
            isStoreEmpty: live.transformations.isEmpty,
            searchText: $searchText,
            viewMode: $viewMode,
            emptyIcon: "wand.and.stars",
            emptyTitle: "No Transformations",
            emptyDescription:
                "Add a preset to have an AI clean up, reformat, or rewrite your transcripts automatically.",
            sectionLabel: "Presets",
            toolbarTrailing: {
                ActionButton("Add Preset", role: .standard) { isPresentingNew = true }
            },
            listHeader: { EmptyView() },
            notice: {
                storeNotice(failure: live.settingsLoadFailure, recovery: live.transformationsRecovery)
            },
            row: { preset in
                TransformationRow(
                    preset: preset,
                    isActive: live.activeTransformationID == preset.id,
                    keyProbeRevision: keyProbeRevision,
                    keychainBackend: keychainBackend,
                    onToggleActive: {
                        store.activeTransformationID =
                            store.activeTransformationID == preset.id ? nil : preset.id
                    },
                    onEdit: { editingTransformation = preset },
                    onDelete: { store.deleteTransformation(preset) }
                )
            },
            card: { preset in
                TransformationCard(
                    preset: preset,
                    isActive: live.activeTransformationID == preset.id,
                    keyProbeRevision: keyProbeRevision,
                    keychainBackend: keychainBackend,
                    onToggleActive: {
                        store.activeTransformationID =
                            store.activeTransformationID == preset.id ? nil : preset.id
                    },
                    onEdit: { editingTransformation = preset },
                    onDelete: { store.deleteTransformation(preset) }
                )
            }
        )
        .sheet(item: $editingTransformation, onDismiss: { keyProbeRevision += 1 }) { preset in
            TransformationEditorView(
                title: "Edit Preset",
                keychainBackend: keychainBackend,
                runTransform: hooks?.transformRunner,
                verifyAPIKey: verifyAPIKey,
                preset: preset,
                onKeyChanged: { keyProbeRevision += 1 }
            ) { updated in
                if !store.updateTransformation(updated) {
                    showDeletedWhileEditingAlert = true
                }
            }
            .environment(\.theme, theme)
            .environment(\.colorScheme, colorScheme)
        }
        .sheet(isPresented: $isPresentingNew, onDismiss: { keyProbeRevision += 1 }) {
            TransformationEditorView(
                title: "New Preset",
                keychainBackend: keychainBackend,
                runTransform: hooks?.transformRunner,
                verifyAPIKey: verifyAPIKey,
                preset: TransformationPreset(
                    id: UUID(), name: "", provider: .groq,
                    model: TranscriptionCatalog.defaultTransformModel(for: .groq), systemPrompt: ""),
                onKeyChanged: { keyProbeRevision += 1 }
            ) { created in
                store.addTransformation(created)
            }
            .environment(\.theme, theme)
            .environment(\.colorScheme, colorScheme)
        }
        .alert("Transformation Deleted", isPresented: $showDeletedWhileEditingAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("This transformation was deleted while you were editing it.")
        }
        .onChange(of: searchText) { _, newValue in
            activeWindowManager.setSavedSearchText(newValue, for: .transformations)
        }
        .onPageHidden {
            if !searchText.isEmpty { searchText = "" }
            if editingTransformation != nil { editingTransformation = nil }
            if isPresentingNew { isPresentingNew = false }
            if showDeletedWhileEditingAlert { showDeletedWhileEditingAlert = false }
        }
        .onDisappear { feedHolder.stop() }
    }

    @ViewBuilder
    private func storeNotice(failure: StoreLoadFailure?, recovery: StoreFileRecovery?) -> some View {
        if let failure {
            InlineStatus(
                .error,
                "\(failure.localizedDescription). Changes won’t be saved until it is resolved.",
                actionTitle: "Show in Finder"
            ) {
                NSWorkspace.shared.open(Store.appSupportDirectory)
            }
        } else if let recovery {
            HStack(spacing: 8) {
                InlineStatus(
                    .warning,
                    "Saved presets were \(recovery.reason) and backed up to \(recovery.backupName).",
                    actionTitle: "Show in Finder"
                ) {
                    NSWorkspace.shared.open(Store.appSupportDirectory)
                }
                IconButton(
                    systemName: "xmark",
                    accessibilityLabel: "Dismiss notice",
                    size: 28,
                    iconSize: 11
                ) {
                    store.dismissTransformationsRecovery()
                }
                .help("Dismiss")
                .libraryControlID("dismiss-transformations-recovery")
            }
        }
    }
}

enum TransformationPresetIssue: Equatable {
    case missingAPIKey
    case missingLocalModel
}

private struct TransformationProviderLine: View {
    let preset: TransformationPreset
    let issue: TransformationPresetIssue?

    var body: some View {
        HStack(spacing: 4) {
            if let issue {
                Image(systemName: issue == .missingAPIKey ? "exclamationmark.triangle.fill" : "arrow.down.circle")
                    .iconRole(.badge)
                    .foregroundStyle(issue == .missingAPIKey ? .ink(.danger) : .ink(.warning))
                    .accessibilityHidden(true)
            }
            Text(text)
                .textRole(.caption)
                .foregroundStyle(textInk)
                .lineLimit(1)
        }
    }

    private var text: String {
        let base = "\(preset.providerLabel) · \(preset.model)"
        return switch issue {
        case .missingAPIKey: "\(base) — no API key"
        case .missingLocalModel: "\(base) — model not downloaded"
        case nil: base
        }
    }

    private var textInk: ThemeInk {
        switch issue {
        case .missingAPIKey: .ink(.danger)
        case .missingLocalModel: .ink(.warning)
        case nil: .ink(.faint)
        }
    }
}

private struct TransformationRow: View {
    @Environment(\.localTextModelStore) private var injectedTextModels
    let preset: TransformationPreset
    let isActive: Bool
    var keyProbeRevision = 0
    var keychainBackend: (any KeychainBackend)? = nil
    let onToggleActive: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    @State private var providerKeyMissing = false

    private var textModels: LocalTextModelStore { injectedTextModels ?? .shared }

    private var issue: TransformationPresetIssue? {
        if providerKeyMissing { return .missingAPIKey }
        if preset.provider == .local, !textModels.isInstalled(preset.model) {
            return .missingLocalModel
        }
        return nil
    }

    var body: some View {
        LibraryRow(isActive: isActive) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(preset.name.isEmpty ? "Untitled" : preset.name)
                        .textRole(.row)
                        .foregroundStyle(.ink(.title))
                        .lineLimit(1)
                    Text(preset.systemPrompt)
                        .textRole(.detail)
                        .foregroundStyle(.ink(.label))
                        .lineLimit(1)
                    TransformationProviderLine(preset: preset, issue: issue)
                        .libraryControlID(
                            issue == .missingAPIKey
                                ? "transformation-missing-key-\(preset.id.uuidString)"
                                : "transformation-provider-\(preset.id.uuidString)"
                        )
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 2) {
                    IconButton(
                        systemName: "pencil", accessibilityLabel: "Edit preset", size: 28, iconSize: 12, action: onEdit
                    )
                    .help("Edit")
                    .libraryControlID("transformation-edit-\(preset.id.uuidString)")
                    IconButton(
                        systemName: "trash",
                        accessibilityLabel: "Delete preset",
                        size: 28,
                        iconSize: 12,
                        hoverTint: .danger,
                        action: onDelete
                    )
                    .help("Delete")
                    RadioDot(isOn: isActive, onHelp: "Deactivate", offHelp: "Set active", action: onToggleActive)
                }
            }
        }
        .providerKeyProbe(
            account: preset.provider.keychainAccount,
            missing: $providerKeyMissing,
            revision: keyProbeRevision,
            backend: keychainBackend
        )
    }
}

private struct TransformationCard: View {
    @Environment(\.localTextModelStore) private var injectedTextModels
    let preset: TransformationPreset
    let isActive: Bool
    var keyProbeRevision = 0
    var keychainBackend: (any KeychainBackend)? = nil
    let onToggleActive: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    @State private var providerKeyMissing = false

    private var textModels: LocalTextModelStore { injectedTextModels ?? .shared }

    private var issue: TransformationPresetIssue? {
        if providerKeyMissing { return .missingAPIKey }
        if preset.provider == .local, !textModels.isInstalled(preset.model) {
            return .missingLocalModel
        }
        return nil
    }

    var body: some View {
        LibraryCard(isActive: isActive, onDoubleClick: onEdit) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(preset.name.isEmpty ? "Untitled" : preset.name)
                        .textRole(.row)
                        .foregroundStyle(.ink(.title))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    RadioDot(isOn: isActive, onHelp: "Deactivate", offHelp: "Set active", action: onToggleActive)
                }
                Text(preset.systemPrompt)
                    .textRole(.detail)
                    .foregroundStyle(.ink(.label))
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                TransformationProviderLine(preset: preset, issue: issue)
                    .libraryControlID(
                        issue == .missingAPIKey
                            ? "transformation-missing-key-\(preset.id.uuidString)"
                            : "transformation-provider-\(preset.id.uuidString)"
                    )
                Spacer(minLength: 0)
                LibraryCardFooter(date: preset.dateAdded, onEdit: onEdit, onDelete: onDelete)
                    .libraryControlID("transformation-card-footer-\(preset.id.uuidString)")
            }
        }
        .providerKeyProbe(
            account: preset.provider.keychainAccount,
            missing: $providerKeyMissing,
            revision: keyProbeRevision,
            backend: keychainBackend
        )
    }
}

private struct RepairKeyTarget: Identifiable, Equatable {
    let account: String
    let providerLabel: String
    var id: String { account }
}

struct TransformationEditorView: View {
    typealias TransformRunner = @Sendable (TransformProviderKind, String, String, String) async throws -> String

    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    let title: String
    var keychainBackend: (any KeychainBackend)? = nil
    var runTransform: TransformRunner? = nil
    var verifyAPIKey: APIKeyVerifier.VerifyClosure? = nil
    @State var preset: TransformationPreset
    let onKeyChanged: () -> Void
    let onSave: (TransformationPreset) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var testInput: String
    @State private var testOutput: String?
    @State private var testFailure: TransformationTestFailure?
    @State private var keyRepairedMessage: String?
    @State private var isTesting = false
    @State private var testTask: Task<Void, Never>?
    @State private var testRequestID = 0
    @State private var providerKeyMissing = false
    @State private var keyProbeNonce = 0
    @State private var repairingKey: RepairKeyTarget?

    init(
        title: String,
        keychainBackend: (any KeychainBackend)? = nil,
        runTransform: TransformRunner? = nil,
        verifyAPIKey: APIKeyVerifier.VerifyClosure? = nil,
        preset: TransformationPreset,
        initialTestInput: String = "",
        initialTestOutput: String? = nil,
        initialTestFailure: TransformationTestFailure? = nil,
        onKeyChanged: @escaping () -> Void = {},
        onSave: @escaping (TransformationPreset) -> Void
    ) {
        self.title = title
        self.keychainBackend = keychainBackend
        self.runTransform = runTransform
        self.verifyAPIKey = verifyAPIKey
        self._preset = State(initialValue: preset)
        self._testInput = State(initialValue: initialTestInput)
        self._testOutput = State(initialValue: initialTestOutput)
        self._testFailure = State(initialValue: initialTestFailure)
        self.onKeyChanged = onKeyChanged
        self.onSave = onSave
    }

    private var isCustomModel: Bool {
        !TranscriptionCatalog.transformPickerModels(for: preset.provider, selected: preset.model)
            .contains { $0.id == preset.model }
    }

    private var canSave: Bool {
        !preset.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !preset.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !(isCustomModel && preset.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.metrics.sheetRadius, style: .continuous)
        VStack(spacing: 0) {
            EditorHeader(title: title)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    SettingsCard {
                        SettingRow("Name") {
                            EntryField(placeholder: "e.g. Polish for email", text: $preset.name, width: 220)
                        }
                        RowDivider()
                        TextModelSettingsRows(provider: $preset.provider, model: $preset.model)
                            .libraryControlID("transformation-model-rows")
                    }
                    .onChange(of: preset.provider) { _, newProvider in
                        invalidateTestResult()
                        let validIDs = Set(
                            TranscriptionCatalog.transformPickerModels(for: newProvider, selected: preset.model)
                                .map(\.id)
                        )
                        if !validIDs.contains(preset.model) {
                            preset.model = TranscriptionCatalog.defaultTransformModel(for: newProvider)
                        }
                    }
                    .onChange(of: preset.model) { _, _ in
                        invalidateTestResult()
                    }

                    if providerKeyMissing, let account = preset.provider.keychainAccount {
                        InlineStatus(
                            .warning,
                            "\(missingAPIKeyMessage(provider: preset.provider.label)) Dictations using this preset will fail.",
                            actionTitle: "Add API Key"
                        ) {
                            repairingKey = RepairKeyTarget(account: account, providerLabel: preset.provider.label)
                        }
                        .libraryControlID("transformation-add-api-key")
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("SYSTEM PROMPT")
                            .textRole(.caption)
                            .foregroundStyle(.ink(.faint))
                        PlainTextEditor(text: $preset.systemPrompt)
                            .padding(8)
                            .frame(minHeight: 112)
                            .background { Surface(kind: .well, cornerRadius: theme.metrics.fieldRadius) }
                            .clipShape(RoundedRectangle(cornerRadius: theme.metrics.fieldRadius, style: .continuous))
                            .overlay(alignment: .topLeading) {
                                if preset.systemPrompt.isEmpty {
                                    Text(
                                        "e.g. Rewrite as a clear, polished message. Fix grammar and punctuation; keep my meaning and tone."
                                    )
                                    .textRole(.detail)
                                    .foregroundStyle(.ink(.faint))
                                    .padding(.leading, 13)
                                    .padding(.top, 8)
                                    .allowsHitTesting(false)
                                }
                            }
                        HelperText(
                            "Write instructions for how to transform the transcript. Your dictated text is added automatically."
                        )
                    }
                }
                .padding(20)
            }
            RowDivider()
            testSection
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background {
                    ZStack {
                        Rectangle().fill(.fill(.sheet))
                        if theme.id == .folio { PaperGrainOverlay(opacity: 0.78) }
                    }
                }
            EditorFooter(canSave: canSave, onCancel: { dismiss() }) {
                preset.name = preset.name.trimmingCharacters(in: .whitespacesAndNewlines)
                onSave(preset)
                dismiss()
            }
            .libraryControlID("transformation-editor-footer")
        }
        .frame(width: 480, height: 610)
        .background { Surface(kind: .sheet) }
        .clipShape(shape)
        .presentationBackground(.clear)
        .providerKeyProbe(
            account: preset.provider.keychainAccount,
            missing: $providerKeyMissing,
            revision: keyProbeNonce,
            backend: keychainBackend
        )
        .sheet(item: $repairingKey) { target in
            TransformationAPIKeyRepairSheet(
                account: target.account,
                providerLabel: target.providerLabel,
                keychainBackend: keychainBackend,
                verifyAPIKey: verifyAPIKey,
                onSaved: {
                    keyProbeNonce += 1
                    onKeyChanged()
                    let isStillMissing =
                        preset.provider.keychainAccount.map {
                            KeyPresenceStore.store(for: keychainBackend).presence(for: $0).isMissing
                        } ?? false
                    if !isStillMissing, testFailure != nil {
                        testFailure = nil
                        keyRepairedMessage = "\(target.providerLabel) API key saved."
                    } else if isStillMissing {
                        keyRepairedMessage = nil
                    }
                },
                onDone: {
                    repairingKey = nil
                }
            )
            .environment(\.theme, theme)
            .environment(\.colorScheme, colorScheme)
        }
        .onDisappear { testTask?.cancel() }
    }

    private var testSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("TEST")
                .textRole(.caption)
                .foregroundStyle(.ink(.faint))
            HStack(spacing: 8) {
                EntryField(placeholder: "Sample transcript…", text: $testInput)
                ActionButton(
                    isTesting ? "Running…" : (testFailure != nil ? "Retry" : "Run test"),
                    role: .standard
                ) {
                    runTest()
                }
                .disabled(isTesting || testInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .libraryControlID("transformation-run-test")
            }
            if isTesting {
                InlineStatus(.working, "Testing with \(preset.provider.label)…")
            } else if let testOutput {
                HStack(alignment: .top, spacing: 8) {
                    ScrollView {
                        Text(testOutput)
                            .textRole(.detail)
                            .foregroundStyle(.ink(.title))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 84)
                    CopyActionButton(accessibilityLabel: "Copy test output") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(testOutput, forType: .string)
                    }
                    .help("Copy output")
                    .libraryControlID("transformation-copy-output")
                }
                .padding(10)
                .background { Surface(kind: .well, cornerRadius: theme.metrics.fieldRadius) }
                .clipShape(RoundedRectangle(cornerRadius: theme.metrics.fieldRadius, style: .continuous))
            } else if let testFailure {
                testFailureBanner(testFailure)
            } else if let keyRepairedMessage {
                InlineStatus(.success, keyRepairedMessage, actionTitle: "Retry") {
                    runTest()
                }
                .libraryControlID("transformation-key-repaired")
            }
        }
    }

    @ViewBuilder
    private func testFailureBanner(_ failure: TransformationTestFailure) -> some View {
        switch failure.fix {
        case .fixAPIKey(let account, let providerLabel):
            InlineStatus(.error, failure.message, actionTitle: "Fix API Key") {
                repairingKey = RepairKeyTarget(account: account, providerLabel: providerLabel)
            }
            .libraryControlID("transformation-fix-api-key")
        case .downloadLocalModel, nil:
            InlineStatus(.error, failure.message, actionTitle: "Retry") {
                runTest()
            }
        }
    }

    private func invalidateTestResult() {
        testTask?.cancel()
        testTask = nil
        testRequestID += 1
        isTesting = false
        testOutput = nil
        testFailure = nil
        keyRepairedMessage = nil
    }

    @MainActor
    private func runTest() {
        testTask?.cancel()
        testOutput = nil
        testFailure = nil
        keyRepairedMessage = nil
        isTesting = true
        testRequestID += 1
        let requestID = testRequestID
        let capturedPreset = preset
        let capturedProvider = capturedPreset.provider
        let capturedModel = capturedPreset.model
        let systemPrompt = capturedPreset.systemPrompt
        let input = testInput
        let runner = runTransform
        let backend = keychainBackend

        testTask = Task {
            do {
                let runnable = try capturedPreset.runnableProvider()
                let result: String
                if let runner {
                    result = try await runner(runnable, capturedModel, systemPrompt, input)
                } else {
                    result = try await KeyPresenceStore.withBackend(backend) {
                        try await LLMClient.run(
                            provider: runnable,
                            model: capturedModel,
                            systemPrompt: systemPrompt,
                            transcript: input
                        )
                    }
                }
                guard !Task.isCancelled,
                    testRequestID == requestID,
                    preset.provider == capturedProvider,
                    preset.model == capturedModel
                else { return }
                isTesting = false
                testOutput = result
            } catch {
                guard !Task.isCancelled,
                    testRequestID == requestID,
                    preset.provider == capturedProvider,
                    preset.model == capturedModel
                else { return }
                isTesting = false
                testFailure = TransformationTestFailure.map(
                    error,
                    provider: capturedProvider,
                    model: capturedModel
                )
            }
        }
    }
}

struct TransformationAPIKeyRepairSheet: View {
    let providerLabel: String
    let onDone: () -> Void
    @State private var controller: APIKeyRowController
    @State private var isFinishing = false

    init(
        account: String,
        providerLabel: String,
        keychainBackend: (any KeychainBackend)? = nil,
        draftStore: APIKeyDraftStore = .shared,
        verifyAPIKey: APIKeyVerifier.VerifyClosure? = nil,
        onSaved: @escaping () -> Void,
        onDone: @escaping () -> Void
    ) {
        self.providerLabel = providerLabel
        self.onDone = onDone
        let verifier: APIKeyVerifier.VerifyClosure =
            verifyAPIKey ?? { await APIKeyVerifier.verify(account: $0, key: $1) }
        self._controller = State(
            initialValue: APIKeyRowController(
                account: account,
                onSaved: onSaved,
                verifier: verifier,
                keychainBackend: keychainBackend,
                draftStore: draftStore
            )
        )
    }

    var body: some View {
        ModalSheet(title: "\(providerLabel) API Key", width: 460) {
            VStack(alignment: .leading, spacing: 12) {
                HelperText("Enter a valid \(providerLabel) API key. Your unsaved preset and test text stay open.")
                SettingsCard {
                    APIKeyRepairRow(controller: controller)
                }
            }
        } footer: {
            if controller.saveFailed {
                ActionButton("Cancel", role: .standard, action: discard)
                    .keyboardShortcut(.cancelAction)
                    .libraryControlID("repair-api-key-cancel")
            }
            ActionButton("Done", role: .primary, action: finish)
                .keyboardShortcut(controller.saveFailed ? .defaultAction : .cancelAction)
                .libraryControlID("repair-api-key-done")
        }
        .presentationBackground(.clear)
    }

    private func finish() {
        if !controller.isDirty && !controller.hasPendingWrite && !controller.saveFailed {
            onDone()
            return
        }
        guard !controller.isLoading || controller.hasPendingWrite else { return }
        guard !isFinishing else { return }
        isFinishing = true
        Task { @MainActor in
            defer { isFinishing = false }
            if controller.isDirty && !controller.hasPendingWrite {
                controller.commitIfNeeded()
            }
            await controller.waitForPendingWrite()
            if controller.isDirty && !controller.saveFailed {
                controller.commitIfNeeded()
                await controller.waitForPendingWrite()
            }
            guard !controller.saveFailed, !controller.isDirty, !controller.hasPendingWrite else { return }
            onDone()
        }
    }

    private func discard() {
        controller.discardEdits()
        onDone()
    }
}

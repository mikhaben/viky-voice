import Foundation
import SwiftUI

struct TransformationsListView: View {
    @Bindable var store: Store
    @State private var editingTransformation: TransformationPreset?
    @State private var isPresentingNew = false
    @State private var searchText = ""
    @State private var showDeletedWhileEditingAlert = false
    @AppStorage(SettingsKeys.transformationsViewMode) private var viewMode = SettingsDefaults.transformationsViewMode

    /// Empty query = the full list; otherwise a name/model/system-prompt match, case- and
    /// diacritic-insensitive (`localizedStandardContains`).
    private var filteredTransformations: [TransformationPreset] {
        guard !searchText.isEmpty else { return store.transformations }
        return store.transformations.filter { preset in
            preset.name.localizedStandardContains(searchText)
                || preset.model.localizedStandardContains(searchText)
                || preset.systemPrompt.localizedStandardContains(searchText)
        }
    }

    var body: some View {
        LibraryPane(
            items: filteredTransformations,
            isStoreEmpty: store.transformations.isEmpty,
            searchText: $searchText,
            viewMode: $viewMode,
            emptyIcon: "wand.and.stars",
            emptyTitle: "No Transformations",
            emptyDescription:
                "Add a preset to have an AI clean up, reformat, or rewrite your transcripts automatically.",
            sectionLabel: "Presets",
            toolbarTrailing: {
                GlassButton("Add Preset") { isPresentingNew = true }
            },
            listHeader: { EmptyView() },
            row: { preset in
                TransformationRow(
                    preset: preset,
                    isActive: store.activeTransformationID == preset.id,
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
                    isActive: store.activeTransformationID == preset.id,
                    onToggleActive: {
                        store.activeTransformationID =
                            store.activeTransformationID == preset.id ? nil : preset.id
                    },
                    onEdit: { editingTransformation = preset },
                    onDelete: { store.deleteTransformation(preset) }
                )
            }
        )
        .sheet(item: $editingTransformation) { preset in
            TransformationEditorView(title: "Edit Preset", preset: preset) { updated in
                if !store.updateTransformation(updated) {
                    showDeletedWhileEditingAlert = true
                }
            }
        }
        .sheet(isPresented: $isPresentingNew) {
            TransformationEditorView(
                title: "New Preset",
                preset: TransformationPreset(
                    id: UUID(), name: "", provider: .groq,
                    model: TranscriptionCatalog.defaultTransformModel(for: .groq), systemPrompt: "")
            ) { created in
                store.addTransformation(created)
            }
        }
        .alert("Transformation Deleted", isPresented: $showDeletedWhileEditingAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("This transformation was deleted while you were editing it.")
        }
    }
}

/// The faint "Provider · model" meta line shared by the Transformations row and card, turning red
/// with a "— no API key" suffix once `keyMissing` is read from the Keychain.
private struct TransformationProviderLine: View {
    let preset: TransformationPreset
    let keyMissing: Bool
    var font: Font = .system(size: 10.5)

    var body: some View {
        Text(
            keyMissing
                ? "\(preset.providerLabel) · \(preset.model) — no API key"
                : "\(preset.providerLabel) · \(preset.model)"
        )
        .font(font)
        .foregroundStyle(keyMissing ? Color.csRed : Color.csFaint)
        .lineLimit(1)
    }
}

/// One glass list row for a transformation preset: a name → prompt preview → provider meta content
/// stack, and edit/delete with the activation radio dot at the far trailing edge — the list-mode
/// counterpart to `TransformationCard`. The active row wears the same violet ring as the active
/// card; no "ACTIVE" badge — ring and dot alone carry the state.
private struct TransformationRow: View {
    let preset: TransformationPreset
    let isActive: Bool
    let onToggleActive: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    @State private var providerKeyMissing = false

    var body: some View {
        LibraryRow(isActive: isActive) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(preset.name.isEmpty ? "Untitled" : preset.name)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Color.csTitle)
                        .lineLimit(1)
                    Text(preset.systemPrompt)
                        .font(.system(size: 11))
                        .foregroundStyle(Color.csLabel)
                        .lineLimit(1)
                    TransformationProviderLine(preset: preset, keyMissing: providerKeyMissing)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 2) {
                    GhostIconButton(systemName: "pencil", action: onEdit).help("Edit")
                    GhostIconButton(systemName: "trash", hoverTint: .csRed, action: onDelete).help("Delete")
                    RadioDot(isOn: isActive, onHelp: "Deactivate", offHelp: "Set active", action: onToggleActive)
                }
            }
        }
        .providerKeyProbe(account: preset.provider.keychainAccount, missing: $providerKeyMissing)
    }
}

private struct TransformationCard: View {
    let preset: TransformationPreset
    let isActive: Bool
    let onToggleActive: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    @State private var providerKeyMissing = false

    var body: some View {
        LibraryCard(isActive: isActive, onDoubleClick: onEdit) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(preset.name.isEmpty ? "Untitled" : preset.name)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Color.csTitle)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    RadioDot(isOn: isActive, onHelp: "Deactivate", offHelp: "Set active", action: onToggleActive)
                }
                Text(preset.systemPrompt)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.csLabel)
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                TransformationProviderLine(preset: preset, keyMissing: providerKeyMissing)
                Spacer(minLength: 0)
                LibraryCardFooter(date: preset.dateAdded, onEdit: onEdit, onDelete: onDelete)
            }
        }
        .providerKeyProbe(account: preset.provider.keychainAccount, missing: $providerKeyMissing)
    }
}

struct TransformationEditorView: View {
    let title: String
    var keychainBackend: (any KeychainBackend)? = nil
    @State var preset: TransformationPreset
    let onSave: (TransformationPreset) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var testInput = ""
    @State private var testOutput: String?
    @State private var testError: String?
    @State private var isTesting = false
    @State private var testTask: Task<Void, Never>?
    @State private var providerKeyMissing = false

    // Model ids drift faster than any curated list, so "Custom…" is a real option, not a
    // fallback — the get/set transform is what lets the popup show "Custom…" for ANY id outside
    // the provider's curated ones (a plain `$preset.model` binding can't express that sentinel).
    private var isCustomModel: Bool {
        !TranscriptionCatalog.transformModels(for: preset.provider).contains { $0.id == preset.model }
    }

    private var canSave: Bool {
        !preset.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !preset.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !(isCustomModel && preset.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SettingsGroup("Preset") {
                    SettingsRow("Name") { GlassTextField(placeholder: "e.g. Polish for email", text: $preset.name) }
                    GlassDivider()
                    TextModelSettingsRows(provider: $preset.provider, model: $preset.model)
                }
                .onChange(of: preset.provider) { _, newProvider in
                    let validIDs = Set(TranscriptionCatalog.transformModels(for: newProvider).map(\.id))
                    if !validIDs.contains(preset.model) {
                        preset.model = TranscriptionCatalog.defaultTransformModel(for: newProvider)
                    }
                }

                if providerKeyMissing {
                    AlertHint(
                        text:
                            "\(missingAPIKeyMessage(provider: preset.provider.label)) Dictations using this preset will fail."
                    )
                }

                VStack(alignment: .leading, spacing: 8) {
                    EyebrowCaption(text: "SYSTEM PROMPT")
                    PlainTextEditor(text: $preset.systemPrompt)
                        .padding(8)
                        .frame(minHeight: 130)
                        .cardBackground()
                        .overlay(alignment: .topLeading) {
                            textEditorPlaceholder(
                                "e.g. Rewrite as a clear, polished message. Fix grammar and punctuation; keep my meaning and tone.",
                                isEmpty: preset.systemPrompt.isEmpty)
                        }
                    Text(
                        "Write instructions for how to transform the transcript (e.g. \"Turn this into a polished email\"). Your dictated text is added automatically — you don't need to include it yourself."
                    )
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color.csFaint)
                    .fixedSize(horizontal: false, vertical: true)
                }

                testSection
            }
            .padding(20)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            EditorHeader(title: title)
        }
        .safeAreaInset(edge: .bottom) {
            EditorFooter(canSave: canSave, onCancel: { dismiss() }) {
                preset.name = preset.name.trimmingCharacters(in: .whitespacesAndNewlines)
                onSave(preset)
                dismiss()
            }
        }
        .frame(width: 460, height: 580)
        .sheetChrome()
        .presentationBackground(.clear)
        .providerKeyProbe(
            account: preset.provider.keychainAccount, missing: $providerKeyMissing, backend: keychainBackend
        )
        .onDisappear { testTask?.cancel() }
    }

    private var testSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            EyebrowCaption(text: "TEST")
            HStack(spacing: 8) {
                GlassTextField(placeholder: "Sample transcript…", text: $testInput)
                GlassButton(isTesting ? "Running…" : "Run test") { runTest() }
                    .disabled(isTesting || testInput.isEmpty)
            }
            if let testOutput {
                Text(testOutput)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.csTitle)
                    .textSelection(.enabled)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.csCard)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
            if let testError {
                Text(testError)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.csRed)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @MainActor
    private func runTest() {
        testOutput = nil
        testError = nil
        isTesting = true
        let preset = preset
        let model = preset.model
        let systemPrompt = preset.systemPrompt
        let input = testInput
        testTask = Task {
            defer { isTesting = false }
            do {
                let result = try await LLMClient.run(
                    provider: preset.runnableProvider(), model: model, systemPrompt: systemPrompt, transcript: input)
                guard !Task.isCancelled else { return }
                testOutput = result
            } catch {
                guard !Task.isCancelled else { return }
                testError = error.localizedDescription
            }
        }
    }
}

import SwiftUI
import VikyEngineAppleTTS

/// The "Design Voice" editor sheet — the shell `VoiceCloneSheet` uses (`EditorHeader` /
/// `EditorFooter` over `sheetChrome`). Google makes the voice from the description with `model`
/// and stores it in the project, so the sheet only collects the two fields and reports the result.
struct VoiceDesignSheet: View {
    let model: String
    /// Handed the stored voice so the caller can list and select what was just made.
    let onCreated: (GoogleVoice) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var voiceDescription = ""
    @State private var createTask: Task<Void, Never>?
    @State private var errorMessage: String?

    private var canCreate: Bool {
        createTask == nil
            && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !voiceDescription.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            EditorHeader(title: "Design Voice")
            VStack(alignment: .leading, spacing: 16) {
                SettingsGroup("Voice") {
                    SettingsRow("Name") {
                        GlassTextField(placeholder: "e.g. Narrator", text: $name)
                    }
                }
                VStack(alignment: .leading, spacing: SettingsMetrics.contentGap) {
                    EyebrowCaption(text: "Description")
                    PlainTextEditor(text: $voiceDescription)
                        .padding(8)
                        .frame(height: 110)
                        .cardBackground()
                        .overlay(alignment: .topLeading) {
                            textEditorPlaceholder(
                                "e.g. a calm, low voice with a slight British accent, speaking unhurriedly",
                                isEmpty: voiceDescription.isEmpty)
                        }
                }
                if createTask != nil {
                    ProgressView().controlSize(.small)
                } else if let errorMessage {
                    AlertHint(text: errorMessage)
                }
            }
            .padding(20)
            EditorFooter(canSave: canCreate, saveTitle: "Create", onCancel: cancel, onSave: create)
        }
        .frame(width: 460)
        .sheetChrome()
        .onDisappear { createTask?.cancel() }
    }

    private func create() {
        errorMessage = nil
        createTask = Task {
            defer { createTask = nil }
            do {
                let voice = try await TTSEngineFactory.designGoogleVoice(
                    model: model, name: name, description: voiceDescription)
                guard !Task.isCancelled else { return }
                onCreated(voice)
                dismiss()
            } catch {
                // Google's own message, e.g. a 400 naming a field it wants; the sheet stays open to retry.
                guard !Task.isCancelled else { return }
                errorMessage = error.localizedDescription
            }
        }
    }

    /// A create still in flight is abandoned; if Google finished storing it anyway, the pane's next
    /// fetch lists it.
    private func cancel() {
        createTask?.cancel()
        dismiss()
    }
}

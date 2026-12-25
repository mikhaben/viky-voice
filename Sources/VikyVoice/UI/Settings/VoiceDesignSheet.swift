import SwiftUI
import VikyEngineAppleTTS

struct VoiceDesignSheet: View {
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss

    let model: String
    var keychainBackend: (any KeychainBackend)? = nil
    let onCreated: (GoogleVoice) -> Void

    @State private var name = ""
    @State private var voiceDescription = ""
    @State private var createTask: Task<Void, Never>?
    @State private var errorMessage: String?
    @State private var descriptionFocused = false

    private var canCreate: Bool {
        createTask == nil
            && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !voiceDescription.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        let editorShape = RoundedRectangle(cornerRadius: theme.metrics.cardRadius, style: .continuous)
        ModalSheet(title: "Design Voice", width: 460) {
            VStack(alignment: .leading, spacing: 14) {
                SettingsCard("Voice") {
                    SettingRow("Name") {
                        EntryField(placeholder: "e.g. Narrator", text: $name, width: 220)
                    }
                }
                VStack(alignment: .leading, spacing: theme.metrics.contentGap) {
                    SectionHeading(text: "Description")
                    PlainTextEditor(text: $voiceDescription, onFocusChange: { descriptionFocused = $0 })
                        .padding(10)
                        .frame(height: 112)
                        .background { Surface(kind: .card) }
                        .clipShape(editorShape)
                        .overlay {
                            if descriptionFocused {
                                editorShape.strokeBorder(.fill(.focusRing), lineWidth: 2)
                            }
                        }
                        .overlay(alignment: .topLeading) {
                            textEditorPlaceholder(
                                "e.g. a calm, low voice with a slight British accent, speaking unhurriedly",
                                isEmpty: voiceDescription.isEmpty,
                                padding: 10
                            )
                        }
                        .animation(
                            theme.motion.animation(.quick, reduceMotion: reduceMotion), value: descriptionFocused)
                }
                if createTask != nil {
                    InlineStatus(.working, "Designing voice…")
                } else if let errorMessage {
                    InlineStatus(.error, errorMessage)
                }
            }
        } footer: {
            ActionButton("Cancel", action: cancel)
            ActionButton("Create", role: .primary, action: create)
                .disabled(!canCreate)
        }
        .onDisappear { createTask?.cancel() }
    }

    private func create() {
        errorMessage = nil
        createTask = Task {
            defer { createTask = nil }
            do {
                let apiKey = await KeyPresenceStore.store(for: keychainBackend).loadSecret(
                    for: TTSProviderKind.google.keychainAccount)
                guard !Task.isCancelled else { return }
                let voice = try await TTSEngineFactory.designGoogleVoice(
                    model: model,
                    name: name,
                    description: voiceDescription,
                    apiKey: apiKey
                )
                guard !Task.isCancelled else { return }
                onCreated(voice)
                dismiss()
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = error.localizedDescription
            }
        }
    }

    private func cancel() {
        createTask?.cancel()
        dismiss()
    }
}

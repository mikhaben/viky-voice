import SwiftUI
import VikyEngineAppleTTS

struct ClonedVoicesSection: View {
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    let appState: AppState
    let store: ClonedVoiceStore
    @Binding var selectedVoice: String

    @State private var isPresentingNew = false

    var body: some View {
        SettingsSection {
            SettingsCard("Cloned Voices") {
                if store.isCloning {
                    InlineStatus(.working, "Cloning voice…")
                        .padding(.vertical, theme.metrics.rowVerticalPadding)
                    RowDivider()
                }
                ForEach(Array(store.voices.enumerated()), id: \.element.id) { index, voice in
                    if index > 0 { RowDivider() }
                    ClonedVoiceRow(
                        voice: voice,
                        isSelected: selectedVoice == voice.voiceID,
                        onSelect: { selectedVoice = voice.voiceID },
                        onRename: { store.rename(voice, to: $0) },
                        onDelete: {
                            if selectedVoice == voice.voiceID {
                                selectedVoice = TTSCatalog.pocketTTSVoices.first?.id ?? ""
                            }
                            store.delete(voice)
                        }
                    )
                }
                if !store.voices.isEmpty { RowDivider() }
                HStack {
                    ActionButton("Add Voice…") { isPresentingNew = true }
                    Spacer()
                }
                .padding(.vertical, theme.metrics.rowVerticalPadding)
            }
            HelperText(
                "Cloned voices work with PocketTTS only — it is the one on-device engine that ships the encoder they need."
            )
            .padding(.horizontal, 4)
        }
        .sheet(isPresented: $isPresentingNew) {
            VoiceCloneSheet(appState: appState, store: store) { created in
                selectedVoice = created
            }
            .environment(\.theme, theme)
            .environment(\.colorScheme, colorScheme)
            .presentationBackground(.clear)
        }
        .onPageHidden {
            if isPresentingNew { isPresentingNew = false }
        }
    }
}

private struct ClonedVoiceRow: View {
    @Environment(\.theme) private var theme
    let voice: ClonedVoice
    let isSelected: Bool
    let onSelect: () -> Void
    let onRename: (String) -> Void
    let onDelete: () -> Void

    @State private var isEditingName = false
    @State private var draftName = ""

    var body: some View {
        HStack(spacing: 12) {
            SelectionRadioControl(
                isSelected: isSelected,
                label: "Select \(voice.name)",
                action: onSelect
            )

            VStack(alignment: .leading, spacing: 3) {
                if isEditingName {
                    EntryField(
                        placeholder: voice.name,
                        text: $draftName,
                        onFocusChange: { focused in
                            if !focused { commitRename() }
                        },
                        onCommit: commitRename
                    )
                    .onKeyPress(.escape) {
                        cancelRename()
                        return .handled
                    }
                } else {
                    Text(voice.name)
                        .textRole(.row)
                        .foregroundStyle(.ink(.title))
                }
                Text(voice.createdAt.formatted(date: .abbreviated, time: .shortened))
                    .textRole(.detail)
                    .foregroundStyle(.ink(.faint))
            }
            Spacer(minLength: 8)
            if isEditingName {
                IconButton(
                    systemName: "checkmark",
                    accessibilityLabel: "Save voice name",
                    hoverTint: .success,
                    action: commitRename
                )
                .help("Save")
                IconButton(
                    systemName: "xmark",
                    accessibilityLabel: "Cancel rename",
                    hoverTint: .danger,
                    action: cancelRename
                )
                .help("Cancel")
            } else {
                IconButton(
                    systemName: "pencil",
                    accessibilityLabel: "Rename \(voice.name)",
                    hoverTint: .accent
                ) {
                    draftName = voice.name
                    isEditingName = true
                }
                .help("Rename")
            }
            IconButton(
                systemName: "trash",
                accessibilityLabel: "Delete \(voice.name)",
                hoverTint: .danger,
                action: onDelete
            )
            .help("Delete voice")
        }
        .padding(.vertical, theme.metrics.rowVerticalPadding)
        .onPageHidden {
            if isEditingName { cancelRename() }
        }
    }

    private func commitRename() {
        guard isEditingName else { return }
        isEditingName = false
        let trimmed = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != voice.name else { return }
        onRename(trimmed)
    }

    private func cancelRename() {
        isEditingName = false
        draftName = voice.name
    }
}

struct DesignedVoicesSection: View {
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    let model: String
    let voices: [GoogleVoice]
    @Binding var selectedVoice: String
    let deletingVoiceID: String?
    let errorMessage: String?
    let keychainBackend: (any KeychainBackend)?
    let onCreated: (GoogleVoice) -> Void
    let onDelete: (GoogleVoice) -> Void

    @State private var isPresentingNew = false
    @State private var pendingDeletion: GoogleVoice?

    var body: some View {
        SettingsSection {
            SettingsCard("Designed Voices") {
                ForEach(Array(voices.enumerated()), id: \.element.id) { index, voice in
                    if index > 0 { RowDivider() }
                    DesignedVoiceRow(
                        voice: voice,
                        isSelected: selectedVoice == voice.id,
                        isDeleting: deletingVoiceID == voice.id,
                        onSelect: { selectedVoice = voice.id },
                        onDelete: { pendingDeletion = voice }
                    )
                }
                if !voices.isEmpty { RowDivider() }
                HStack {
                    ActionButton("Design Voice…") { isPresentingNew = true }
                    Spacer()
                }
                .padding(.vertical, theme.metrics.rowVerticalPadding)
            }
            if let errorMessage {
                InlineStatus(.error, errorMessage)
            }
        }
        .sheet(isPresented: $isPresentingNew) {
            VoiceDesignSheet(model: model, keychainBackend: keychainBackend, onCreated: onCreated)
                .environment(\.theme, theme)
                .environment(\.colorScheme, colorScheme)
                .presentationBackground(.clear)
        }
        .alert(
            "Delete “\(pendingDeletion?.displayName ?? "")”?",
            isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }),
            presenting: pendingDeletion
        ) { voice in
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) { onDelete(voice) }
        } message: { _ in
            Text("It is removed from your Google project.")
        }
        .onPageHidden {
            if isPresentingNew { isPresentingNew = false }
            if pendingDeletion != nil { pendingDeletion = nil }
        }
    }
}

private struct DesignedVoiceRow: View {
    @Environment(\.theme) private var theme
    let voice: GoogleVoice
    let isSelected: Bool
    let isDeleting: Bool
    let onSelect: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            SelectionRadioControl(
                isSelected: isSelected,
                label: "Select \(voice.displayName)",
                action: onSelect
            )

            VStack(alignment: .leading, spacing: 3) {
                Text(voice.displayName)
                    .textRole(.row)
                    .foregroundStyle(.ink(.title))
                if let description = voice.description, !description.isEmpty {
                    Text(description)
                        .textRole(.detail)
                        .foregroundStyle(.ink(.faint))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            Spacer(minLength: 8)
            if isDeleting {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 24, height: 24)
                    .accessibilityLabel("Deleting \(voice.displayName)")
            } else {
                IconButton(
                    systemName: "trash",
                    accessibilityLabel: "Delete \(voice.displayName)",
                    hoverTint: .danger,
                    action: onDelete
                )
                .help("Delete voice")
            }
        }
        .padding(.vertical, theme.metrics.rowVerticalPadding)
    }
}

struct LocalTTSSection: View {
    @Binding var selection: String
    let store: LocalTTSStore
    @State private var removingBackends: Set<LocalTTSBackend> = []

    var body: some View {
        SettingsSection {
            SettingsCard("On-Device Voice Model") {
                ForEach(Array(LocalTTSBackend.allCases.enumerated()), id: \.element) { index, backend in
                    if index > 0 { RowDivider() }
                    LocalTTSRow(
                        backend: backend,
                        isSelected: selection == backend.id,
                        isDownloaded: store.downloadedBackends.contains(backend),
                        isRemoving: removingBackends.contains(backend),
                        progress: store.downloadProgress[backend],
                        errorMessage: store.downloadErrors[backend],
                        onSelect: { selection = backend.id },
                        onDownload: { Task { await store.download(backend) } },
                        onDelete: {
                            Task {
                                removingBackends.insert(backend)
                                defer { removingBackends.remove(backend) }
                                await store.delete(backend)
                                selection = store.selection(afterDeleting: backend, from: selection)
                            }
                        },
                        onCancel: { store.cancelDownload(backend) }
                    )
                    .settingFocus(.localModel(backend.id))
                }
            }
            HelperText(
                "Speech is generated on-device — no network, no API key. Download once to use it. Only PocketTTS can clone a voice from a recording."
            )
            .padding(.horizontal, 4)
        }
    }
}

private struct LocalTTSRow: View {
    let backend: LocalTTSBackend
    let isSelected: Bool
    let isDownloaded: Bool
    let isRemoving: Bool
    let progress: Double?
    let errorMessage: String?
    let onSelect: () -> Void
    let onDownload: () -> Void
    let onDelete: () -> Void
    let onCancel: () -> Void

    var body: some View {
        ModelDownloadRow(
            title: backend.displayName,
            selection: .init(isSelected: isSelected, isEnabled: isDownloaded, action: onSelect),
            progress: progress,
            errorMessage: errorMessage
        ) {
            Text(backend.note)
                .textRole(.detail)
                .foregroundStyle(.ink(.label))
                .fixedSize(horizontal: false, vertical: true)
            Text(backend.sizeLabel)
                .textRole(.detail)
                .foregroundStyle(.ink(.faint))
        } trailing: {
            DownloadStateControl(
                progress: progress,
                isDownloaded: isDownloaded,
                onDownload: onDownload,
                onDelete: onDelete,
                onCancel: onCancel,
                isRemoving: isRemoving
            )
        }
    }
}

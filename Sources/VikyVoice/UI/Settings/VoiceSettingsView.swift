import SwiftUI
import VikyEngineAppleTTS

/// Voice cloning, offered only while PocketTTS is the selected engine — it is the one backend that
/// ships the Mimi encoder conditioning needs. A reference sample can come from a file the user
/// already has or from a recording made here; both feed the same cloner, since FluidAudio converts
/// whatever it's given to the 24 kHz mono the encoder wants.
private struct ClonedVoicesSection: View {
    let appState: AppState
    let store: ClonedVoiceStore
    @Binding var selectedVoice: String

    @State private var isPresentingNew = false

    var body: some View {
        SettingsSection {
            SettingsGroup("Cloned Voices") {
                ForEach(Array(store.voices.enumerated()), id: \.element.id) { index, voice in
                    if index > 0 { GlassDivider() }
                    ClonedVoiceRow(
                        voice: voice, isSelected: selectedVoice == voice.voiceID,
                        onSelect: { selectedVoice = voice.voiceID },
                        onRename: { store.rename(voice, to: $0) },
                        onDelete: {
                            // Drop the selection with the voice, or `resolve` would silently
                            // repoint it at a built-in one at the next utterance.
                            if selectedVoice == voice.voiceID {
                                selectedVoice = TTSCatalog.defaultLocalVoice(for: .pocketTts)
                            }
                            store.delete(voice)
                        })
                }
                if !store.voices.isEmpty { GlassDivider() }
                HStack {
                    GlassButton("Add Voice…", action: { isPresentingNew = true })
                    Spacer()
                }
                .padding(.vertical, 11)
                .padding(.horizontal, 14)
            }
            Footnote(
                "Cloned voices work with PocketTTS only — it is the one on-device engine that ships the encoder they need."
            )
            .padding(.horizontal, 2)
        }
        .sheet(isPresented: $isPresentingNew) {
            VoiceCloneSheet(appState: appState, store: store) { created in
                selectedVoice = created
            }
        }
    }
}

private struct ClonedVoiceRow: View {
    let voice: ClonedVoice
    let isSelected: Bool
    let onSelect: () -> Void
    let onRename: (String) -> Void
    let onDelete: () -> Void

    /// Renaming happens in place rather than in a sheet of its own: the name is the row's whole
    /// content, so a modal to change one field would be more ceremony than the edit is worth.
    @State private var isEditingName = false
    @State private var draftName = ""
    @FocusState private var nameFocused: Bool

    var body: some View {
        HStack(spacing: 12) {
            SelectionRadio(isSelected: isSelected, isEnabled: true, action: onSelect)

            VStack(alignment: .leading, spacing: 2) {
                if isEditingName {
                    GlassTextField(placeholder: voice.name, text: $draftName)
                        .focused($nameFocused)
                        .onSubmit(commitRename)
                        // Clicking away commits too — an edit left open shouldn't quietly discard
                        // what was typed.
                        .onChange(of: nameFocused) { _, focused in
                            if !focused { commitRename() }
                        }
                } else {
                    Text(voice.name)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Color.csTitle)
                }
                Text(voice.createdAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color.csFaint)
            }
            Spacer(minLength: 8)
            if !isEditingName {
                GhostIconButton(systemName: "pencil") {
                    draftName = voice.name
                    isEditingName = true
                    nameFocused = true
                }
                .help("Rename")
            }
            GhostIconButton(systemName: "trash", hoverTint: .csRed, action: onDelete)
        }
        .padding(.vertical, 11)
        .padding(.horizontal, 14)
    }

    private func commitRename() {
        guard isEditingName else { return }
        isEditingName = false
        let trimmed = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != voice.name else { return }
        onRename(trimmed)
    }
}

/// The Google project's designed voices for the selected 3.8 model. They live server-side, so the
/// pane owns the list and the calls; this section only lays them out and confirms a delete.
private struct DesignedVoicesSection: View {
    let model: String
    let voices: [GoogleVoice]
    @Binding var selectedVoice: String
    let deletingVoiceID: String?
    let errorMessage: String?
    let onCreated: (GoogleVoice) -> Void
    let onDelete: (GoogleVoice) -> Void

    @State private var isPresentingNew = false
    @State private var pendingDeletion: GoogleVoice?

    var body: some View {
        SettingsSection {
            SettingsGroup("Designed Voices") {
                ForEach(Array(voices.enumerated()), id: \.element.id) { index, voice in
                    if index > 0 { GlassDivider() }
                    DesignedVoiceRow(
                        voice: voice, isSelected: selectedVoice == voice.id,
                        isDeleting: deletingVoiceID == voice.id,
                        onSelect: { selectedVoice = voice.id },
                        onDelete: { pendingDeletion = voice })
                }
                if !voices.isEmpty { GlassDivider() }
                HStack {
                    GlassButton("Design Voice…", action: { isPresentingNew = true })
                    Spacer()
                }
                .padding(.vertical, 11)
                .padding(.horizontal, 14)
            }
            if let errorMessage {
                AlertHint(text: errorMessage).padding(.horizontal, 2)
            }
        }
        .sheet(isPresented: $isPresentingNew) {
            VoiceDesignSheet(model: model, onCreated: onCreated)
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
    }
}

private struct DesignedVoiceRow: View {
    let voice: GoogleVoice
    let isSelected: Bool
    let isDeleting: Bool
    let onSelect: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            SelectionRadio(isSelected: isSelected, isEnabled: true, action: onSelect)

            VStack(alignment: .leading, spacing: 2) {
                Text(voice.displayName)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Color.csTitle)
                if let description = voice.description, !description.isEmpty {
                    Text(description)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color.csFaint)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            Spacer(minLength: 8)
            if isDeleting {
                ProgressView().controlSize(.small).frame(width: 22, height: 22)
            } else {
                GhostIconButton(systemName: "trash", hoverTint: .csRed, action: onDelete)
            }
        }
        .padding(.vertical, 11)
        .padding(.horizontal, 14)
    }
}

/// Download / progress / delete for the on-device speech engines, and the radio that picks between
/// them — the Voice-pane counterpart to `LocalModelsSection`. Deliberately *not* the shared "Model"
/// popup every cloud provider uses: that row can only show the note of whatever is already selected,
/// and the whole basis for choosing here is comparing the three trade-offs against each other.
private struct LocalTTSSection: View {
    @Binding var selection: String
    let store: LocalTTSStore

    var body: some View {
        SettingsSection {
            SettingsGroup("On-Device Voice Model") {
                ForEach(Array(LocalTTSBackend.allCases.enumerated()), id: \.element) { index, backend in
                    if index > 0 { GlassDivider() }
                    LocalTTSRow(
                        backend: backend, isSelected: selection == backend.id,
                        isDownloaded: store.downloadedBackends.contains(backend),
                        progress: store.downloadProgress[backend],
                        errorMessage: store.downloadErrors[backend],
                        onSelect: { selection = backend.id },
                        onDownload: { Task { await store.download(backend) } },
                        onDelete: {
                            Task {
                                await store.delete(backend)
                                selection = store.selection(afterDeleting: backend, from: selection)
                            }
                        },
                        onCancel: { store.cancelDownload(backend) }
                    )
                    .settingFocus(.localModel(backend.id))
                }
            }
            Footnote(
                "Speech is generated on-device — no network, no API key. Download once to use it. Only PocketTTS can clone a voice from a recording."
            )
            .padding(.horizontal, 2)
        }
    }
}

private struct LocalTTSRow: View {
    let backend: LocalTTSBackend
    let isSelected: Bool
    let isDownloaded: Bool
    let progress: Double?
    let errorMessage: String?
    let onSelect: () -> Void
    let onDownload: () -> Void
    let onDelete: () -> Void
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            SelectionRadio(isSelected: isSelected, isEnabled: isDownloaded, action: onSelect)

            VStack(alignment: .leading, spacing: 2) {
                Text(backend.displayName)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Color.csTitle)
                if let errorMessage {
                    Text(errorMessage)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color.csRed)
                } else {
                    Text(backend.note)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color.csLabel)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(backend.sizeLabel)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color.csFaint)
                }
                if let progress { DownloadProgressLine(progress: progress) }
            }
            Spacer(minLength: 8)
            DownloadStateControl(
                progress: progress, isDownloaded: isDownloaded, onDownload: onDownload,
                onDelete: onDelete, onCancel: onCancel)
        }
        .padding(.vertical, 11)
        .padding(.horizontal, 14)
    }
}

struct VoiceSettingsView: View {
    @AppStorage(SettingsKeys.ttsProvider) private var provider: TTSProviderKind = SettingsDefaults.ttsProvider
    @AppStorage(SettingsKeys.ttsModel) private var model = SettingsDefaults.ttsModel
    @AppStorage(SettingsKeys.ttsVoice) private var voice = SettingsDefaults.ttsVoice
    @AppStorage(SettingsKeys.ttsCustomVoiceID) private var customVoiceID = SettingsDefaults.ttsCustomVoiceID
    @AppStorage(SettingsKeys.ttsVoiceInstructions) private var voiceInstructions = SettingsDefaults.ttsVoiceInstructions

    @State private var systemVoices: [STTModelOption] = []
    @State private var elevenLabsVoices: [TTSVoiceOption] = []
    @State private var elevenLabsRequestGeneration = 0
    @State private var isLoadingElevenLabsVoices = false
    @State private var elevenLabsLoadError: String?
    /// Every voice the Google project lists — library and designed — fetched while a 3.8 model is
    /// selected. The 30 standard voices are the catalog's and never depend on this.
    @State private var googleAccountVoices: [GoogleVoice] = []
    @State private var googleRequestGeneration = 0
    @State private var isLoadingGoogleVoices = false
    @State private var googleLoadError: String?
    @State private var googleDeleteError: String?
    @State private var deletingGoogleVoiceID: String?
    /// The Language row's filter over library voices; `""` is All. `nil` until the library first
    /// loads, when it takes its starting value.
    @State private var googleLanguage: String?
    @State private var isPreviewing = false
    @State private var previewError: String?
    /// Whether the Keychain has no key for the current provider's account — driven by
    /// `providerKeyProbe`, for the single inline hint. The synchronous `keyMissing(for:)` below gates
    /// the ElevenLabs voice fetch inside `.task`, where the probe's async write would arrive too late.
    @State private var providerKeyMissing = false
    // Shared, not view-local: download progress must survive pane navigation.
    private let localTTS = LocalTTSStore.shared
    private let clonedVoices = ClonedVoiceStore.shared
    /// Voice sampling records through the dictation recorder rather than a capture graph of its
    /// own, so the cloning block needs the pipeline that owns it.
    let appState: AppState

    private static let previewSentence = "This is a preview of the selected voice."

    private func keyMissing(for provider: TTSProviderKind) -> Bool {
        provider.needsAPIKey && Keychain.get(account: provider.keychainAccount).isEmpty
    }

    /// The on-device engine `ttsModel` names. Falls back to the catalog default for an empty or
    /// unrecognized value — `.local` carried no model at all before it grew a second engine, so an
    /// existing install arrives here with `ttsModel` empty rather than wrong.
    private var selectedLocalBackend: LocalTTSBackend {
        LocalTTSBackend(rawValue: model) ?? .supertonic3
    }

    /// Why preview can't run right now, or `nil` when it can. Drives both the single inline hint and
    /// the play button's disabled state, so the two never disagree.
    private var previewBlockedReason: String? {
        if provider.needsAPIKey && providerKeyMissing {
            return missingAPIKeyMessage(provider: provider.label)
        }
        if provider == .local, !localTTS.downloadedBackends.contains(selectedLocalBackend) {
            return "Download \(selectedLocalBackend.displayName) below to speak on-device."
        }
        return nil
    }

    var body: some View {
        SettingsPane {
            SettingsGroup("Provider") {
                SettingsRow("Service", subtitle: "Text-to-speech service used for spoken replies") {
                    PopupControl(options: TTSProviderKind.allCases.map { ($0.label, $0) }, selection: $provider)
                }
                if provider != .system && provider != .local {
                    if provider.allowsCustomModel {
                        customCapableModelRow(
                            options: TTSCatalog.models(for: provider), selection: $model,
                            customHint: "Any OpenRouter TTS model id, e.g. minimax/speech-2.8-hd")
                    } else {
                        modelPickerRow(options: TTSCatalog.models(for: provider), selection: $model)
                    }
                }
            }
            if provider == .local {
                LocalTTSSection(selection: $model, store: localTTS)
                if selectedLocalBackend.clonesVoices {
                    ClonedVoicesSection(appState: appState, store: clonedVoices, selectedVoice: $voice)
                }
            }
            if usesGoogleAccountVoices && !providerKeyMissing {
                DesignedVoicesSection(
                    model: model, voices: googleDesignedVoices, selectedVoice: $voice,
                    deletingVoiceID: deletingGoogleVoiceID, errorMessage: googleDeleteError,
                    onCreated: googleVoiceCreated,
                    onDelete: { designed in Task { await deleteGoogleVoice(designed) } })
            }
            // The whole voice section goes inert when preview is blocked (no key / undownloaded
            // model) — the picker, reload, voice-id field, and play button all disable together, so
            // there's nothing to fiddle with until the one hint below is resolved.
            SettingsSection {
                SettingsGroup("Voice") { voiceRows }
                    .disabled(previewBlockedReason != nil)
                    .opacity(previewBlockedReason != nil ? 0.5 : 1)
                // One error surface: the reason preview is blocked (missing key / undownloaded model), or
                // failing that a runtime preview error.
                if let hint = previewBlockedReason ?? previewError {
                    AlertHint(text: hint).padding(.horizontal, 2)
                }
            }
            voiceInstructionsSection
            if provider != .system && provider != .local {
                Footnote(
                    "Cloud voices are AI-generated speech. If you share this audio, disclose that to listeners — providers' usage policies require it."
                )
                .padding(.horizontal, 2)
            }
        }
        // `systemVoices` must be populated before `normalize(for:)` can validate a `.system`
        // selection — SwiftUI doesn't guarantee `.task`/`.onAppear` ordering across separate
        // modifiers, so both run in sequence inside one `.task`.
        .task {
            systemVoices = TTSCatalog.systemVoices()
            normalize(for: provider)
            localTTS.refresh()
            let missing = keyMissing(for: provider)
            // Skip the live voice fetch when the key is missing — it can only fail, and the unified
            // key-missing hint already covers it. Clear any stale row error so it isn't duplicated.
            if missing { elevenLabsLoadError = nil }
            if provider == .elevenLabs && !missing { await loadElevenLabsVoices() }
        }
        .onChange(of: provider) { _, newProvider in
            // Drop the previous provider's model on an explicit switch so it isn't reinterpreted as
            // an OpenRouter custom id; `normalize` then fills in the voice. `resolve` alone can't do
            // this for OpenRouter, which now deliberately keeps any non-empty model.
            model = TTSCatalog.defaultModel(for: newProvider)
            // On 3.8 `resolve` keeps any voice id, since it can't tell a Google library or designed
            // voice from another provider's leftover. Only this switch knows the id came from
            // elsewhere, so a voice outside the 30 standard ones resets here.
            if newProvider == .google, !TTSCatalog.googleVoices.contains(where: { $0.id == voice }) {
                voice = TTSCatalog.defaultVoice(for: .google)
            }
            if newProvider == .openRouter, voice != TTSCatalog.customVoiceSentinel {
                voice = TTSCatalog.defaultVoice(for: .openRouter)
            }
            normalize(for: newProvider)
            previewError = nil
            let missing = keyMissing(for: newProvider)
            if missing { elevenLabsLoadError = nil }
            if newProvider == .elevenLabs && !missing { Task { await loadElevenLabsVoices() } }
        }
        .onChange(of: model) { _, _ in
            if provider == .openRouter, !model.isEmpty {
                voice = TTSCatalog.openRouterVoiceAfterModelChange(voice, to: model)
            }
            guard provider == .local || provider == .google else { return }
            normalize(for: provider)
            previewError = nil
        }
        // Keyed on whether the account voices apply, so it runs on appear, on a switch to Google,
        // and on a move into a 3.8 model — and a move off one cancels a fetch still in flight.
        .task(id: usesGoogleAccountVoices) {
            guard usesGoogleAccountVoices else { return }
            // Same as ElevenLabs: without a key the fetch can only fail, and the key hint covers it.
            if keyMissing(for: .google) {
                googleLoadError = nil
                return
            }
            await loadGoogleVoices()
        }
        .providerKeyProbe(account: provider.keychainAccount, missing: $providerKeyMissing)
    }

    @ViewBuilder
    private var voiceRows: some View {
        switch provider {
        case .system:
            SettingsRow("Voice", subtitle: "A curated set of built-in macOS voices") {
                HStack(spacing: 6) {
                    previewButton
                    PopupControl(
                        options: [("System Default", "")] + systemVoices.map { ($0.displayName, $0.id) },
                        selection: $voice)
                }
            }
        case .openai:
            SettingsRow("Voice", subtitle: TTSCatalog.openAIVoices.first { $0.id == voice }?.note) {
                HStack(spacing: 6) {
                    previewButton
                    PopupControl(options: TTSCatalog.openAIVoices.map { ($0.displayName, $0.id) }, selection: $voice)
                }
            }
        case .google:
            googleVoiceRows
        case .elevenLabs:
            elevenLabsVoiceRows
        case .xai:
            xaiVoiceRows
        case .openRouter:
            openRouterVoiceRows
        case .local:
            SettingsRow("Voice", subtitle: "\(selectedLocalBackend.displayName) voices") {
                HStack(spacing: 6) {
                    previewButton
                    // Cloned voices are appended rather than merged into `TTSCatalog`: that side is
                    // `nonisolated` and can't read the main-actor store, and the list is per-user
                    // rather than part of the catalog.
                    PopupControl(
                        options: TTSCatalog.localVoices(for: selectedLocalBackend).map { ($0.displayName, $0.id) }
                            + (selectedLocalBackend.clonesVoices
                                ? clonedVoices.voices.map { ("\($0.name) (cloned)", $0.voiceID) } : []),
                        selection: $voice)
                }
            }
        }
    }

    /// A sample-play button matching the Recordings list's play affordance — a `play.fill` that spins
    /// while the (cloud) voice synthesizes, sat right before the voice picker instead of in its own
    /// Preview group.
    @ViewBuilder
    private var previewButton: some View {
        if isPreviewing {
            ProgressView().controlSize(.small).frame(width: 22, height: 22)
        } else {
            GhostIconButton(systemName: "play.fill") { Task { await preview() } }
                .help("Play a sample of this voice")
        }
    }

    @ViewBuilder
    private var elevenLabsVoiceRows: some View {
        let sentinel = TTSCatalog.customVoiceSentinel
        let options = elevenLabsVoices.map { ($0.displayName, $0.id) } + [("Custom…", sentinel)]
        // With no fetched voices (no key yet, or a failed fetch), "Custom…" is the only real choice —
        // so show it selected and reveal the Voice ID field directly, rather than a lone dropdown
        // that resolves to nothing.
        let isCustomVoice = voice == sentinel || elevenLabsVoices.isEmpty
        let picker = CustomSentinelPicker(
            value: $voice, isCustom: isCustomVoice, sentinel: sentinel, storage: .separate($customVoiceID))
        SettingsRow(
            "Voice",
            subtitle: isLoadingElevenLabsVoices ? "Loading voices from your account…" : elevenLabsLoadError,
            alert: elevenLabsLoadError != nil
        ) {
            HStack(spacing: 6) {
                previewButton
                GhostIconButton(systemName: "arrow.clockwise") { Task { await loadElevenLabsVoices() } }
                    .help("Refresh voices from your account")
                    .disabled(isLoadingElevenLabsVoices)
                PopupControl(options: options, selection: picker.popup)
            }
        }
        if isCustomVoice {
            GlassDivider()
            SettingsRow("Voice ID", subtitle: "ElevenLabs voice id, e.g. from the Voice Library") {
                GlassTextField(placeholder: "Voice ID", text: picker.field)
            }
        }
    }

    /// On 3.8 the picker lists the standard voices, then the designed ones for this model, then the
    /// library voices in the chosen language, with a refresh beside it; on 3.1 only the standard 30.
    @ViewBuilder
    private var googleVoiceRows: some View {
        if usesGoogleAccountVoices {
            SettingsRow(
                "Voice",
                subtitle: isLoadingGoogleVoices ? "Loading voices from Google…" : googleLoadError,
                alert: googleLoadError != nil
            ) {
                HStack(spacing: 6) {
                    previewButton
                    GhostIconButton(systemName: "arrow.clockwise") { Task { await loadGoogleVoices() } }
                        .help("Refresh voices from Google")
                        .disabled(isLoadingGoogleVoices)
                    PopupControl(options: googleVoiceOptions, selection: $voice)
                }
            }
            if !googleLibraryVoices.isEmpty {
                GlassDivider()
                SettingsRow("Language") {
                    PopupControl(
                        options: [("All", "")] + googleLibraryLanguages.map { ($0.label, $0.code) },
                        selection: Binding(get: { selectedGoogleLanguage }, set: { googleLanguage = $0 }))
                }
            }
        } else {
            SettingsRow("Voice") {
                HStack(spacing: 6) {
                    previewButton
                    PopupControl(options: TTSCatalog.googleVoices.map(Self.googleStandardOption), selection: $voice)
                }
            }
        }
    }

    private static func googleStandardOption(_ option: STTModelOption) -> (String, String) {
        (option.note.map { "\(option.displayName) — \($0)" } ?? option.displayName, option.id)
    }

    private static func googleAccountOption(_ voice: GoogleVoice) -> (String, String) {
        (voice.type == "prompted" ? "\(voice.displayName) (designed)" : voice.displayName, voice.id)
    }

    private var googleVoiceOptions: [(String, String)] {
        let language = selectedGoogleLanguage
        let library = googleLibraryVoices.filter { language.isEmpty || $0.languageCode == language }
        var options =
            TTSCatalog.googleVoices.map(Self.googleStandardOption)
            + googleDesignedVoices.map(Self.googleAccountOption)
            + library.map(Self.googleAccountOption)
        // The language filter never moves the selection, and a designed voice made with the other
        // 3.8 model isn't listed — so a selection outside the lists is appended rather than letting
        // the chip fall back to the first row's label while another voice is what speaks.
        if !voice.isEmpty, !options.contains(where: { $0.1 == voice }) {
            options.append(
                googleAccountVoices.first { $0.id == voice }.map(Self.googleAccountOption) ?? (voice, voice))
        }
        return options
    }

    private var usesGoogleAccountVoices: Bool {
        provider == .google && TTSCatalog.googleModelSupportsAccountVoices(model)
    }

    /// A designed voice is listed only for the model it was made with; one that names no model is
    /// listed for both.
    private var googleDesignedVoices: [GoogleVoice] {
        googleAccountVoices.filter { $0.type == "prompted" && ($0.model == nil || $0.model == model) }
    }

    /// Library voices, minus any the listing repeats from the standard 30.
    private var googleLibraryVoices: [GoogleVoice] {
        let standard = Set(TTSCatalog.googleVoices.map(\.id))
        return googleAccountVoices.filter { $0.type == "prebuilt" && !standard.contains($0.id) }
    }

    /// The languages present among library voices, labeled in the user's locale and sorted by label.
    private var googleLibraryLanguages: [(label: String, code: String)] {
        let codes = Set(googleLibraryVoices.compactMap(\.languageCode).filter { !$0.isEmpty })
        return
            codes
            .map { (label: Locale.current.localizedString(forIdentifier: $0) ?? $0, code: $0) }
            .sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
    }

    /// The filter in effect: a stored language a refresh no longer lists reads as All.
    private var selectedGoogleLanguage: String {
        guard let googleLanguage, googleLibraryLanguages.contains(where: { $0.code == googleLanguage }) else {
            return ""
        }
        return googleLanguage
    }

    /// The selected library voice's language, else the first listed language matching the user's
    /// locale, else All.
    private func initialGoogleLanguage() -> String {
        if let code = googleLibraryVoices.first(where: { $0.id == voice })?.languageCode { return code }
        let current = Locale.current.language.languageCode
        return googleLibraryLanguages.first { Locale.Language(identifier: $0.code).languageCode == current }?.code
            ?? ""
    }

    /// xAI's `/v1/tts` serves a small fixed voice roster plus a cloned-voice escape hatch — same
    /// shape as `openRouterVoiceRows`, minus the account fetch.
    @ViewBuilder
    private var xaiVoiceRows: some View {
        let sentinel = TTSCatalog.customVoiceSentinel
        let options = TTSCatalog.xaiVoices.map { ($0.displayName, $0.id) } + [("Custom…", sentinel)]
        let picker = CustomSentinelPicker(
            value: $voice, isCustom: voice == sentinel, sentinel: sentinel, storage: .separate($customVoiceID))
        SettingsRow("Voice", subtitle: "Built-in Grok voices — Custom takes a cloned voice id from the xAI console") {
            HStack(spacing: 6) {
                previewButton
                PopupControl(options: options, selection: picker.popup)
            }
        }
        if voice == sentinel {
            GlassDivider()
            SettingsRow("Voice ID", subtitle: "A cloned voice id from the xAI console") {
                GlassTextField(placeholder: "Voice ID", text: picker.field)
            }
        }
    }

    @ViewBuilder
    private var openRouterVoiceRows: some View {
        let sentinel = TTSCatalog.customVoiceSentinel
        let options = TTSCatalog.openRouterVoices(for: model).map { ($0.displayName, $0.id) } + [("Custom…", sentinel)]
        let picker = CustomSentinelPicker(
            value: $voice, isCustom: voice == sentinel, sentinel: sentinel, storage: .separate($customVoiceID))
        SettingsRow("Voice", subtitle: "Voices depend on the selected model") {
            HStack(spacing: 6) {
                previewButton
                PopupControl(options: options, selection: picker.popup)
            }
        }
        if voice == sentinel {
            GlassDivider()
            SettingsRow("Voice ID", subtitle: "A voice id supported by the selected model") {
                GlassTextField(placeholder: "Voice ID", text: picker.field)
            }
        }
    }

    @ViewBuilder
    private var voiceInstructionsSection: some View {
        // Only providers whose wire protocol has a style slot (OpenAI, Google) show this section at
        // all — a provider that can't use it (ElevenLabs, System) simply omits it rather than showing
        // a "not supported" note.
        if provider.supportsVoiceInstructions {
            HintedTextArea(
                label: "Voice Style",
                hint:
                    "Steer how the voice sounds — tone, emotion, accent, speed. (Not what it says — that's Reply Instructions in the MCP pane.)",
                placeholder: "e.g. warm and calm, speaking slowly and clearly",
                text: $voiceInstructions)
        }
    }

    private func normalize(for provider: TTSProviderKind) {
        let selection = TTSCatalog.settingsSelection(
            provider: provider, model: model, voice: voice, customVoiceID: customVoiceID,
            systemVoiceIDs: systemVoices.map(\.id))
        model = selection.model
        voice = selection.voice
    }

    private func loadElevenLabsVoices() async {
        elevenLabsRequestGeneration += 1
        let requestGeneration = elevenLabsRequestGeneration
        isLoadingElevenLabsVoices = true
        elevenLabsLoadError = nil
        defer {
            if requestGeneration == elevenLabsRequestGeneration { isLoadingElevenLabsVoices = false }
        }
        do {
            let voices = try await TTSEngineFactory.elevenLabsVoices()
            guard !Task.isCancelled, requestGeneration == elevenLabsRequestGeneration else { return }
            elevenLabsVoices = voices
            reconcileElevenLabsVoice()
        } catch {
            guard !Task.isCancelled, requestGeneration == elevenLabsRequestGeneration else { return }
            elevenLabsLoadError = error.localizedDescription
        }
    }

    /// After a successful fetch, make sure the stored voice is one this account actually has: an
    /// empty selection, or a leftover id from another provider (e.g. an OpenAI "marin"), gets
    /// replaced by the first fetched voice so a bogus id is never sent as an ElevenLabs voice id.
    /// The "Custom…" sentinel is left alone — the user typed that voice id deliberately.
    private func reconcileElevenLabsVoice() {
        guard voice != TTSCatalog.customVoiceSentinel else { return }
        let ids = Set(elevenLabsVoices.map(\.id))
        if voice.isEmpty || !ids.contains(voice) {
            if let first = elevenLabsVoices.first?.id { voice = first }
        }
    }

    private func loadGoogleVoices() async {
        googleRequestGeneration += 1
        let requestGeneration = googleRequestGeneration
        isLoadingGoogleVoices = true
        googleLoadError = nil
        defer {
            if requestGeneration == googleRequestGeneration { isLoadingGoogleVoices = false }
        }
        do {
            let voices = try await TTSEngineFactory.googleVoices(model: model)
            guard !Task.isCancelled, requestGeneration == googleRequestGeneration else { return }
            googleAccountVoices = voices
            if googleLanguage == nil && !googleLibraryVoices.isEmpty {
                googleLanguage = initialGoogleLanguage()
            }
        } catch {
            guard !Task.isCancelled, requestGeneration == googleRequestGeneration else { return }
            googleLoadError = error.localizedDescription
        }
    }

    /// A voice fresh from the design sheet is listed and selected at once, then heard; the refresh
    /// brings the list back in line with the project.
    private func googleVoiceCreated(_ created: GoogleVoice) {
        googleDeleteError = nil
        googleAccountVoices.append(created)
        voice = created.id
        Task { await loadGoogleVoices() }
        Task { await preview() }
    }

    private func deleteGoogleVoice(_ designed: GoogleVoice) async {
        googleDeleteError = nil
        // Move off the voice first, or the next utterance would name a voice that no longer exists.
        if voice == designed.id { voice = TTSCatalog.defaultVoice(for: .google) }
        deletingGoogleVoiceID = designed.id
        defer { deletingGoogleVoiceID = nil }
        do {
            try await TTSEngineFactory.deleteGoogleVoice(id: designed.id)
            googleAccountVoices.removeAll { $0.id == designed.id }
        } catch {
            googleDeleteError = error.localizedDescription
        }
    }

    private func preview() async {
        previewError = nil
        isPreviewing = true
        defer { isPreviewing = false }
        let resolved = TTSCatalog.resolve(
            provider: provider, model: model, voice: voice, customVoiceID: customVoiceID,
            systemVoiceIDs: systemVoices.map(\.id))
        do {
            // Preview interrupts whatever is playing (an agent reply, an earlier preview) and plays now.
            try await appState.speech.speak(
                selection: resolved, instructions: voiceInstructions, text: Self.previewSentence, mode: .interrupt)
        } catch {
            previewError = error.localizedDescription
        }
    }
}

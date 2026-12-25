import SwiftUI
import VikyEngineAppleTTS
import VikyEngineCore

struct VoiceSettingsView: MainWindowPage {
    static var pane: Pane { .voice }

    @Environment(\.theme) private var theme
    @Environment(\.pageVisibility) var pageVisibility
    @Environment(\.windowManager) private var injectedWindowManager

    @AppStorage private var provider: TTSProviderKind
    @AppStorage private var model: String
    @AppStorage private var voice: String
    @AppStorage private var customVoiceID: String
    @AppStorage private var voiceInstructions: String

    @State private var systemVoices: [STTModelOption] = TTSCatalog.cachedSystemVoices() ?? []
    @State private var kokoroVoices: [STTModelOption] = TTSCatalog.cachedKokoroVoices() ?? []
    @State private var elevenLabsVoices: [TTSVoiceOption] = []
    @State private var elevenLabsRequestGeneration = 0
    @State private var isLoadingElevenLabsVoices = false
    @State private var elevenLabsLoadError: String?
    @State private var googleAccountVoices: [GoogleVoice] = []
    @State private var googleRequestGeneration = 0
    @State private var isLoadingGoogleVoices = false
    @State private var googleLoadError: String?
    @State private var googleDeleteError: String?
    @State private var deletingGoogleVoiceID: String?
    @State private var googleDeleteGeneration = 0
    @State private var googleLanguage: String?
    @State private var isPreviewing = false
    @State private var previewError: String?
    @State private var previewTask: Task<Void, Never>?
    @State private var previewGeneration = 0
    @State private var activePreviewRequestID: TTSRequestID?
    @State private var providerKeyMissing = false
    @State private var inventoryChecked: Bool
    @State private var taskRunner = PageTaskRunner()
    @State private var catalogFeedHolder = PageDataFeedHolder<[STTModelOption]>()

    private let localTTS: LocalTTSStore
    private let clonedVoices: ClonedVoiceStore
    private let voiceCatalog: VoiceCatalogStore = .shared
    private let keychainBackend: (any KeychainBackend)?
    private let hooks: MainWindowPageHooks?
    private let elevenLabsVoiceLoader: (@Sendable (_ apiKey: String) async throws -> [TTSVoiceOption])?
    let appState: AppState

    static let previewSourceLabel = "Voice Preview"
    private static let previewSentence = "This is a preview of the selected voice."

    init(
        appState: AppState,
        defaults: UserDefaults? = nil,
        localTTS: LocalTTSStore = .shared,
        clonedVoices: ClonedVoiceStore = .shared,
        keychainBackend: (any KeychainBackend)? = nil,
        hooks: MainWindowPageHooks? = nil,
        elevenLabsVoiceLoader: (@Sendable (_ apiKey: String) async throws -> [TTSVoiceOption])? = nil
    ) {
        self.appState = appState
        self.localTTS = localTTS
        self.clonedVoices = clonedVoices
        self.keychainBackend = keychainBackend
        self.hooks = hooks
        self.elevenLabsVoiceLoader = elevenLabsVoiceLoader
        _inventoryChecked = State(initialValue: localTTS.hasCheckedInventory)
        _provider = AppStorage(wrappedValue: SettingsDefaults.ttsProvider, SettingsKeys.ttsProvider, store: defaults)
        _model = AppStorage(wrappedValue: SettingsDefaults.ttsModel, SettingsKeys.ttsModel, store: defaults)
        _voice = AppStorage(wrappedValue: SettingsDefaults.ttsVoice, SettingsKeys.ttsVoice, store: defaults)
        _customVoiceID = AppStorage(
            wrappedValue: SettingsDefaults.ttsCustomVoiceID,
            SettingsKeys.ttsCustomVoiceID,
            store: defaults
        )
        _voiceInstructions = AppStorage(
            wrappedValue: SettingsDefaults.ttsVoiceInstructions,
            SettingsKeys.ttsVoiceInstructions,
            store: defaults
        )
    }

    private var isPageVisible: Bool {
        pageVisibility?.isShown ?? true
    }

    private func loadSecretOffMain(for provider: TTSProviderKind) async -> String {
        guard provider.needsAPIKey else { return "" }
        return await KeyPresenceStore.store(for: keychainBackend).loadSecret(for: provider.keychainAccount)
    }

    private var providerPickerBinding: Binding<TTSProviderKind> {
        Binding(
            get: { provider },
            set: { newProvider in
                guard newProvider != provider else { return }
                provider = newProvider
                model = TTSCatalog.defaultModel(for: newProvider)
                if newProvider == .google, !TTSCatalog.googleVoices.contains(where: { $0.id == voice }) {
                    voice = TTSCatalog.defaultVoice(for: .google)
                }
                if newProvider == .openRouter, voice != TTSCatalog.customVoiceSentinel {
                    voice = TTSCatalog.defaultVoice(for: .openRouter)
                }
                normalize(for: newProvider)
                previewError = nil
            }
        )
    }

    private var modelPickerBinding: Binding<String> {
        Binding(
            get: { model },
            set: { newModel in
                guard newModel != model else { return }
                model = newModel
                if provider == .openRouter, !newModel.isEmpty {
                    voice = TTSCatalog.openRouterVoiceAfterModelChange(voice, to: newModel)
                }
                if provider == .local || provider == .google || provider == .openai {
                    normalize(for: provider)
                    previewError = nil
                }
            }
        )
    }

    private var selectedLocalBackend: LocalTTSBackend {
        LocalTTSBackend(rawValue: model) ?? .supertonic3
    }

    private enum PreviewBlocker: Equatable {
        case missingKey(label: String, account: String)
        case localNotDownloaded(name: String)
    }

    private var previewBlocker: PreviewBlocker? {
        if provider.needsAPIKey && providerKeyMissing {
            return .missingKey(label: provider.label, account: provider.keychainAccount)
        }
        if provider == .local, inventoryChecked, !localTTS.downloadedBackends.contains(selectedLocalBackend) {
            return .localNotDownloaded(name: selectedLocalBackend.displayName)
        }
        return nil
    }

    func handlePageShown() {}

    private func startVoiceTasks() {
        taskRunner.cancelAll()
        taskRunner.start {
            let loaded: [STTModelOption] =
                if let loader = hooks?.voiceSystemVoiceLoader {
                    await Task.detached(priority: .userInitiated) { loader() }.value
                } else {
                    await TTSCatalog.loadSystemVoices()
                }
            guard !Task.isCancelled, isPageVisible else { return }
            if systemVoices != loaded { systemVoices = loaded }
            if provider == .local, selectedLocalBackend == .kokoro {
                let kokoro = await TTSCatalog.loadKokoroVoices()
                guard !Task.isCancelled, isPageVisible else { return }
                if kokoroVoices != kokoro { kokoroVoices = kokoro }
            }
            normalize(for: provider)
            hooks?.onVoiceModelRefresh?()
            localTTS.refresh()
            await localTTS.whenInventoryChecked()
            guard !Task.isCancelled, isPageVisible else { return }
            if !inventoryChecked { inventoryChecked = true }
            let activeProvider = provider
            let apiKey = await loadSecretOffMain(for: activeProvider)
            guard !Task.isCancelled, isPageVisible, provider == activeProvider else { return }
            let hasKey = !activeProvider.needsAPIKey || !apiKey.isEmpty
            if !hasKey, elevenLabsLoadError != nil { elevenLabsLoadError = nil }
            if !hasKey, googleLoadError != nil { googleLoadError = nil }
            if activeProvider == .elevenLabs && hasKey {
                await loadElevenLabsVoices(apiKey: apiKey)
            }
        }
    }

    var pageContent: some View {
        let publishedSystemVoices = catalogFeedHolder.resolve(
            visibility: pageVisibility,
            read: { voiceCatalog.systemVoices }
        ).value
        return SettingsPane {
            SettingsSection {
                SettingsCard("Provider") {
                    SettingRow("Service", subtitle: "Text-to-speech service for spoken replies") {
                        SelectControl(
                            options: TTSProviderKind.allCases.map { ($0.label, $0) },
                            selection: providerPickerBinding
                        )
                    }
                    if provider != .system && provider != .local {
                        if provider.allowsCustomModel {
                            customCapableModelRow(
                                options: TTSCatalog.models(for: provider),
                                selection: modelPickerBinding,
                                customHint: "Any OpenRouter TTS model id, e.g. minimax/speech-2.8-hd"
                            )
                        } else {
                            modelPickerRow(
                                options: TTSCatalog.pickerModels(for: provider, selected: model),
                                selection: modelPickerBinding)
                        }
                    }
                }
                if let blocker = previewBlocker {
                    switch blocker {
                    case .missingKey(let label, let account):
                        InlineStatus(
                            .warning,
                            missingAPIKeyMessage(provider: label),
                            actionTitle: "Open API Keys"
                        ) {
                            (injectedWindowManager ?? .shared).show(pane: .apiKeys, focus: .apiKey(account))
                        }
                    case .localNotDownloaded(let name):
                        InlineStatus(.warning, "Download \(name) below to speak on-device.")
                    }
                }
            }
            if provider == .local {
                LocalTTSSection(selection: modelPickerBinding, store: localTTS)
                if selectedLocalBackend.clonesVoices {
                    ClonedVoicesSection(appState: appState, store: clonedVoices, selectedVoice: $voice)
                }
            }
            if usesGoogleAccountVoices && !providerKeyMissing {
                DesignedVoicesSection(
                    model: model,
                    voices: googleDesignedVoices,
                    selectedVoice: $voice,
                    deletingVoiceID: deletingGoogleVoiceID,
                    errorMessage: googleDeleteError,
                    keychainBackend: keychainBackend,
                    onCreated: googleVoiceCreated,
                    onDelete: { designed in
                        taskRunner.start { await deleteGoogleVoice(designed) }
                    }
                )
            }
            SettingsSection {
                SettingsCard("Voice") { voiceRows }
                    .disabled(previewBlocker != nil)
                    .opacity(previewBlocker != nil ? 0.5 : 1)
                if let previewError {
                    InlineStatus(.error, previewError)
                }
            }
            voiceInstructionsSection
            if provider != .system && provider != .local {
                HelperText(
                    "Cloud voices are AI-generated speech. If you share this audio, disclose that to listeners — providers' usage policies require it."
                )
                .padding(.horizontal, 4)
            }
        }
        .pageTask {
            startVoiceTasks()
        }
        .onChange(of: publishedSystemVoices) { _, updated in
            guard hooks?.voiceSystemVoiceLoader == nil, !updated.isEmpty else { return }
            if systemVoices != updated { systemVoices = updated }
            if isPageVisible, provider == .system { normalize(for: .system) }
        }
        .onPageHidden {
            cancelPageWork()
        }
        .onDisappear {
            cancelPageWork()
            catalogFeedHolder.stop()
        }
        .onChange(of: provider) { _, newProvider in
            elevenLabsRequestGeneration += 1
            googleRequestGeneration += 1
            googleDeleteGeneration += 1
            isLoadingElevenLabsVoices = false
            isLoadingGoogleVoices = false
            deletingGoogleVoiceID = nil
            previewError = nil
            elevenLabsLoadError = nil
            googleLoadError = nil
            googleDeleteError = nil
            stopOwnedPreview()
            guard isPageVisible else { return }
            if newProvider == .elevenLabs {
                taskRunner.start {
                    let apiKey = await loadSecretOffMain(for: .elevenLabs)
                    guard !Task.isCancelled, isPageVisible, provider == .elevenLabs else { return }
                    if apiKey.isEmpty {
                        elevenLabsLoadError = nil
                    } else {
                        await loadElevenLabsVoices(apiKey: apiKey)
                    }
                }
            } else if newProvider == .local, selectedLocalBackend == .kokoro {
                taskRunner.start {
                    let loaded = await TTSCatalog.loadKokoroVoices()
                    guard !Task.isCancelled, isPageVisible else { return }
                    if kokoroVoices != loaded { kokoroVoices = loaded }
                }
            }
        }
        .onChange(of: model) { _, _ in
            googleRequestGeneration += 1
            googleDeleteGeneration += 1
            isLoadingGoogleVoices = false
            deletingGoogleVoiceID = nil
            previewError = nil
            guard isPageVisible else { return }
            if provider == .local, selectedLocalBackend == .kokoro {
                taskRunner.start {
                    let loaded = await TTSCatalog.loadKokoroVoices()
                    guard !Task.isCancelled, isPageVisible else { return }
                    if kokoroVoices != loaded { kokoroVoices = loaded }
                }
            }
        }
        .pageTask(id: usesGoogleAccountVoices ? model : "") {
            guard usesGoogleAccountVoices else { return }
            let targetModel = model
            let apiKey = await loadSecretOffMain(for: .google)
            guard !Task.isCancelled, isPageVisible, provider == .google, model == targetModel else { return }
            if apiKey.isEmpty {
                googleLoadError = nil
                return
            }
            await loadGoogleVoices(apiKey: apiKey)
        }
        .providerKeyProbe(account: provider.keychainAccount, missing: $providerKeyMissing, backend: keychainBackend)
    }

    @ViewBuilder
    private var voiceRows: some View {
        switch provider {
        case .system:
            SettingRow("Voice") {
                HStack(spacing: 8) {
                    previewButton
                    SelectControl(
                        options: systemVoicePickerOptions,
                        selection: $voice
                    )
                }
            }
        case .openai:
            let voices = TTSCatalog.openAIVoices(for: model)
            SettingRow("Voice", subtitle: voices.first { $0.id == voice }?.note) {
                HStack(spacing: 8) {
                    previewButton
                    SelectControl(
                        options: voices.map { ($0.displayName, $0.id) },
                        selection: $voice
                    )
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
            let baseVoices: [STTModelOption] =
                selectedLocalBackend == .kokoro
                ? kokoroVoices
                : TTSCatalog.cachedLocalVoices(for: selectedLocalBackend)
            SettingRow("Voice", subtitle: "\(selectedLocalBackend.displayName) voices") {
                HStack(spacing: 8) {
                    previewButton
                    SelectControl(
                        options: baseVoices.map { ($0.displayName, $0.id) }
                            + (selectedLocalBackend.clonesVoices
                                ? clonedVoices.voices.map { ("\($0.name) (cloned)", $0.voiceID) } : []),
                        selection: $voice
                    )
                }
            }
        }
    }

    private var systemVoicePickerOptions: [(String, String)] {
        var options = [("System Default", "")] + systemVoices.map { ($0.displayName, $0.id) }
        if !voice.isEmpty, !options.contains(where: { $0.1 == voice }) {
            options.append((Self.fallbackVoiceDisplayName(for: voice), voice))
        }
        return options
    }

    private static func fallbackVoiceDisplayName(for identifier: String) -> String {
        let components = identifier.split(separator: ".")
        if let last = components.last, !last.isEmpty {
            return String(last)
        }
        return identifier
    }

    @ViewBuilder
    private var previewButton: some View {
        if isPreviewing {
            ProgressView()
                .controlSize(.small)
                .frame(width: 32, height: 32)
                .accessibilityLabel("Playing voice sample")
        } else {
            IconButton(
                systemName: "play",
                accessibilityLabel: "Play voice sample",
                hoverTint: .accent
            ) {
                startPreview()
            }
            .help("Play a sample of this voice")
        }
    }

    @ViewBuilder
    private var elevenLabsVoiceRows: some View {
        let sentinel = TTSCatalog.customVoiceSentinel
        let options = elevenLabsVoices.map { ($0.displayName, $0.id) } + [("Custom…", sentinel)]
        let isCustomVoice = voice == sentinel || elevenLabsVoices.isEmpty
        let picker = CustomSentinelPicker(
            value: $voice,
            isCustom: isCustomVoice,
            sentinel: sentinel,
            storage: .separate($customVoiceID)
        )
        let hasBanner = isLoadingElevenLabsVoices || elevenLabsLoadError != nil
        SettingRow("Voice", compactBottom: hasBanner) {
            HStack(spacing: 6) {
                previewButton
                IconButton(
                    systemName: "arrow.clockwise",
                    accessibilityLabel: "Refresh ElevenLabs voices",
                    hoverTint: .accent
                ) {
                    taskRunner.start { await loadElevenLabsVoices() }
                }
                .help("Refresh voices from your account")
                .disabled(isLoadingElevenLabsVoices)
                SelectControl(options: options, selection: picker.popup)
            }
        }
        if isLoadingElevenLabsVoices {
            InlineStatus(.working, "Loading voices from your account…")
                .padding(.top, 2)
                .padding(.bottom, theme.metrics.rowVerticalPadding)
        } else if let elevenLabsLoadError {
            InlineStatus(.error, elevenLabsLoadError, actionTitle: "Retry") {
                taskRunner.start { await loadElevenLabsVoices() }
            }
            .padding(.top, 2)
            .padding(.bottom, theme.metrics.rowVerticalPadding)
        }
        if isCustomVoice {
            RowDivider()
            SettingRow("Voice ID", subtitle: "ElevenLabs voice id, e.g. from the Voice Library") {
                EntryField(placeholder: "Voice ID", text: picker.field, width: 220)
            }
        }
    }

    @ViewBuilder
    private var googleVoiceRows: some View {
        if usesGoogleAccountVoices {
            let hasBanner = isLoadingGoogleVoices || googleLoadError != nil
            SettingRow("Voice", compactBottom: hasBanner) {
                HStack(spacing: 6) {
                    previewButton
                    IconButton(
                        systemName: "arrow.clockwise",
                        accessibilityLabel: "Refresh Google voices",
                        hoverTint: .accent
                    ) {
                        taskRunner.start { await loadGoogleVoices() }
                    }
                    .help("Refresh voices from Google")
                    .disabled(isLoadingGoogleVoices)
                    SelectControl(options: googleVoiceOptions, selection: $voice)
                }
            }
            if isLoadingGoogleVoices {
                InlineStatus(.working, "Loading voices from Google…")
                    .padding(.top, 2)
                    .padding(.bottom, theme.metrics.rowVerticalPadding)
            } else if let googleLoadError {
                InlineStatus(.error, googleLoadError, actionTitle: "Retry") {
                    taskRunner.start { await loadGoogleVoices() }
                }
                .padding(.top, 2)
                .padding(.bottom, theme.metrics.rowVerticalPadding)
            }
            if !googleLibraryVoices.isEmpty {
                RowDivider()
                SettingRow("Language") {
                    SelectControl(
                        options: [("All", "")] + googleLibraryLanguages.map { ($0.label, $0.code) },
                        selection: Binding(get: { selectedGoogleLanguage }, set: { googleLanguage = $0 })
                    )
                }
            }
        } else {
            SettingRow("Voice") {
                HStack(spacing: 8) {
                    previewButton
                    SelectControl(
                        options: TTSCatalog.googleVoices.map(Self.googleStandardOption),
                        selection: $voice
                    )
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
        if !voice.isEmpty, !options.contains(where: { $0.1 == voice }) {
            options.append(
                googleAccountVoices.first { $0.id == voice }.map(Self.googleAccountOption) ?? (voice, voice)
            )
        }
        return options
    }

    private var usesGoogleAccountVoices: Bool {
        provider == .google && TTSCatalog.googleModelSupportsAccountVoices(model)
    }

    private var googleDesignedVoices: [GoogleVoice] {
        googleAccountVoices.filter { $0.type == "prompted" && ($0.model == nil || $0.model == model) }
    }

    private var googleLibraryVoices: [GoogleVoice] {
        let standard = Set(TTSCatalog.googleVoices.map(\.id))
        return googleAccountVoices.filter { $0.type == "prebuilt" && !standard.contains($0.id) }
    }

    private var googleLibraryLanguages: [(label: String, code: String)] {
        let codes = Set(googleLibraryVoices.compactMap(\.languageCode).filter { !$0.isEmpty })
        return
            codes
            .map { (label: Locale.current.localizedString(forIdentifier: $0) ?? $0, code: $0) }
            .sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
    }

    private var selectedGoogleLanguage: String {
        guard let googleLanguage, googleLibraryLanguages.contains(where: { $0.code == googleLanguage }) else {
            return ""
        }
        return googleLanguage
    }

    private func initialGoogleLanguage() -> String {
        if let code = googleLibraryVoices.first(where: { $0.id == voice })?.languageCode { return code }
        let current = Locale.current.language.languageCode
        return googleLibraryLanguages.first { Locale.Language(identifier: $0.code).languageCode == current }?.code
            ?? ""
    }

    @ViewBuilder
    private var xaiVoiceRows: some View {
        let sentinel = TTSCatalog.customVoiceSentinel
        let options = TTSCatalog.xaiVoices.map { ($0.displayName, $0.id) } + [("Custom…", sentinel)]
        let picker = CustomSentinelPicker(
            value: $voice,
            isCustom: voice == sentinel,
            sentinel: sentinel,
            storage: .separate($customVoiceID)
        )
        SettingRow("Voice", subtitle: "Built-in Grok voices — Custom takes a cloned voice id from the xAI console") {
            HStack(spacing: 8) {
                previewButton
                SelectControl(options: options, selection: picker.popup)
            }
        }
        if voice == sentinel {
            RowDivider()
            SettingRow("Voice ID", subtitle: "A cloned voice id from the xAI console") {
                EntryField(placeholder: "Voice ID", text: picker.field, width: 220)
            }
        }
    }

    @ViewBuilder
    private var openRouterVoiceRows: some View {
        let sentinel = TTSCatalog.customVoiceSentinel
        let options = TTSCatalog.openRouterVoices(for: model).map { ($0.displayName, $0.id) } + [("Custom…", sentinel)]
        let picker = CustomSentinelPicker(
            value: $voice,
            isCustom: voice == sentinel,
            sentinel: sentinel,
            storage: .separate($customVoiceID)
        )
        SettingRow("Voice", subtitle: "Voices depend on the selected model") {
            HStack(spacing: 8) {
                previewButton
                SelectControl(options: options, selection: picker.popup)
            }
        }
        if voice == sentinel {
            RowDivider()
            SettingRow("Voice ID", subtitle: "A voice id supported by the selected model") {
                EntryField(placeholder: "Voice ID", text: picker.field, width: 220)
            }
        }
    }

    @ViewBuilder
    private var voiceInstructionsSection: some View {
        if provider.supportsVoiceInstructions {
            HintedTextArea(
                label: "Voice Style",
                hint:
                    "Steer how the voice sounds — tone, emotion, accent, speed. (Not what it says — that's Reply Instructions in the MCP pane.)",
                placeholder: "e.g. warm and calm, speaking slowly and clearly",
                text: $voiceInstructions
            )
        }
    }

    private func normalize(for targetProvider: TTSProviderKind) {
        let selection = TTSCatalog.settingsSelection(
            provider: targetProvider,
            model: model,
            voice: voice,
            customVoiceID: customVoiceID,
            systemVoiceIDs: systemVoices.map(\.id),
            kokoroVoiceIDs: kokoroVoices.map(\.id),
            clonedVoiceIDs: Set(clonedVoices.voices.map(\.voiceID))
        )
        if model != selection.model { model = selection.model }
        if voice != selection.voice { voice = selection.voice }
    }

    private func loadElevenLabsVoices(apiKey: String? = nil) async {
        elevenLabsRequestGeneration += 1
        let requestGeneration = elevenLabsRequestGeneration
        isLoadingElevenLabsVoices = true
        elevenLabsLoadError = nil
        defer {
            if requestGeneration == elevenLabsRequestGeneration { isLoadingElevenLabsVoices = false }
        }
        let resolvedKey: String
        if let apiKey {
            resolvedKey = apiKey
        } else {
            resolvedKey = await loadSecretOffMain(for: .elevenLabs)
        }
        guard !Task.isCancelled, isPageVisible, requestGeneration == elevenLabsRequestGeneration,
            provider == .elevenLabs
        else { return }
        guard !resolvedKey.isEmpty else {
            elevenLabsLoadError = nil
            return
        }
        do {
            let voices: [TTSVoiceOption]
            if let loader = elevenLabsVoiceLoader {
                voices = try await loader(resolvedKey)
            } else {
                voices = try await TTSEngineFactory.elevenLabsVoices(apiKey: resolvedKey)
            }
            guard !Task.isCancelled, isPageVisible, requestGeneration == elevenLabsRequestGeneration,
                provider == .elevenLabs
            else { return }
            elevenLabsVoices = voices
            reconcileElevenLabsVoice()
        } catch {
            guard !Task.isCancelled, isPageVisible, requestGeneration == elevenLabsRequestGeneration,
                provider == .elevenLabs
            else { return }
            elevenLabsLoadError = error.localizedDescription
        }
    }

    private func reconcileElevenLabsVoice() {
        guard provider == .elevenLabs, voice != TTSCatalog.customVoiceSentinel else { return }
        let ids = Set(elevenLabsVoices.map(\.id))
        if voice.isEmpty || !ids.contains(voice) {
            if let first = elevenLabsVoices.first?.id { voice = first }
        }
    }

    private func loadGoogleVoices(apiKey: String? = nil) async {
        googleRequestGeneration += 1
        let requestGeneration = googleRequestGeneration
        let targetModel = model
        isLoadingGoogleVoices = true
        googleLoadError = nil
        defer {
            if requestGeneration == googleRequestGeneration { isLoadingGoogleVoices = false }
        }
        let resolvedKey: String
        if let apiKey {
            resolvedKey = apiKey
        } else {
            resolvedKey = await loadSecretOffMain(for: .google)
        }
        guard !Task.isCancelled, isPageVisible, requestGeneration == googleRequestGeneration,
            provider == .google, model == targetModel
        else { return }
        guard !resolvedKey.isEmpty else {
            googleLoadError = nil
            return
        }
        do {
            let voices =
                if let loader = hooks?.voiceGoogleVoiceLoader {
                    try await loader(targetModel)
                } else {
                    try await TTSEngineFactory.googleVoices(model: targetModel, apiKey: resolvedKey)
                }
            guard !Task.isCancelled, isPageVisible, requestGeneration == googleRequestGeneration,
                provider == .google, model == targetModel
            else { return }
            googleAccountVoices = voices
            if googleLanguage == nil && !googleLibraryVoices.isEmpty {
                googleLanguage = initialGoogleLanguage()
            }
        } catch {
            guard !Task.isCancelled, isPageVisible, requestGeneration == googleRequestGeneration,
                provider == .google, model == targetModel
            else { return }
            googleLoadError = error.localizedDescription
        }
    }

    private func googleVoiceCreated(_ created: GoogleVoice) {
        guard isPageVisible, provider == .google else { return }
        googleDeleteError = nil
        googleAccountVoices.append(created)
        voice = created.id
        taskRunner.start { await loadGoogleVoices() }
        startPreview()
    }

    private func deleteGoogleVoice(_ designed: GoogleVoice) async {
        googleDeleteGeneration += 1
        let deleteGeneration = googleDeleteGeneration
        googleDeleteError = nil
        if voice == designed.id { voice = TTSCatalog.defaultVoice(for: .google) }
        deletingGoogleVoiceID = designed.id
        defer {
            if deleteGeneration == googleDeleteGeneration { deletingGoogleVoiceID = nil }
        }
        let resolvedKey = await loadSecretOffMain(for: .google)
        guard !Task.isCancelled, isPageVisible, deleteGeneration == googleDeleteGeneration,
            provider == .google
        else { return }
        do {
            try await TTSEngineFactory.deleteGoogleVoice(id: designed.id, apiKey: resolvedKey)
            guard !Task.isCancelled, isPageVisible, deleteGeneration == googleDeleteGeneration,
                provider == .google
            else { return }
            googleAccountVoices.removeAll { $0.id == designed.id }
        } catch {
            guard !Task.isCancelled, isPageVisible, deleteGeneration == googleDeleteGeneration,
                provider == .google
            else { return }
            googleDeleteError = error.localizedDescription
        }
    }

    private func startPreview() {
        let previousRequestID = activePreviewRequestID
        previewGeneration += 1
        let generation = previewGeneration
        previewTask?.cancel()
        if let previousRequestID {
            appState.speech.cancel(request: previousRequestID)
        }
        let requestID = TTSRequestID(rawValue: "voice-preview-\(UUID().uuidString)")
        activePreviewRequestID = requestID
        previewError = nil
        isPreviewing = true
        let baseResolved = TTSCatalog.resolve(
            provider: provider,
            model: model,
            voice: voice,
            customVoiceID: customVoiceID,
            systemVoiceIDs: systemVoices.map(\.id),
            kokoroVoiceIDs: kokoroVoices.map(\.id),
            clonedVoiceIDs: Set(clonedVoices.voices.map(\.voiceID))
        )
        let instructions = voiceInstructions
        previewTask = Task {
            defer {
                if generation == previewGeneration {
                    isPreviewing = false
                    previewTask = nil
                }
            }
            let apiKey = await loadSecretOffMain(for: baseResolved.provider)
            guard !Task.isCancelled, isPageVisible, generation == previewGeneration,
                activePreviewRequestID == requestID
            else { return }
            do {
                try await appState.speech.speak(
                    selection: baseResolved,
                    instructions: instructions,
                    text: Self.previewSentence,
                    sourceLabel: Self.previewSourceLabel,
                    requestID: requestID,
                    apiKey: apiKey,
                    mode: .interrupt
                )
            } catch {
                guard !Task.isCancelled, isPageVisible, generation == previewGeneration else { return }
                if activePreviewRequestID == requestID { activePreviewRequestID = nil }
                previewError = error.localizedDescription
            }
        }
    }

    private func stopOwnedPreview() {
        let requestID = activePreviewRequestID
        activePreviewRequestID = nil
        previewGeneration += 1
        previewTask?.cancel()
        previewTask = nil
        isPreviewing = false
        if let requestID {
            appState.speech.cancel(request: requestID)
        }
    }

    private func cancelPageWork() {
        taskRunner.cancelAll()
        elevenLabsRequestGeneration += 1
        googleRequestGeneration += 1
        googleDeleteGeneration += 1
        isLoadingElevenLabsVoices = false
        isLoadingGoogleVoices = false
        deletingGoogleVoiceID = nil
        stopOwnedPreview()
        previewError = nil
        elevenLabsLoadError = nil
        googleLoadError = nil
        googleDeleteError = nil
    }
}

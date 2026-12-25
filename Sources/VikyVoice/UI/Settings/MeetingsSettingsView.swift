import Observation
import SwiftUI

struct MeetingsSettingsView: MainWindowPage {
    static var pane: Pane { .meetingSettings }

    private struct SpeakersLive: Equatable {
        let speakers: [StoredSpeaker]
        let meetings: [MeetingEntry]
    }

    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.pageVisibility) var pageVisibility
    @Environment(\.windowManager) private var injectedWindowManager

    let appState: AppState
    var keychainBackend: (any KeychainBackend)?
    var speakerModels: MeetingSpeakerModelStore
    var showsRememberedSpeakers: Bool
    private let defaults: UserDefaults?
    private let hooks: MainWindowPageHooks?

    @AppStorage private var meetingSpeakerMemory: Bool
    @AppStorage private var meetingCleanupEnabled: Bool
    @AppStorage private var meetingCleanupProvider: TransformProviderKind
    @AppStorage private var meetingCleanupModel: String
    @AppStorage private var meetingSummaryEnabled: Bool
    @AppStorage private var summaryProviderRaw: String
    @AppStorage private var meetingSummaryModel: String
    @AppStorage private var meetingAutoDetect: Bool
    @AppStorage private var meetingAutoStopAsk: Bool
    @AppStorage private var meetingLiveWindow: Bool
    @AppStorage private var startMuted: Bool
    @AppStorage private var warnSpeakerPickup: Bool
    @AppStorage private var usesDictationKeys: Bool
    @AppStorage private var preferLocalRetry: Bool

    @State private var summaryKeyMissing = false
    @State private var cleanupKeyMissing = false
    @State private var showingForgetConfirmation = false
    @State private var forgetError: String?
    @State private var isForgettingAll = false
    @State private var removingSpeakerModels: Set<MeetingSpeakerModelStore.Model> = []
    @State private var speakersFeedHolder = PageDataFeedHolder<SpeakersLive>()
    @State private var taskRunner = PageTaskRunner()

    init(
        appState: AppState,
        keychainBackend: (any KeychainBackend)? = nil,
        speakerModels: MeetingSpeakerModelStore = .shared,
        showsRememberedSpeakers: Bool = false,
        defaults: UserDefaults? = nil,
        hooks: MainWindowPageHooks? = nil
    ) {
        self.appState = appState
        self.keychainBackend = keychainBackend
        self.speakerModels = speakerModels
        self.showsRememberedSpeakers = showsRememberedSpeakers
        self.defaults = defaults
        self.hooks = hooks
        _meetingSpeakerMemory = AppStorage(
            wrappedValue: SettingsDefaults.meetingSpeakerMemory,
            SettingsKeys.meetingSpeakerMemory,
            store: defaults
        )
        _meetingCleanupEnabled = AppStorage(
            wrappedValue: SettingsDefaults.meetingCleanupEnabled,
            SettingsKeys.meetingCleanupEnabled,
            store: defaults
        )
        _meetingCleanupProvider = AppStorage(
            wrappedValue: SettingsDefaults.meetingCleanupProvider,
            SettingsKeys.meetingCleanupProvider,
            store: defaults
        )
        _meetingCleanupModel = AppStorage(
            wrappedValue: SettingsDefaults.meetingCleanupModel,
            SettingsKeys.meetingCleanupModel,
            store: defaults
        )
        _meetingSummaryEnabled = AppStorage(
            wrappedValue: SettingsDefaults.meetingSummaryEnabled,
            SettingsKeys.meetingSummaryEnabled,
            store: defaults
        )
        _summaryProviderRaw = AppStorage(
            wrappedValue: SettingsDefaults.meetingSummaryProvider.rawValue,
            SettingsKeys.meetingSummaryProvider,
            store: defaults
        )
        _meetingSummaryModel = AppStorage(
            wrappedValue: SettingsDefaults.meetingSummaryModel,
            SettingsKeys.meetingSummaryModel,
            store: defaults
        )
        _meetingAutoDetect = AppStorage(
            wrappedValue: SettingsDefaults.meetingAutoDetect,
            SettingsKeys.meetingAutoDetect,
            store: defaults
        )
        _meetingAutoStopAsk = AppStorage(
            wrappedValue: SettingsDefaults.meetingAutoStopAsk,
            SettingsKeys.meetingAutoStopAsk,
            store: defaults
        )
        _meetingLiveWindow = AppStorage(
            wrappedValue: SettingsDefaults.meetingLiveWindow,
            SettingsKeys.meetingLiveWindow,
            store: defaults
        )
        _startMuted = AppStorage(
            wrappedValue: SettingsDefaults.meetingStartMuted,
            SettingsKeys.meetingStartMuted,
            store: defaults
        )
        _warnSpeakerPickup = AppStorage(
            wrappedValue: SettingsDefaults.meetingWarnSpeakerPickup,
            SettingsKeys.meetingWarnSpeakerPickup,
            store: defaults
        )
        _usesDictationKeys = AppStorage(
            wrappedValue: SettingsDefaults.meetingUsesDictationShortcuts,
            SettingsKeys.meetingUsesDictationShortcuts,
            store: defaults
        )
        _preferLocalRetry = AppStorage(
            wrappedValue: SettingsDefaults.meetingPreferLocalRetry,
            SettingsKeys.meetingPreferLocalRetry,
            store: defaults
        )
    }

    private var speakerStore: MeetingSpeakerStore? { appState.meetingCoordinator?.speakerStore }
    private var activeWindowManager: WindowManager { injectedWindowManager ?? .shared }

    func handlePageShown() {}

    private func startModelRefresh() {
        taskRunner.cancelAll()
        hooks?.onMeetingModelRefresh?()
        taskRunner.start {
            await speakerModels.refresh()
        }
    }

    private var validSummaryProvider: TransformProviderKind? {
        TransformProviderKind(rawValue: summaryProviderRaw)
    }

    private var summaryProviderOptions: [(String, String)] {
        var options = TransformProviderKind.pickerOrder.map { ($0.label, $0.rawValue) }
        if validSummaryProvider == nil {
            options.insert(("Unsupported (\(summaryProviderRaw))", summaryProviderRaw), at: 0)
        }
        return options
    }

    private var summaryProviderRawBinding: Binding<String> {
        Binding(
            get: { summaryProviderRaw },
            set: { raw in
                summaryProviderRaw = raw
                if let provider = TransformProviderKind(rawValue: raw) {
                    meetingSummaryModel = TranscriptionCatalog.defaultTransformModel(for: provider)
                }
            }
        )
    }

    var pageContent: some View {
        SettingsPane {
            SettingsCard("Recording") {
                SettingRow("Start with mic muted") {
                    ThemeToggle(isOn: $startMuted)
                }
                RowDivider()
                SettingRow("Warn when the mic picks up speaker audio") {
                    ThemeToggle(isOn: $warnSpeakerPickup)
                }
                RowDivider()
                SettingRow("Meeting shortcuts") {
                    MeetingShortcutsLinkButton(label: shortcutSummary) {
                        activeWindowManager.show(pane: .shortcuts)
                    }
                }
            }
            SettingsCard("Transcription recovery") {
                SettingRow("Prefer this Mac for retained audio retry", subtitle: "Viky still asks before retrying.") {
                    ThemeToggle(isOn: $preferLocalRetry)
                }
            }
            MeetingSpeechSettingsRows(
                keychainBackend: keychainBackend,
                defaults: defaults
            )
            SettingsCard("Display") {
                SettingRow("Show live transcript window") {
                    ThemeToggle(isOn: $meetingLiveWindow)
                }
            }
            cleanupCard
            summaryCard
            speakersSection
            SettingsCard("Automation") {
                SettingRow(
                    "Detect call apps",
                    subtitle: "Notify when a known call app starts playing audio; never starts recording"
                ) {
                    ThemeToggle(isOn: $meetingAutoDetect)
                }
                RowDivider()
                SettingRow(
                    "Ask before auto-stop",
                    subtitle: "Ask after 10 minutes with no audible activity; never stops automatically"
                ) {
                    ThemeToggle(isOn: $meetingAutoStopAsk)
                }
            }
        }
        .onPageAppear {
            startModelRefresh()
        }
        .onPageHidden {
            taskRunner.cancelAll()
            if showingForgetConfirmation { showingForgetConfirmation = false }
        }
        .onDisappear {
            taskRunner.cancelAll()
            speakersFeedHolder.stop()
        }
        .onChange(of: meetingCleanupProvider) { _, newProvider in
            meetingCleanupModel = TranscriptionCatalog.defaultTransformModel(for: newProvider)
        }
        .providerKeyProbe(
            account: meetingCleanupEnabled ? meetingCleanupProvider.keychainAccount : nil,
            missing: $cleanupKeyMissing,
            backend: keychainBackend
        )
        .providerKeyProbe(
            account: meetingSummaryEnabled ? validSummaryProvider?.keychainAccount : nil,
            missing: $summaryKeyMissing,
            backend: keychainBackend
        )
        .confirmationDialog(
            "Forget all voices?",
            isPresented: $showingForgetConfirmation
        ) {
            Button("Forget All", role: .destructive) {
                forgetAllSpeakers()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Remove the stored voiceprints and names? Existing transcripts keep their speaker IDs.")
        }
    }

    @ViewBuilder
    private var cleanupCard: some View {
        SettingsCard("Cleanup") {
            let missingKey = meetingCleanupEnabled && cleanupKeyMissing
            SettingRow(
                "Correct names and punctuation",
                subtitle: "Use an LLM to fix recognition errors without rewriting the transcript",
                compactBottom: missingKey
            ) {
                ThemeToggle(isOn: $meetingCleanupEnabled)
            }
            if missingKey {
                InlineStatus(
                    .warning,
                    missingAPIKeyMessage(provider: meetingCleanupProvider.label),
                    actionTitle: "Open API Keys"
                ) {
                    WindowManager.shared.show(
                        pane: .apiKeys,
                        focus: meetingCleanupProvider.keychainAccount.map(SettingFocus.apiKey)
                    )
                }
                .padding(.top, 2)
                .padding(.bottom, theme.metrics.rowVerticalPadding)
            }
            if meetingCleanupEnabled {
                RowDivider()
                TextModelSettingsRows(provider: $meetingCleanupProvider, model: $meetingCleanupModel)
            }
        }
    }

    @ViewBuilder
    private var summaryCard: some View {
        SettingsCard("Summary") {
            SettingRow("Summarize meetings", subtitle: MeetingSummaryPrompt.accuracyWarning) {
                ThemeToggle(isOn: $meetingSummaryEnabled, identifier: SettingsKeys.meetingSummaryEnabled)
                    .accessibilityIdentifier(SettingsKeys.meetingSummaryEnabled)
            }
            if meetingSummaryEnabled {
                RowDivider()
                if let validProvider = validSummaryProvider {
                    ProviderModelRows(
                        providers: summaryProviderOptions,
                        provider: summaryProviderRawBinding,
                        models: TranscriptionCatalog.transformPickerModels(
                            for: validProvider, selected: meetingSummaryModel),
                        model: $meetingSummaryModel,
                        customHint: validProvider == .local ? nil : "Any model id supported by the selected provider"
                    )
                    if validProvider == .local {
                        RowDivider()
                        LocalTextModelRow(modelID: meetingSummaryModel)
                    } else {
                        InlineStatus(
                            .info,
                            "Transcript text, not audio, is sent to \(validProvider.label) after the meeting. The provider and model are captured at Start."
                        )
                        .padding(.top, 2)
                        .padding(.bottom, summaryKeyMissing ? 6 : theme.metrics.rowVerticalPadding)
                    }
                    if summaryKeyMissing {
                        InlineStatus(
                            .warning,
                            missingAPIKeyMessage(provider: validProvider.label),
                            actionTitle: "Open API Keys"
                        ) {
                            WindowManager.shared.show(
                                pane: .apiKeys,
                                focus: validProvider.keychainAccount.map(SettingFocus.apiKey)
                            )
                        }
                        .padding(.top, 2)
                        .padding(.bottom, theme.metrics.rowVerticalPadding)
                    }
                } else {
                    SettingRow("Provider", compactBottom: true) {
                        SelectControl(options: summaryProviderOptions, selection: summaryProviderRawBinding)
                    }
                    InlineStatus(
                        .warning,
                        "The saved summary provider is unsupported. Choose a provider to summarize."
                    )
                    .padding(.top, 2)
                    .padding(.bottom, theme.metrics.rowVerticalPadding)
                }
            }
        }
    }

    @ViewBuilder
    private var speakersSection: some View {
        SettingsSection {
            SettingsCard("Speakers") {
                SettingRow("Speaker memory", subtitle: "Remember other voices between meetings") {
                    ThemeToggle(
                        isOn: Binding(
                            get: { meetingSpeakerMemory },
                            set: { enabled in
                                speakerStore?.setMemoryEnabled(enabled)
                                meetingSpeakerMemory = enabled
                            }
                        )
                    )
                }
                ForEach(MeetingSpeakerModelStore.requiredModels(speakerMemory: meetingSpeakerMemory), id: \.self) {
                    model in
                    RowDivider()
                    ModelDownloadRow(
                        title: model == .diarizer ? "Speaker labels" : "Speaker memory model",
                        isDownloaded: speakerModels.isInstalled(model),
                        progress: speakerModels.progress(model),
                        errorMessage: speakerModels.error(model),
                        onDownload: { Task { await speakerModels.download(model) } },
                        onDelete: {
                            Task {
                                removingSpeakerModels.insert(model)
                                defer { removingSpeakerModels.remove(model) }
                                await speakerModels.remove(model)
                            }
                        },
                        onCancel: { speakerModels.cancelDownload(model) },
                        deleteBlockedReason: speakerModels.deletionBlockedReason(for: model),
                        isRemoving: removingSpeakerModels.contains(model)
                    ) {
                        Text(speakerModelSubtitle(model))
                            .textRole(.detail)
                            .foregroundStyle(.ink(.faint))
                    }
                    .accessibilityIdentifier("meeting-speaker-\(model.rawValue)")
                }
                if isForgettingAll {
                    RowDivider()
                    InlineStatus(.working, "Forgetting saved voices…")
                        .padding(.vertical, theme.metrics.rowVerticalPadding)
                } else if let forgetError {
                    RowDivider()
                    InlineStatus(.error, forgetError, actionTitle: "Retry") {
                        forgetAllSpeakers()
                    }
                    .padding(.vertical, theme.metrics.rowVerticalPadding)
                }
                let liveSpeakers = speakersFeedHolder.resolve(
                    visibility: pageVisibility,
                    pane: .meetingSettings,
                    hooks: hooks,
                    read: {
                        SpeakersLive(
                            speakers: speakerStore?.speakers ?? [],
                            meetings: appState.meetingCoordinator?.store.entries ?? []
                        )
                    }
                ).value
                if let speakerStore, !liveSpeakers.speakers.isEmpty {
                    RowDivider()
                    RememberedSpeakersRows(
                        speakerStore: speakerStore,
                        meetings: liveSpeakers.meetings,
                        isExpanded: showsRememberedSpeakers
                    ) {
                        showingForgetConfirmation = true
                    }
                }
            }
            HelperText("Voiceprints stay on this Mac and are sent to no provider.")
                .padding(.horizontal, 4)
        }
    }

    private func forgetAllSpeakers() {
        guard let speakerStore else { return }
        isForgettingAll = true
        forgetError = nil
        Task {
            defer { isForgettingAll = false }
            do {
                _ = try await speakerStore.forgetAll()
            } catch {
                forgetError = error.localizedDescription
            }
        }
    }

    private var shortcutSummary: String {
        let mode = usesDictationKeys ? "Use dictation keys" : "Custom shortcuts"
        guard let start = RecordingShortcuts.hint(.startMeeting) else { return mode }
        return "\(mode) · Start \(start)"
    }

    private func speakerModelSubtitle(_ model: MeetingSpeakerModelStore.Model) -> String {
        let size = speakerModels.requiredBytes(model).map { DiskSpace.format($0) }
        return [
            speakerModels.isInstalled(model) ? "Installed" : "Required",
            model == .diarizer ? "Nemotron" : "WeSpeaker",
            size,
        ]
        .compactMap { $0 }
        .joined(separator: " · ")
    }
}

private struct MeetingShortcutsLinkButton: View {
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let label: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.metrics.controlRadius, style: .continuous)
        Button(action: action) {
            HStack(spacing: 8) {
                Text(label)
                    .textRole(.control)
                    .lineLimit(1)
                Image(systemName: "chevron.right")
                    .iconRole(.inlineEmphasis)
            }
            .foregroundStyle(theme.id == .folio ? .ink(.accent) : .ink(.title))
            .padding(.horizontal, theme.id == .folio ? 16 : 13)
            .frame(minHeight: theme.metrics.controlHeight)
            .fixedSize(horizontal: true, vertical: false)
            .background { background(shape: shape) }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .pointerOnHover { hovering = $0 }
        .animation(theme.motion.animation(.quick, reduceMotion: reduceMotion), value: hovering)
        .accessibilityLabel("Meeting shortcuts")
        .accessibilityValue(label)
    }

    @ViewBuilder
    private func background(shape: RoundedRectangle) -> some View {
        switch theme.id {
        case .folio:
            shape
                .fill(.fill(hovering ? .controlHover : .control))
                .shadow(color: theme.color(.shadow, for: colorScheme).opacity(0.85), radius: 4.5, x: 0, y: 2.5)
                .overlay {
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [
                                theme.color(.topHighlight, for: colorScheme),
                                theme.color(.bottomEdge, for: colorScheme),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 1
                    )
                }
        case .prism:
            shape
                .fill(.fill(hovering ? .controlHover : .control))
                .overlay { shape.strokeBorder(.fill(.divider), lineWidth: 1) }
        }
    }
}

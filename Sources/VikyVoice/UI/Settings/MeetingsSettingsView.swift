import Observation
import SwiftUI

struct MeetingsSettingsView: View {
    let appState: AppState
    var keychainBackend: (any KeychainBackend)? = nil
    @AppStorage(SettingsKeys.meetingSpeakerMemory) private var meetingSpeakerMemory = SettingsDefaults
        .meetingSpeakerMemory
    @AppStorage(SettingsKeys.meetingCleanupEnabled) private var meetingCleanupEnabled = SettingsDefaults
        .meetingCleanupEnabled
    @AppStorage(SettingsKeys.meetingCleanupProvider) private var meetingCleanupProvider: TransformProviderKind =
        SettingsDefaults.meetingCleanupProvider
    @AppStorage(SettingsKeys.meetingCleanupModel) private var meetingCleanupModel = SettingsDefaults.meetingCleanupModel
    @AppStorage(SettingsKeys.meetingSummaryEnabled) private var meetingSummaryEnabled = SettingsDefaults
        .meetingSummaryEnabled
    @AppStorage(SettingsKeys.meetingSummaryProvider) private var summaryProviderRaw = SettingsDefaults
        .meetingSummaryProvider.rawValue
    @State private var summaryKeyMissing = false
    @AppStorage(SettingsKeys.meetingSummaryModel) private var meetingSummaryModel = SettingsDefaults.meetingSummaryModel
    @AppStorage(SettingsKeys.meetingAutoDetect) private var meetingAutoDetect = SettingsDefaults.meetingAutoDetect
    @AppStorage(SettingsKeys.meetingAutoStopAsk) private var meetingAutoStopAsk = SettingsDefaults.meetingAutoStopAsk
    @AppStorage(SettingsKeys.meetingLiveWindow) private var meetingLiveWindow = SettingsDefaults.meetingLiveWindow
    @AppStorage(SettingsKeys.meetingStartMuted) private var startMuted = SettingsDefaults.meetingStartMuted
    @AppStorage(SettingsKeys.meetingWarnSpeakerPickup) private var warnSpeakerPickup = SettingsDefaults
        .meetingWarnSpeakerPickup
    @AppStorage(SettingsKeys.meetingUsesDictationShortcuts) private var usesDictationKeys = SettingsDefaults
        .meetingUsesDictationShortcuts
    @AppStorage(SettingsKeys.meetingPreferLocalRetry) private var preferLocalRetry = SettingsDefaults
        .meetingPreferLocalRetry
    @State private var cleanupKeyMissing = false
    @State private var showingForgetConfirmation = false
    var speakerModels: MeetingSpeakerModelStore = .shared
    var showsRememberedSpeakers = false

    private var speakerStore: MeetingSpeakerStore? { appState.meetingCoordinator?.speakerStore }

    var body: some View {
        SettingsPane {
            SettingsGroup("Recording") {
                SettingsRow("Start with mic muted") {
                    SettingsToggle(isOn: $startMuted)
                }
                GlassDivider()
                SettingsRow("Warn when the mic picks up speaker audio") {
                    SettingsToggle(isOn: $warnSpeakerPickup)
                }
                GlassDivider()
                Button {
                    WindowManager.shared.show(pane: .shortcuts)
                } label: {
                    SettingsRow("Meeting shortcuts") {
                        HStack(spacing: 6) {
                            Text(shortcutSummary)
                                .font(.system(size: 11))
                            Image(systemName: "chevron.right")
                                .font(.system(size: 8, weight: .semibold))
                        }
                        .foregroundStyle(Color.csLabel)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Meeting shortcuts")
                .accessibilityValue(shortcutSummary)
            }
            SettingsGroup("Transcription recovery") {
                SettingsRow("Prefer this Mac for retained audio retry", subtitle: "Viky still asks before retrying.") {
                    SettingsToggle(isOn: $preferLocalRetry)
                }
            }
            MeetingSpeechSettingsRows(keychainBackend: keychainBackend)
            SettingsGroup("Display") {
                SettingsRow("Show live transcript window") {
                    SettingsToggle(isOn: $meetingLiveWindow)
                }
            }
            SettingsGroup("Cleanup") {
                SettingsRow(
                    "Correct names and punctuation",
                    subtitle: meetingCleanupEnabled && cleanupKeyMissing
                        ? missingAPIKeyMessage(provider: meetingCleanupProvider.label)
                        : "Use an LLM to fix recognition errors without rewriting the transcript",
                    alert: meetingCleanupEnabled && cleanupKeyMissing
                ) {
                    SettingsToggle(isOn: $meetingCleanupEnabled)
                }
                if meetingCleanupEnabled {
                    GlassDivider()
                    TextModelSettingsRows(provider: $meetingCleanupProvider, model: $meetingCleanupModel)
                }
            }
            SettingsGroup("Summary") {
                SettingsRow("Summarize meetings", subtitle: MeetingSummaryPrompt.accuracyWarning) {
                    SettingsToggle(isOn: $meetingSummaryEnabled)
                        .accessibilityIdentifier(SettingsKeys.meetingSummaryEnabled)
                }
                if meetingSummaryEnabled {
                    GlassDivider()
                    TextModelSettingsRows(provider: summaryProviderBinding, model: $meetingSummaryModel)
                    if let provider = TransformProviderKind(rawValue: summaryProviderRaw), provider != .local {
                        AlertHint(
                            text:
                                "Transcript text, not audio, is sent to \(provider.label) after the meeting. The provider and model are captured at Start."
                        )
                    }
                    if TransformProviderKind(rawValue: summaryProviderRaw) == nil {
                        AlertHint(text: "The saved summary provider is unsupported. Choose a provider to summarize.")
                    } else if summaryKeyMissing {
                        AlertHint(text: missingAPIKeyMessage(provider: summaryProviderBinding.wrappedValue.label))
                    }
                }
            }
            SettingsSection {
                SettingsGroup("Speakers") {
                    SettingsRow("Speaker memory", subtitle: "Remember other voices between meetings") {
                        SettingsToggle(
                            isOn: Binding(
                                get: { meetingSpeakerMemory },
                                set: { enabled in
                                    speakerStore?.setMemoryEnabled(enabled)
                                    meetingSpeakerMemory = enabled
                                }))
                    }
                    ForEach(MeetingSpeakerModelStore.requiredModels(speakerMemory: meetingSpeakerMemory), id: \.self) {
                        model in
                        GlassDivider()
                        ModelDownloadRow(
                            title: model == .diarizer ? "Speaker labels" : "Speaker memory model",
                            isDownloaded: speakerModels.isInstalled(model),
                            progress: speakerModels.progress(model),
                            errorMessage: speakerModels.error(model),
                            onDownload: { Task { await speakerModels.download(model) } },
                            onDelete: { Task { await speakerModels.remove(model) } },
                            onCancel: { speakerModels.cancelDownload(model) },
                            deleteBlockedReason: speakerModels.deletionBlockedReason(for: model)
                        ) {
                            Text(speakerModelSubtitle(model))
                                .font(.system(size: 10.5))
                                .foregroundStyle(Color.csFaint)
                        }
                        .accessibilityIdentifier("meeting-speaker-\(model.rawValue)")
                    }
                    if let speakerStore, !speakerStore.speakers.isEmpty {
                        GlassDivider()
                        RememberedSpeakersRows(
                            speakerStore: speakerStore,
                            meetings: appState.meetingCoordinator?.store.entries ?? [],
                            isExpanded: showsRememberedSpeakers
                        ) {
                            showingForgetConfirmation = true
                        }
                    }
                }
                Footnote("Voiceprints stay on this Mac and are sent to no provider.")
            }
            SettingsGroup("Automation") {
                SettingsRow(
                    "Detect call apps",
                    subtitle: "Notify when a known call app starts playing audio; never starts recording"
                ) {
                    SettingsToggle(isOn: $meetingAutoDetect)
                }
                GlassDivider()
                SettingsRow(
                    "Ask before auto-stop",
                    subtitle: "Ask after 10 minutes with no audible activity; never stops automatically"
                ) {
                    SettingsToggle(isOn: $meetingAutoStopAsk)
                }
            }
        }
        .task { await speakerModels.refresh() }
        .onChange(of: meetingCleanupProvider) { _, newProvider in
            meetingCleanupModel = TranscriptionCatalog.defaultTransformModel(for: newProvider)
        }
        .providerKeyProbe(
            account: meetingCleanupEnabled ? meetingCleanupProvider.keychainAccount : nil, missing: $cleanupKeyMissing,
            backend: keychainBackend
        )
        .providerKeyProbe(
            account: meetingSummaryEnabled ? TransformProviderKind(rawValue: summaryProviderRaw)?.keychainAccount : nil,
            missing: $summaryKeyMissing, backend: keychainBackend
        )
        .confirmationDialog(
            "Forget all voices?",
            isPresented: $showingForgetConfirmation
        ) {
            Button("Forget All", role: .destructive) {
                guard let speakerStore else { return }
                Task { _ = try? await speakerStore.forgetAll() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Remove the stored voiceprints and names? Existing transcripts keep their speaker IDs.")
        }
    }

    private var shortcutSummary: String {
        let mode = usesDictationKeys ? "Use dictation shortcuts" : "Use custom shortcuts"
        guard let start = RecordingShortcuts.hint(.startMeeting) else { return mode }
        return "\(mode) · Start \(start)"
    }

    private var summaryProviderBinding: Binding<TransformProviderKind> {
        Binding(
            get: { TransformProviderKind(rawValue: summaryProviderRaw) ?? .local },
            set: { provider in
                summaryProviderRaw = provider.rawValue
                meetingSummaryModel = TranscriptionCatalog.defaultTransformModel(for: provider)
            })
    }

    private func speakerModelSubtitle(_ model: MeetingSpeakerModelStore.Model) -> String {
        let size = speakerModels.requiredBytes(model).map { DiskSpace.format($0) }
        return [
            speakerModels.isInstalled(model) ? "Installed" : "Required",
            model == .diarizer ? "Nemotron" : "WeSpeaker", size,
        ]
        .compactMap { $0 }.joined(separator: " · ")
    }

}

import AppKit
import SwiftUI
import VikyEngineCore

struct MeetingsPane: MainWindowPage {
    static var pane: Pane { .meetings }

    private struct LiveData: Equatable {
        let isActive: Bool
        let openMeetingID: UUID?
        let entries: [MeetingEntry]
        let speakers: [StoredSpeaker]
        let hasPendingStart: Bool
        let requestedMeetingID: UUID?
    }

    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.pageVisibility) var pageVisibility
    @Environment(\.windowManager) private var injectedWindowManager
    let appState: AppState
    var externalPlayback: LibraryPlaybackController? = nil
    var reviewPlayback: LibraryPlaybackController? = nil
    var hooks: MainWindowPageHooks? = nil
    private let speakerModels: MeetingSpeakerModelStore = .shared
    @State private var pendingDeletion: MeetingEntry?
    @State private var deletionError: String?
    @State private var searchText: String
    @State private var attempts: [UUID: MeetingRetryAttempt] = [:]
    @State private var ownedPlayback = LibraryPlaybackController()
    @State private var feedHolder = PageDataFeedHolder<LiveData>()
    @AppStorage(SettingsKeys.meetingsViewMode) private var viewMode: LibraryViewMode = SettingsDefaults.meetingsViewMode

    init(
        appState: AppState,
        externalPlayback: LibraryPlaybackController? = nil,
        reviewPlayback: LibraryPlaybackController? = nil,
        hooks: MainWindowPageHooks? = nil,
        initialSearchText: String = ""
    ) {
        self.appState = appState
        self.externalPlayback = externalPlayback
        self.reviewPlayback = reviewPlayback
        self.hooks = hooks
        self._searchText = State(initialValue: initialSearchText)
    }

    private var playback: LibraryPlaybackController { externalPlayback ?? ownedPlayback }
    private var coordinator: MeetingCoordinator? { appState.meetingCoordinator }
    private var activeWindowManager: WindowManager { injectedWindowManager ?? .shared }

    func handlePageShown() {}

    var pageContent: some View {
        let feed = feedHolder.resolve(
            visibility: pageVisibility,
            pane: .meetings,
            hooks: hooks,
            read: {
                LiveData(
                    isActive: coordinator?.isActive ?? false,
                    openMeetingID: coordinator?.openMeetingID,
                    entries: coordinator?.store.entries ?? [],
                    speakers: coordinator?.speakerStore.speakers ?? [],
                    hasPendingStart: coordinator?.pendingStart != nil,
                    requestedMeetingID: activeWindowManager.requestedMeetingID
                )
            }
        )
        let live = feed.value
        content(live)
            .sheet(
                isPresented: Binding(
                    get: { live.hasPendingStart },
                    set: { if !$0 { coordinator?.cancelStart() } })
            ) {
                if let coordinator {
                    MeetingConsentSheet(coordinator: coordinator)
                        .environment(\.theme, theme)
                        .environment(\.colorScheme, colorScheme)
                }
            }
            .alert(
                "Couldn’t Delete Meeting",
                isPresented: Binding(
                    get: { deletionError != nil }, set: { if !$0 { deletionError = nil } })
            ) {
                Button("OK", role: .cancel) { deletionError = nil }
            } message: {
                Text(deletionError ?? "The meeting could not be deleted.")
            }
            .confirmationDialog(
                Self.deletionConfirmationTitle,
                isPresented: Binding(
                    get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } })
            ) {
                Button("Delete", role: .destructive, action: deletePending)
                Button("Cancel", role: .cancel) { pendingDeletion = nil }
            } message: {
                Text(Self.deletionConfirmationMessage(for: pendingDeletion))
            }
            .onPageAppear {
                selectRequestedMeeting()
            }
            .pageTask {
                await speakerModels.refresh()
            }
            .onPageHidden {
                playback.stop()
                playback.clearError()
                coordinator?.cancelStart()
                if !searchText.isEmpty { searchText = "" }
                if pendingDeletion != nil { pendingDeletion = nil }
                if deletionError != nil { deletionError = nil }
            }
            .onDisappear {
                if pageVisibility?.wasEverShown ?? true {
                    playback.stop()
                    playback.clearError()
                    coordinator?.cancelStart()
                }
                feedHolder.stop()
            }
            .onChange(of: searchText) { _, newValue in
                activeWindowManager.setSavedSearchText(newValue, for: .meetings)
            }
            .onChange(of: live.requestedMeetingID) { selectRequestedMeeting() }
    }

    @ViewBuilder private func content(_ live: LiveData) -> some View {
        #if DEBUG
            if let fixture = MeetingsUIFixture.current { fixture.content } else { route(live) }
        #else
            route(live)
        #endif
    }

    @ViewBuilder private func route(_ snapshot: LiveData) -> some View {
        if let coordinator, snapshot.isActive {
            live(coordinator)
        } else if let coordinator, let openID = snapshot.openMeetingID,
            let entry = snapshot.entries.first(where: { $0.id == openID })
        {
            MeetingReviewView(
                entry: entry, coordinator: coordinator, attempt: attempts[entry.id],
                playback: reviewPlayback,
                onBack: {
                    activeWindowManager.clearSavedTranscriptSearchText()
                    coordinator.openMeetingID = nil
                },
                onShowInFinder: { NSWorkspace.shared.open(coordinator.store.directory(for: entry.id)) },
                onDelete: { pendingDeletion = entry },
                onRetry: { retry($0, entry: entry, coordinator: coordinator) },
                onRetryOnDevice: { retry(.replay, entry: entry, coordinator: coordinator, using: $0) })
        } else {
            MeetingLibraryView(
                entries: snapshot.entries, coordinator: coordinator, speakerModels: speakerModels,
                playback: playback, playbackURLs: { coordinator?.store.playbackURLs(for: $0) ?? [] },
                speakerNames: MeetingUIProjection.speakerNames(snapshot.speakers),
                viewMode: $viewMode, searchText: $searchText,
                actions: MeetingLibraryActions(
                    open: { coordinator?.openMeetingID = $0.id }, delete: { pendingDeletion = $0 },
                    openFolder: { NSWorkspace.shared.open(MeetingStore.meetingsDirectory) }))
        }
    }

    private func live(_ coordinator: MeetingCoordinator) -> some View {
        let provider = coordinator.providerSnapshot
        let recordingID = coordinator.activeEntry?.id
        let holdsElapsed = MeetingUIProjection.isProcessing(coordinator.state) || coordinator.isRecordingPaused
        return MeetingLiveStudio(
            snapshot: MeetingLiveSnapshot(
                state: coordinator.state, isReplaying: coordinator.replayingPrimary,
                startsAfterStop: provider?.requiresArchive == true,
                modelLabel: provider?.modelLabel ?? "Meeting transcription",
                startedAt: coordinator.startedAt ?? Date(),
                fixedElapsedSeconds: holdsElapsed ? coordinator.recordingElapsed(at: Date()) : nil,
                microphoneLabel: coordinator.captureMicrophone.map { MeetingUIProjection.microphoneLabel($0) }
                    ?? "Saved audio",
                sourceStates: coordinator.sourceStates,
                captureMessage: coordinator.replayingPrimary
                    ? nil : MeetingDiagnostics.texts(in: coordinator.activeEntry?.errorMessage).first,
                speechError: MeetingDiagnostics.texts(in: coordinator.lastError).first,
                labellingNotice: coordinator.labellingNotice,
                showsSpeakerLabels: coordinator.activeEntry?.effectiveProcessing.speakerLabels ?? true,
                providerLabel: provider.map { $0.processesAudioLocally ? "On-Device" : $0.providerLabel },
                recordingID: recordingID,
                isRecordingPaused: coordinator.isRecordingPaused, isMicrophoneMuted: coordinator.isMicrophoneMuted,
                isMicrophoneCutOffByLid: coordinator.isMicrophoneCutOffByLid,
                canControlRecording: coordinator.canControlRecording, canStop: coordinator.canStop,
                canCancelProcessing: coordinator.canCancelProcessing,
                possibleSpeakerPickup: coordinator.possibleSpeakerPickup,
                savedReplayError: coordinator.activeEntry?.errorMessage,
                hasSavedText: coordinator.activeEntry?.segments.isEmpty == false),
            transcript: coordinator.liveTranscript, levels: coordinator.levelTraces,
            speakerStore: coordinator.speakerStore, speakerModels: speakerModels,
            elapsed: { coordinator.recordingElapsed(at: $0) },
            onPause: { coordinator.toggleRecordingPause() },
            onMute: { coordinator.toggleMicrophoneMute() },
            onStop: {
                guard let recordingID else { return }
                Task { await coordinator.stopRecording(recordingID) }
            },
            onDiscard: { id in
                Task {
                    guard coordinator.activeEntry?.id == id, coordinator.canStop else { return }
                    await coordinator.discardRecording()
                }
            },
            onCancelProcessing: {
                Task { await coordinator.cancel() }
            })
    }

    private func selectRequestedMeeting() {
        guard let coordinator, let id = activeWindowManager.consumeRequestedMeetingID() else { return }
        coordinator.openMeetingID = id
    }

    private func retry(
        _ retry: MeetingUIProjection.Retry, entry: MeetingEntry, coordinator: MeetingCoordinator,
        using provider: MeetingProviderSnapshot? = nil
    ) {
        Task {
            switch retry {
            case .pass: await coordinator.retryEnhancement(entry)
            case .replay:
                guard coordinator.canRetry(entry: entry) else { return }
                if let provider {
                    await coordinator.retryOnDevice(entry, using: provider)
                } else {
                    await coordinator.retry(entry)
                }
                attempts[entry.id] =
                    coordinator.state == .completed
                    ? nil
                    : MeetingRetryAttempt(error: coordinator.lastError)
            }
        }
    }

    private func deletePending() {
        guard let entry = pendingDeletion else { return }
        pendingDeletion = nil
        Task {
            do {
                try await coordinator?.deleteMeeting(entry)
                if coordinator?.openMeetingID == entry.id { coordinator?.openMeetingID = nil }
            } catch {
                deletionError = error.localizedDescription
            }
        }
    }

    static let deletionConfirmationTitle = "Delete Meeting?"

    static func deletionConfirmationMessage(for entry: MeetingEntry?) -> String {
        guard let entry else { return "Delete this meeting and its transcript?" }
        return
            "Delete the meeting from \(entry.startedAt.formatted(date: .abbreviated, time: .shortened)) and its transcript?"
    }
}

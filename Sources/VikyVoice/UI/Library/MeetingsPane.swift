import AppKit
import SwiftUI
import VikyEngineCore

struct MeetingsPane: View {
    let appState: AppState
    @State private var pendingDeletion: MeetingEntry?
    @State private var deletionError: String?
    @State private var searchText = ""
    @State private var attempts: [UUID: MeetingRetryAttempt] = [:]
    @State private var playback = LibraryPlaybackController()
    private let speakerModels = MeetingSpeakerModelStore.shared
    @AppStorage(SettingsKeys.meetingsViewMode) private var viewMode: LibraryViewMode = SettingsDefaults.meetingsViewMode

    private var coordinator: MeetingCoordinator? { appState.meetingCoordinator }

    var body: some View {
        content
            .sheet(
                isPresented: Binding(
                    get: { coordinator?.pendingStart != nil },
                    set: { if !$0 { coordinator?.cancelStart() } })
            ) {
                if let coordinator { MeetingConsentSheet(coordinator: coordinator) }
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
            .onDisappear {
                playback.stop()
                coordinator?.cancelStart()
            }
            .task { await speakerModels.refresh() }
            .task { selectRequestedMeeting() }
            .onChange(of: WindowManager.shared.requestedMeetingID) { selectRequestedMeeting() }
    }

    @ViewBuilder private var content: some View {
        #if DEBUG
            if let fixture = MeetingsUIFixture.current { fixture.content } else { route }
        #else
            route
        #endif
    }

    @ViewBuilder private var route: some View {
        if let coordinator, coordinator.isActive {
            live(coordinator)
        } else if let coordinator, let openID = coordinator.openMeetingID,
            let entry = coordinator.store.entries.first(where: { $0.id == openID })
        {
            MeetingReviewView(
                entry: entry, coordinator: coordinator, attempt: attempts[entry.id],
                onBack: { coordinator.openMeetingID = nil },
                onShowInFinder: { NSWorkspace.shared.open(coordinator.store.directory(for: entry.id)) },
                onDelete: { pendingDeletion = entry },
                onRetry: { retry($0, entry: entry, coordinator: coordinator) },
                onRetryOnDevice: { retry(.replay, entry: entry, coordinator: coordinator, using: $0) })
        } else {
            MeetingLibraryView(
                entries: coordinator?.store.entries ?? [], coordinator: coordinator, speakerModels: speakerModels,
                playback: playback, playbackURLs: { coordinator?.store.playbackURLs(for: $0) ?? [] },
                speakerNames: MeetingUIProjection.speakerNames(coordinator?.speakerStore.speakers ?? []),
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
                labellingNotice: coordinator.labellingNotice,
                showsSpeakerLabels: coordinator.activeEntry?.effectiveProcessing.speakerLabels ?? true,
                providerLabel: provider.map { $0.processesAudioLocally ? "On-Device" : $0.providerLabel },
                recordingID: recordingID,
                isRecordingPaused: coordinator.isRecordingPaused, isMicrophoneMuted: coordinator.isMicrophoneMuted,
                canControlRecording: coordinator.canControlRecording, canStop: coordinator.canStop,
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
            })
    }

    private func selectRequestedMeeting() {
        guard let coordinator, let id = WindowManager.shared.consumeRequestedMeetingID() else { return }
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
                guard coordinator.canStartMeeting else { return }
                if let provider {
                    await coordinator.retryOnDevice(entry, using: provider)
                } else {
                    await coordinator.retry(entry)
                }
                attempts[entry.id] =
                    coordinator.state == .failed ? MeetingRetryAttempt(error: coordinator.lastError) : nil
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

import SwiftUI
import VikyEngineCore

struct MeetingReviewView: View {
    let entry: MeetingEntry
    let coordinator: MeetingCoordinator?
    let attempt: MeetingRetryAttempt?
    let onBack: () -> Void
    let onShowInFinder: () -> Void
    let onDelete: () -> Void
    let onRetry: (MeetingUIProjection.Retry) -> Void
    var onRetryOnDevice: (MeetingProviderSnapshot) -> Void = { _ in }
    var externalPlayback: LibraryPlaybackController? = nil
    @State private var ownedPlayback = LibraryPlaybackController()
    @State private var durationState: PlaybackDurationState = .loading

    private var playback: LibraryPlaybackController { externalPlayback ?? ownedPlayback }

    init(
        entry: MeetingEntry,
        coordinator: MeetingCoordinator?,
        attempt: MeetingRetryAttempt?,
        playback: LibraryPlaybackController? = nil,
        onBack: @escaping () -> Void,
        onShowInFinder: @escaping () -> Void,
        onDelete: @escaping () -> Void,
        onRetry: @escaping (MeetingUIProjection.Retry) -> Void,
        onRetryOnDevice: @escaping (MeetingProviderSnapshot) -> Void = { _ in }
    ) {
        self.entry = entry
        self.coordinator = coordinator
        self.attempt = attempt
        self.externalPlayback = playback
        self.onBack = onBack
        self.onShowInFinder = onShowInFinder
        self.onDelete = onDelete
        self.onRetry = onRetry
        self.onRetryOnDevice = onRetryOnDevice
    }

    private var playbackURLs: [URL] { coordinator?.store.playbackURLs(for: entry) ?? [] }

    var body: some View {
        MeetingStudioFrame { width in
            VStack(spacing: 0) {
                header(inset: width.inset)
                if !playbackURLs.isEmpty {
                    MeetingReviewPlayer(
                        id: entry.id, urls: playbackURLs, playback: playback, durationState: durationState
                    )
                    .id(entry.id)
                    .padding(.horizontal, width.inset)
                    .padding(.bottom, 14)
                }
                RowDivider()
                MeetingReviewContent(
                    entry: entry, coordinator: coordinator, width: width,
                    playbackDuration: durationState.seconds, onPlayFrom: playFrom
                ) {
                    MeetingProcessingStatusView(
                        entry: entry, coordinator: coordinator, attempt: attempt, inset: width.inset, onRetry: onRetry,
                        onRetryOnDevice: onRetryOnDevice)
                }
            }
        }
        .onPageHidden {
            playback.stop()
            playback.clearError()
        }
        .onDisappear {
            playback.stop()
            playback.clearError()
        }
        .onChange(of: entry.id) { playback.stop() }
        .onChange(of: playbackURLs) { playback.stop() }
        .pageTask(id: playbackURLs) {
            durationState = .loading
            let duration = await MeetingReviewPlayer.playbackDuration(of: playbackURLs)
            guard !Task.isCancelled else { return }
            durationState = duration.map(PlaybackDurationState.loaded) ?? .unavailable
        }
    }

    private func playFrom(_ position: TimeInterval) {
        playback.play(id: entry.id, urls: playbackURLs, startingAt: position)
    }

    private func header(inset: CGFloat) -> some View {
        HStack(spacing: 12) {
            IconButton(
                systemName: "arrow.left",
                accessibilityLabel: "Back",
                filled: true,
                size: 32,
                iconSize: 13,
                action: onBack
            )
            .help("Back to meetings")
            .libraryControlID("meeting-review-back")
            VStack(alignment: .leading, spacing: 3) {
                Text(MeetingUIProjection.date(entry))
                    .textRole(.sectionTitle)
                    .foregroundStyle(.ink(.heading))
                Text("\(MeetingUIProjection.duration(entry.durationSeconds)) · \(entry.provider.modelLabel)")
                    .textRole(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.ink(.faint))
            }
            .lineLimit(1)
            Spacer(minLength: 8)
            ActionButton("Show in Finder", systemImage: "folder", action: onShowInFinder)
                .fixedSize()
            MeetingGlassIconButton(systemImage: "trash", label: "Delete meeting", hoverTint: .danger, action: onDelete)
        }
        .padding(.leading, inset - 4)
        .padding(.trailing, inset)
        .padding(.vertical, 14)
    }
}

private struct MeetingReviewContent<Leading: View>: View {
    let entry: MeetingEntry
    let coordinator: MeetingCoordinator?
    let width: MeetingStudioWidth
    let playbackDuration: TimeInterval?
    let onPlayFrom: (TimeInterval) -> Void
    @ViewBuilder let leading: () -> Leading

    private var speakerStore: MeetingSpeakerStore? { coordinator?.speakerStore }
    private var hasSummary: Bool {
        coordinator != nil && entry.processing?.summaryModelID != nil && !entry.segments.isEmpty
    }

    var body: some View {
        if width == .roomy, hasSummary {
            MeetingStudioSplit {
                ScrollView { MeetingReviewSummary(entry: entry, coordinator: coordinator).padding(width.inset - 3) }
            } main: {
                transcript
            }
        } else {
            transcript
        }
    }

    private var transcript: some View {
        MeetingReviewTranscript(
            entry: entry, speakerStore: speakerStore, width: width, playbackDuration: playbackDuration,
            onPlayFrom: onPlayFrom
        ) {
            leading()
            if width == .compact, hasSummary {
                MeetingReviewSummary(entry: entry, coordinator: coordinator)
                    .padding(width.inset)
                RowDivider()
            }
        }
        .id(entry.id)
    }
}

private struct MeetingReviewSummary: View {
    let entry: MeetingEntry
    let coordinator: MeetingCoordinator?

    var body: some View {
        if let coordinator,
            let display = MeetingSummaryDisplay.resolve(
                entry: entry, load: coordinator.store.summaries[entry.id],
                currentSourceHash: coordinator.summaries.currentSourceHash(for: entry),
                isRunning: coordinator.summaries.running.contains(entry.id),
                saveFailure: coordinator.summaries.saveFailures[entry.id])
        {
            MeetingSummaryView(
                display: display, onRetry: { coordinator.summaries.retry(entry.id) },
                provider: entry.processing?.summaryProvider ?? .local,
                waitsForCleanup: entry.primaryTranscriptSettled && !entry.cleanupSatisfied)
        }
    }
}

struct MeetingStudioSplit<Aside: View, Main: View>: View {
    @ViewBuilder let aside: () -> Aside
    @ViewBuilder let main: () -> Main

    var body: some View {
        HStack(spacing: 0) {
            aside()
                .containerRelativeFrame(.horizontal) { length, _ in min(max(length * 0.31, 216), 320) }
                .frame(maxHeight: .infinity, alignment: .topLeading)
                .background(.fill(.well))
            Rectangle().fill(.fill(.divider)).frame(width: 1)
            main().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

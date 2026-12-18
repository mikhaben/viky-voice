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
    @State private var playback = LibraryPlaybackController()
    @State private var playbackDuration: TimeInterval?

    private var playbackURLs: [URL] { coordinator?.store.playbackURLs(for: entry) ?? [] }

    var body: some View {
        MeetingStudioFrame { width in
            VStack(spacing: 0) {
                header(inset: width.inset)
                if !playbackURLs.isEmpty {
                    MeetingReviewPlayer(
                        id: entry.id, urls: playbackURLs, playback: playback, duration: playbackDuration
                    )
                    .id(entry.id)
                    .padding(.horizontal, width.inset)
                    .padding(.bottom, 14)
                }
                GlassDivider()
                MeetingReviewContent(
                    entry: entry, coordinator: coordinator, width: width,
                    playbackDuration: playbackDuration, onPlayFrom: playFrom
                ) {
                    MeetingProcessingStatusView(
                        entry: entry, coordinator: coordinator, attempt: attempt, inset: width.inset, onRetry: onRetry,
                        onRetryOnDevice: onRetryOnDevice)
                }
            }
        }
        .onDisappear { playback.stop() }
        .onChange(of: entry.id) { playback.stop() }
        .onChange(of: playbackURLs) { playback.stop() }
        .task(id: playbackURLs) {
            playbackDuration = nil
            let duration = await MeetingReviewPlayer.playbackDuration(of: playbackURLs)
            if !Task.isCancelled { playbackDuration = duration }
        }
    }

    private func playFrom(_ position: TimeInterval) {
        playback.play(id: entry.id, urls: playbackURLs, startingAt: position)
    }

    private func header(inset: CGFloat) -> some View {
        HStack(spacing: 12) {
            GhostIconButton(systemName: "arrow.left", action: onBack)
                .help("Back to meetings")
                .accessibilityLabel("Back")
            VStack(alignment: .leading, spacing: 3) {
                Text(MeetingUIProjection.date(entry))
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Color.csTitle)
                Text("\(MeetingUIProjection.duration(entry.durationSeconds)) · \(entry.provider.modelLabel)")
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(Color.meetingSub)
            }
            .lineLimit(1)
            Spacer(minLength: 8)
            GlassButton("Show in Finder", systemImage: "folder", action: onShowInFinder)
                .fixedSize()
            MeetingGlassIconButton(systemImage: "trash", label: "Delete meeting", hoverTint: .csRed, action: onDelete)
        }
        .padding(.leading, inset - 5)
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
                GlassDivider()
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
                currentSourceHash: coordinator.summaries.currentSource(for: entry).hash,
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
                .background(Color.csSidebar)
            Rectangle().fill(Color.csDivider).frame(width: 1)
            main().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

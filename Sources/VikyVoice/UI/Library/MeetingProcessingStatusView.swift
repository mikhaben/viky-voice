import SwiftUI

struct MeetingProcessingStatusView: View {
    let entry: MeetingEntry
    let coordinator: MeetingCoordinator?
    var attempt: MeetingRetryAttempt?
    var inset: CGFloat = MeetingStudioWidth.roomy.inset
    var onRetry: (MeetingUIProjection.Retry) -> Void = { _ in }
    var onRetryOnDevice: (MeetingProviderSnapshot) -> Void = { _ in }

    private var progress: Double? { coordinator?.enhancementProgress[entry.id]?.1 }

    var body: some View {
        VStack(spacing: 0) {
            if let failure = MeetingUIProjection.failure(for: entry, attempt: attempt) {
                recoveryCard(title: MeetingFailure.title, message: failure.message, details: failure.details) {
                    if failure.canRetry { retryButton }
                }
            }
            ForEach(
                MeetingUIProjection.notices(
                    for: entry, stage: coordinator?.enhancementProgress[entry.id]?.0, attempt: attempt)
            ) { notice in
                if notice.subject == .transcript || notice.action == .retryAudio {
                    recoveryCard(
                        title: notice.subject == .transcript ? "Transcription stopped early" : "Retained audio",
                        message: notice.details.contains(notice.text) ? nil : notice.text, details: notice.details
                    ) {
                        if notice.action == .retryAudio { retryButton }
                    }
                } else {
                    MeetingNoticeRow(
                        text: notice.text, tone: tone(of: notice),
                        details: notice.details, inset: inset
                    ) { action(for: notice) }
                }
            }
            if entry.enhancement == .awaitingModels {
                MeetingSpeakerModelsNotice(models: .shared, inset: inset)
            }
        }
    }

    private func recoveryCard<Actions: View>(
        title: String, message: String?, details: [String], @ViewBuilder actions: @escaping () -> Actions
    ) -> some View {
        MeetingRecoveryCard(entry: entry, title: title, message: message, details: details, actions: actions)
            .padding(.horizontal, inset)
            .padding(.top, 16)
    }

    private var retryButton: some View {
        MeetingRetryButton(
            entry: entry, coordinator: coordinator, onRetry: { onRetry(.replay) }, onRetryOnDevice: onRetryOnDevice
        )
        .id(entry.id)
    }

    private func tone(of notice: MeetingNotice) -> MeetingNoticeTone {
        switch notice.subject {
        case .progress: .progress(progress)
        case .recovery: .information
        default: .problem
        }
    }

    @ViewBuilder private func action(for notice: MeetingNotice) -> some View {
        switch notice.action {
        case .retryLabels:
            GlassButton("Retry", systemImage: "arrow.clockwise") { onRetry(.pass) }.fixedSize()
        case .retryCleanup:
            GlassButton("Retry cleanup", systemImage: "arrow.clockwise") {
                Task { await coordinator?.retryCleanup(entry) }
            }
            .fixedSize()
        case .retryAudio, nil: EmptyView()
        }
    }
}

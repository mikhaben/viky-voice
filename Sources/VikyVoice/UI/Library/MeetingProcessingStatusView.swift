import SwiftUI

struct MeetingProcessingStatusView: View {
    let entry: MeetingEntry
    let coordinator: MeetingCoordinator?
    var attempt: MeetingRetryAttempt?
    var inset: CGFloat = MeetingStudioWidth.roomy.inset
    var onRetry: (MeetingUIProjection.Retry) -> Void = { _ in }
    var onRetryOnDevice: (MeetingProviderSnapshot) -> Void = { _ in }

    private var passProgress: MeetingPassProgress? { coordinator?.enhancementProgress[entry.id] }

    private var relevantActionError: MeetingActionError? {
        guard let error = coordinator?.actionError else { return nil }
        guard error.meetingID == nil || error.meetingID == entry.id else { return nil }
        return error
    }

    var body: some View {
        VStack(spacing: 0) {
            if let actionError = relevantActionError {
                MeetingNoticeRow(text: actionError.message, details: [actionError.message], inset: inset) {
                    IconButton(
                        systemName: "xmark",
                        accessibilityLabel: "Dismiss error",
                        size: 26,
                        iconSize: 11,
                        tint: .danger
                    ) {
                        coordinator?.dismissActionError()
                    }
                    .help("Dismiss")
                }
            }
            if let failure = MeetingUIProjection.failure(for: entry, attempt: attempt) {
                recoveryCard(title: MeetingFailure.title, message: failure.message, details: failure.details) {
                    if failure.canRetry { retryButton }
                }
            }
            ForEach(
                MeetingUIProjection.notices(for: entry, passProgress: passProgress, attempt: attempt)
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
        case .progress: .progress(notice.progressFraction)
        case .recovery: .information
        default: .problem
        }
    }

    @ViewBuilder private func action(for notice: MeetingNotice) -> some View {
        switch notice.action {
        case .retryLabels:
            ActionButton("Retry", systemImage: "arrow.clockwise") { onRetry(.pass) }.fixedSize()
        case .retryCleanup:
            ActionButton("Retry cleanup", systemImage: "arrow.clockwise") {
                Task { await coordinator?.retryCleanup(entry) }
            }
            .fixedSize()
        case .retryAudio, nil: EmptyView()
        }
    }
}

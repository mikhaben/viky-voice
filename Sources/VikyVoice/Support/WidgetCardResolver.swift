import Foundation
import VikyEngineCore

extension StatusWidgetController {
    static func showsAnimation(card: WidgetCard?, state: WidgetVisualState) -> Bool {
        guard let card, !card.keepsAnimation else { return true }
        return switch state {
        case .listening, .starting, .startingSlowly, .recording, .paused, .processing, .processingStalled, .speaking:
            true
        default: false
        }
    }

    static func resolveActiveCard(
        approval: MCPApprovalRequest? = nil, error: ErrorCardState? = nil, meeting: MeetingWidgetSnapshot? = nil,
        take: TimedTake? = nil, stopTake: (@MainActor (UUID) -> Void)? = { _ in },
        transcript: Bool = false, preparingModel: Bool = false, download: (id: String, label: String)? = nil,
        downloadFailure: (id: String, message: String)? = nil,
        dismissDownloadFailure: (@MainActor (String) -> Void)? = nil,
        status: WidgetStatus? = nil
    ) -> WidgetCard? {
        if let approval { return approvalCard(approval) }
        if let meeting, meeting.phase == .recording, !meeting.lostSources.isEmpty {
            return meetingCard(meeting)
        }
        if let error { return errorCard(error) }
        if let meeting { return meetingCard(meeting) }
        if let status, status == .paused || status == .cancelled || status == .noSpeech { return statusCard(status) }
        if status == .stillProcessing, take == nil { return statusCard(.stillProcessing) }
        if transcript || take != nil { return takeCard(take, transcript: transcript, stop: stopTake) }
        if let status, case .microphoneUnavailable = status { return statusCard(status) }
        if status == .waitingForMicrophone { return statusCard(.waitingForMicrophone) }
        if preparingModel { return preparingModelCard }
        if let download {
            return WidgetCard(
                kind: .download, message: download.label, icon: "arrow.down.circle", identitySuffix: download.id)
        }
        if let downloadFailure {
            return downloadFailureCard(
                id: downloadFailure.id, message: downloadFailure.message, dismiss: dismissDownloadFailure)
        }
        return status.map(statusCard)
    }

    static func downloadFailureCard(
        id: String, message: String, dismiss: (@MainActor (String) -> Void)? = nil
    ) -> WidgetCard {
        let dismissAction: (@MainActor () -> Void)? =
            if let dismiss { { dismiss(id) } } else { nil }
        return WidgetCard(
            kind: .error, message: "Download failed", detail: message, copyText: message,
            icon: "arrow.down.circle",
            actions: [
                WidgetCard.Action(label: "Fix in Settings", role: .accent) {
                    open(.settings(.transcription, focus: .localModel(id)))
                }
            ],
            isExpanded: true,
            dismiss: dismissAction,
            identitySuffix: "download-failed-\(id)")
    }

    static var preparingModelCard: WidgetCard {
        WidgetCard(
            kind: .preparingModel, message: "Preparing model. This can take a few minutes.", isWorking: true)
    }

    static func approvalCard(_ request: MCPApprovalRequest) -> WidgetCard {
        let claim = MCPApprovalRequest.claimPrefix
        let isClaim = request.clientLabel.hasPrefix(claim)
        return WidgetCard(
            kind: .approval,
            message: isClaim ? String(request.clientLabel.dropFirst(claim.count)) : request.clientLabel,
            claim: isClaim ? claim.trimmingCharacters(in: .whitespaces) : nil,
            detail: "Wants to \(request.summary).", icon: "checkmark.shield",
            actions: [
                WidgetCard.Action(label: "Reject", role: .ghost) { MCPServerController.shared.deny(request.id) },
                WidgetCard.Action(label: "Approve", role: request.isDestructive ? .destructive : .accent) {
                    MCPServerController.shared.approve(request.id)
                },
            ],
            identitySuffix: request.id.uuidString)
    }

    static func errorCard(_ error: ErrorCardState) -> WidgetCard {
        let fix = error.fix.map { fix in
            WidgetCard.Action(label: "Fix in Settings", role: .accent) { open(fix) }
        }
        return WidgetCard(
            kind: .error, message: error.title, detail: error.detail, copyText: error.raw,
            icon: "exclamationmark.circle", actions: fix.map { [$0] } ?? [], isExpanded: error.isExpanded,
            setExpanded: { WidgetCardCenter.shared.setExpanded($0, for: error.id) },
            dismiss: { WidgetCardCenter.shared.dismissError(error.id) },
            identitySuffix: error.id.uuidString)
    }

    private static func open(_ fix: ErrorFix) {
        switch fix {
        case .settings(let pane, let focus): WindowManager.shared.show(pane: pane, focus: focus)
        case .microphoneAccess: PermissionsMonitor.shared.openMicSettings()
        }
    }

    private static func meetingCard(_ meeting: MeetingWidgetSnapshot) -> WidgetCard? {
        guard meeting.phase != .recording || meeting.showsElapsed || !meeting.lostSources.isEmpty else { return nil }
        return WidgetCard(
            kind: .meeting, message: meeting.phase == .recording && !meeting.showsElapsed ? "" : meeting.phase.message,
            keepsAnimation: true,
            readout: meeting.phase == .recording && meeting.showsElapsed ? .elapsed(since: meeting.startedAt) : nil,
            warnings: meeting.phase == .processing ? [] : meeting.lostSources.map(sourceLossWarning),
            actions: meeting.canStop && meeting.phase != .processing
                ? meeting.stop.map { [WidgetCard.Action(label: "Stop meeting", role: .stop, handler: $0)] } ?? [] : [],
            identitySuffix: meeting.id.uuidString)
    }

    private static func sourceLossWarning(_ source: MeetingAudioSource) -> String {
        source == .microphone ? "Mic disconnected" : "Mac audio disconnected"
    }

    private static func takeCard(
        _ take: TimedTake?, transcript: Bool, stop: (@MainActor (UUID) -> Void)?
    ) -> WidgetCard {
        let readout = take.map { take in
            take.stopsAt.map { WidgetReadout.countdown(to: $0, pausedAt: take.pausedAt) }
                ?? .elapsed(since: take.startedAt, pausedAt: take.pausedAt)
        }
        let message =
            switch readout {
            case .countdown: "Recording stops in"
            case .elapsed: transcript ? "Recording" : "Recording for"
            case nil: "Live transcript"
            }
        return WidgetCard(
            kind: transcript ? .transcript : .timedTake, message: message, keepsAnimation: true, readout: readout,
            actions: take.flatMap { take in
                stop.map { handler in [WidgetCard.Action(label: "Stop recording", role: .stop) { handler(take.id) }] }
            } ?? [],
            identitySuffix: take?.id.uuidString)
    }

    private static func statusCard(_ status: WidgetStatus) -> WidgetCard {
        switch status {
        case .waitingForMicrophone:
            WidgetCard(kind: .status(status), message: "Waiting for microphone", keepsAnimation: true)
        case .stillProcessing:
            WidgetCard(kind: .status(status), message: "Still processing", keepsAnimation: true)
        case .paused: WidgetCard(kind: .status(status), message: "PAUSED", keepsAnimation: true)
        case .cancelled: WidgetCard(kind: .status(status), message: "Cancelled", keepsAnimation: true)
        case .noSpeech: WidgetCard(kind: .status(status), message: "No speech", keepsAnimation: true)
        case .warming: WidgetCard(kind: .status(status), message: "Warming up", keepsAnimation: true)
        case .microphoneUnavailable(let reason): microphoneCard(reason)
        }
    }

    private static func microphoneCard(_ reason: String) -> WidgetCard {
        let permissionTitle: String? =
            switch reason {
            case EngineFailureMessages.micDeniedMessage: "Microphone access is off"
            case EngineFailureMessages.micPermissionTimeoutMessage: EngineFailureMessages.micPermissionTimeoutTitle
            default: nil
            }
        let fix: ErrorFix = permissionTitle != nil ? .microphoneAccess : .settings(.recording, focus: nil)
        return WidgetCard(
            kind: .status(.microphoneUnavailable(reason)),
            message: permissionTitle ?? "Microphone unavailable", detail: reason,
            icon: "mic.slash", actions: [WidgetCard.Action(label: "Fix in Settings", role: .accent) { open(fix) }])
    }

    static func resolveQueueBadge(
        recording: Bool, queuedCount: Int, retranscribeCount: Int, failureFlash: Bool
    ) -> WidgetBadge? {
        guard recording else { return nil }
        let count = queuedCount + retranscribeCount
        guard count > 0 || failureFlash else { return nil }
        return WidgetBadge(count: max(count, failureFlash ? 1 : 0), failed: failureFlash)
    }

    static func meetingLevelDB(
        levels: [MeetingAudioSource: Float], states: [MeetingAudioSource: MeetingSourceState]
    ) -> Float {
        var peak = AudioLevelMath.unmeteredPeakLevel
        for (source, level) in levels where states[source]?.lostCapture != true {
            peak = max(peak, level)
        }
        return peak
    }

}

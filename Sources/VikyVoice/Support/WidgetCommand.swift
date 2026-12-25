import Foundation

extension AppState {
    var isRecordingMicMuted: Bool { activeTake?.isMicMuted == true }

    var widgetMeeting: MeetingCoordinator? {
        guard let meetingCoordinator, meetingCoordinator.isActive else { return nil }
        if meetingCoordinator.replayingPrimary, activeTake != nil { return nil }
        return meetingCoordinator
    }
}

enum WidgetCommand: Equatable {
    case start, pauseViky, resumeViky, stopSpeaking, dismiss
    case startMeeting
    case pauseMeeting(UUID)
    case resumeMeeting(UUID)
    case muteMeeting(UUID, muted: Bool)
    case stopMeeting(UUID)
    case cancelMeeting(UUID)
    case pause(UUID)
    case resume(UUID)
    case mute(UUID, muted: Bool)
    case stop(UUID)
    case cancel(UUID)
    case cancelProcessing(UUID)
    case expandError(String?)

    var title: String {
        switch self {
        case .start: "Start recording"
        case .startMeeting: "Start meeting recording"
        case .pauseMeeting: "Pause meeting"
        case .resumeMeeting: "Resume meeting"
        case .muteMeeting(_, let muted), .mute(_, let muted): muted ? "Unmute mic" : "Mute mic"
        case .stopMeeting: "Stop meeting"
        case .cancelMeeting: "Cancel meeting…"
        case .pauseViky: "Pause Viky"
        case .resumeViky: "Resume Viky"
        case .stopSpeaking: "Stop speaking"
        case .dismiss: "Dismiss"
        case .pause: "Pause recording"
        case .resume: "Resume recording"
        case .stop: "Stop recording"
        case .cancel: "Cancel recording"
        case .cancelProcessing: "Cancel processing"
        case .expandError: "Show error details"
        }
    }

    @MainActor
    var shortcut: RecordingShortcuts.Action? {
        switch self {
        case .start: .startRecording
        case .startMeeting: .startMeeting
        case .pause, .resume: .pauseRecording
        case .pauseMeeting, .resumeMeeting: .pauseMeeting
        case .mute: .muteRecording
        case .muteMeeting: .muteMeeting
        case .stop: .stopRecording
        case .stopMeeting: .stopMeeting
        case .cancel, .cancelProcessing: .cancelRecording
        case .cancelMeeting: .cancelMeeting
        case .pauseViky, .resumeViky: .pauseViky
        case .stopSpeaking, .dismiss, .expandError: nil
        }
    }

    var isVikyPause: Bool { self == .pauseViky || self == .resumeViky }

    @MainActor
    static func primary(in app: AppState) -> Self? {
        switch available(in: app).first {
        case .startMeeting, .stopMeeting, .stop: nil
        case let command: command
        }
    }

    @MainActor
    static func available(in app: AppState) -> [Self] {
        let controls = recordingControls(in: app).map { [$0.pause, $0.mute] } ?? []
        if let meeting = app.widgetMeeting {
            guard meeting.canStop, let id = meeting.activeEntry?.id else { return [] }
            return controls + [.stopMeeting(id), .cancelMeeting(id)]
        }
        if let take = app.activeTake {
            let finish: [Self] = [.stop(take.id), .cancel(take.id)]
            return controls + finish
        }
        guard app.captureState == .idle else { return [] }
        if app.speech.isSpeaking { return [.stopSpeaking] }
        if let id = app.processingTakeID { return [.cancelProcessing(id)] }
        guard app.status == .idle else { return [] }
        if app.isPaused { return [.resumeViky] }
        if app.isListening || app.isStartingListening { return [.pauseViky] }
        if app.meetingCoordinator?.canRequestRecording == true { return [.start, .startMeeting, .pauseViky] }
        return [.start, .pauseViky]
    }

    @MainActor
    static func recordingControls(in app: AppState) -> (pause: Self, mute: Self)? {
        if let meeting = app.widgetMeeting {
            guard meeting.canControlRecording, let id = meeting.activeEntry?.id else { return nil }
            return (
                meeting.isRecordingPaused ? .resumeMeeting(id) : .pauseMeeting(id),
                .muteMeeting(id, muted: meeting.isMicrophoneMuted)
            )
        }
        guard let take = app.activeTake, app.captureHearing != .nothing else { return nil }
        return (
            take.isPaused ? .resume(take.id) : .pause(take.id),
            .mute(take.id, muted: take.isMicMuted)
        )
    }
}

import Foundation
import VikyEngineCore

enum WidgetScene: String, CaseIterable, Identifiable, Hashable {
    case idle, warming, starting, slowStart, listening, recording, paused, cancelled, noSpeech, processing, stalled,
        speaking
    case transcript, timedTranscript, longTake, takeCountdown, queued, queuedMany, queueFailed, routed
    case approval, destructiveApproval, missingKey, serverError, microphoneUnavailable
    case preparingModel, downloadingModel, downloadFailed
    case meetingPreparing, meetingRecording, meetingSourceLost, meetingProcessing

    struct Group: Identifiable {
        let title: String
        let scenes: [WidgetScene]
        var id: String { title }
        var lead: WidgetScene { scenes.contains(.recording) ? .recording : scenes[0] }
    }

    static let groups = [
        Group(
            title: "States",
            scenes: [
                .idle, .warming, .starting, .slowStart, .listening, .recording, .paused, .cancelled, .noSpeech,
                .processing, .stalled, .speaking,
            ]),
        Group(
            title: "Transcript and queue",
            scenes: [
                .transcript, .timedTranscript, .longTake, .takeCountdown, .queued, .queuedMany, .queueFailed, .routed,
            ]),
        Group(
            title: "Approvals and errors",
            scenes: [.approval, .destructiveApproval, .missingKey, .serverError, .microphoneUnavailable]),
        Group(title: "Models", scenes: [.preparingModel, .downloadingModel, .downloadFailed]),
        Group(
            title: "Meetings", scenes: [.meetingPreparing, .meetingRecording, .meetingSourceLost, .meetingProcessing]),
    ]

    static let downloadID = "studio-download"

    var id: Self { self }

    var title: String {
        switch self {
        case .idle: "Idle"
        case .warming: "Warming up"
        case .starting: "Starting"
        case .slowStart: "Slow start"
        case .listening: "Listening"
        case .recording: "Recording"
        case .paused: "Paused"
        case .cancelled: "Cancelled"
        case .noSpeech: "No speech"
        case .processing: "Processing"
        case .stalled: "Stalled"
        case .speaking: "Speaking"
        case .transcript: "Live transcript"
        case .timedTranscript: "Timed transcript"
        case .longTake: "Long take"
        case .takeCountdown: "Countdown"
        case .queued: "2 queued"
        case .queuedMany: "12 queued"
        case .queueFailed: "Queue failure"
        case .routed: "Routed"
        case .approval: "Approval"
        case .destructiveApproval: "Destructive approval"
        case .missingKey: "Missing API key"
        case .serverError: "Server error"
        case .microphoneUnavailable: "No microphone"
        case .preparingModel: "Preparing model"
        case .downloadingModel: "Downloading model"
        case .downloadFailed: "Download failed"
        case .meetingPreparing: "Preparing meeting"
        case .meetingRecording: "Recording meeting"
        case .meetingSourceLost: "Audio source lost"
        case .meetingProcessing: "Processing meeting"
        }
    }

    var group: Group { Self.groups.first { $0.scenes.contains(self) } ?? Self.groups[0] }

    func neighbor(_ offset: Int) -> WidgetScene {
        let all = Self.allCases
        let index = all.firstIndex(of: self) ?? 0
        return all[(index + offset + all.count) % all.count]
    }

    var state: WidgetVisualState {
        switch self {
        case .idle, .warming, .noSpeech, .approval, .destructiveApproval, .missingKey, .serverError,
            .microphoneUnavailable, .preparingModel, .downloadingModel, .downloadFailed:
            .idle
        case .starting, .meetingPreparing: .starting
        case .slowStart: .startingSlowly
        case .listening: .listening
        case .recording, .transcript, .timedTranscript, .longTake, .takeCountdown, .queued, .queuedMany, .queueFailed,
            .routed, .meetingRecording, .meetingSourceLost:
            .recording
        case .paused: .paused
        case .cancelled: .cancelled
        case .processing, .meetingProcessing: .processing
        case .stalled: .processingStalled
        case .speaking: .speaking
        }
    }

    var streamsTranscript: Bool { self == .transcript || self == .timedTranscript }

    var badge: WidgetBadge? {
        switch self {
        case .queued: WidgetBadge(count: 2, failed: false)
        case .queuedMany: WidgetBadge(count: 12, failed: false)
        case .queueFailed: WidgetBadge(count: 1, failed: true)
        default: nil
        }
    }

    var route: String? { self == .routed ? "Claude Code" : nil }

    @MainActor
    func makeCard() -> WidgetCard? {
        typealias Resolver = StatusWidgetController
        let countdown = TimeInterval(AppState.maximumTakeWarningLead.components.seconds)
        return switch self {
        case .idle, .starting, .listening, .recording, .processing, .speaking, .queued, .queuedMany, .queueFailed,
            .routed:
            nil
        case .warming: Resolver.resolveActiveCard(status: .warming)
        case .slowStart: Resolver.resolveActiveCard(status: .waitingForMicrophone)
        case .paused: Resolver.resolveActiveCard(status: .paused)
        case .cancelled: Resolver.resolveActiveCard(status: .cancelled)
        case .noSpeech: Resolver.resolveActiveCard(status: .noSpeech)
        case .stalled: Resolver.resolveActiveCard(status: .stillProcessing)
        case .microphoneUnavailable:
            Resolver.resolveActiveCard(status: .microphoneUnavailable("Microphone disconnected"))
        case .transcript: Resolver.resolveActiveCard(transcript: true)
        case .timedTranscript: Resolver.resolveActiveCard(take: Self.take(remaining: countdown), transcript: true)
        case .longTake: Resolver.resolveActiveCard(take: Self.take(elapsed: 683))
        case .takeCountdown: Resolver.resolveActiveCard(take: Self.take(remaining: countdown))
        case .approval: Self.approval("set the transcription provider to Groq", isDestructive: false)
        case .destructiveApproval: Self.approval("delete the snippet “weekly update”", isDestructive: true)
        case .missingKey:
            Resolver.resolveActiveCard(
                error: ErrorCardState(
                    title: "Groq needs an API key", detail: "Add your Groq API key to use this provider.",
                    raw: "Groq needs an API key", fix: .settings(.apiKeys, focus: nil), isExpanded: false))
        case .serverError:
            Resolver.resolveActiveCard(
                error: ErrorCardState(
                    title: "Transcription failed",
                    detail: "Server error 500. The provider is having trouble. Try again in a moment.",
                    raw: "Server error 500", fix: nil))
        case .preparingModel: Resolver.resolveActiveCard(preparingModel: true)
        case .downloadingModel:
            Resolver.resolveActiveCard(download: (id: Self.downloadID, label: "Downloading model"))
        case .downloadFailed:
            Resolver.resolveActiveCard(
                downloadFailure: (id: Self.downloadID, message: "The connection failed before the download finished."),
                dismissDownloadFailure: { _ in })
        case .meetingPreparing: Self.meeting(.preparing)
        case .meetingRecording: Self.meeting(.recording)
        case .meetingSourceLost:
            Self.meeting(.recording, elapsed: 3661, lost: [.system])
        case .meetingProcessing: Self.meeting(.processing)
        }
    }

    private static func take(elapsed: TimeInterval = 0, remaining: TimeInterval? = nil) -> TimedTake {
        TimedTake(
            id: UUID(), startedAt: Date(timeIntervalSinceNow: -elapsed),
            stopsAt: remaining.map { Date(timeIntervalSinceNow: $0) })
    }

    @MainActor
    private static func approval(_ summary: String, isDestructive: Bool) -> WidgetCard? {
        StatusWidgetController.resolveActiveCard(
            approval: MCPApprovalRequest(
                id: UUID(), clientLabel: MCPApprovalRequest.claimPrefix + "Claude Code", summary: summary,
                isDestructive: isDestructive))
    }

    @MainActor
    private static func meeting(
        _ phase: MeetingWidgetPhase, elapsed: TimeInterval = 0, lost: [MeetingAudioSource] = []
    ) -> WidgetCard? {
        StatusWidgetController.resolveActiveCard(
            meeting: MeetingWidgetSnapshot(
                phase: phase, startedAt: Date(timeIntervalSinceNow: -elapsed), lostSources: lost, stop: {}))
    }
}

import Foundation
import VikyEngineCore

enum MeetingWidgetPhase: Equatable {
    case preparing
    case recording
    case processing

    init?(_ state: MeetingCoordinatorState) {
        switch state {
        case .preparing: self = .preparing
        case .recording: self = .recording
        case .stopping, .transcribing: self = .processing
        case .idle, .completed, .partial, .failed, .cancelled: return nil
        }
    }

    var visualState: WidgetVisualState {
        switch self {
        case .preparing: .starting
        case .recording: .recording
        case .processing: .processing
        }
    }

    var message: String {
        switch self {
        case .preparing: "Preparing meeting"
        case .recording: "Meeting recording"
        case .processing: "Processing meeting"
        }
    }
}

struct MeetingWidgetSnapshot {
    var id = UUID()
    let phase: MeetingWidgetPhase
    let startedAt: Date
    var canStop = true
    var showsElapsed = true
    var lostSources: [MeetingAudioSource] = []
    var stop: (@MainActor () -> Void)?

    static func lostSources(in states: [MeetingAudioSource: MeetingSourceState]) -> [MeetingAudioSource] {
        [.microphone, .system].filter { states[$0]?.lostCapture == true }
    }
}

enum WidgetStatus: Equatable {
    case waitingForMicrophone, stillProcessing, paused, cancelled, noSpeech, warming
    case microphoneUnavailable(String)

    init?(
        state: WidgetVisualState, isWarming: Bool, microphoneFailure: String? = nil, noSpeech: Bool = false
    ) {
        switch state {
        case .startingSlowly: self = .waitingForMicrophone
        case .processingStalled: self = .stillProcessing
        case .paused: self = .paused
        case .cancelled: self = .cancelled
        case .idle:
            if noSpeech {
                self = .noSpeech
            } else if let microphoneFailure {
                self = .microphoneUnavailable(microphoneFailure)
            } else if isWarming {
                self = .warming
            } else {
                return nil
            }
        default: return nil
        }
    }
}

struct WidgetBadge: Equatable {
    let count: Int
    let failed: Bool

    var summary: String {
        guard failed else { return "\(count) queued" }
        return count == 1 ? "A queued item failed." : "\(count) queued. A previous item failed."
    }
}

enum WidgetReadout: Hashable {
    case elapsed(since: Date, pausedAt: Date? = nil)
    case countdown(to: Date, pausedAt: Date? = nil)
}

@MainActor
struct WidgetCard {
    enum Kind: Equatable {
        case approval, error, meeting, timedTake, preparingModel, download, transcript
        case status(WidgetStatus)

        var isStatus: Bool {
            if case .status = self { return true }
            return false
        }
    }

    struct Action {
        enum Role: Equatable { case accent, destructive, ghost, stop }
        let label: String
        let role: Role
        let handler: @MainActor () -> Void
    }

    let kind: Kind
    let message: String
    var claim: String?
    var detail: String?
    var copyText: String?
    var icon: String?
    var isWorking = false
    var keepsAnimation = false
    var readout: WidgetReadout?
    var warnings: [String] = []
    var actions: [Action] = []
    var isExpanded = true
    var setExpanded: (@MainActor (Bool) -> Void)?
    var dismiss: (@MainActor () -> Void)?
    var identitySuffix: String?

    var hasActions: Bool { !actions.isEmpty || dismiss != nil }

    var stop: Action? { actions.first { $0.role == .stop } }

    var renderIdentity: String {
        let readout =
            switch readout {
            case .elapsed(let date, let pause):
                "elapsed-\(date.timeIntervalSinceReferenceDate)-\(pause?.timeIntervalSinceReferenceDate ?? 0)"
            case .countdown(let date, let pause):
                "countdown-\(date.timeIntervalSinceReferenceDate)-\(pause?.timeIntervalSinceReferenceDate ?? 0)"
            case nil: ""
            }
        return [
            "\(kind)", message, detail ?? "", copyText ?? "", readout, warnings.joined(separator: ","),
            actions.map { "\($0.label):\($0.role)" }.joined(separator: ","), "\(isExpanded)", identitySuffix ?? "",
        ].joined(separator: "|")
    }
}

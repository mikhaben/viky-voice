import Foundation
import VikyEngineCore

enum MeetingLog {
    enum Event: Sendable {
        case started(provider: MeetingProviderKind, model: String, generation: UInt64)
        case sourceState(MeetingAudioSource, state: String)
        case segment(source: MeetingAudioSource, durationMs: Int)
        case failure(source: MeetingAudioSource?, code: String)
        case settled(state: MeetingState, durationMs: Int, segmentCount: Int)
        case labellingStopped(source: MeetingAudioSource, code: String)
        case passDropped(reason: String)
        case checkpointFailed
    }

    /// Testable scalar serialization seam. Only the allowlisted event fields reach the logger;
    /// transcript/audio/window/app-list/provider-payload values have no input path here.
    static func message(for event: Event) -> String {
        let message: String
        switch event {
        case .started(let provider, let model, let generation):
            // Only the curated model id is an allowlisted scalar; arbitrary adapter/provider
            // payloads are reduced to a neutral marker before they can reach logs.
            let safeModel = model == provider.model ? model : "redacted"
            message = "meeting.start provider=\(provider.rawValue) model=\(safeModel) generation=\(generation)"
        case .sourceState(let source, let state):
            message = "meeting.source source=\(source.rawValue) state=\(state)"
        case .segment(let source, let durationMs):
            message = "meeting.segment source=\(source.rawValue) durationMs=\(durationMs)"
        case .failure(let source, let code):
            message = "meeting.failure source=\(source?.rawValue ?? "meeting") code=\(code)"
        case .settled(let state, let durationMs, let segmentCount):
            message = "meeting.settled state=\(state.rawValue) durationMs=\(durationMs) segmentCount=\(segmentCount)"
        case .labellingStopped(let source, let code):
            message = "meeting.labelling outcome=stopped source=\(source.rawValue) code=\(code)"
        case .passDropped(let reason):
            message = "meeting.pass outcome=dropped reason=\(reason)"
        case .checkpointFailed:
            message = "meeting.checkpoint outcome=failed"
        }
        return message
    }

    static func record(_ event: Event) {
        Log.event(.recorder, .info, message(for: event))
    }
}

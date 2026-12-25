import Synchronization
import VikyEngineCore

@testable import VikyVoice

final class ScriptedMeetingSession: MeetingSessionProtocol {
    private let stream: AsyncStream<MeetingEvent>
    private let continuation: AsyncStream<MeetingEvent>.Continuation
    private let stopEntered = AsyncStream<Void>.makeStream()
    private let stopReleased = AsyncStream<Void>.makeStream()
    private let replayEntered = AsyncStream<Void>.makeStream()
    private let replayCancelled = AsyncStream<Void>.makeStream()
    private let replaying = Mutex(false)
    private let startEntered = AsyncStream<Void>.makeStream()
    private let startReleased = AsyncStream<Void>.makeStream()
    private let startFailure = Mutex<EngineFailure?>(nil)
    private let ended = Mutex<MeetingResult?>(nil)
    private let eventsEntered = AsyncStream<Void>.makeStream()
    private let eventsReleased = AsyncStream<Void>.makeStream()
    private let holdsEvents: Bool
    private let holdsStart: Bool
    private let holdsStop: Bool
    private let archivesSystem: Bool
    private let announcesRecording: Bool
    private let replayText: String?

    init(
        holdsEvents: Bool = false, holdsStart: Bool = false, holdsStop: Bool = false, archivesSystem: Bool = false,
        announcesRecording: Bool = true, replayText: String? = nil
    ) {
        self.holdsEvents = holdsEvents
        self.holdsStart = holdsStart
        (stream, continuation) = AsyncStream<MeetingEvent>.makeStream()
        self.holdsStop = holdsStop
        self.archivesSystem = archivesSystem
        self.announcesRecording = announcesRecording
        self.replayText = replayText
    }

    func emit(_ event: MeetingEvent) { continuation.yield(event) }
    func events() async -> AsyncStream<MeetingEvent> {
        eventsEntered.continuation.finish()
        if holdsEvents { await Task { for await _ in eventsReleased.stream {} }.value }
        return stream
    }

    var replayStarted: Bool { replaying.withLock { $0 } }
    func waitUntilEventsEntered() async { for await _ in eventsEntered.stream {} }
    func releaseEvents() { eventsReleased.continuation.finish() }

    private let started = Mutex(false)
    var captureStarted: Bool { started.withLock { $0 } }

    func start(_ request: MeetingStartRequest) async throws {
        started.withLock { $0 = true }
        startEntered.continuation.finish()
        if archivesSystem { try writeMeetingPlaybackCAF(to: request.systemAudioURL) }
        if holdsStart { for await _ in startReleased.stream {} }
        if let failure = startFailure.withLock({ $0 }) { throw failure }
        if announcesRecording, ended.withLock({ $0 == nil }) { emit(.stateChanged(.recording)) }
    }

    func waitUntilStartEntered() async { for await _ in startEntered.stream {} }
    func releaseStart(throwing failure: EngineFailure? = nil) {
        startFailure.withLock { $0 = failure }
        startReleased.continuation.finish()
    }

    func end(with result: MeetingResult, announcing states: [MeetingState] = [.stopping, .transcribing]) {
        ended.withLock { $0 = result }
        for state in states + [result.state] { emit(.stateChanged(state)) }
        emit(.finished(result))
    }

    func endWithoutFinishing(_ result: MeetingResult) {
        ended.withLock { $0 = result }
        emit(.stateChanged(result.state))
    }

    func stop() async -> MeetingResult {
        if replaying.withLock({ $0 }) { return await cancel() }
        stopEntered.continuation.finish()
        if holdsStop { for await _ in stopReleased.stream {} }
        if let result = ended.withLock({ $0 }) { return result }
        return MeetingResult(
            state: .completed, durationSeconds: 60,
            segments: [MeetingTranscriptSegment(source: .system, startSeconds: 0, endSeconds: 1, text: "final words")!],
            archiveContainsFrames: archivesSystem ? [.system: true] : [:])
    }

    func waitUntilStopEntered() async { for await _ in stopEntered.stream {} }
    func releaseStop() { stopReleased.continuation.finish() }
    func waitUntilReplayEntered() async { for await _ in replayEntered.stream {} }

    func cancel() async -> MeetingResult {
        replayCancelled.continuation.finish()
        if let result = ended.withLock({ $0 }) { return result }
        return cancelledReplay
    }

    func replay(_ request: MeetingReplayRequest) async throws -> MeetingResult {
        replaying.withLock { $0 = true }
        replayEntered.continuation.finish()
        if let replayText {
            return MeetingResult(
                state: .completed, durationSeconds: 1,
                segments: [
                    MeetingTranscriptSegment(source: .system, startSeconds: 0, endSeconds: 1, text: replayText)!
                ])
        }
        for await _ in replayCancelled.stream {}
        return cancelledReplay
    }

    private var cancelledReplay: MeetingResult {
        MeetingResult(
            state: .cancelled, durationSeconds: 2, segments: [], archiveContainsFrames: [.system: true])
    }
}

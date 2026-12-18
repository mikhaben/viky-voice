import Foundation
import Testing
import VikyEngineCore

@testable import VikyVoice

/// A recording stops and processes on its own at `maximumTakeDuration`, after the long-take card
/// has counted down for `maximumTakeWarningLead`. The long-take clock's sleep is stepped by hand, so
/// each mark is reached without waiting.
@Suite("Maximum take length", .serialized, IsolatedSettings())
struct MaxTakeTests {
    @MainActor
    @Test("the countdown starts at its mark and the take stops through the normal hand-off at the limit")
    func countdownThenAutoStop() async throws {
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let settings = SettingsScratch()
        defer { settings.restore() }
        settings.useStubTranscriptionProvider()

        let sleeper = SteppedSleep()
        defer { sleeper.cancelAll() }
        let session = StopRecordingSession(answersStopWithTerminal: false)
        let appState = AppState(
            makeDictationSession: { _ in session }, playSystemSound: { _ in },
            longTakeSleep: { try await sleeper.sleep($0) }, store: fixture.store)
        await appState.store.whenLoaded()

        appState.startRecording()
        await waitUntil { appState.microphoneState == .ready && sleeper.parked == 1 }
        let startedAt = try #require(appState.recordingStartedAt)
        #expect(appState.longTakeWarningActive == false)

        sleeper.releaseFirst()
        await waitUntil { sleeper.parked == 1 && sleeper.requested.count == 2 }
        #expect(appState.longTakeWarningActive)
        #expect(appState.takeAutoStopAt == nil)

        sleeper.releaseFirst()
        await waitUntil { sleeper.parked == 1 && sleeper.requested.count == 3 }
        #expect(
            appState.takeAutoStopAt
                == startedAt.addingTimeInterval(
                    TimeInterval(AppState.maximumTakeDuration.components.seconds)))
        #expect(
            sleeper.requested == [
                AppState.longTakeWarningDelay,
                AppState.maximumTakeDuration - AppState.maximumTakeWarningLead - AppState.longTakeWarningDelay,
                AppState.maximumTakeWarningLead,
            ])
        #expect(session.stopCount == 0)

        sleeper.releaseFirst()
        await waitUntil { session.stopCount == 1 }
        #expect(session.stopCount == 1)
        // Handed off as a take job: once capture frees, the pipeline reads the job's transcribing
        // phase. A stop sent around `beginDelivery` leaves no job, and the pipeline reads idle.
        await waitUntil { appState.captureState == .idle && appState.status == .transcribing }
        #expect(appState.captureState == .idle)
        #expect(appState.status == .transcribing)

        await appState.cancelActiveTake()
        await waitUntil { appState.status == .idle }
    }

    @MainActor
    @Test("a take stopped during the countdown clears it and never stops the take that follows")
    func stoppedTakeNeverAutoStops() async throws {
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let settings = SettingsScratch()
        defer { settings.restore() }
        settings.useStubTranscriptionProvider()

        let sleeper = SteppedSleep()
        defer { sleeper.cancelAll() }
        let first = StopRecordingSession(answersStopWithTerminal: true)
        let second = StopRecordingSession(answersStopWithTerminal: false)
        var sessions = [first, second]
        let appState = AppState(
            makeDictationSession: { _ in sessions.removeFirst() }, playSystemSound: { _ in },
            longTakeSleep: { try await sleeper.sleep($0) }, store: fixture.store)
        await appState.store.whenLoaded()

        appState.startRecording()
        await waitUntil { appState.microphoneState == .ready && sleeper.parked == 1 }
        sleeper.releaseFirst()
        await waitUntil { sleeper.requested.count == 2 }
        sleeper.releaseFirst()
        await waitUntil { sleeper.requested.count == 3 }
        #expect(appState.takeAutoStopAt != nil)

        appState.beginDeliveryForTesting()
        await waitUntil { appState.captureState == .idle }
        #expect(appState.captureState == .idle)
        #expect(appState.takeAutoStopAt == nil)
        #expect(appState.longTakeWarningActive == false)
        #expect(first.stopCount == 1)

        appState.startRecording()
        await waitUntil { appState.microphoneState == .ready && sleeper.requested.count == 4 }
        #expect(appState.captureState == .recording)
        // The first take's clock is still parked on its final mark; letting it run must not stop the
        // second take.
        sleeper.releaseFirst()
        await waitUntil { second.stopCount > 0 }
        #expect(second.stopCount == 0)
        #expect(appState.captureState == .recording)
        #expect(appState.takeAutoStopAt == nil)

        await appState.cancelDictation()
        await waitUntil { appState.captureState == .idle }
    }

    /// Polls `condition` for up to two seconds; a check that stays false is asserted by the caller.
    @MainActor
    private func waitUntil(_ condition: () -> Bool) async {
        let clock = ContinuousClock()
        let limit = clock.now.advanced(by: .seconds(2))
        while !condition(), clock.now < limit {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }
}

/// A long-take clock sleep that parks each call until the test releases it, in call order.
@MainActor
private final class SteppedSleep {
    private(set) var requested: [Duration] = []
    private var waiters: [CheckedContinuation<Void, any Error>] = []
    var parked: Int { waiters.count }

    func sleep(_ duration: Duration) async throws {
        requested.append(duration)
        try await withCheckedThrowingContinuation { waiters.append($0) }
    }

    func releaseFirst() {
        guard !waiters.isEmpty else { return }
        waiters.removeFirst().resume()
    }

    func cancelAll() {
        for waiter in waiters { waiter.resume(throwing: CancellationError()) }
        waiters.removeAll()
    }
}

/// Accepts a turn and counts its stops. A stop is answered with a terminal failure when
/// `answersStopWithTerminal` (so the take ends and capture frees without a paste), otherwise only
/// with the transcribing state, leaving the hand-off open; a cancel always ends the turn.
@MainActor
private final class StopRecordingSession: DictationSessionProtocol {
    let events: AsyncStream<EngineEvent>
    let resolvedInputDeviceUID: String? = nil
    private let continuation: AsyncStream<EngineEvent>.Continuation
    private let answersStopWithTerminal: Bool
    private(set) var stopCount = 0

    init(answersStopWithTerminal: Bool) {
        self.answersStopWithTerminal = answersStopWithTerminal
        let (events, continuation) = AsyncStream<EngineEvent>.makeStream()
        self.events = events
        self.continuation = continuation
    }

    func send(_ command: EngineCommand) async {
        switch command {
        case .startTurn:
            continuation.yield(.turnStarted(turn: 1, origin: .human))
        case .stopTurn:
            stopCount += 1
            continuation.yield(.sessionState(.transcribing))
            if answersStopWithTerminal {
                continuation.yield(
                    .turnFailed(
                        turn: 1,
                        failure: EngineFailure(
                            module: .stt, kind: .recoverable, code: "test-stop", message: "Stopped by the test."),
                        timing: TurnTiming()))
            }
        case .cancelTurn(let reason):
            continuation.yield(.turnCancelled(turn: 1, reason: reason, verdict: nil))
        default:
            break
        }
    }

    func takeAudio(for turn: TurnID) async -> [Float]? { nil }

    func shutdown() async { continuation.finish() }
}

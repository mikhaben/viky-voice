import AppKit
import Testing
import VikyEngineCore

@testable import VikyVoice

@MainActor
@Suite("Timed take actions", .serialized, IsolatedSettings())
struct TimedTakeTests {
    @Test("clock changes while paused cannot move the recording limit", arguments: [-3600.0, 3600.0])
    func clockChange(jump: TimeInterval) {
        let start = Date(timeIntervalSinceReferenceDate: 100_000)
        var take = TimedTake(id: UUID(), startedAt: start, stopsAt: start + 7200, pausedAt: start + 60)
        let resume = start + 120 + jump
        take.resume(at: resume, recorded: 50)
        #expect(take.startedAt == resume - 50)
        #expect(take.stopsAt == resume + 7150)
    }

    @MainActor
    private final class Fixture {
        let store = IsolatedStore()
        let settings = SettingsScratch()
        var sessions: [CountingSession] = []
        var answersStop = true
        private var marks = 0
        private(set) var appState: AppState!

        init() {
            settings.useStubTranscriptionProvider()
            appState = AppState(
                makeDictationSession: { [unowned self] _ in
                    let session = CountingSession(answersStopWithTerminal: answersStop)
                    sessions.append(session)
                    return session
                },
                playSystemSound: { _ in }, captureDeliveryOrigin: { nil },
                longTakeSleep: { [unowned self] _ in
                    marks += 1
                    if marks.isMultiple(of: 3) { try await Task.sleep(for: .seconds(600)) }
                },
                store: store.store)
        }

        func startTimedTake() async throws -> TimedTake {
            appState.startRecording()
            await waitUntil { self.appState.microphoneState == .ready && self.appState.timedTake?.stopsAt != nil }
            return try #require(appState.timedTake)
        }

        func tearDown() async {
            await appState.cancelDictation()
            await waitUntil { self.appState.status == .idle }
            settings.restore()
            store.removeFiles()
        }
    }

    @Test("Stop hands the take off once, however often it is pressed, and never cancels it")
    func stopFinishesOnce() async throws {
        let fixture = Fixture()
        fixture.answersStop = false
        let take = try await fixture.startTimedTake()
        let session = try #require(fixture.sessions.first)

        fixture.appState.stopTake(take.id)
        #expect(fixture.appState.timedTake == nil)
        fixture.appState.stopTake(take.id)
        #expect(fixture.appState.cancelTake(take.id) == false)
        await waitUntil { fixture.appState.status == .transcribing }

        #expect(fixture.appState.status == .transcribing)
        #expect(session.stopCount == 1)
        #expect(session.cancelCount == 0)
        await fixture.tearDown()
    }

    @Test("Cancel discards the displayed take without transcribing it")
    func cancelDiscards() async throws {
        let fixture = Fixture()
        let take = try await fixture.startTimedTake()
        let session = try #require(fixture.sessions.first)

        #expect(fixture.appState.cancelTake(take.id))
        #expect(fixture.appState.captureState == .idle)
        await waitUntil { session.cancelCount == 1 }

        #expect(session.cancelCount == 1)
        #expect(session.stopCount == 0)
        #expect(fixture.appState.store.recordings.isEmpty)
        await fixture.tearDown()
    }

    @Test("Stop and Cancel held over from a finished take leave the next take recording")
    func staleActionsLeaveTheNextTakeAlone() async throws {
        let fixture = Fixture()
        let first = try await fixture.startTimedTake()
        fixture.appState.stopRecordingFromShortcut()
        await waitUntil { fixture.appState.status == .idle }

        let second = try await fixture.startTimedTake()
        #expect(second.id != first.id)
        fixture.appState.stopTake(first.id)
        #expect(fixture.appState.cancelTake(first.id) == false)
        #expect(fixture.appState.captureState == .recording)
        #expect(fixture.appState.timedTake?.id == second.id)
        #expect(fixture.sessions.last?.stopCount == 0)
        #expect(fixture.sessions.last?.cancelCount == 0)
        await fixture.tearDown()
    }

    @Test("the widget menu's Cancel belongs to the take it was opened on")
    func heldMenuCancelsOnlyItsTake() async throws {
        let fixture = Fixture()
        let existing = NSApplication.shared.windows.map(ObjectIdentifier.init)
        let controller = StatusWidgetController(presentPanel: { $0.orderFrontImperceptibly() })
        controller.configure(appState: fixture.appState)
        let panel = try #require(
            NSApplication.shared.windows.first { $0 is WidgetPanel && !existing.contains(ObjectIdentifier($0)) })
        panel.alphaValue = 0.01
        defer { panel.close() }
        let menu = try #require((panel.contentView as? WidgetInteractionView)?.contextMenu)
        func cancelItem() -> NSMenuItem? {
            controller.menuNeedsUpdate(menu)
            return menu.items.first { $0.title == "Cancel recording" }
        }
        #expect(cancelItem() == nil)

        let first = try await fixture.startTimedTake()
        let held = try #require(cancelItem())
        fixture.appState.stopTake(first.id)
        await waitUntil { fixture.appState.status == .idle }
        let second = try await fixture.startTimedTake()
        _ = (held.target as? NSObject)?.perform(held.action, with: held)
        #expect(fixture.appState.timedTake?.id == second.id)

        let current = try #require(cancelItem())
        _ = (current.target as? NSObject)?.perform(current.action, with: current)
        #expect(fixture.appState.captureState == .idle)
        await fixture.tearDown()
    }
}

@MainActor
private func waitUntil(_ condition: () -> Bool) async {
    let limit = ContinuousClock.now.advanced(by: .seconds(5))
    while !condition(), ContinuousClock.now < limit { try? await Task.sleep(for: .milliseconds(5)) }
}

@MainActor
private final class CountingSession: DictationSessionProtocol {
    let events: AsyncStream<EngineEvent>
    private let continuation: AsyncStream<EngineEvent>.Continuation
    private let answersStopWithTerminal: Bool
    private(set) var stopCount = 0
    private(set) var cancelCount = 0

    init(answersStopWithTerminal: Bool) {
        self.answersStopWithTerminal = answersStopWithTerminal
        (events, continuation) = AsyncStream<EngineEvent>.makeStream()
    }

    func send(_ command: EngineCommand) async {
        switch command {
        case .startTurn:
            continuation.yield(.turnStarted(turn: 1, origin: .human))
        case .stopTurn:
            stopCount += 1
            continuation.yield(.sessionState(.transcribing))
            guard answersStopWithTerminal else { return }
            let failure = EngineFailure(module: .stt, kind: .recoverable, code: "test-stop", message: "Stopped.")
            continuation.yield(.turnFailed(turn: 1, failure: failure, timing: TurnTiming()))
        case .cancelTurn(let reason):
            cancelCount += 1
            continuation.yield(.turnCancelled(turn: 1, reason: reason, verdict: nil))
        default:
            break
        }
    }

    func takeAudio(for turn: TurnID) async -> [Float]? { nil }

    func shutdown() async { continuation.finish() }
}

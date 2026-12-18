import Foundation
import Testing
import VikyEngineCore

@testable import VikyVoice

/// Quit is bounded step by step: no single teardown may make the app unquittable. The history
/// flush was the one step without a cap — it awaits three file writes plus every pending file
/// disposal, into a user-configurable recordings directory that can be a stalled network volume.
@Suite("Quit step deadline")
struct QuitDeadlineTests {
    @MainActor
    @Test("a step that finishes inside the deadline reports completed")
    func fastStepCompletes() async {
        let completed = await AppDelegate.bounded(.seconds(5), step: "test-fast") {}
        #expect(completed)
    }

    @MainActor
    @Test("a wedged step is abandoned at the deadline instead of holding quit", .timeLimit(.minutes(1)))
    func stalledStepTimesOut() async {
        let wedged = ParkedStep()
        let deadline = Duration.milliseconds(30)
        let started = ContinuousClock.now
        let completed = await AppDelegate.bounded(deadline, step: "test-stalled") { await wedged.run() }
        let waited = ContinuousClock.now - started

        #expect(completed == false)
        #expect(wedged.finished == false)
        #expect(waited >= deadline)
        wedged.release()
        await wedged.waitUntilFinished()
    }
}

@Suite("Quit declined while the text model is still stopping", IsolatedSettings())
@MainActor
struct QuitTextModelDeclineTests {
    @Test(
        "an unload past its deadline declines quit, reopens dictation and speech, and a retry quits",
        .timeLimit(.minutes(1)))
    func unloadTimeoutDeclinesQuit() async throws {
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let session = ScriptedDictationSession()
        let speech = SpeechCoordinator(audioOutput: TestAudioOutput())
        let appState = AppState(makeDictationSession: { _ in session }, store: fixture.store, speech: speech)
        await appState.store.whenLoaded()
        let unload = ParkedStep()
        var reopened = 0

        let proceeded = await AppDelegate.prepareToQuit(
            appState: appState, textModelDeadline: .milliseconds(50),
            reopenTextModel: { reopened += 1 },
            unloadTextModel: { await unload.run() })

        #expect(proceeded == false)
        #expect(reopened == 1)
        #expect(unload.finished == false)
        #expect(speech.acceptingRequests)
        let settings = SettingsScratch()
        settings.useStubTranscriptionProvider()
        appState.startRecording()
        settings.restore()
        for _ in 0..<20 { await Task.yield() }
        #expect(appState.captureState == .recording)
        await appState.cancelDictation()

        unload.release()
        await unload.waitUntilFinished()
        let retried = await AppDelegate.prepareToQuit(
            appState: appState, textModelDeadline: .seconds(5),
            reopenTextModel: { reopened += 1 },
            unloadTextModel: {})
        #expect(retried)
        #expect(reopened == 1)
        #expect(speech.acceptingRequests == false)
    }
}

@MainActor
private final class ParkedStep {
    private(set) var finished = false
    private let gate: AsyncStream<Void>
    private let gateContinuation: AsyncStream<Void>.Continuation
    private var finishWaiters: [CheckedContinuation<Void, Never>] = []

    init() {
        (gate, gateContinuation) = AsyncStream<Void>.makeStream()
    }

    func run() async {
        for await _ in gate { break }
        finished = true
        for waiter in finishWaiters { waiter.resume() }
        finishWaiters.removeAll()
    }

    func release() {
        gateContinuation.yield(())
        gateContinuation.finish()
    }

    func waitUntilFinished() async {
        guard !finished else { return }
        await withCheckedContinuation { finishWaiters.append($0) }
    }
}

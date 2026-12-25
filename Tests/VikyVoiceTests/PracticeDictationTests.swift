import Foundation
import Testing
import VikyEngineCore

@testable import VikyVoice

@Suite("Practice dictation", .serialized, .timeLimit(.minutes(1)), IsolatedSettings())
@MainActor
struct PracticeDictationTests {
    private func makeHost(
        _ script: ScriptedTranscription, on runtime: DictationRuntime = .rust
    ) async throws -> DictationHost {
        try await DictationHost(runtime, stt: GatedStreamingSTT([script]))
    }

    @Test("the tour hears the person and keeps none of it", arguments: DictationRuntime.allCases)
    func practiceReturnsTextAndKeepsNothing(runtime: DictationRuntime) async throws {
        let host = try await makeHost(ScriptedTranscription(finalText: "hi Viky um it's me"), on: runtime)
        defer { host.tearDown() }
        host.appState.practice.open()
        let take = try await host.start()
        await host.speak()
        await host.stop(take)
        #expect(await waitForObserved(within: .seconds(5)) { host.appState.practice.outcome != nil })
        await host.settle()

        guard case .typed(let text, let seconds) = host.appState.practice.outcome else {
            Issue.record("expected text, got \(String(describing: host.appState.practice.outcome))")
            return
        }
        #expect(text.contains("Viky"))
        #expect(!text.contains("um"))
        #expect(seconds > 0)
        #expect(host.history.isEmpty)
        #expect(host.router.queued.isEmpty)
        #expect(await pollUntil { host.recordingsOnDisk == 0 })
    }

    @Test("dictation after the tour is kept as usual")
    func dictationAfterTheTourIsKept() async throws {
        let host = try await makeHost(ScriptedTranscription(finalText: "words"))
        defer { host.tearDown() }
        host.appState.practice.open()
        host.appState.closePractice()
        let take = try await host.start()
        await host.speak()
        await host.stop(take)
        await host.settle()
        #expect(host.appState.practice.outcome == nil)
        #expect(host.history.map(\.transcript) == ["words"])
    }

    @Test("leaving a step in the middle of a sentence drops the take")
    func leavingMidSentenceDropsTheTake() async throws {
        let host = try await makeHost(ScriptedTranscription(finalText: "half a sentence"))
        defer { host.tearDown() }
        host.appState.practice.open()
        _ = try await host.start()
        await host.speak()
        host.appState.closePractice()
        await host.settle()
        #expect(host.appState.practice.outcome == nil)
        #expect(host.history.isEmpty)
        #expect(await pollUntil { host.recordingsOnDisk == 0 })
    }

    @Test("silence is reported in the tour and nowhere else")
    func silenceIsReportedInTheTour() async throws {
        let host = try await makeHost(ScriptedTranscription(finalText: "  "))
        defer { host.tearDown() }
        host.appState.practice.open()
        let take = try await host.start()
        await host.speak()
        await host.stop(take)
        #expect(await waitForObserved(within: .seconds(5)) { host.appState.practice.outcome == .nothingHeard })
        await host.settle()
        #expect(host.appState.lastNoSpeechTakeID == nil)
        #expect(host.history.isEmpty)
    }

    @Test("a failed recognition is explained in the tour and leaves no failed recording behind")
    func failureStaysInTheTour() async throws {
        let failure = EngineFailure(
            module: .stt, kind: .recoverable, code: "stt-suspicious-blank", message: "recognition returned no text")
        let host = try await makeHost(ScriptedTranscription(failure: failure))
        defer { host.tearDown() }
        host.appState.practice.open()
        let take = try await host.start()
        await host.speak()
        await host.stop(take)
        #expect(
            await waitForObserved(within: .seconds(5)) {
                if case .failed = host.appState.practice.outcome { true } else { false }
            })
        await host.settle()
        #expect(host.history.isEmpty)
        #expect(await pollUntil { host.recordingsOnDisk == 0 })
    }
}

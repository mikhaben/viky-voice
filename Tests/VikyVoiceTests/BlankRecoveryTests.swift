import Foundation
import Testing
import VikyEngineCore

@testable import VikyVoice

@Suite("Blank recognition recovery", .serialized, IsolatedSettings())
@MainActor
struct BlankRecoveryTests {
    private static let suspiciousBlank = EngineFailure(
        module: .stt, kind: .recoverable, code: "stt-suspicious-blank",
        message: "recognition returned no text although speech was detected")

    private func host(
        _ runtime: DictationRuntime, keepsAudio: Bool = true, _ scripts: ScriptedTranscription...
    ) async throws -> DictationHost {
        try await DictationHost(runtime, keepsAudio: keepsAudio, stt: GatedStreamingSTT(scripts))
    }

    @Test("a blank over detected speech keeps the recording for a manual retry", arguments: DictationRuntime.allCases)
    func suspiciousBlankIsRecoverable(runtime: DictationRuntime) async throws {
        let host = try await host(
            runtime, ScriptedTranscription(failure: Self.suspiciousBlank),
            ScriptedTranscription(failure: Self.suspiciousBlank), ScriptedTranscription(finalText: "recovered words"))
        defer { host.tearDown() }
        let take = try await host.start()
        await host.speak()
        await host.stop(take)
        await host.settle()

        let entry = try #require(host.history.first)
        #expect(host.history.count == 1)
        #expect(entry.transcript.isEmpty)
        #expect(entry.errorMessage?.hasPrefix("Transcription failed") == true)
        #expect(host.savedTakes == [Array(repeating: DictationHost.speech, count: 16_000)])
        #expect(host.recordingsOnDisk == 1)
        #expect(host.router.queued.isEmpty)

        await host.appState.retranscribe(entry.id)
        #expect(host.history.first?.errorMessage?.hasPrefix("Transcription failed") == true)
        #expect(host.recordingsOnDisk == 1)
        await host.appState.retranscribe(entry.id)
        #expect(host.history.first?.transcript == "recovered words")
        #expect(host.history.first?.errorMessage == nil)
        #expect(host.router.queued.isEmpty)
    }

    @Test(
        "a blank over detected speech writes no audio when the take may not keep any",
        arguments: DictationRuntime.allCases)
    func suspiciousBlankRespectsRetention(runtime: DictationRuntime) async throws {
        let host = try await host(runtime, keepsAudio: false, ScriptedTranscription(failure: Self.suspiciousBlank))
        defer { host.tearDown() }
        let take = try await host.start()
        await host.speak()
        await host.stop(take)
        await host.settle()

        #expect(host.savedTakes.isEmpty)
        #expect(host.history.isEmpty)
        #expect(host.router.queued.isEmpty)
    }

    @Test(
        "silence and text removed by the output filter leave nothing behind",
        arguments: DictationRuntime.allCases, ["", "  ", "[Music]"])
    func ordinaryBlankIsDiscarded(runtime: DictationRuntime, text: String) async throws {
        let host = try await host(runtime, ScriptedTranscription(finalText: text))
        defer { host.tearDown() }
        let take = try await host.start()
        await host.speak()
        await host.stop(take)
        await host.settle()

        #expect(host.history.isEmpty)
        #expect(host.router.queued.isEmpty)
        #expect(await pollUntil { host.recordingsOnDisk == 0 })
    }

    @Test(
        "a discarded take stays discarded when its recognition then reports a blank",
        arguments: DictationRuntime.allCases)
    func discardOutranksRecovery(runtime: DictationRuntime) async throws {
        let host = try await host(runtime, ScriptedTranscription(failure: Self.suspiciousBlank))
        defer { host.tearDown() }
        let take = try await host.start()
        await host.speak()
        #expect(host.appState.cancelTake(take))
        await host.settle()
        #expect(await pollUntil { host.microphone.isOpen == false })

        #expect(host.savedTakes.isEmpty)
        #expect(host.history.isEmpty)
    }

    @Test(
        "a blank part among transcribed ones is delivered as a gap with its time span",
        arguments: DictationRuntime.allCases)
    func blankPartBecomesAGap(runtime: DictationRuntime) async throws {
        let text = "one [untranscribed 0:01–0:02]"
        let host = try await host(
            runtime,
            ScriptedTranscription(
                finalText: text,
                segments: [
                    STTSegment(index: 0, start: 0, end: 1, text: "one"),
                    STTSegment(index: 1, start: 1, end: 2, failure: Self.suspiciousBlank),
                ]))
        defer { host.tearDown() }
        let take = try await host.start()
        await host.speak(seconds: 2)
        await host.stop(take)
        await host.settle()

        let entry = try #require(host.history.first)
        #expect(host.router.queued.map(\.text) == [text])
        #expect(entry.parts?.count == 2)
        #expect(entry.errorMessage?.hasPrefix("Part 2 of 2") == true)
        #expect(host.recordingsOnDisk == 1)
    }
}

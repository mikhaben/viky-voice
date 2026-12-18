import Foundation
import Testing
import VikyEngineCore
import VikyRust

@testable import VikyVoice

@Suite("Microphone ownership", .serialized, IsolatedSettings())
@MainActor
struct MicrophoneOwnershipTests {
    private let config = DictationConfig(provider: .custom, model: "test-model")

    @Test(
        "an earlier take that finishes late leaves the next take's microphone open",
        arguments: DictationRuntime.allCases)
    func lateFinishLeavesTheNextCapture(runtime: DictationRuntime) async throws {
        let hold = SettlementLatch()
        defer { hold.settle() }
        let host = try await DictationHost(
            runtime,
            stt: GatedStreamingSTT([
                ScriptedTranscription(finalText: "first", hold: hold), ScriptedTranscription(finalText: "second"),
            ]))
        defer { host.tearDown() }
        let first = try await host.start()
        await host.speak(0.25)
        await host.stop(first)
        let second = try await host.start()
        await host.speak(0.1)

        hold.settle()
        #expect(await pollUntil { host.router.queued.map(\.text) == ["first"] })
        #expect(host.microphone.isOpen)
        await host.speak(0.2)
        await host.stop(second)
        await host.settle()

        #expect(host.router.queued.map(\.text) == ["first", "second"])
        #expect(
            host.savedTakes == [
                Array(repeating: 0.25, count: 16_000),
                Array(repeating: 0.1, count: 16_000) + Array(repeating: 0.2, count: 16_000),
            ])
        #expect(host.microphone.isOpen == false)
    }

    @Test("a second Rust session cannot take a microphone another one holds, and can once it is released")
    func busyMicrophoneRefusesASecondSession() async throws {
        let microphone = ScriptedMicrophone()
        let assembly = try microphone.assembly(.rust)
        let holder = try await DictationSessionFactory.make(config, assembly: assembly)
        let rival = try await DictationSessionFactory.make(config, assembly: assembly)
        await holder.send(.startTurn(origin: .human, transcribe: true))
        #expect(await holder.boundInputDeviceUID() == microphone.uid)

        await rival.send(.startTurn(origin: .human, transcribe: true))
        #expect(await firstFailure(in: rival)?.code == "input-busy")
        await rival.shutdown()
        #expect(microphone.isOpen)
        #expect(await holder.boundInputDeviceUID() == microphone.uid)

        await holder.send(.cancelTurn(reason: .user))
        let successor = try await DictationSessionFactory.make(config, assembly: assembly)
        await successor.send(.startTurn(origin: .human, transcribe: true))
        #expect(await successor.boundInputDeviceUID() == microphone.uid)
        await holder.shutdown()
        #expect(microphone.isOpen)
        await successor.shutdown()
        #expect(microphone.isOpen == false)
    }

    enum AbandonedOpening: CaseIterable { case cancelled, stoppedThenCancelled }

    @Test(
        "a take started while a cancelled one is still opening waits for the microphone and records",
        arguments: AbandonedOpening.allCases)
    func newTakeWaitsForACancelledOpening(abandoned: AbandonedOpening) async throws {
        let words = ScriptedTranscription(finalText: "words")
        let host = try await DictationHost(.rust, stt: GatedStreamingSTT([words, words]))
        defer { host.tearDown() }
        let opening = SettlementLatch()
        defer { opening.settle() }
        host.microphone.holdNextOpening(until: opening)
        let first = try #require(host.appState.startRecording())
        #expect(await pollUntil { host.microphone.openings == 1 })
        switch abandoned {
        case .cancelled:
            #expect(host.appState.cancelTake(first))
        case .stoppedThenCancelled:
            #expect(host.appState.stopTake(first))
            await host.appState.cancelDictation()
        }
        #expect(await pollUntil { host.appState.captureState == .idle }, "the cancel waited for the microphone")

        let second = try #require(host.appState.startRecording())
        try await Task.sleep(for: .milliseconds(100))
        #expect(host.microphone.openings == 1)
        #expect(host.microphone.isOpen == false)
        opening.settle()
        #expect(
            await pollUntil { host.appState.activeTake?.id == second && host.appState.microphoneState == .ready },
            "the second take never got the microphone")
        #expect(host.microphone.openings == 2)
        await host.speak()
        await host.stop(second)
        await host.settle()

        #expect(host.router.queued.map(\.text) == ["words"])
        #expect(host.savedTakes.last == Array(repeating: DictationHost.speech, count: 16_000))
        #expect(host.microphone.isOpen == false)
    }

    @Test(
        "a microphone lost while a take is opening ends it only if that is the microphone it opened",
        arguments: DictationRuntime.allCases, [false, true])
    func lossReportedWhileOpening(runtime: DictationRuntime, losesOpenedMicrophone: Bool) async throws {
        let pinned = "unplugged-microphone"
        let settings = SettingsScratch()
        defer { settings.restore() }
        settings.set(pinned, for: SettingsKeys.inputDeviceID)
        var reported: [AudioDeviceEvent] = []
        let host = try await DictationHost(
            runtime, stt: GatedStreamingSTT([ScriptedTranscription(finalText: "words")]),
            onEvent: { if case .inputDeviceEvent(let event) = $0 { reported.append(event) } })
        defer { host.tearDown() }
        let opening = SettlementLatch()
        defer { opening.settle() }
        host.microphone.holdNextOpening(until: opening)
        let take = try #require(host.appState.startRecording())
        try #require(await pollUntil { host.microphone.openings == 1 })
        let lost = losesOpenedMicrophone ? host.microphone.uid : pinned
        try #require(await pollUntil { host.microphone.reportLoss(of: lost) })
        try #require(await pollUntil { reported.count == 1 }, "the loss waited for the microphone to open")
        #expect(host.microphone.isOpen == false)
        opening.settle()

        if losesOpenedMicrophone {
            #expect(await pollUntil { host.appState.captureState == .idle }, "the lost microphone kept recording")
            #expect(host.appState.microphoneState == .unavailable("Microphone disconnected"))
        } else {
            #expect(await pollUntil { host.appState.microphoneState == .ready })
            #expect(host.appState.activeTake?.id == take)
            await host.speak()
            await host.stop(take)
        }
        await host.settle()

        #expect(host.router.queued.map(\.text) == (losesOpenedMicrophone ? [] : ["words"]))
        #expect(host.microphone.isOpen == false)
    }

    @Test("audio captured before Stop is kept even when Stop follows immediately")
    func stopKeepsTheQueuedTail() async throws {
        let host = try await DictationHost(.rust, stt: GatedStreamingSTT([ScriptedTranscription(finalText: "words")]))
        defer { host.tearDown() }
        let take = try await host.start()
        await host.speak()
        for _ in 0..<5 { #expect(host.microphone.deliver(Array(repeating: 0.5, count: 1_600))) }
        await host.stop(take)
        await host.settle()

        let spoken = Array(repeating: DictationHost.speech, count: 16_000)
        #expect(host.savedTakes == [spoken + Array(repeating: 0.5, count: 8_000)])
    }

    @Test("takes share one session audio budget, and the one that overruns it fails without hurting the other")
    func overlappingTakesShareTheSessionBudget() async throws {
        let hold = SettlementLatch()
        defer { hold.settle() }
        let microphone = ScriptedMicrophone()
        let stt = GatedStreamingSTT([
            ScriptedTranscription(finalText: "first", hold: hold), ScriptedTranscription(finalText: "second"),
        ])
        let assembly = try microphone.rustAssembly(
            sessionBudget: SessionBudget(samples: SampleBudget(limit: 40_000)), makeSTT: { _ in stt })
        var policy = DictationConfig.everyBufferMeteredPolicy
        policy.retainTakeAudio = true
        let config = DictationConfig(provider: .custom, model: "test-model", policy: policy)
        let first = try await DictationSessionFactory.make(config, assembly: assembly)
        await first.send(.startTurn(origin: .human, transcribe: true))
        #expect(microphone.deliver(Array(repeating: 0.25, count: 16_000)))
        await first.send(.stopTurn)

        let second = try await DictationSessionFactory.make(config, assembly: assembly)
        await second.send(.startTurn(origin: .human, transcribe: true))
        #expect(microphone.deliver(Array(repeating: 0.25, count: 32_000)))
        let failure = await firstFailure(in: second)
        #expect(failure?.code == "input-audio-overflow")
        #expect(failure?.message.contains("max_buffered_samples=40000") == true)
        await second.shutdown()

        hold.settle()
        #expect(await firstTranscript(in: first) == "first")
        await first.shutdown()
    }

    @Test("a microphone queue larger than the shared input budget is refused before the microphone opens")
    func inputBudgetBoundsTheQueue() async throws {
        let microphone = ScriptedMicrophone()
        let budget = try AudioSampleBudget(limitSamples: ScriptedMicrophone.queueCapacitySamples - 1)
        let assembly = try microphone.rustAssembly(inputBudget: budget, sessionBudget: SessionBudget())
        let session = try await DictationSessionFactory.make(config, assembly: assembly)
        await session.send(.startTurn(origin: .human, transcribe: true))

        #expect(await firstFailure(in: session)?.code == "input-audio-overflow")
        #expect(microphone.openings == 0)
        #expect(budget.usedSamples == 0)
        await session.shutdown()
    }

    private func firstTranscript(in session: any DictationSessionProtocol) async -> String? {
        for await event in session.events {
            if case .turnCompleted(_, let transcript, _) = event { return transcript.text }
        }
        return nil
    }

    private func firstFailure(in session: any DictationSessionProtocol) async -> EngineFailure? {
        for await event in session.events {
            if case .turnFailed(_, let failure, _) = event { return failure }
        }
        return nil
    }
}

import Foundation
import Synchronization
import Testing
import VikyEngineCore
import VikyRust

@testable import VikyVoice

enum SpeechTestRuntime: CaseIterable {
    case engine, rust

    @MainActor
    func coordinator(
        speakingWith engine: ScriptedTTSEngine, through output: TestAudioOutput = TestAudioOutput()
    ) -> SpeechCoordinator {
        switch self {
        case .engine: SpeechCoordinator(makeEngine: { _, _ in engine }, audioOutput: output)
        case .rust: SpeechCoordinator(makeAdapter: { _, _ in .engine(engine) }, audioOutput: output)
        }
    }
}

@Suite("Speech coordinator")
struct SpeechCoordinatorTests {
    @MainActor
    @Test("a cancelled queued request does not clear an active speaking state")
    func cancelledQueuedRequestDoesNotFlipSpeaking() {
        let coordinator = SpeechCoordinator(audioOutput: TestAudioOutput())
        coordinator.handle(.sessionState(.speaking))
        coordinator.handle(
            .speechEnded(
                request: TTSRequestID(rawValue: "queued"),
                reason: .cancelled,
                playedSeconds: 0,
                timing: TurnTiming()))

        #expect(coordinator.isSpeaking)
        coordinator.handle(.sessionState(.idle))
        #expect(coordinator.isSpeaking == false)
    }

    @MainActor
    @Test("the seventeenth enqueue is rejected before the dispatcher is called")
    func queueCapIsEnforcedBeforeSend() async throws {
        let engine = ScriptedTTSEngine(yieldsFirstChunk: false)
        let buildCount = Mutex(0)
        let coordinator = SpeechCoordinator(
            makeEngine: { _, _ in
                buildCount.withLock { $0 += 1 }
                return engine
            },
            audioOutput: TestAudioOutput())
        let selection = ResolvedTTSSelection(provider: .system, model: "", voice: "")

        for _ in 0..<16 {
            _ = try await coordinator.speak(
                selection: selection, instructions: "", text: "queued", mode: .enqueue)
        }
        let seventeenth = try await coordinator.speak(
            selection: selection, instructions: "", text: "refused", mode: .enqueue)

        guard case .queueFull = seventeenth else {
            Issue.record("the seventeenth enqueue was not rejected")
            return
        }
        #expect(buildCount.withLock { $0 } == 16, "engine builder not invoked for the capped request")
        await coordinator.stopAndWait()
    }

    @MainActor
    @Test("an interrupt result waits for the reporting output acknowledgement", arguments: SpeechTestRuntime.allCases)
    func interruptWaitsForPlaybackStart(runtime: SpeechTestRuntime) async throws {
        let output = TestAudioOutput(gatesBegin: true)
        let engine = ScriptedTTSEngine(yieldsFirstChunk: true)
        let coordinator = runtime.coordinator(speakingWith: engine, through: output)
        let selection = ResolvedTTSSelection(provider: .system, model: "", voice: "")
        let completed = CompletionFlag()

        let resultTask = Task { @MainActor in
            defer { completed.set(true) }
            return try await coordinator.speak(
                selection: selection, instructions: "", text: "preview", mode: .interrupt)
        }

        await output.waitForBegin()
        await Task.yield()
        #expect(completed.value == false)

        output.releaseBegin()
        let result = try await resultTask.value
        guard case .playing = result else {
            Issue.record("interrupt did not report playback")
            return
        }
        #expect(completed.value)
        await coordinator.stopAndWait()
    }

    @MainActor
    @Test("cancelling a queued request preserves the active source and speaking state")
    func queuedCancellationKeepsActiveLedgerEntry() async throws {
        let engine = ScriptedTTSEngine(yieldsFirstChunk: false)
        let coordinator = SpeechCoordinator(
            makeEngine: { _, _ in engine }, audioOutput: TestAudioOutput())
        let selection = ResolvedTTSSelection(provider: .system, model: "", voice: "")
        _ = try await coordinator.speak(
            selection: selection, instructions: "", text: "active", sourceLabel: "active", mode: .enqueue)
        _ = try await coordinator.speak(
            selection: selection, instructions: "", text: "queued", sourceLabel: "queued", mode: .enqueue)
        for _ in 0..<10 { await Task.yield() }
        let ids = coordinator.requestIDsForTesting
        let queued = try #require(ids.queued.first)
        coordinator.handle(
            .speechEnded(
                request: queued, reason: .cancelled, playedSeconds: 0, timing: TurnTiming()))

        #expect(coordinator.isSpeaking)
        #expect(coordinator.sourceLabel == "active")
        #expect(coordinator.requestIDsForTesting.queued.isEmpty)
        await coordinator.stopAndWait()
    }

    @MainActor
    @Test("speech admission closes before teardown drains the ledger", arguments: SpeechTestRuntime.allCases)
    func teardownRejectsLateAdmission(runtime: SpeechTestRuntime) async throws {
        let engine = ScriptedTTSEngine(yieldsFirstChunk: true)
        let coordinator = runtime.coordinator(speakingWith: engine)
        let selection = ResolvedTTSSelection(provider: .system, model: "", voice: "")

        await coordinator.stopAndWait()
        do {
            _ = try await coordinator.speak(
                selection: selection, instructions: "", text: "late", mode: .enqueue)
            Issue.record("a speak crossing teardown was admitted")
        } catch SpeechPlaybackError.admissionClosed {
            // Expected: no ledger entry or synthesis may be created after the boundary.
        }
        #expect(engine.synthesisCount == 0)
        coordinator.resumeAdmission()
    }

    @MainActor
    @Test("a speak during an in-flight stop waits for the cancel barrier before registering")
    func speakWaitsForCancelBarrier() async throws {
        let engine = ScriptedTTSEngine(yieldsFirstChunk: false, cancelDelay: .milliseconds(200))
        let coordinator = SpeechCoordinator(
            makeEngine: { _, _ in engine }, audioOutput: TestAudioOutput())
        let selection = ResolvedTTSSelection(provider: .system, model: "", voice: "")

        // One queued request that stays in the ledger (the engine never finishes it) — the thing
        // `stop()` will cancel on a slow path.
        _ = try await coordinator.speak(
            selection: selection, instructions: "", text: "active", mode: .enqueue)
        #expect(coordinator.pendingCountForTesting == 1)

        // `stop()` kicks off a slow cancel; the barrier task is now in flight.
        coordinator.stop()
        #expect(coordinator.pendingCountForTesting == 1)

        // A following `speak()` must block on the barrier and not register its own request until
        // the cancellations have been sent; only then does it register against a settled snapshot.
        let completed = CompletionFlag()
        let speakTask = Task { @MainActor in
            defer { completed.set(true) }
            return try await coordinator.speak(
                selection: selection, instructions: "", text: "barge-in", mode: .enqueue)
        }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(completed.value == false, "speak is blocked on the in-flight stop barrier")
        #expect(
            coordinator.pendingCountForTesting == 1,
            "no new ledger entry until the cancel barrier resolves")

        _ = try await speakTask.value
        #expect(completed.value == true)
        await coordinator.stopAndWait()
    }

    @MainActor
    @Test("a failed speech terminal still releases the stop-and-wait drain")
    func failedTerminalSettles() async throws {
        let engine = ScriptedTTSEngine(yieldsFirstChunk: false)
        let coordinator = SpeechCoordinator(
            makeEngine: { _, _ in engine }, audioOutput: TestAudioOutput())
        let selection = ResolvedTTSSelection(provider: .system, model: "", voice: "")
        _ = try await coordinator.speak(
            selection: selection, instructions: "", text: "will fail", mode: .enqueue)
        // The engine's `speechStarted` can land before this read and move the request from the
        // queue to active in one main-actor step, so it is always in exactly one of the two.
        let ids = coordinator.requestIDsForTesting
        let request = try #require(ids.active ?? ids.queued.first)
        coordinator.handle(
            .speechEnded(
                request: request,
                reason: .failed(
                    failure: EngineFailure(
                        module: .tts, kind: .recoverable, code: "test-failure", message: "failed")),
                playedSeconds: 0,
                timing: TurnTiming()))

        await coordinator.stopAndWait()
        #expect(coordinator.pendingCountForTesting == 0)
    }

    @MainActor
    @Test("a queued request the engine refuses leaves the ledger on its failed terminal")
    func refusedQueuedRequestLeavesLedger() async throws {
        let engine = ScriptedTTSEngine(yieldsFirstChunk: false)
        let coordinator = SpeechCoordinator(
            makeEngine: { _, _ in engine }, audioOutput: TestAudioOutput())
        let selection = ResolvedTTSSelection(provider: .system, model: "", voice: "")
        _ = try await coordinator.speak(
            selection: selection, instructions: "", text: "holds the synthesizer", mode: .enqueue)
        _ = try await coordinator.speak(
            selection: selection, instructions: "", text: "refused", mode: .enqueue)
        // The first request never finishes synthesis, so the second can never start: it is the
        // last queued id whether or not the first has reported `speechStarted` yet.
        let refused = try #require(coordinator.requestIDsForTesting.queued.last)

        // What the engine sends for a speak it refuses: a failed terminal and no `speechStarted`.
        coordinator.handle(
            .speechEnded(
                request: refused,
                reason: .failed(
                    failure: EngineFailure(
                        module: .tts, kind: .recoverable, code: "speech-queue-full", message: "refused")),
                playedSeconds: 0,
                timing: TurnTiming()))

        #expect(coordinator.pendingCountForTesting == 1, "only the held request stays in the ledger")
        #expect(!coordinator.requestIDsForTesting.queued.contains(refused))
        await coordinator.stopAndWait()
        #expect(coordinator.pendingCountForTesting == 0)
    }

    @MainActor
    @Test(
        "an enqueue during a capture hold reaches the engine only after release",
        arguments: SpeechTestRuntime.allCases)
    func heldEnqueueWaitsForRelease(runtime: SpeechTestRuntime) async throws {
        let engine = ScriptedTTSEngine(yieldsFirstChunk: true)
        let coordinator = runtime.coordinator(speakingWith: engine)
        let selection = ResolvedTTSSelection(provider: .system, model: "", voice: "")

        coordinator.holdForCapture()
        let result = try await coordinator.speak(
            selection: selection, instructions: "", text: "held", mode: .enqueue)
        guard case .queued = result else {
            Issue.record("a held enqueue did not report a queued position")
            return
        }
        try? await Task.sleep(for: .milliseconds(100))
        #expect(engine.synthesizedTexts.isEmpty, "held speech played while the take was recording")

        coordinator.releaseCaptureHold()
        await engine.waitForSynthesis(count: 1)
        #expect(engine.synthesizedTexts == ["held"])
        await coordinator.stopAndWait()
    }

    @MainActor
    @Test("release sends held requests in the order they arrived", arguments: SpeechTestRuntime.allCases)
    func releasePlaysInOrder(runtime: SpeechTestRuntime) async throws {
        let engine = ScriptedTTSEngine(yieldsFirstChunk: true)
        let coordinator = runtime.coordinator(speakingWith: engine)
        let selection = ResolvedTTSSelection(provider: .system, model: "", voice: "")

        coordinator.holdForCapture()
        for text in ["one", "two", "three"] {
            _ = try await coordinator.speak(
                selection: selection, instructions: "", text: text, mode: .enqueue)
        }
        #expect(engine.synthesizedTexts.isEmpty)

        coordinator.releaseCaptureHold()
        await engine.waitForSynthesis(count: 3)
        #expect(engine.synthesizedTexts == ["one", "two", "three"])
        await coordinator.stopAndWait()
    }

    @MainActor
    @Test("a speak parked at the cancel barrier when a take starts is held too")
    func speakAtBarrierIsHeld() async throws {
        let engine = ScriptedTTSEngine(yieldsFirstChunk: false, cancelDelay: .milliseconds(200))
        let coordinator = SpeechCoordinator(
            makeEngine: { _, _ in engine }, audioOutput: TestAudioOutput())
        let selection = ResolvedTTSSelection(provider: .system, model: "", voice: "")
        _ = try await coordinator.speak(
            selection: selection, instructions: "", text: "active", mode: .enqueue)
        await engine.waitForSynthesis(count: 1)

        // The same order `startRecording` uses: barge-in stop, then the hold.
        coordinator.stop()
        let speakTask = Task { @MainActor in
            try await coordinator.speak(
                selection: selection, instructions: "", text: "parked", mode: .enqueue)
        }
        await Task.yield()
        coordinator.holdForCapture()

        _ = try await speakTask.value
        try? await Task.sleep(for: .milliseconds(100))
        #expect(engine.synthesizedTexts == ["active"], "a speak released from the barrier played mid-take")

        coordinator.releaseCaptureHold()
        await engine.waitForSynthesis(count: 2)
        #expect(engine.synthesizedTexts == ["active", "parked"])
        await coordinator.stopAndWait()
    }

    @MainActor
    @Test(
        "stop-and-wait during a capture hold settles held requests without sending them",
        arguments: SpeechTestRuntime.allCases)
    func stopAndWaitSettlesHeldRequests(runtime: SpeechTestRuntime) async throws {
        let engine = ScriptedTTSEngine(yieldsFirstChunk: false)
        let coordinator = runtime.coordinator(speakingWith: engine)
        let selection = ResolvedTTSSelection(provider: .system, model: "", voice: "")

        coordinator.holdForCapture()
        _ = try await coordinator.speak(
            selection: selection, instructions: "", text: "queued", mode: .enqueue)
        let interrupt = Task { @MainActor in
            try await coordinator.speak(
                selection: selection, instructions: "", text: "interrupt", mode: .interrupt)
        }
        for _ in 0..<10 { await Task.yield() }

        let drained = CompletionFlag()
        Task { @MainActor in
            await coordinator.stopAndWait()
            drained.set(true)
        }
        let clock = ContinuousClock()
        let limit = clock.now.advanced(by: .seconds(2))
        while !drained.value, clock.now < limit {
            try? await Task.sleep(for: .milliseconds(10))
        }

        #expect(drained.value, "stopAndWait hung on requests the engine never received")
        #expect(coordinator.hasLiveSpeechRequest == false)
        #expect(engine.synthesisCount == 0)
        await #expect(throws: SpeechPlaybackError.self) { try await interrupt.value }
        coordinator.releaseCaptureHold()
        coordinator.resumeAdmission()
    }

    @MainActor
    @Test("playback RMS 0.1 converts to -20 dBFS")
    func playbackMeterConversion() {
        #expect(abs(SpeechCoordinator.playbackDBFS(forRMS: 0.1) + 20) < 0.000_1)
    }
}

@Suite("Speech failure surfacing", .serialized)
struct SpeechFailureSurfacingTests {
    private static let failure = EngineFailure(
        module: .tts, kind: .recoverable, code: "tts-stream-broke", message: "synthesis stopped")

    @MainActor
    private func waitForCard(within deadline: Duration = .seconds(2)) async -> ErrorCardState? {
        let clock = ContinuousClock()
        let limit = clock.now.advanced(by: deadline)
        while WidgetCardCenter.shared.errorCard == nil, clock.now < limit {
            try? await Task.sleep(for: .milliseconds(10))
        }
        return WidgetCardCenter.shared.errorCard
    }

    @MainActor
    @Test(
        "a preview that fails after its output opened still shows one error card",
        arguments: SpeechTestRuntime.allCases)
    func lateFailureAfterPlaybackOpenedIsSurfaced(runtime: SpeechTestRuntime) async throws {
        WidgetCardCenter.shared.clearOnPreflightPass()
        defer { WidgetCardCenter.shared.clearOnPreflightPass() }
        let engine = ScriptedTTSEngine(yieldsFirstChunk: true, holdsStream: true)
        let coordinator = runtime.coordinator(speakingWith: engine)
        let selection = ResolvedTTSSelection(provider: .system, model: "", voice: "")

        let result = try await coordinator.speak(
            selection: selection, instructions: "", text: "preview", mode: .interrupt)
        guard case .playing = result else {
            Issue.record("the preview did not report playback before it failed")
            return
        }
        #expect(WidgetCardCenter.shared.errorCard == nil)

        engine.fail(with: Self.failure)
        let card = try #require(await waitForCard())
        #expect(card.raw == "Speech playback failed (tts-stream-broke).")
        #expect(card.raw.contains("synthesis stopped") == false)
        await coordinator.stopAndWait()
    }

    @MainActor
    @Test(
        "a preview that fails before its output opened reaches the caller and posts no card",
        arguments: SpeechTestRuntime.allCases)
    func earlyFailureReachesTheCallerOnly(runtime: SpeechTestRuntime) async throws {
        WidgetCardCenter.shared.clearOnPreflightPass()
        defer { WidgetCardCenter.shared.clearOnPreflightPass() }
        let engine = ScriptedTTSEngine(yieldsFirstChunk: false)
        let coordinator = runtime.coordinator(speakingWith: engine)
        let selection = ResolvedTTSSelection(provider: .system, model: "", voice: "")

        let preview = Task { @MainActor in
            try await coordinator.speak(
                selection: selection, instructions: "", text: "preview", mode: .interrupt)
        }
        await engine.waitForSynthesis(count: 1)
        engine.fail(with: Self.failure)

        do {
            _ = try await preview.value
            Issue.record("the failed preview reported success")
        } catch {
            #expect(error.localizedDescription == "synthesis stopped")
        }
        for _ in 0..<20 { await Task.yield() }
        #expect(WidgetCardCenter.shared.errorCard == nil)
        await coordinator.stopAndWait()
    }

    @MainActor
    @Test("a failure that follows an explicit interruption posts no card", arguments: SpeechTestRuntime.allCases)
    func interruptedRequestDoesNotSurfaceItsFailure(runtime: SpeechTestRuntime) async throws {
        WidgetCardCenter.shared.clearOnPreflightPass()
        defer { WidgetCardCenter.shared.clearOnPreflightPass() }
        let engine = ScriptedTTSEngine(yieldsFirstChunk: false)
        let coordinator = runtime.coordinator(speakingWith: engine)
        let selection = ResolvedTTSSelection(provider: .system, model: "", voice: "")

        let preview = Task { @MainActor in
            try await coordinator.speak(
                selection: selection, instructions: "", text: "preview", mode: .interrupt)
        }
        await engine.waitForSynthesis(count: 1)
        coordinator.stop()
        await #expect(throws: SpeechPlaybackError.self) { try await preview.value }
        engine.fail(with: Self.failure)
        await coordinator.stopAndWait()

        for _ in 0..<20 { await Task.yield() }
        #expect(WidgetCardCenter.shared.errorCard == nil)
        coordinator.resumeAdmission()
    }

    @MainActor
    @Test(
        "a queued request that fails after playback began shows its error card",
        arguments: SpeechTestRuntime.allCases)
    func queuedRequestFailureIsSurfaced(runtime: SpeechTestRuntime) async throws {
        WidgetCardCenter.shared.clearOnPreflightPass()
        defer { WidgetCardCenter.shared.clearOnPreflightPass() }
        let engine = ScriptedTTSEngine(yieldsFirstChunk: true, holdsStream: true)
        let coordinator = runtime.coordinator(speakingWith: engine)
        let selection = ResolvedTTSSelection(provider: .system, model: "", voice: "")

        _ = try await coordinator.speak(
            selection: selection, instructions: "", text: "reply", mode: .enqueue)
        await engine.waitForSynthesis(count: 1)
        engine.fail(with: Self.failure)

        let card = try #require(await waitForCard())
        #expect(card.raw == "Speech playback failed (tts-stream-broke).")
        #expect(card.raw.contains("synthesis stopped") == false)
        await coordinator.stopAndWait()
    }

    @MainActor
    @Test("a preview whose provider fails right behind the first sound reports playback and then the failure")
    func failureRightAfterAcknowledgementIsSurfaced() async throws {
        WidgetCardCenter.shared.clearOnPreflightPass()
        defer { WidgetCardCenter.shared.clearOnPreflightPass() }
        let engine = ScriptedTTSEngine(yieldsFirstChunk: true, failureAfterFirstChunk: Self.failure)
        let coordinator = SpeechTestRuntime.rust.coordinator(speakingWith: engine)
        let selection = ResolvedTTSSelection(provider: .system, model: "", voice: "")

        let result = try await coordinator.speak(
            selection: selection, instructions: "", text: "preview", mode: .interrupt)
        guard case .playing = result else {
            Issue.record("the preview did not report the playback that opened")
            return
        }
        let card = try #require(await waitForCard())
        #expect(card.raw == "Speech playback failed (tts-stream-broke).")
        #expect(card.raw.contains("synthesis stopped") == false)
        await coordinator.stopAndWait()
    }

    @MainActor
    @Test("a spoken reply that fails after the MCP call returned opens the rejected provider's key")
    func mcpReplyFailureIsSurfaced() async throws {
        try await withIsolatedSettings {
            WidgetCardCenter.shared.clearOnPreflightPass()
            defer { WidgetCardCenter.shared.clearOnPreflightPass() }
            let defaults = SettingsPreferences.defaults
            defaults.set(TTSProviderKind.openai.rawValue, forKey: SettingsKeys.ttsProvider)
            let engine = ScriptedTTSEngine(yieldsFirstChunk: false)
            let coordinator = SpeechTestRuntime.rust.coordinator(speakingWith: engine)
            let tool = MCPToolCatalog.speakTool(defaults: defaults, speech: { coordinator })

            let response = try await tool.run(["text": .string("reply")])
            #expect(response.isError != true)
            await engine.waitForSynthesis(count: 1)
            engine.fail(
                with: EngineFailure(module: .tts, kind: .recoverable, code: "http-401", message: "key rejected"))

            let card = try #require(await waitForCard())
            #expect(card.fix == .settings(.apiKeys, focus: .apiKey(KeychainAccounts.openai)))
            await coordinator.stopAndWait()
        }
    }

    @MainActor
    @Test("after a fatal failure ends the session, the next request says speech has stopped")
    func fatalFailureEndsSpeech() async throws {
        WidgetCardCenter.shared.clearOnPreflightPass()
        defer { WidgetCardCenter.shared.clearOnPreflightPass() }
        let engine = ScriptedTTSEngine(yieldsFirstChunk: false)
        let coordinator = SpeechTestRuntime.rust.coordinator(speakingWith: engine)
        let selection = ResolvedTTSSelection(provider: .system, model: "", voice: "")
        _ = try await coordinator.speak(
            selection: selection, instructions: "", text: "reply", mode: .enqueue)
        await engine.waitForSynthesis(count: 1)
        engine.fail(with: EngineFailure(module: .tts, kind: .fatal, code: "engine-gone", message: "engine is gone"))

        let card = try #require(await waitForCard())
        #expect(card.raw == "Speech playback failed (engine-gone).")
        #expect(card.raw.contains("engine is gone") == false)
        do {
            _ = try await coordinator.speak(
                selection: selection, instructions: "", text: "next", mode: .interrupt)
            Issue.record("a closed speech session accepted another request")
        } catch SpeechPlaybackError.sessionEnded {
            #expect(engine.synthesizedTexts == ["reply"])
        }
        await coordinator.stopAndWait()
    }
}

private final class CompletionFlag: @unchecked Sendable {
    private let storage = Mutex(false)

    var value: Bool { storage.withLock { $0 } }

    func set(_ value: Bool) {
        storage.withLock { $0 = value }
    }
}

final class ScriptedTTSEngine: TTSEngine, @unchecked Sendable {
    private struct State {
        var synthesisCount = 0
        var synthesizedTexts: [String] = []
        var streams: [TTSRequestID: AsyncThrowingStream<TTSChunk, Error>.Continuation] = [:]
    }

    let id = ModuleID(rawValue: "test-tts")
    let capabilities = TTSCapabilities(
        voices: [], streamingAudioOut: true, outputSampleRate: 24_000)
    private let yieldsFirstChunk: Bool
    private let holdsStream: Bool
    private let cancelDelay: Duration
    private let failureAfterFirstChunk: EngineFailure?
    private let state = Mutex(State())

    init(
        yieldsFirstChunk: Bool, holdsStream: Bool = false, cancelDelay: Duration = .zero,
        failureAfterFirstChunk: EngineFailure? = nil
    ) {
        self.failureAfterFirstChunk = failureAfterFirstChunk
        self.yieldsFirstChunk = yieldsFirstChunk
        self.holdsStream = holdsStream
        self.cancelDelay = cancelDelay
    }

    func fail(with failure: any Error) {
        let open = state.withLock { state in
            let open = Array(state.streams.values)
            state.streams.removeAll()
            return open
        }
        for continuation in open { continuation.finish(throwing: failure) }
    }

    var synthesisCount: Int { state.withLock { $0.synthesisCount } }
    var synthesizedTexts: [String] { state.withLock { $0.synthesizedTexts } }

    /// Polls for up to two seconds, so a release that never sends fails its expectation rather
    /// than hanging the suite.
    func waitForSynthesis(count: Int) async {
        let clock = ContinuousClock()
        let limit = clock.now.advanced(by: .seconds(2))
        while synthesisCount < count, clock.now < limit {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    func isAvailable() async -> Bool { true }
    func prepare() async throws(EngineFailure) {}

    func synthesize(_ request: TTSRequest) -> AsyncThrowingStream<TTSChunk, Error> {
        let yieldsFirstChunk = self.yieldsFirstChunk
        let holdsStream = self.holdsStream
        let failureAfterFirstChunk = self.failureAfterFirstChunk
        state.withLock { state in
            state.synthesisCount += 1
            state.synthesizedTexts.append(request.text)
        }
        return AsyncThrowingStream { continuation in
            self.state.withLock { $0.streams[request.id] = continuation }
            if yieldsFirstChunk {
                continuation.yield(TTSChunk(samples: [0.1, 0.2], sampleRate: 24_000))
                if !holdsStream { continuation.finish(throwing: failureAfterFirstChunk) }
            }
        }
    }

    func cancel(_ id: TTSRequestID) async {
        if cancelDelay > .zero { try? await Task.sleep(for: cancelDelay) }
        let continuation = state.withLock { $0.streams.removeValue(forKey: id) }
        continuation?.finish()
    }
}

final class TestAudioOutput: AudioOutput, @unchecked Sendable {
    private let gatesBegin: Bool
    private let beginGate: AsyncStream<Void>
    private let beginGateContinuation: AsyncStream<Void>.Continuation
    private let beginEvents: AsyncStream<Void>
    private let beginEventsContinuation: AsyncStream<Void>.Continuation

    init(gatesBegin: Bool = false) {
        self.gatesBegin = gatesBegin
        let (beginGate, beginGateContinuation) = AsyncStream<Void>.makeStream()
        let (beginEvents, beginEventsContinuation) = AsyncStream<Void>.makeStream()
        self.beginGate = beginGate
        self.beginGateContinuation = beginGateContinuation
        self.beginEvents = beginEvents
        self.beginEventsContinuation = beginEventsContinuation
    }

    func waitForBegin() async {
        for await _ in beginEvents { return }
    }

    func releaseBegin() {
        beginGateContinuation.yield(())
        beginGateContinuation.finish()
    }

    func devices() async throws(EngineFailure) -> [AudioDevice] { [] }
    func setPreferredDevice(_ selection: AudioDeviceSelection) async {}

    func beginUtterance(sampleRate: Double) async throws(EngineFailure) {
        beginEventsContinuation.yield(())
        if gatesBegin {
            for await _ in beginGate { return }
        }
    }

    func enqueue(_ samples: [Float], sampleRate: Double) async throws(EngineFailure) {}

    func finishUtterance() async throws(EngineFailure) -> UtteranceOutcome {
        .rendered(seconds: 0.01)
    }

    func flush() async -> Double { 0 }
    func stop() async {}
    func levelEvents() -> AsyncStream<AudioLevelSample> {
        AsyncStream { $0.finish() }
    }
}

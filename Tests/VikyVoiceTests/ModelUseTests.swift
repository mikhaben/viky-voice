import Foundation
import Synchronization
import Testing
import VikyEngineAppleMeeting
import VikyEngineCore
import VikyRust

@testable import VikyVoice

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)), IsolatedSettings())
struct ModelUseTests {
    private let refusal = EngineFailure(
        module: .session, kind: .fatal, code: "fixture-unavailable", message: "Models are unavailable")

    @Test func aRecognizerKeepsItsModelUntilCancelledWorkStops() async throws {
        let lifecycle = try ModelLifecycleCase.rust.open()
        let route = ModelProvisioners.stt(for: LocalModelStore.defaultModelID)
        let work = LingeringWork()
        let engine = LeasedSTTEngine(
            engine: LingeringRecognizer(work: work), route: route, lifecycle: lifecycle, load: {})
        let take = Task {
            for try await _ in engine.transcribe(.samples([0], sampleRate: 16_000)) {}
        }
        try await waitUntil { work.starts == 1 }

        take.cancel()
        _ = await take.result
        try await expectInUse(route, lifecycle)

        work.finish.settle()
        try await removeOnceFree(route, lifecycle)
    }

    @Test func aVoiceKeepsItsModelUntilCancelledWorkStops() async throws {
        let lifecycle = try ModelLifecycleCase.rust.open()
        let route = ModelProvisioners.tts(for: .supertonic3)
        let work = LingeringWork()
        let engine = LeasedTTSEngine(engine: LingeringVoice(work: work), route: route, lifecycle: lifecycle)
        let request = TTSRequest(id: TTSRequestID(rawValue: "reply"), text: "reply", voice: "")
        let reply = Task { for try await _ in engine.synthesize(request) {} }
        try await waitUntil { work.starts == 1 }

        await engine.cancel(request.id)
        _ = await reply.result
        try await expectInUse(route, lifecycle)

        work.finish.settle()
        try await removeOnceFree(route, lifecycle)
    }

    @Test func aRefusedLeaseNeverReachesTheProvider() async throws {
        let lifecycle = ModelLifecycle.unavailable(refusal)
        let work = LingeringWork()
        let recognizer = LeasedSTTEngine(
            engine: LingeringRecognizer(work: work), route: ModelProvisioners.stt(for: LocalModelStore.defaultModelID),
            lifecycle: lifecycle, load: { work.recordStart() })
        let voice = LeasedTTSEngine(
            engine: LingeringVoice(work: work), route: ModelProvisioners.tts(for: .supertonic3), lifecycle: lifecycle)
        let request = TTSRequest(id: TTSRequestID(rawValue: "reply"), text: "reply", voice: "")

        await #expect(throws: refusal) { try await recognizer.prepare() }
        await #expect(throws: refusal) { try await recognizer.loadModel() }
        await #expect(throws: refusal) { try await voice.prepare() }
        await #expect(throws: refusal) {
            for try await _ in recognizer.transcribe(.samples([0], sampleRate: 16_000)) {}
        }
        await #expect(throws: refusal) { for try await _ in voice.synthesize(request) {} }
        #expect(work.starts == 0)
    }

    @Test func aDictationKeepsItsModelFromOpeningToShutdown() async throws {
        let lifecycle = try ModelLifecycleCase.rust.open()
        let microphone = ScriptedMicrophone()
        let config = DictationConfig(
            provider: .local, model: LocalModelStore.defaultModelID, localModelIsDownloaded: true)
        let route = ModelProvisioners.stt(for: config.model)

        let session = try await DictationSessionFactory.make(
            config, assembly: microphone.rustAssembly(sessionBudget: SessionBudget(), lifecycle: lifecycle))
        try await expectInUse(route, lifecycle)
        await session.shutdown()
        try await removeOnceFree(route, lifecycle)

        let unavailable = try microphone.rustAssembly(
            sessionBudget: SessionBudget(), lifecycle: .unavailable(refusal))
        await #expect(throws: refusal) {
            _ = try await DictationSessionFactory.make(config, assembly: unavailable)
        }
        #expect(microphone.openings == 0)
    }

    @Test func aMeetingKeepsItsSpeechAndSpeakerModelsUntilItStops() async throws {
        let lifecycle = try ModelLifecycleCase.rust.open()
        let labelling = MeetingLabellingModules(
            diarizerRootDirectory: ModelProvisioners.nemotronDiarizer().root,
            embedderModelsDirectory: ModelProvisioners.diarizer().root, makeDecoder: { NullSTT() },
            vocabulary: [])
        let routes = ModelProvisioners.meetingRoutes(
            for: MeetingProviderSnapshot(provider: .localParakeet), labelling: labelling)
        #expect(routes.count == 3)
        let session = LeasedMeetingSession(IdleMeetingSession(), routes: routes, lifecycle: lifecycle)

        try await session.start(MeetingStartRequest(systemAudioURL: TestDataRoot.url.appending(path: "system.caf")))
        for route in routes { try await expectInUse(route, lifecycle) }
        _ = await session.stop()
        for route in routes { try await removeOnceFree(route, lifecycle) }
    }

    @Test func aSpeakerPassKeepsItsModelsWhileItLabels() async throws {
        let lifecycle = try ModelLifecycleCase.rust.open()
        let work = LingeringWork()
        let passes = MeetingSpeakerPasses(
            diarizerInstalled: { true },
            label: { _, _, _ in
                work.recordStart()
                await work.finish.wait()
                throw CancellationError()
            },
            repairSeams: { segments, _, _, _ in segments }
        ).leasing(from: lifecycle)
        let request = MeetingEnhancementRequest(
            archives: [:], diarizerRootDirectory: ModelProvisioners.nemotronDiarizer().root,
            embedderModelsDirectory: ModelProvisioners.diarizer().root)
        let pass = Task { try await passes.label(request, { LingeringRecognizer(work: work) }, { _, _ in }) }
        try await waitUntil { work.starts == 1 }

        let routes = ModelProvisioners.speakerRoutes(matchesVoices: true)
        for route in routes { try await expectInUse(route, lifecycle) }
        work.finish.settle()
        _ = await pass.result
        for route in routes { try await removeOnceFree(route, lifecycle) }
    }

    @Test func theRustAssemblyGivesEveryAdapterItsLifecycle() async throws {
        let assembly = try VoiceAssembly.rust(
            modelStores: ModelStores(lifecycle: .unavailable(refusal)),
            makeRuntime: { try ScriptedMicrophone().rustRuntime(lifecycle: $0, makeSTT: nil) })
        let recognizer = try assembly.dictation.makeSTT(
            DictationConfig(provider: .local, model: LocalModelStore.defaultModelID, localModelIsDownloaded: true))
        let makeDecoder = try #require(
            assembly.meeting.makeDecoder(MeetingProviderSnapshot(provider: .localParakeet)))
        let decoder = try makeDecoder()
        let request = MeetingEnhancementRequest(
            archives: [:], diarizerRootDirectory: ModelProvisioners.nemotronDiarizer().root)

        await #expect(throws: refusal) { try await recognizer.prepare() }
        await #expect(throws: refusal) { try await decoder.prepare() }
        await #expect(throws: refusal) {
            _ = try await assembly.meeting.speakerPasses.label(request, makeDecoder, { _, _ in })
        }
    }

    private func expectInUse(_ route: ModelProvisioners.Route, _ lifecycle: ModelLifecycle) async throws {
        try TestDataRoot.requireInside(route.directory)
        let failure = await #expect(throws: EngineFailure.self) { try await lifecycle.remove(route) }
        #expect(failure?.code == "model-operation-in-use")
    }

    private func removeOnceFree(_ route: ModelProvisioners.Route, _ lifecycle: ModelLifecycle) async throws {
        try TestDataRoot.requireInside(route.directory)
        while true {
            do {
                return try await lifecycle.remove(route)
            } catch  where error.code == "model-operation-in-use" {
                try await Task.sleep(for: .milliseconds(1))
            }
        }
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        while !condition() { try await Task.sleep(for: .milliseconds(1)) }
    }
}

private final class LingeringWork: Sendable {
    let finish: SettlementLatch
    private let startCount = Mutex(0)

    @MainActor
    init() {
        finish = SettlementLatch()
    }

    var starts: Int { startCount.withLock { $0 } }
    func recordStart() { startCount.withLock { $0 += 1 } }

    func stream<Element: Sendable>() -> AsyncThrowingStream<Element, Error> {
        recordStart()
        return AsyncThrowingStream { output in
            let work = Task {
                await finish.wait()
                output.finish()
            }
            output.onTermination = { _ in work.cancel() }
        }
    }
}

private struct LingeringRecognizer: STTEngine {
    let id = ModuleID(rawValue: "lingering-recognizer")
    let capabilities = STTCapabilities(streaming: false, wantsSampleRate: 16_000)
    let work: LingeringWork

    func isAvailable() async -> Bool { true }
    func prepare() async throws(EngineFailure) { work.recordStart() }
    func transcribe(_ audio: STTAudioSource) -> AsyncThrowingStream<STTResult, Error> { work.stream() }
}

private struct LingeringVoice: TTSEngine {
    let id = ModuleID(rawValue: "lingering-voice")
    let capabilities = TTSCapabilities(voices: [], streamingAudioOut: false, outputSampleRate: 24_000)
    let work: LingeringWork

    func isAvailable() async -> Bool { true }
    func prepare() async throws(EngineFailure) { work.recordStart() }
    func synthesize(_ request: TTSRequest) -> AsyncThrowingStream<TTSChunk, Error> { work.stream() }
    func cancel(_ id: TTSRequestID) async {}
}

private struct IdleMeetingSession: MeetingSessionProtocol {
    private let result = MeetingResult(state: .completed, durationSeconds: 0, segments: [])

    func events() async -> AsyncStream<MeetingEvent> { AsyncStream { $0.finish() } }
    func start(_ request: MeetingStartRequest) async throws {}
    func stop() async -> MeetingResult { result }
    func cancel() async -> MeetingResult { result }
    func replay(_ request: MeetingReplayRequest) async throws -> MeetingResult { result }
}

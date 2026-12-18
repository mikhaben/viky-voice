import Foundation
import Testing
import VikyEngineCore
import VikyRust

@testable import VikyVoice

@MainActor
@Suite("Ending a meeting before its models are ready", .serialized, .timeLimit(.minutes(1)), IsolatedSettings())
struct MeetingAdmissionTests {
    enum Ending: CaseIterable, Sendable {
        case stop, cancel

        func end(_ session: any MeetingSessionProtocol) async -> MeetingResult {
            switch self {
            case .stop: await session.stop()
            case .cancel: await session.cancel()
            }
        }

        @MainActor
        func end(_ coordinator: MeetingCoordinator) async {
            switch self {
            case .stop: await coordinator.stop()
            case .cancel: await coordinator.cancel()
            }
        }
    }

    enum ReplayEnding: CaseIterable, Sendable { case stop, cancel, taskCancellation }

    @Test("a start still waiting for its models never captures after the meeting ends", arguments: Ending.allCases)
    func endedStartNeverCaptures(ending: Ending) async throws {
        let models = try HeldModels()
        let inputs = RecordingInputs()
        let session = models.session(around: inputs)
        try await models.holdLastModel()
        let starting = Task { try await session.start(request) }
        try await models.waitUntilFirstModelIsLeased()

        let result = await ending.end(session)
        #expect(result == MeetingResult(state: .cancelled, durationSeconds: 0, segments: []))
        try await models.waitUntilFirstModelIsFree()

        try await models.releaseLastModel()
        let failure = await #expect(throws: EngineFailure.self) { try await starting.value }
        #expect(failure.map { MeetingCoordinator.isStartCancelled($0) } == true)
        #expect(await inputs.admissions == 0)
        #expect(await inputs.commands == 0)
        #expect(await session.stop() == result)
        #expect(await session.cancel() == result)
        try await models.waitUntilEveryModelIsFree()
    }

    @Test("a command that arrives before the start refuses it", arguments: Ending.allCases)
    func commandBeforeStartRefusesIt(ending: Ending) async throws {
        let models = try HeldModels()
        let inputs = RecordingInputs()
        let session = models.session(around: inputs)

        #expect(await ending.end(session).state == .cancelled)
        let failure = await #expect(throws: EngineFailure.self) { try await session.start(request) }

        #expect(failure.map { MeetingCoordinator.isStartCancelled($0) } == true)
        #expect(await inputs.admissions == 0)
    }

    @Test(
        "an assembled meeting that ended before its start refuses the start",
        arguments: MeetingRuntime.allCases, Ending.allCases)
    func assembledMeetingRefusesALateStart(runtime: MeetingRuntime, ending: Ending) async throws {
        let snapshot = MeetingProviderSnapshot(
            speechProvider: .groq, model: "test-model", modelLabel: "Test", language: nil, vocabulary: [])
        let keychain = InMemoryKeychain()
        keychain.seed("test-key", account: STTProviderKind.groq.keychainAccount)
        let session = try Keychain.$backend.withValue(keychain) {
            try runtime.defaultAssembly.makeSession(snapshot, .systemDefault, nil)
        }

        #expect(await ending.end(session).state == .cancelled)
        let failure = await #expect(throws: EngineFailure.self) {
            try await session.start(
                MeetingStartRequest(systemAudioURL: request.systemAudioURL, archivesAudio: false))
        }

        #expect(failure?.code == "meeting-start-cancelled")
    }

    @Test("a start that fails frees its models and leaves the engine's result to Cancel")
    func failedStartFreesItsModels() async throws {
        let failure = EngineFailure(
            module: .audioInput, kind: .recoverable, code: "fixture-start-failed", message: "No input")
        let models = try HeldModels()
        let inputs = RecordingInputs(startFailure: failure)
        let session = models.session(around: inputs)

        await #expect(throws: failure) { try await session.start(request) }
        try await models.waitUntilEveryModelIsFree()

        _ = await session.cancel()
        #expect(await inputs.commands == 1)
    }

    @Test("a replay that finishes returns its own result and frees its models")
    func finishedReplayKeepsItsResult() async throws {
        let models = try HeldModels()
        let inputs = RecordingInputs()
        let session = models.session(around: inputs)
        let replay = try #require(MeetingReplayRequest(systemAudioURL: request.systemAudioURL))

        let result = try await session.replay(replay)
        try await models.waitUntilEveryModelIsFree()

        #expect(result.state == .completed)
        #expect(result.durationSeconds == RecordingInputs.capturedSeconds)
        #expect(await session.stop() == result)
        #expect(await inputs.admissions == 1)
        #expect(await inputs.commands == 0)
    }

    @Test("a command that overtakes an admitted start still ends its capture", arguments: Ending.allCases)
    func commandDuringHandoffEndsTheCapture(ending: Ending) async throws {
        let models = try HeldModels()
        let inputs = RecordingInputs(entersAfterFirstCommand: true)
        let session = models.session(around: inputs)
        let starting = Task { try await session.start(request) }
        while await !inputs.isWaitingToEnter { try await Task.sleep(for: .milliseconds(1)) }

        let result = await ending.end(session)
        try await starting.value

        #expect(result.state == (ending == .stop ? .completed : .cancelled))
        #expect(result.durationSeconds == RecordingInputs.capturedSeconds)
        #expect(await inputs.admissions == 1)
        #expect(await inputs.isCapturing == false)
        #expect(await session.stop() == result)
        try await models.waitUntilEveryModelIsFree()
    }

    @Test("a replay still waiting for its models never runs after it ends", arguments: ReplayEnding.allCases)
    func endedReplayNeverRuns(ending: ReplayEnding) async throws {
        let models = try HeldModels()
        let inputs = RecordingInputs()
        let session = models.session(around: inputs)
        let replay = try #require(MeetingReplayRequest(systemAudioURL: request.systemAudioURL))
        try await models.holdLastModel()
        let replaying = Task { try await session.replay(replay) }
        try await models.waitUntilFirstModelIsLeased()

        switch ending {
        case .stop: #expect(await session.stop().state == .cancelled)
        case .cancel: #expect(await session.cancel().state == .cancelled)
        case .taskCancellation: replaying.cancel()
        }
        try await models.releaseLastModel()

        if ending == .taskCancellation {
            await #expect(throws: CancellationError.self) { try await replaying.value }
        } else {
            #expect(try await replaying.value.state == .cancelled)
        }
        #expect(await inputs.admissions == 0)
        #expect(await session.stop().state == .cancelled)
        try await models.waitUntilEveryModelIsFree()
    }

    @Test("a meeting ended while its models load is saved once and frees capture", arguments: Ending.allCases)
    func endedMeetingIsSavedOnce(ending: Ending) async throws {
        let root = TestDataRoot.url.appending(path: "meeting-admission-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let models = try HeldModels()
        let inputs = RecordingInputs()
        let session = models.session(around: inputs)
        let appState = AppState()
        let store = MeetingStore(rootURL: root)
        let coordinator = makeTestMeetingCoordinator(root: root, appState: appState, store: store) { _, _, _ in
            session
        }
        var announced = 0
        coordinator.onMeetingStarted = { announced += 1 }
        try await models.holdLastModel()
        let starting = Task { await coordinator.startWithConsentForTesting() }
        try await models.waitUntilFirstModelIsLeased()

        await ending.end(coordinator)
        #expect(coordinator.activeEntry == nil)
        #expect(!appState.isMeetingCaptureLeased)
        let saved = try #require(store.entries.first)
        #expect(saved.state == .cancelled)

        try await models.releaseLastModel()
        await starting.value

        #expect(store.entries == [saved])
        #expect(coordinator.state == .cancelled)
        #expect(coordinator.lastError == nil)
        #expect(coordinator.canStartMeeting)
        #expect(announced == 0)
        #expect(await inputs.admissions == 0)
    }

    private var request: MeetingStartRequest {
        MeetingStartRequest(systemAudioURL: TestDataRoot.url.appending(path: "system.caf"))
    }
}

@MainActor
private final class HeldModels {
    private let coordinator: RustModelCoordinator
    private let first = ModelProvisioners.nemotronDiarizer()
    private let last = ModelProvisioners.diarizer()
    private let evictionBegan = SettlementLatch()
    private let evictionReleased = SettlementLatch()
    private var eviction: Task<Void, any Error>?

    init() throws {
        coordinator = try RustModelCoordinator()
        for route in [first, last] { try TestDataRoot.requireInside(route.directory) }
    }

    func session(around inputs: RecordingInputs) -> LeasedMeetingSession {
        LeasedMeetingSession(inputs, routes: [first, last], lifecycle: .rust(coordinator))
    }

    func holdLastModel() async throws {
        eviction = Task { [coordinator, last, evictionBegan, evictionReleased] in
            try await coordinator.unload(last.managed) {
                await evictionBegan.settle()
                await evictionReleased.wait()
            }
        }
        await evictionBegan.wait()
    }

    func releaseLastModel() async throws {
        evictionReleased.settle()
        try await eviction?.value
    }

    func waitUntilFirstModelIsLeased() async throws { try await wait(for: first, toBeLeased: true) }
    func waitUntilFirstModelIsFree() async throws { try await wait(for: first, toBeLeased: false) }
    func waitUntilEveryModelIsFree() async throws {
        for route in [first, last] { try await wait(for: route, toBeLeased: false) }
    }

    private func wait(for route: ModelProvisioners.Route, toBeLeased expected: Bool) async throws {
        while try await isLeased(route) != expected { try await Task.sleep(for: .milliseconds(1)) }
    }

    private func isLeased(_ route: ModelProvisioners.Route) async throws -> Bool {
        do throws(EngineFailure) {
            try await coordinator.unload(route.managed) {}
            return false
        } catch {
            guard error.code == "model-operation-in-use" else { throw error }
            return true
        }
    }
}

private actor RecordingInputs: MeetingSessionProtocol {
    static let capturedSeconds = 1.0

    private let entersAfterFirstCommand: Bool
    private let startFailure: EngineFailure?
    private var entry: CheckedContinuation<Void, Never>?
    private var settled: MeetingResult?
    private(set) var admissions = 0
    private(set) var commands = 0
    private(set) var isCapturing = false

    init(entersAfterFirstCommand: Bool = false, startFailure: EngineFailure? = nil) {
        self.entersAfterFirstCommand = entersAfterFirstCommand
        self.startFailure = startFailure
    }

    var isWaitingToEnter: Bool { entry != nil }

    func events() async -> AsyncStream<MeetingEvent> { AsyncStream { $0.finish() } }

    func start(_ request: MeetingStartRequest) async throws {
        if entersAfterFirstCommand { await withCheckedContinuation { entry = $0 } }
        if let startFailure { throw startFailure }
        admissions += 1
        isCapturing = true
    }

    func stop() async -> MeetingResult { end(as: .completed) }

    func cancel() async -> MeetingResult { end(as: .cancelled) }

    func replay(_ request: MeetingReplayRequest) async throws -> MeetingResult {
        admissions += 1
        return MeetingResult(state: .completed, durationSeconds: Self.capturedSeconds, segments: [])
    }

    private func end(as state: MeetingState) -> MeetingResult {
        commands += 1
        entry?.resume()
        entry = nil
        guard isCapturing else { return settled ?? MeetingResult(state: .idle, durationSeconds: 0, segments: []) }
        isCapturing = false
        let result = MeetingResult(state: state, durationSeconds: Self.capturedSeconds, segments: [])
        settled = result
        return result
    }
}

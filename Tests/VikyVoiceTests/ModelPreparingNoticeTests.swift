import Foundation
import Synchronization
import Testing
import VikyEngineCore

@testable import VikyVoice

@Suite("Local model preparing notice", .serialized, IsolatedSettings())
struct ModelPreparingNoticeTests {
    @MainActor
    @Test(
        "the notice follows the model load: raised past the delay, dropped when the load ends even with the warmup still queued"
    )
    func noticeEndsWithTheLoadNotTheWarmup() async throws {
        let scene = try PreparingScene()
        defer { scene.tearDown() }

        scene.prewarm()
        let first = try await scene.attempt(0)
        await scene.sleeper.waitForParked(1)
        #expect(scene.appState.sttModelPreparing == false)

        scene.sleeper.release(0)
        await waitUntil { scene.appState.sttModelPreparing }
        #expect(scene.appState.sttModelPreparing)

        first.load.open()
        await waitUntil { scene.appState.sttModelPreparing == false }
        #expect(scene.appState.sttModelPreparing == false)
        #expect(scene.appState.sttModelWarming)

        first.warmup.open()
        await waitUntil { scene.appState.sttModelWarming == false }
        #expect(scene.appState.sttModelPreparing == false)
    }

    @MainActor
    @Test("a load that ends before the delay raises no notice")
    func fastLoadStaysQuiet() async throws {
        let scene = try PreparingScene()
        defer { scene.tearDown() }

        scene.prewarm()
        let first = try await scene.attempt(0)
        await scene.sleeper.waitForParked(1)
        first.load.open()
        try await Task.sleep(for: .milliseconds(50))

        scene.sleeper.release(0)
        try await Task.sleep(for: .milliseconds(50))
        #expect(scene.appState.sttModelPreparing == false)
        #expect(scene.appState.sttModelWarming)
    }

    @MainActor
    @Test("switching to a cloud provider before the delay keeps the pending notice from rising")
    func cloudSwitchBeforeTheDelay() async throws {
        let scene = try PreparingScene()
        defer { scene.tearDown() }

        scene.prewarm()
        _ = try await scene.attempt(0)
        await scene.sleeper.waitForParked(1)

        scene.selectCloud()
        scene.sleeper.release(0)
        try await Task.sleep(for: .milliseconds(50))
        #expect(scene.appState.sttModelPreparing == false)
    }

    @MainActor
    @Test("switching to a cloud provider withdraws a notice already showing")
    func cloudSwitchAfterTheNoticeShows() async throws {
        let scene = try PreparingScene()
        defer { scene.tearDown() }

        scene.prewarm()
        _ = try await scene.attempt(0)
        await scene.sleeper.waitForParked(1)
        scene.sleeper.release(0)
        await waitUntil { scene.appState.sttModelPreparing }

        scene.selectCloud()
        #expect(scene.appState.sttModelPreparing == false)
    }

    @MainActor
    @Test("switching to another local model withdraws the old notice; the new model earns its own")
    func localSwitchWithdrawsThenReRaises() async throws {
        let scene = try PreparingScene()
        defer { scene.tearDown() }

        scene.prewarm()
        _ = try await scene.attempt(0)
        await scene.sleeper.waitForParked(1)
        scene.sleeper.release(0)
        await waitUntil { scene.appState.sttModelPreparing }

        scene.select(scene.modelB)
        #expect(scene.appState.sttModelPreparing == false)
        let second = try await scene.attempt(1)
        #expect(second.model == scene.modelB)
        await scene.sleeper.waitForParked(2)
        #expect(scene.appState.sttModelPreparing == false)

        scene.sleeper.release(1)
        await waitUntil { scene.appState.sttModelPreparing }
        #expect(scene.appState.sttModelPreparing)
        second.load.open()
        await waitUntil { scene.appState.sttModelPreparing == false }
        #expect(scene.appState.sttModelPreparing == false)
    }

    @MainActor
    @Test("after A → B → A, the first A finishing leaves the newer A's latch and notice alone")
    func supersededSameModelWarmCannotClearTheNewerOne() async throws {
        let scene = try PreparingScene()
        defer { scene.tearDown() }

        scene.prewarm()
        let oldA = try await scene.attempt(0)
        scene.select(scene.modelB)
        _ = try await scene.attempt(1)
        scene.select(scene.modelA)
        let newA = try await scene.attempt(2)
        #expect(newA.model == scene.modelA)
        await scene.sleeper.waitForParked(3)

        oldA.load.open()
        oldA.warmup.open()
        try await Task.sleep(for: .milliseconds(50))
        #expect(scene.appState.sttModelWarming)

        scene.sleeper.release(0)
        scene.sleeper.release(2)
        await waitUntil { scene.appState.sttModelPreparing }
        #expect(scene.appState.sttModelPreparing)

        newA.load.open()
        await waitUntil { scene.appState.sttModelPreparing == false }
        #expect(scene.appState.sttModelPreparing == false)
    }

    @MainActor
    @Test("returning to the model whose load is still past the delay brings its notice straight back")
    func returnAfterACloudDetourWhileTheLoadIsSlow() async throws {
        let scene = try PreparingScene()
        defer { scene.tearDown() }

        scene.prewarm()
        let first = try await scene.attempt(0)
        await scene.sleeper.waitForParked(1)
        scene.sleeper.release(0)
        await waitUntil { scene.appState.sttModelPreparing }

        scene.selectCloud()
        #expect(scene.appState.sttModelPreparing == false)
        scene.select(scene.modelA)
        #expect(scene.appState.sttModelPreparing)
        #expect(scene.engines.made.count == 1)

        first.load.open()
        await waitUntil { scene.appState.sttModelPreparing == false }
        #expect(scene.appState.sttModelPreparing == false)
    }

    @MainActor
    @Test("a cloud detour before the delay still lets the returning model's notice rise")
    func returnAfterACloudDetourBeforeTheDelay() async throws {
        let scene = try PreparingScene()
        defer { scene.tearDown() }

        scene.prewarm()
        let first = try await scene.attempt(0)
        await scene.sleeper.waitForParked(1)

        scene.selectCloud()
        scene.select(scene.modelA)
        #expect(scene.engines.made.count == 1)
        scene.sleeper.release(0)
        await waitUntil { scene.appState.sttModelPreparing }
        #expect(scene.appState.sttModelPreparing)

        first.load.open()
        await waitUntil { scene.appState.sttModelPreparing == false }
        #expect(scene.appState.sttModelPreparing == false)
    }

    @MainActor
    @Test("a superseded load going slow after the newer one keeps the newer model's notice on return")
    func olderSlowLoadCannotHideTheNewerOnesNotice() async throws {
        let scene = try PreparingScene()
        defer { scene.tearDown() }

        scene.prewarm()
        _ = try await scene.attempt(0)
        scene.select(scene.modelB)
        let second = try await scene.attempt(1)
        await scene.sleeper.waitForParked(2)
        scene.sleeper.release(1)
        await waitUntil { scene.appState.sttModelPreparing }
        scene.sleeper.release(0)
        try await Task.sleep(for: .milliseconds(50))

        scene.selectCloud()
        #expect(scene.appState.sttModelPreparing == false)
        scene.select(scene.modelB)
        #expect(scene.appState.sttModelPreparing)

        second.load.open()
        await waitUntil { scene.appState.sttModelPreparing == false }
        #expect(scene.appState.sttModelPreparing == false)
    }

    @MainActor
    @Test("a load that fails or is cancelled drops the notice")
    func failedLoadDropsTheNotice() async throws {
        let scene = try PreparingScene()
        defer { scene.tearDown() }

        scene.prewarm()
        let first = try await scene.attempt(0)
        await scene.sleeper.waitForParked(1)
        scene.sleeper.release(0)
        await waitUntil { scene.appState.sttModelPreparing }

        first.load.fail()
        await waitUntil { scene.appState.sttModelWarming == false }
        #expect(scene.appState.sttModelPreparing == false)
    }

    @MainActor
    private func waitUntil(_ condition: () -> Bool) async {
        let clock = ContinuousClock()
        let limit = clock.now.advanced(by: .seconds(2))
        while !condition(), clock.now < limit {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }
}

@MainActor
private struct PreparingScene {
    let appState: AppState
    let modelA: String
    let modelB: String
    let sleeper = NoticeSleeper()
    let engines = EngineLedger()
    private let fixture = IsolatedStore()
    private let folders: [URL]

    init() throws {
        let whisper = LocalModelStore.models.filter { LocalModelStore.engine(for: $0.id) == .whisperKit }
        try #require(whisper.count >= 2)
        modelA = whisper[0].id
        modelB = whisper[1].id
        folders = [modelA, modelB].map { LocalModelStore.modelFolderURL(for: $0) }
        for folder in folders { try TestDataRoot.requireInside(folder) }
        for folder in folders {
            for bundle in ["MelSpectrogram", "AudioEncoder", "TextDecoder"] {
                try FileManager.default.createDirectory(
                    at: folder.appending(path: "\(bundle).mlmodelc"), withIntermediateDirectories: true)
            }
        }
        let sleeper = sleeper
        let engines = engines
        appState = AppState(
            playSystemSound: { _ in },
            makeSTTEngine: { engines.make(model: $0.model) },
            preparingNoticeSleep: { try await sleeper.sleep($0) },
            store: fixture.store)
    }

    func attempt(_ index: Int) async throws -> GatedLoadingEngine {
        let clock = ContinuousClock()
        let limit = clock.now.advanced(by: .seconds(2))
        while engines.made.count <= index, clock.now < limit {
            try await Task.sleep(for: .milliseconds(5))
        }
        return try #require(engines.made.count > index ? engines.made[index] : nil)
    }

    func prewarm() {
        withSelectionWindow {
            $0.set(STTProviderKind.local.rawValue, for: SettingsKeys.sttProvider)
            $0.set(modelA, for: SettingsKeys.sttModel)
            appState.prewarmLocalModelIfNeeded()
        }
    }

    func selectCloud() {
        withSelectionWindow { _ in
            _ = appState.commitTranscriptionSelection(provider: .custom, model: "test-model")
        }
    }

    func select(_ model: String) {
        withSelectionWindow { _ in
            _ = appState.commitTranscriptionSelection(provider: .local, model: model)
        }
    }

    private func withSelectionWindow(_ body: (SettingsScratch) -> Void) {
        let scratch = SettingsScratch()
        for key in [SettingsKeys.sttProvider, SettingsKeys.sttModel, SettingsKeys.customModelID] {
            scratch.capture(key)
        }
        body(scratch)
        scratch.restore()
    }

    func tearDown() {
        for engine in engines.made {
            engine.load.open()
            engine.warmup.open()
        }
        sleeper.cancelAll()
        for folder in folders { try? FileManager.default.removeItem(at: folder) }
        fixture.removeFiles()
    }
}

@MainActor
private final class EngineLedger {
    private(set) var made: [GatedLoadingEngine] = []

    func make(model: String) -> GatedLoadingEngine {
        let engine = GatedLoadingEngine(model: model)
        made.append(engine)
        return engine
    }
}

@MainActor
private final class NoticeSleeper {
    private var waiters: [Int: CheckedContinuation<Void, any Error>] = [:]
    private var calls = 0
    var parked: Int { waiters.count }

    func sleep(_ duration: Duration) async throws {
        #expect(duration == ModelPreparingNotice.delay)
        let index = calls
        calls += 1
        try await withCheckedThrowingContinuation { waiters[index] = $0 }
    }

    func waitForParked(_ count: Int) async {
        let clock = ContinuousClock()
        let limit = clock.now.advanced(by: .seconds(2))
        while calls < count, clock.now < limit {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(calls >= count)
    }

    func release(_ index: Int) {
        waiters.removeValue(forKey: index)?.resume()
    }

    func cancelAll() {
        for waiter in waiters.values { waiter.resume(throwing: CancellationError()) }
        waiters.removeAll()
    }
}

private final class Gate: Sendable {
    private struct State {
        var outcome: Bool?
        var waiters: [CheckedContinuation<Bool, Never>] = []
    }

    private let state = Mutex(State())

    func open() { finish(passed: true) }

    func fail() { finish(passed: false) }

    func pass() async -> Bool {
        await withCheckedContinuation { continuation in
            let settled = state.withLock { state -> Bool? in
                if let outcome = state.outcome { return outcome }
                state.waiters.append(continuation)
                return nil
            }
            if let settled { continuation.resume(returning: settled) }
        }
    }

    private func finish(passed: Bool) {
        let waiters = state.withLock { state -> [CheckedContinuation<Bool, Never>] in
            guard state.outcome == nil else { return [] }
            state.outcome = passed
            let waiters = state.waiters
            state.waiters = []
            return waiters
        }
        for waiter in waiters { waiter.resume(returning: passed) }
    }
}

private struct GatedLoadingEngine: STTEngine, LocalModelLoading {
    let model: String
    let load = Gate()
    let warmup = Gate()
    let id = ModuleID(rawValue: "gated-loading-stt")
    let capabilities = STTCapabilities(streaming: false, wantsSampleRate: 16_000)

    func isAvailable() async -> Bool { true }

    func loadModel() async throws(EngineFailure) {
        guard await load.pass() else {
            throw EngineFailure(module: .stt, kind: .recoverable, code: "stt-cancelled", message: "load cancelled")
        }
    }

    func prepare() async throws(EngineFailure) {
        try await loadModel()
        _ = await warmup.pass()
    }

    func transcribe(_ audio: STTAudioSource) -> AsyncThrowingStream<STTResult, Error> {
        AsyncThrowingStream { $0.finish() }
    }
}

import Foundation
import MCP
import Testing
import VikyEngineCore

@testable import VikyVoice

/// The route in the ordered tail: a take that settles while a client holds the route is handed to it
/// and never pasted, and the same take still lands in history.
@Suite("Dictation route delivery", .serialized, IsolatedSettings())
struct DictationRouteDeliveryTests {
    @MainActor
    @Test("an approved MCP client receives a take from the injected Rust capture and can release the route")
    func rustCaptureReachesMCP() async throws {
        let defaults = SettingsPreferences.defaults
        defaults.set(false, forKey: SettingsKeys.mcpServerEnabled)
        defaults.set(true, forKey: SettingsKeys.mcpToolsDictation)
        let host = try await DictationHost(
            .rust, stt: GatedStreamingSTT([ScriptedTranscription(finalText: "hello from Rust")]),
            claimRoute: false)
        defer { host.tearDown() }
        let server = MCPServerController(approvalTimeout: .seconds(10))
        server.configure(appState: host.appState)
        defer { server.denyPending() }
        let registry = server.makeRegistry(defaults: defaults)

        let claim = Task { try await registry.call(name: "claim_dictation", args: [:]) }
        try #require(await pollUntil { server.pendingApproval != nil })
        #expect(host.router.isRouting == false)
        let approval = try #require(server.pendingApproval)
        server.approve(approval.id)
        let claimed = try await claim.value
        try #require(claimed.isError != true)
        try #require(host.router.isRouting)

        let takeID = try await host.start()
        await host.speak()
        let poll = Task { try await registry.call(name: "next_dictation", args: [:]) }
        let isWaiting = await pollUntil { host.router.isWaiting }
        await host.stop(takeID)
        await host.settle()
        try #require(isWaiting)

        let reply = try await poll.value
        try #require(reply.isError != true)
        guard case .text(let body, _, _) = try #require(reply.content.first) else {
            throw CocoaError(.coderInvalidValue)
        }
        let delivered = try JSONDecoder().decode(DeliveredDictation.self, from: Data(body.utf8))
        let saved = try #require(host.history.first)
        #expect(host.history.count == 1)
        #expect(delivered.status == "take")
        #expect(delivered.take.text == "hello from Rust")
        #expect(delivered.take.id == saved.id)

        let released = try await registry.call(name: "release_dictation", args: [:])
        #expect(released.isError != true)
        #expect(host.router.isRouting == false)
        #expect(server.pendingApproval == nil)
    }

    @MainActor
    @Test("MCP shutdown wakes the injected router's poll and clears its lease")
    func shutdownReleasesInjectedRoute() async {
        SettingsPreferences.defaults.set(false, forKey: SettingsKeys.mcpServerEnabled)
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let router = DictationRouter()
        let appState = AppState(dictationRouter: router, store: fixture.store, speech: SpeechCoordinator())
        await appState.store.whenLoaded()
        let server = MCPServerController()
        server.configure(appState: appState)
        router.claim(clientLabel: "test client", leaseSeconds: DictationRouter.leaseDefaultSeconds)
        async let poll = router.next(timeoutSeconds: DictationRouter.pollDefaultSeconds)
        #expect(await pollUntil { router.isWaiting })

        await server.shutdown()

        #expect(router.isWaiting == false)
        #expect(router.isRouting == false)
        router.release(reason: .released)
        #expect(await poll == .timedOut)
    }

    @MainActor
    @Test("approval from a retired MCP registry cannot claim the app route")
    func retiredRegistryCannotClaim() async throws {
        let defaults = SettingsPreferences.defaults
        defaults.set(false, forKey: SettingsKeys.mcpServerEnabled)
        defaults.set(true, forKey: SettingsKeys.mcpToolsDictation)
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let router = DictationRouter()
        defer { router.release(reason: .released) }
        let appState = AppState(dictationRouter: router, store: fixture.store, speech: SpeechCoordinator())
        await appState.store.whenLoaded()
        let server = MCPServerController(approvalTimeout: .seconds(10))
        server.configure(appState: appState)
        let retired = server.makeRegistry(defaults: defaults)
        await server.shutdown()
        defer { server.denyPending() }

        let claim = Task { try await retired.call(name: "claim_dictation", args: [:]) }
        try #require(await pollUntil { server.pendingApproval != nil })
        let approval = try #require(server.pendingApproval)
        server.approve(approval.id)
        let result = try await claim.value

        #expect(result.isError == true)
        #expect(router.isRouting == false)
    }

    private struct DeliveredDictation: Decodable {
        struct Take: Decodable {
            let id: UUID
            let text: String
        }

        let status: String
        let take: Take
    }

    @MainActor
    @Test("a take that settles while the route is held goes to the client, not the paste path")
    func routedTakeGoesToTheClient() async {
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let settings = SettingsScratch()
        defer { settings.restore() }
        configureSettings(settings)

        let router = DictationRouter()
        router.claim(clientLabel: "test client", leaseSeconds: DictationRouter.leaseDefaultSeconds)
        let session = RouteDictationSession()
        let appState = makeAppState(session: session, router: router, store: fixture.store)
        await appState.store.whenLoaded()
        let before = appState.store.recordings.count

        await completeTake(appState, session: session, until: { appState.store.recordings.count > before })

        #expect(router.queued.count == 1)
        // No preset runs here, so the final text is the transcript itself.
        #expect(router.queued.first?.text == "hello")
        // The routed take is the persisted take: one recording, and the client's id is the history
        // id it can pass to `get_recording`.
        #expect(appState.store.recordings.count == before + 1)
        #expect(router.queued.first?.id == appState.store.recordings[0].id)
        #expect(appState.store.recordings[0].errorMessage == nil)
    }

    @MainActor
    @Test("with no holder the take is delivered normally and the router stays empty")
    func unroutedTakeIsDeliveredNormally() async {
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let settings = SettingsScratch()
        defer { settings.restore() }
        configureSettings(settings)

        let router = DictationRouter()
        let session = RouteDictationSession()
        let appState = makeAppState(session: session, router: router, store: fixture.store)
        await appState.store.whenLoaded()
        let before = appState.store.recordings.count

        await completeTake(appState, session: session, until: { appState.store.recordings.count > before })

        // Nothing claimed the route, so the take must not have been swallowed by it.
        #expect(router.queued.isEmpty)
        #expect(router.isRouting == false)
        #expect(appState.store.recordings.count == before + 1)
        #expect(appState.store.recordings[0].transcript == "hello")
    }

    @MainActor
    private func configureSettings(_ settings: SettingsScratch) {
        settings.useStubTranscriptionProvider()
        // Delivery writes nothing and posts no keystroke from the test runner.
        settings.set(false, for: SettingsKeys.copyToClipboard)
        settings.set(false, for: SettingsKeys.pasteAtCursor)
    }

    @MainActor
    private func makeAppState(
        session: RouteDictationSession, router: DictationRouter, store: Store
    ) -> AppState {
        AppState(
            makeDictationSession: { _ in session },
            writeTakeAudio: { _, url in
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data([0x06]).write(to: url)
            },
            // Silent whatever the shared `soundsEnabled` happens to be while suites run in parallel.
            playSystemSound: { _ in },
            dictationRouter: router,
            store: store)
    }

    /// Records a take end to end: start, hand off, transcript, then yield until the tail has settled.
    @MainActor
    private func completeTake(
        _ appState: AppState, session: RouteDictationSession, until settled: () -> Bool
    ) async {
        appState.startRecording()
        for _ in 0..<20 { await Task.yield() }
        appState.beginDeliveryForTesting()
        for _ in 0..<20 { await Task.yield() }
        session.emitCompleted("hello")
        for _ in 0..<200 {
            await Task.yield()
            if settled() { break }
        }
        // The router hand-off runs in the same tail as the persist; give it a few more turns so the
        // assertions read a settled take, not a half-run one.
        for _ in 0..<20 { await Task.yield() }
    }
}

/// A session that accepts a turn, answers a stop with the transcribing state, and emits its terminal
/// transcript on demand — enough for a take to reach the ordered tail without a real engine.
@MainActor
final class RouteDictationSession: DictationSessionProtocol {
    let events: AsyncStream<EngineEvent>
    let resolvedInputDeviceUID: String? = nil
    private let continuation: AsyncStream<EngineEvent>.Continuation
    private let samples = [Float](repeating: 0.25, count: 16_000)

    init() {
        let (events, continuation) = AsyncStream<EngineEvent>.makeStream()
        self.events = events
        self.continuation = continuation
    }

    func send(_ command: EngineCommand) async {
        switch command {
        case .startTurn:
            continuation.yield(.turnStarted(turn: 1, origin: .human))
        case .stopTurn:
            continuation.yield(.sessionState(.transcribing))
        case .cancelTurn(let reason):
            continuation.yield(.turnCancelled(turn: 1, reason: reason, verdict: nil))
        default:
            break
        }
    }

    func emitCompleted(_ text: String) {
        continuation.yield(
            .turnCompleted(
                turn: 1, transcript: STTResult(text: text, state: .final), timing: TurnTiming()))
    }

    func takeAudio(for turn: TurnID) async -> [Float]? { samples }

    func shutdown() async { continuation.finish() }
}

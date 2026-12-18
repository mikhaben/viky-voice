import Foundation
import Testing
import VikyEngineCore

@testable import VikyVoice

@Suite("Delivery origin capture", .serialized, IsolatedSettings())
struct DeliveryOriginCaptureTests {
    @MainActor
    @Test("the origin is read at record start, not at hand-off")
    func originIsReadAtRecordStart() async {
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let settings = SettingsScratch()
        defer { settings.restore() }
        settings.useStubTranscriptionProvider()
        settings.set(true, for: SettingsKeys.pasteIntoOriginApp)

        let session = CancellableDictationSession()
        let probe = OriginProbe(origin: DeliveryOrigin(pid: 4242, name: "Origin"))
        let appState = makeAppState(session: session, probe: probe, store: fixture.store)
        await appState.store.whenLoaded()

        appState.startRecording()
        for _ in 0..<20 { await Task.yield() }
        // The user switches apps mid-take: reading the origin at hand-off instead of at start would
        // pick this one up and paste into the app they moved to, which is the bug the feature exists
        // to fix.
        probe.origin = DeliveryOrigin(pid: 99, name: "Elsewhere")
        // Read before yielding: `beginDelivery` binds the job synchronously, and the job is released
        // again as soon as the take settles.
        appState.beginDeliveryForTesting()

        #expect(appState.capturingJobDeliveryOriginForTesting() == DeliveryOrigin(pid: 4242, name: "Origin"))

        await appState.cancelActiveTake()
        for _ in 0..<50 { await Task.yield() }
    }

    @MainActor
    @Test("with the setting off the origin is never read and no origin travels")
    func settingOffSkipsTheCapture() async {
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let settings = SettingsScratch()
        defer { settings.restore() }
        settings.useStubTranscriptionProvider()
        settings.set(false, for: SettingsKeys.pasteIntoOriginApp)

        let session = CancellableDictationSession()
        let probe = OriginProbe(origin: DeliveryOrigin(pid: 4242, name: "Origin"))
        let appState = makeAppState(session: session, probe: probe, store: fixture.store)
        await appState.store.whenLoaded()

        appState.startRecording()
        for _ in 0..<20 { await Task.yield() }
        appState.beginDeliveryForTesting()

        #expect(probe.calls == 0)
        #expect(appState.capturingJobDeliveryOriginForTesting() == nil)

        await appState.cancelActiveTake()
        for _ in 0..<50 { await Task.yield() }
    }

    @MainActor
    @Test("a cancelled take's origin does not carry into the next take")
    func cancelledTakeDoesNotLeakItsOrigin() async {
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let settings = SettingsScratch()
        defer { settings.restore() }
        settings.useStubTranscriptionProvider()
        settings.set(true, for: SettingsKeys.pasteIntoOriginApp)

        let session = CancellableDictationSession()
        let probe = OriginProbe(origin: DeliveryOrigin(pid: 4242, name: "Origin"))
        let appState = makeAppState(session: session, probe: probe, store: fixture.store)
        await appState.store.whenLoaded()

        appState.startRecording()
        for _ in 0..<20 { await Task.yield() }
        await appState.cancelActiveTake()
        for _ in 0..<50 { await Task.yield() }

        settings.set(false, for: SettingsKeys.pasteIntoOriginApp)
        appState.startRecording()
        for _ in 0..<20 { await Task.yield() }
        appState.beginDeliveryForTesting()

        // Exactly one read: the first take asked the seam, the second (setting off) must not have.
        // Pinning the count proves the second take reached the capture line at all, which is what
        // makes the nil below a cleared origin rather than a take that never bound a job.
        #expect(probe.calls == 1)
        #expect(appState.capturingJobDeliveryOriginForTesting() == nil)

        await appState.cancelActiveTake()
        for _ in 0..<50 { await Task.yield() }
    }

    @MainActor
    private func makeAppState(
        session: CancellableDictationSession, probe: OriginProbe, store: Store
    ) -> AppState {
        AppState(
            makeDictationSession: { _ in session },
            writeTakeAudio: { _, url in
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data([0x05]).write(to: url)
            },
            captureDeliveryOrigin: { probe.capture() },
            store: store)
    }
}

/// The origin the injected seam hands back, plus a count of how often it was asked — the setting-off
/// test proves the read never happens, which a nil return alone would not distinguish from a read
/// that found nothing.
@MainActor
private final class OriginProbe {
    var origin: DeliveryOrigin?
    private(set) var calls = 0

    init(origin: DeliveryOrigin?) {
        self.origin = origin
    }

    func capture() -> DeliveryOrigin? {
        calls += 1
        return origin
    }
}

/// A session that accepts a turn and answers a cancel with its terminal event, so a test can end a
/// take without waiting out the ten-second terminal watchdog.
private final class CancellableDictationSession: DictationSessionProtocol {
    let events: AsyncStream<EngineEvent>
    let resolvedInputDeviceUID: String? = nil
    private let continuation: AsyncStream<EngineEvent>.Continuation

    init() {
        let (events, continuation) = AsyncStream<EngineEvent>.makeStream()
        self.events = events
        self.continuation = continuation
    }

    func send(_ command: EngineCommand) async {
        switch command {
        case .startTurn:
            continuation.yield(.turnStarted(turn: 1, origin: .human))
        case .cancelTurn(let reason):
            continuation.yield(.turnCancelled(turn: 1, reason: reason, verdict: nil))
        case .stopTurn:
            continuation.yield(.sessionState(.transcribing))
        default:
            break
        }
    }

    func takeAudio(for turn: TurnID) async -> [Float]? { nil }

    func shutdown() async { continuation.finish() }
}

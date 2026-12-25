import Foundation
import Synchronization
import Testing
import VikyEngineCore

@testable import VikyVoice

@Suite("Live take lifecycle", .serialized, IsolatedSettings())
struct LiveTakeTests {
    @MainActor
    @Test("a delayed start cue uses the verified output at most once", arguments: [true, false])
    func bluetoothStartCue(safeOutput: Bool) {
        let press = ContinuousClock.now
        let live = readinessTake(pressedAt: press)
        var playback: [String] = []
        func play(at now: ContinuousClock.Instant, output: String?) {
            live.playStartCue(
                "configured", at: now, playOrdinary: { playback.append($0) },
                headphoneOutput: { output }, playOnHeadphones: { playback.append("\($0)@\($1)") })
        }

        live.hear(rms: 0.00005)
        live.markStartAccepted()
        play(at: press + .milliseconds(500), output: "headphones")
        #expect(playback.isEmpty)
        #expect(live.finishOpening(boundUID: "actual") { _ in .bluetooth } == nil)
        #expect(live.startupHearing == .settlingNoise)
        live.hear(rms: 0.003)
        #expect(live.startupHearing == .sound)
        play(at: press + .milliseconds(1_600), output: safeOutput ? "headphones" : nil)
        play(at: press + .milliseconds(1_700), output: "headphones")
        #expect(playback == (safeOutput ? ["configured@headphones"] : []))
    }

    @MainActor
    @Test(
        "non-Bluetooth signal can arrive before binding, with a cue only on a verified route",
        arguments: [CaptureCueRoute.ordinary, .unverified])
    func nonBluetoothStartCue(route: CaptureCueRoute) {
        let press = ContinuousClock.now
        let live = readinessTake(pressedAt: press)
        live.hear(rms: 0.00005)
        live.markStartAccepted()
        #expect(live.startupHearing == .nothing)
        #expect(live.finishOpening(boundUID: "wired") { _ in route } == nil)
        #expect(live.startupHearing == .sound)
        var played: [String] = []
        live.playStartCue("configured", at: press + .milliseconds(100), playOrdinary: { played.append($0) })
        #expect(played == (route == .ordinary ? ["configured"] : []))
    }

    @MainActor
    @Test(
        "an opening loss, timeout, pause, mute or terminal event suppresses a late cue",
        arguments: ["disconnect", "timeout", "pause", "mute", "terminal"])
    func lateStartCue(interruption: String) {
        let press = ContinuousClock.now
        let live = readinessTake(pressedAt: press)
        live.markStartAccepted()
        if interruption == "disconnect" {
            let loss = CaptureDeviceLoss(deviceUID: "actual", takeID: live.trace.id)
            #expect(live.holdWhileOpening(loss))
            #expect(live.finishOpening(boundUID: "actual") { _ in .bluetooth } != nil)
        } else {
            #expect(live.finishOpening(boundUID: "actual") { _ in .bluetooth } == nil)
        }
        if interruption == "pause" { #expect(live.setPaused(true)) }
        if interruption == "mute" { #expect(live.setMicMuted(true)) }
        if interruption == "terminal" { #expect(live.beginTerminal()) }
        live.hear(rms: 0.003)
        if interruption == "pause" || interruption == "mute" || interruption == "terminal" {
            #expect(live.startupHearing == .nothing)
        }
        if interruption == "pause" { #expect(live.setPaused(false)) }
        if interruption == "mute" { #expect(live.setMicMuted(false)) }
        live.hear(rms: 0.003)
        let elapsed: Duration = interruption == "timeout" ? .seconds(3) : .seconds(1)
        var played = false
        live.playStartCue(
            "configured", at: press + elapsed, playOrdinary: { _ in played = true },
            headphoneOutput: { "headphones" }, playOnHeadphones: { _, _ in played = true })
        #expect(!played)
    }

    @MainActor
    private func readinessTake(pressedAt: ContinuousClock.Instant) -> LiveTake {
        LiveTake(
            session: PassiveDictationSession(),
            config: DictationConfig(provider: .custom, model: "test"),
            trace: TakeTrace(id: UUID(), generation: 1, pressedAt: pressedAt),
            destinationURL: URL(fileURLWithPath: "/tmp/readiness-test.m4a"))
    }

    @MainActor
    @Test("terminal resolution wakes every waiter and a nil deadline arms no watchdog")
    func terminalResolutionHasMultipleWaiters() async {
        let live = LiveTake(
            session: PassiveDictationSession(),
            config: DictationConfig(provider: .custom, model: "test"),
            trace: TakeTrace(id: UUID(), generation: 1),
            destinationURL: URL(fileURLWithPath: "/tmp/live-take-test.m4a"))
        let first = Task { await live.waitForTerminal(deadline: nil) }
        let second = Task { await live.waitForTerminal(deadline: nil) }
        await Task.yield()

        #expect(live.terminalWatchdogArmedForTesting == false)
        live.resolve(
            LiveTakeResult(
                event: .failed(
                    EngineFailure(
                        module: .audioInput,
                        kind: .recoverable,
                        code: "test-terminal",
                        message: "test")),
                audioFileURL: nil,
                audioError: nil,
                sampleCount: 7))

        let firstResult = await first.value
        let secondResult = await second.value
        #expect(firstResult.sampleCount == 7)
        #expect(secondResult.sampleCount == 7)
        #expect(live.terminalWatchdogArmedForTesting == false)
    }

    @MainActor
    @Test("voice samples cannot be handed to the dictation delivery path")
    func voiceSampleDeliveryGuard() async {
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let session = VoiceSampleSession()
        let appState = AppState(makeDictationSession: { _ in session }, store: fixture.store)
        #expect(await appState.startVoiceSample())

        appState.beginDeliveryForTesting()
        #expect(appState.captureState == .recording)
        #expect(
            session.commands.contains { command in
                if case .stopTurn = command { return true }
                return false
            } == false)

        _ = await appState.finishVoiceSample()
    }

    /// A session that never reaches a terminal left the app in `.recording` with a dead hotkey.
    /// The shutdown here never returns until the test releases it, so a fix that awaited it
    /// inline would leave the job unsettled.
    @MainActor
    @Test("a take whose terminal wait times out frees capture and does not wait on shutdown")
    func timedOutTakeFreesCapture() async {
        defer { WidgetCardCenter.shared.clearOnPreflightPass() }
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let settings = SettingsScratch()
        defer { settings.restore() }
        settings.useStubTranscriptionProvider()

        let session = WedgedDictationSession()
        let appState = AppState(
            makeDictationSession: { _ in session },
            playSystemSound: { _ in },
            terminalDeadline: { _, _ in .milliseconds(200) },
            store: fixture.store)
        await appState.store.whenLoaded()

        appState.startRecording()
        for _ in 0..<50 where appState.microphoneState != .ready { await Task.yield() }
        appState.beginDeliveryForTesting()
        #expect(appState.captureState == .recording)

        let clock = ContinuousClock()
        let limit = clock.now.advanced(by: .seconds(5))
        while appState.captureState == .recording || appState.status != .idle, clock.now < limit {
            try? await Task.sleep(for: .milliseconds(20))
        }

        #expect(appState.captureState == .idle)
        #expect(appState.status == .idle)
        #expect(session.shutdownRequested)
        session.releaseShutdown()
    }

    @MainActor
    @Test(
        "a voice sample records through the real assembly without STT settings, keys or a settings load",
        arguments: DictationRuntime.allCases)
    func voiceSampleAssemblesCaptureOnly(runtime: DictationRuntime) async throws {
        TestDataRoot.activate()
        let settingsGate = SettlementLatch()
        defer { settingsGate.settle() }
        let store = Store(
            loadSettings: {
                await settingsGate.wait()
                return ([], [])
            },
            loadHistory: { [] })
        let settings = SettingsScratch()
        defer { settings.restore() }
        settings.set(STTProviderKind.custom.rawValue, for: SettingsKeys.sttProvider)
        settings.set("not a url", for: SettingsKeys.customBaseURL)
        settings.set("", for: SettingsKeys.customModelID)
        let keychain = InMemoryKeychain()
        let probe = AssemblyProbe()
        let microphone = ScriptedMicrophone()
        let assembly = try microphone.assembly(runtime, probe: probe, makeSTT: runtime.makeProviderSTT)
        let written = Mutex<[Int]>([])

        let sample: URL? = await Keychain.$backend.withValue(keychain) {
            let appState = AppState(
                makeDictationSession: { try await DictationSessionFactory.make($0, assembly: assembly) },
                writeTakeAudio: { samples, url in
                    written.withLock { $0.append(samples.count) }
                    try FileManager.default.createDirectory(
                        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try Data([0x01]).write(to: url)
                },
                playSystemSound: { _ in },
                store: store)
            #expect(await appState.startVoiceSample())
            #expect(appState.microphoneState == .ready)
            #expect(microphone.deliver(Array(repeating: 0.25, count: 48_000)))
            #expect(await pollUntil { appState.currentMicrophoneLevelDB > -100 })
            let url = await appState.finishVoiceSample()
            #expect(appState.store.recordings.isEmpty)
            #expect(appState.captureState == .idle)
            return url
        }
        defer {
            if let sample { try? FileManager.default.removeItem(at: sample) }
        }

        #expect(sample != nil)
        #expect(microphone.isOpen == false)
        #expect(written.withLock { $0 } == [48_000])
        #expect(probe.sttBuilds == 0)
        #expect(keychain.calls.isEmpty)
        #expect(settingsGate.isSettled == false)
    }

    @MainActor
    @Test("a voice sample snapshot carries no vocabulary, route facts or model lookup")
    func voiceSampleSnapshotIsCaptureOnly() {
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let settings = SettingsScratch()
        defer { settings.restore() }
        settings.set(STTProviderKind.local.rawValue, for: SettingsKeys.sttProvider)
        let appState = AppState(store: fixture.store)
        let snippets = [Snippet(triggers: ["acme"], expansion: "Acme Corporation")]

        let sample = appState.dictationConfig(snippets: snippets, voiceSample: true)
        let dictation = appState.dictationConfig(snippets: snippets)

        #expect(sample.intent == .voiceSample)
        #expect(sample.hints.terms.isEmpty)
        #expect(sample.localModelDirectory == nil)
        #expect(sample.localModelIsDownloaded == false)
        #expect(sample.policy.minTakeSeconds == 0)
        #expect(sample.policy.retainTakeAudio)
        #expect(dictation.intent == .dictation)
        #expect(dictation.hints.terms.contains("acme"))
    }

    enum UnusableRoute: CaseIterable {
        case missingLocalModel
        case invalidCustomEndpoint

        func config(_ intent: CaptureIntent) -> DictationConfig {
            switch self {
            case .missingLocalModel:
                DictationConfig(provider: .local, model: "model-that-is-not-installed", intent: intent)
            case .invalidCustomEndpoint:
                DictationConfig(
                    provider: .custom, model: "m", customBaseURL: "not a url", customModelID: "m", intent: intent)
            }
        }

        var rejection: String {
            switch self {
            case .missingLocalModel: ConfigurationError.localModelNotDownloaded.localizedDescription
            case .invalidCustomEndpoint: ConfigurationError.invalidCustomBaseURL.localizedDescription
            }
        }
    }

    @MainActor
    @Test(
        "the real assembly builds a capture-only sample over an unusable route and still rejects dictation",
        arguments: DictationRuntime.allCases, UnusableRoute.allCases)
    func assemblyRejectsOnlyTranscribingTakes(runtime: DictationRuntime, route: UnusableRoute) async throws {
        try await Keychain.$backend.withValue(InMemoryKeychain()) {
            let dictationProbe = AssemblyProbe()
            let dictation = try ScriptedMicrophone().assembly(
                runtime, probe: dictationProbe, makeSTT: runtime.makeProviderSTT)
            do {
                let session = try await DictationSessionFactory.make(route.config(.dictation), assembly: dictation)
                await session.shutdown()
                Issue.record("dictation assembled over \(route)")
            } catch {
                #expect(error.localizedDescription == route.rejection)
            }
            #expect(dictationProbe.sttBuilds == 1)

            let sampleProbe = AssemblyProbe()
            let sample = try ScriptedMicrophone().assembly(
                runtime, probe: sampleProbe, makeSTT: runtime.makeProviderSTT)
            let session = try await DictationSessionFactory.make(route.config(.voiceSample), assembly: sample)
            await session.shutdown()
            #expect(sampleProbe.sttBuilds == 0)
        }
    }

    @MainActor
    @Test("an input failure is a recording failure once the turn started and an STT failure is not")
    func failureClassificationFollowsTheModule() {
        let live = LiveTake(
            session: PassiveDictationSession(),
            config: DictationConfig(provider: .custom, model: "test"),
            trace: TakeTrace(id: UUID(), generation: 1),
            destinationURL: URL(fileURLWithPath: "/tmp/live-take-classification.m4a"))
        live.markStartAccepted()
        let input = EngineFailure(module: .audioInput, kind: .recoverable, code: "mic-denied", message: "denied")
        let stt = EngineFailure(module: .stt, kind: .recoverable, code: "http-500", message: "server")

        #expect(live.didFailToStart == false)
        #expect(live.isRecordingFailure(input))
        #expect(live.isRecordingFailure(stt) == false)
    }

    @MainActor
    @Test("a failure before the turn was accepted is a recording failure whatever the module")
    func unacceptedTurnFailureIsARecordingFailure() {
        let live = LiveTake(
            session: PassiveDictationSession(),
            config: DictationConfig(provider: .custom, model: "test"),
            trace: TakeTrace(id: UUID(), generation: 1),
            destinationURL: URL(fileURLWithPath: "/tmp/live-take-unaccepted.m4a"))
        live.markStartFailed()

        #expect(live.isRecordingFailure(EngineFailure(module: .session, kind: .fatal, code: "x", message: "x")))
    }
}

@MainActor
private final class PassiveDictationSession: DictationSessionProtocol {
    let events: AsyncStream<EngineEvent>

    init() {
        let (events, continuation) = AsyncStream<EngineEvent>.makeStream()
        self.events = events
        continuation.finish()
    }

    func send(_ command: EngineCommand) async {}
    func takeAudio(for turn: TurnID) async -> [Float]? { nil }
    func setCapturePaused(_ paused: Bool) -> Bool { true }
    func shutdown() async {}
}

@MainActor
private final class VoiceSampleSession: DictationSessionProtocol {
    let events: AsyncStream<EngineEvent>
    private let continuation: AsyncStream<EngineEvent>.Continuation
    private(set) var commands: [EngineCommand] = []

    init() {
        let (events, continuation) = AsyncStream<EngineEvent>.makeStream()
        self.events = events
        self.continuation = continuation
    }

    func send(_ command: EngineCommand) async {
        commands.append(command)
        switch command {
        case .startTurn:
            continuation.yield(.turnStarted(turn: 1, origin: .human))
        case .stopTurn:
            continuation.yield(.turnCancelled(turn: 1, reason: .user, verdict: nil))
        default:
            break
        }
    }

    func takeAudio(for turn: TurnID) async -> [Float]? { nil }
    func shutdown() async { continuation.finish() }
}

/// Accepts the start and then never answers again: no transcribing state, no terminal. Its
/// shutdown parks until the test releases it, like a session wedged on the input's lifecycle lock.
@MainActor
private final class WedgedDictationSession: DictationSessionProtocol {
    let events: AsyncStream<EngineEvent>
    private let continuation: AsyncStream<EngineEvent>.Continuation
    private var shutdownWaiter: CheckedContinuation<Void, Never>?
    private var released = false
    private(set) var shutdownRequested = false

    init() {
        let (events, continuation) = AsyncStream<EngineEvent>.makeStream()
        self.events = events
        self.continuation = continuation
    }

    func send(_ command: EngineCommand) async {
        if case .startTurn = command {
            continuation.yield(.turnStarted(turn: 1, origin: .human))
        }
    }

    func takeAudio(for turn: TurnID) async -> [Float]? { nil }

    func shutdown() async {
        shutdownRequested = true
        if !released {
            await withCheckedContinuation { shutdownWaiter = $0 }
        }
        continuation.finish()
    }

    func releaseShutdown() {
        released = true
        shutdownWaiter?.resume()
        shutdownWaiter = nil
    }
}

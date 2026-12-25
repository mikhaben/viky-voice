import Foundation
import VikyEngineAppleAudio
import VikyEngineCore

/// The app-side session seam. Tests inject scripted sessions; production uses one engine session per
/// take and one process-wide AppleAudioInput behind claim-token adapters.
@MainActor
protocol DictationSessionProtocol: AnyObject {
    var events: AsyncStream<EngineEvent> { get }
    func boundInputDeviceUID() async -> String?
    func send(_ command: EngineCommand) async
    func takeAudio(for turn: TurnID) async -> [Float]?
    func setCapturePaused(_ paused: Bool) -> Bool
    func shutdown() async
}

@MainActor
extension DictationSessionProtocol {
    func boundInputDeviceUID() async -> String? { nil }
    func setCapturePaused(_ paused: Bool) -> Bool { false }
}

@MainActor
final class EngineDictationSession: DictationSessionProtocol {
    let session: EngineSession
    let events: AsyncStream<EngineEvent>
    private let input: any AudioInput

    init(session: EngineSession, input: any AudioInput, events: AsyncStream<EngineEvent>) {
        self.session = session
        self.input = input
        self.events = events
    }

    func boundInputDeviceUID() async -> String? {
        await input.boundDeviceUID()
    }

    func send(_ command: EngineCommand) async {
        await session.send(command)
    }

    func takeAudio(for turn: TurnID) async -> [Float]? {
        await session.takeAudio(for: turn)
    }

    func setCapturePaused(_ paused: Bool) -> Bool {
        (input as? ClaimedAudioInput)?.setPaused(paused) ?? false
    }

    func shutdown() async {
        await session.shutdown()
    }
}

struct DictationAssembly: Sendable {
    typealias MakeSTT = @Sendable (DictationConfig) throws -> any STTEngine
    typealias OpenSession =
        @MainActor @Sendable (DictationConfig, (any STTEngine)?) async throws -> any DictationSessionProtocol

    let makeSTT: MakeSTT
    let openSession: OpenSession

    static let production = DictationAssembly(
        input: DictationSessionFactory.sharedInput,
        startFiltered: DictationSessionFactory.sharedInput.start(filter:),
        makeSTT: { try STTEngineFactory.make($0) })

    init(makeSTT: @escaping MakeSTT, openSession: @escaping OpenSession) {
        self.makeSTT = makeSTT
        self.openSession = openSession
    }

    init(
        input: any AudioInput, startFiltered: ClaimedAudioInput.FilteredStart?, makeSTT: @escaping MakeSTT,
        makePauseGate: @escaping @Sendable () -> CapturePauseGate = { CapturePauseGate() }
    ) {
        self.init(makeSTT: makeSTT) { config, stt in
            let claimed = ClaimedAudioInput(input, startFiltered: startFiltered, pauseGate: makePauseGate())
            await claimed.setPreferredDevice(config.inputDevice)
            let session = try EngineSession(
                modules: EngineModules(audio: claimed, stt: stt), policy: config.policy)
            let events = await session.events()
            return EngineDictationSession(session: session, input: claimed, events: events)
        }
    }
}

enum DictationSessionFactory {
    /// One hardware graph for the process. Each take gets its own claim adapter and engine session.
    static let bluetoothHold = BluetoothMicHold()
    static let sharedInput = AppleAudioInput(prefersDirectBluetooth: { bluetoothHold.holds($0) })

    @MainActor
    static func make(
        _ config: DictationConfig, assembly: DictationAssembly = .production
    ) async throws -> any DictationSessionProtocol {
        let stt: (any STTEngine)? = try config.intent.transcribes ? assembly.makeSTT(config) : nil
        return try await assembly.openSession(config, stt)
    }
}

enum TakeDisposition: Sendable, Equatable {
    case normal
    case discardLive
    case cancelButSave
    case quitSalvage
    case voiceSample
}

enum LiveTakeTerminalEvent {
    case completed(STTResult)
    case failed(EngineFailure)
    case cancelled(CancelReason, PolicyVerdict?)
}

extension LiveTakeTerminalEvent {
    /// Whether this terminal is a hard turn failure (as opposed to a normal completion or a user
    /// cancel). Used to avoid double-surfacing an audio-save error on a take whose turn also failed.
    var isFailure: Bool {
        if case .failed = self { true } else { false }
    }
}

struct LiveTakeResult {
    let event: LiveTakeTerminalEvent
    let audioFileURL: URL?
    let audioError: Error?
    let sampleCount: Int

    /// True when `waitForTerminal`'s deadline produced this result: the engine never answered, so
    /// its session is wedged rather than finished.
    var timedOut: Bool {
        if case .failed(let failure) = event { failure.code == LiveTake.terminalTimeoutCode } else { false }
    }
}

/// Owns one engine session from capture claim through terminal event and retained-audio write.
@MainActor
final class LiveTake {
    let session: any DictationSessionProtocol
    let config: DictationConfig
    let trace: TakeTrace
    let destinationURL: URL
    let isVoiceSample: Bool
    let isVoiceActivated: Bool
    /// When this take's session was claimed — the upper bound on its audio length that sizes the
    /// app's terminal deadline.
    let startedAt = ContinuousClock.now
    let terminalLatch = SettlementLatch()

    var eventPump: Task<Void, Never>?
    var turnID: TurnID?
    var currentMicrophoneLevelDB: Float = AudioLevelMath.unmeteredPeakLevel
    var disposition: TakeDisposition
    var didHandleTerminal = false
    var result: LiveTakeResult?
    var deviceUID: String?
    private var lossesWhileOpening: [CaptureDeviceLoss]? = []
    private var startOutcome: Bool?
    private var startWaiter: CheckedContinuation<Bool, Never>?
    private var terminalWatchdog: Task<Void, Never>?
    private var pausedAt: ContinuousClock.Instant?
    private var pausedTime: Duration = .zero
    private var isMicMuted = false
    private var startTiming: CaptureStartTiming
    private var checkingStartupInput = false
    private var startupInputChanged = false
    private(set) var captureCueRoute = CaptureCueRoute.unverified

    var startupHearing: CaptureHearing {
        let heard = rawStartupHearing
        return captureCueRoute != .bluetooth && heard == .settlingNoise ? .sound : heard
    }

    private var rawStartupHearing: CaptureHearing {
        guard startOutcome == true, lossesWhileOpening == nil, !didHandleTerminal, pausedAt == nil, !isMicMuted
        else { return .nothing }
        return startTiming.heard
    }

    func resolveStartupHearing(
        after published: CaptureHearing,
        confirmSignal: Bool,
        cueRoute: @MainActor (String?) -> CaptureCueRoute,
        stillOwnsCapture: @MainActor () -> Bool
    ) async -> (hearing: CaptureHearing, verifiedUID: String?, canPlayCue: Bool)? {
        let hearing = rawStartupHearing
        guard hearing > published, !checkingStartupInput else { return nil }
        guard hearing > .digitalSilence, !isVoiceActivated, !isVoiceSample,
            published < .settlingNoise || (confirmSignal && !startupInputChanged)
        else {
            return (hearing, nil, false)
        }
        checkingStartupInput = true
        defer { checkingStartupInput = false }
        let currentUID = await session.boundInputDeviceUID()
        let latest = rawStartupHearing
        guard stillOwnsCapture(), latest > published else { return nil }
        let currentRoute = cueRoute(currentUID)
        let resolved = currentRoute != .bluetooth && latest == .settlingNoise ? .sound : latest
        let verifiedUID = currentUID == deviceUID ? currentUID : nil
        if verifiedUID == nil {
            startupInputChanged = true
            startTiming.suppressStartCue()
        }
        let canPlayCue =
            resolved == .sound && verifiedUID != nil && currentRoute != .unverified && currentRoute == captureCueRoute
        return (resolved, verifiedUID, canPlayCue)
    }

    func playStartCue(
        _ name: String, at now: ContinuousClock.Instant = .now,
        playOrdinary: (String) -> Void,
        headphoneOutput: () -> String? = CaptureCueRoute.bluetoothHeadphonesOutputUID,
        playOnHeadphones: @MainActor (String, String) -> Void = { SystemSounds.play($0, outputDeviceUID: $1) }
    ) {
        guard !name.isEmpty, !isVoiceActivated, !isVoiceSample, startupHearing == .sound,
            startTiming.consumeStartCue(at: now)
        else { return }
        switch captureCueRoute {
        case .ordinary:
            playOrdinary(name)
        case .bluetooth:
            if let output = headphoneOutput() { playOnHeadphones(name, output) }
        case .unverified:
            break
        }
    }

    var recordedSeconds: Double {
        (startedAt.duration(to: pausedAt ?? .now) - pausedTime) / .seconds(1)
    }

    func setPaused(_ paused: Bool) -> Bool {
        guard paused == (pausedAt == nil), isMicMuted || session.setCapturePaused(paused) else { return false }
        if let pausedAt { pausedTime += pausedAt.duration(to: .now) }
        pausedAt = paused ? .now : nil
        if paused { startTiming.suppressStartCue() }
        currentMicrophoneLevelDB = AudioLevelMath.unmeteredPeakLevel
        return true
    }

    func setMicMuted(_ muted: Bool) -> Bool {
        guard pausedAt != nil || session.setCapturePaused(muted) else { return false }
        isMicMuted = muted
        if muted { startTiming.suppressStartCue() }
        currentMicrophoneLevelDB = AudioLevelMath.unmeteredPeakLevel
        return true
    }

    var terminalWatchdogArmedForTesting: Bool { terminalWatchdog != nil }

    nonisolated static let terminalTimeoutCode = "take-terminal-timeout"

    /// The UID a pinned selection already names. `.systemDefault` names none — only the engine can
    /// say which device that resolved to.
    static func seededDeviceUID(for selection: AudioDeviceSelection) -> String? {
        switch selection {
        case .device(let uid, _): uid
        case .systemDefault: nil
        }
    }

    init(
        session: any DictationSessionProtocol,
        config: DictationConfig,
        trace: TakeTrace,
        destinationURL: URL,
        isVoiceActivated: Bool = false
    ) {
        self.session = session
        self.config = config
        self.trace = trace
        self.isVoiceActivated = isVoiceActivated
        startTiming = CaptureStartTiming(pressedAt: trace.pressedAt)
        self.destinationURL = destinationURL
        self.deviceUID = Self.seededDeviceUID(for: config.inputDevice)
        isVoiceSample = config.intent == .voiceSample
        disposition = isVoiceSample ? .voiceSample : .normal
    }

    func startPump(
        handler: @escaping @MainActor (LiveTake, EngineEvent) async -> Void
    ) {
        eventPump = Task { @MainActor [weak self] in
            guard let self else { return }
            for await event in self.session.events {
                await handler(self, event)
            }
        }
    }

    func waitForTerminal(deadline: Duration? = nil) async -> LiveTakeResult {
        if let result { return result }
        if let deadline, terminalWatchdog == nil {
            terminalWatchdog = Task { [weak self] in
                try? await Task.sleep(for: deadline)
                guard !Task.isCancelled else { return }
                self?.resolve(
                    LiveTakeResult(
                        event: .failed(
                            EngineFailure(
                                module: .audioInput, kind: .recoverable,
                                code: Self.terminalTimeoutCode,
                                message: "The recording did not finish.")),
                        audioFileURL: nil, audioError: nil, sampleCount: 0))
            }
        }
        await terminalLatch.wait()
        terminalWatchdog?.cancel()
        terminalWatchdog = nil
        return result!
    }

    func startTurn() async {
        startTiming.requestMic()
        await session.send(.startTurn(origin: .human, transcribe: config.intent.transcribes))
    }

    func hear(rms: Float) {
        guard !isMicMuted, pausedAt == nil, !didHandleTerminal, rms.isFinite, rms >= 0 else { return }
        currentMicrophoneLevelDB = max(AudioLevelMath.unmeteredPeakLevel, 20 * log10(max(rms, 1e-7)))
        let hearing = CaptureHearing(
            rms: rms, checkingForSettlingNoise: !isVoiceActivated && !isVoiceSample)
        if let line = startTiming.hear(hearing, levelDB: currentMicrophoneLevelDB) {
            Log.event(.recorder, .notice, line, take: trace)
        }
    }

    func markStartAccepted() {
        guard startOutcome == nil else { return }
        startTiming.openMic()
        startOutcome = true
        startWaiter?.resume(returning: true)
        startWaiter = nil
    }

    func markStartFailed() {
        guard startOutcome == nil else { return }
        startOutcome = false
        startWaiter?.resume(returning: false)
        startWaiter = nil
    }

    /// Whether the turn failed before it was ever accepted — a capture-start failure (mic/input
    /// story), as opposed to a mid-take failure. `markStartFailed` only flips `startOutcome` to
    /// false when acceptance never arrived, so this stays false for a normal completed take.
    var didFailToStart: Bool { startOutcome == false }

    func isRecordingFailure(_ failure: EngineFailure) -> Bool {
        didFailToStart || failure.module == .audioInput
    }

    func holdWhileOpening(_ loss: CaptureDeviceLoss) -> Bool {
        lossesWhileOpening?.append(loss) != nil
    }

    func continueOnReplacement(of loss: CaptureDeviceLoss) -> Bool {
        guard let replacement = loss.replacementUID else { return false }
        deviceUID = replacement
        return true
    }

    func finishOpening(
        boundUID: String?, cueRoute: @MainActor (String?) -> CaptureCueRoute = CaptureCueRoute.init(inputUID:)
    ) -> CaptureDeviceLoss? {
        if let boundUID { deviceUID = boundUID }
        if !isVoiceActivated, !isVoiceSample { captureCueRoute = cueRoute(boundUID) }
        defer { lossesWhileOpening = nil }
        let loss = lossesWhileOpening?.first { $0.deviceUID == deviceUID }
        if loss != nil { startTiming.suppressStartCue() }
        return loss
    }

    func waitForStartOutcome() async -> Bool {
        if let startOutcome { return startOutcome }
        return await withCheckedContinuation { startWaiter = $0 }
    }

    func beginTerminal() -> Bool {
        guard !didHandleTerminal else { return false }
        didHandleTerminal = true
        return true
    }

    func resolve(_ result: LiveTakeResult) {
        guard self.result == nil else { return }
        self.result = result
        terminalWatchdog?.cancel()
        terminalWatchdog = nil
        terminalLatch.settle()
    }

    func cancel(disposition: TakeDisposition, reason: CancelReason = .user) async {
        self.disposition = disposition
        await session.send(.cancelTurn(reason: reason))
    }
}

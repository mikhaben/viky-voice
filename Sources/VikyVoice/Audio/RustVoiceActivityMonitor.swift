import VikyEngineCore
import VikyRust

@MainActor
final class RustVoiceActivityMonitor: VoiceMonitor {
    typealias FirstSampleTimeout = @MainActor (_ deviceID: String?, _ modelID: String?) -> Duration

    static let policy = ActivationPolicy(
        speechThresholdDBFS: VoiceActivityMonitor.speechThreshold,
        windowSamples: samples(in: VoiceActivityMonitor.pollInterval),
        attackSamples: samples(in: VoiceActivityMonitor.attackDuration),
        hangoverSamples: samples(in: VoiceActivityMonitor.hangoverDuration))

    var onUnavailable: (@MainActor ((any Error)?) -> Void)?
    private let runtime: RustDictationRuntime
    private let firstSampleTimeout: FirstSampleTimeout
    private var speech: SpeechMonitor?
    private var isReady: (() -> Bool)?
    private var onSpeechStart: (() -> StartSpokenTake)?
    private var onSpeechEnd: (() -> Void)?
    private var isSpeaking = false
    private var isHolding = false
    private var interruptedAt: Int64?
    private var ignored: SpeechUtterance?
    private var closing: SettlementLatch?

    init(
        runtime: RustDictationRuntime,
        firstSampleTimeout: @escaping FirstSampleTimeout = RustVoiceActivityMonitor.firstSampleTimeout
    ) {
        self.runtime = runtime
        self.firstSampleTimeout = firstSampleTimeout
    }

    var currentLevelDB: Float {
        max(AudioLevelMath.unmeteredPeakLevel, speech?.levelDBFS ?? AudioLevelMath.unmeteredPeakLevel)
    }

    func start(
        deviceID: String?, modelID: String?, isReady: @escaping () -> Bool,
        onSpeechStart: @escaping () -> StartSpokenTake, onSpeechEnd: @escaping () -> Void
    ) async throws {
        await runtime.handoff.waitForEarlierTakes()
        guard closing == nil else { return }
        self.isReady = isReady
        self.onSpeechStart = onSpeechStart
        self.onSpeechEnd = onSpeechEnd
        let selection = deviceID.map { AudioDeviceSelection.device(uid: $0, modelID: modelID) } ?? .systemDefault
        guard let edges = try await arm(on: selection) else { return }
        try await waitForAudio(within: firstSampleTimeout(deviceID, modelID))
        guard closing == nil else { return }
        Task { [weak self] in
            for await edge in edges {
                guard let self else { return }
                await self.hear(edge)
            }
            self?.reportLostMicrophone()
        }
        Log.event(.recorder, .info, "vad.started")
    }

    func finishUtteranceIfSpeaking() {
        guard isSpeaking else { return }
        isSpeaking = false
        Log.event(.recorder, .info, "vad.speechEnd reason=toggledOff")
        onSpeechEnd?()
    }

    func holdUtterance() {
        isHolding = true
    }

    func continueUtterance() {
        isHolding = false
    }

    func dropHeldUtterance() {
        guard isHolding else { return }
        isHolding = false
        isSpeaking = false
        interruptedAt = nil
        _ = speech?.setPaused(false)
    }

    func setPaused(_ paused: Bool) -> Bool {
        speech?.setPaused(paused) ?? false
    }

    func stop() {
        guard closing == nil else { return }
        let closing = runtime.handoff.begin()
        self.closing = closing
        onUnavailable = nil
        isReady = nil
        onSpeechStart = nil
        onSpeechEnd = nil
        isSpeaking = false
        isHolding = false
        let speech = speech
        self.speech = nil
        Task {
            await speech?.disarm()
            closing.settle()
        }
    }

    func waitUntilClosed() async {
        await runtime.handoff.waitForEarlierTakes()
    }

    func finishClosing() async {
        await closing?.wait()
    }

    private func arm(on selection: AudioDeviceSelection) async throws -> AsyncStream<SpeechEdge>? {
        let opening = runtime.handoff.begin()
        defer { opening.settle() }
        do throws(EngineFailure) {
            let speech = try runtime.makeSpeechMonitor()
            self.speech = speech
            let edges = try await speech.arm(on: selection)
            guard closing == nil else {
                await speech.disarm()
                return nil
            }
            return edges
        } catch {
            throw EngineFailureMessages.error(for: error)
        }
    }

    private func waitForAudio(within timeout: Duration) async throws {
        let deadline = ContinuousClock.now + timeout
        while let speech, speech.levelDBFS == nil {
            if let failure = speech.captureOutcome.failure { throw EngineFailureMessages.error(for: failure) }
            guard ContinuousClock.now < deadline else {
                stop()
                throw MicrophoneError.noAudioSamples
            }
            try await Task.sleep(for: VoiceActivityMonitor.pollInterval)
        }
    }

    private func hear(_ edge: SpeechEdge) async {
        switch edge {
        case .started(let utterance, let atSample):
            if continuesInterruptedSpeech(atSample) {
                ignore(utterance)
            } else {
                await begin(utterance)
            }
        case .ended(let atSample, let cause):
            await end(atSample: atSample, cause)
        }
    }

    private func begin(_ utterance: SpeechUtterance) async {
        let startTake = onSpeechStart?()
        while let isReady, !isReady() {
            do { try await Task.sleep(for: VoiceActivityMonitor.pollInterval) } catch { return }
        }
        guard closing == nil else { return }
        isSpeaking = true
        interruptedAt = nil
        Log.event(.recorder, .info, "vad.speechStart")
        let openSession: OpenDictationSession = { [self, runtime] config in
            do {
                return try await runtime.openSession(config, on: .listening(utterance, self))
            } catch {
                await utterance.stop()
                throw error
            }
        }
        startTake?(openSession)
    }

    private func end(atSample: Int64, _ cause: SpeechEndCause) async {
        let wasSpeaking = isSpeaking
        isSpeaking = false
        interruptedAt = wasSpeaking && cause == .stopped ? atSample : nil
        if let ignored {
            self.ignored = nil
            await ignored.stop()
        }
        guard wasSpeaking, cause == .silence else { return }
        Log.event(.recorder, .info, "vad.speechEnd reason=hangover")
        onSpeechEnd?()
    }

    private func continuesInterruptedSpeech(_ atSample: Int64) -> Bool {
        guard let interruptedAt else { return false }
        return atSample - interruptedAt < Int64(Self.policy.attackSamples + Self.policy.hangoverSamples)
    }

    private func ignore(_ utterance: SpeechUtterance) {
        ignored = utterance
        Task {
            guard let chunks = try? await utterance.start() else { return }
            for await _ in chunks {}
        }
    }

    private func reportLostMicrophone() {
        guard closing == nil else { return }
        let failure = speech?.captureOutcome.failure
        let isUnplugged =
            failure.map {
                [
                    "input-device-lost", "no-input-device", EngineFailureMessages.lidClosedCode,
                ].contains($0.code)
            } ?? true
        let reason: (any Error)? = isUnplugged ? nil : failure.map { EngineFailureMessages.error(for: $0) }
        onUnavailable?(reason)
    }

    private static func firstSampleTimeout(deviceID: String?, modelID: String?) -> Duration {
        let device = MicrophoneCatalog.device(for: deviceID, modelID: modelID)
        return VoiceActivityMonitor.firstSampleTimeout(
            isBluetooth: device.map { MicrophoneCatalog.isBluetooth(uniqueID: $0.uniqueID) } ?? false)
    }

    private static func samples(in duration: Duration) -> Int {
        Int((duration / .seconds(1) * TakeAudioFile.sampleRate).rounded())
    }
}

import AVFoundation
import Accelerate
import VikyEngineAppleAudio
import VikyEngineCore
import os

/// Continuous mic-level tap for Voice Activated hotkey mode: watches input level via a non-writing
/// `AVCaptureAudioDataOutput` and fires `onSpeechStart`/`onSpeechEnd` past attack/hangover timers.
/// Deliberately separate from the engine take session (which reports levels only while a turn is
/// active) — this is a second, independent capture graph that never touches disk.
///
/// Tunables below are a plain energy/hangover VAD, not a port of any specific library: Whispering
/// (the app this port is modeled on) runs `@ricky0123/vad-web`'s Silero model entirely on its
/// shipped defaults, unmodified and not user-exposed — there's no threshold/timing to port from it.
/// These are hand-picked fallbacks for a native dBFS-based detector.
@MainActor
final class VoiceActivityMonitor: NSObject, VoiceMonitor {
    /// Average input power (dBFS, the same scale used by the take session) above which the
    /// signal counts as speech.
    static let speechThreshold: Float = -40
    /// Speech must stay above `speechThreshold` this long before a take actually starts — filters
    /// out brief transients (a cough, a click) from triggering a recording.
    static let attackDuration: Duration = .milliseconds(200)
    /// Silence must persist this long before an in-progress take is considered finished — long
    /// enough to survive natural pauses mid-sentence without cutting the take short.
    static let hangoverDuration: Duration = .seconds(1.5)

    static let pollInterval: Duration = .milliseconds(50)

    /// How long an armed session may run before its first buffer, after which the device counts
    /// as producing no audio.
    static let firstSampleTimeout: Duration = .seconds(1.5)
    /// Extra wait for a Bluetooth input: a headset switching to HFP delivers nothing until the
    /// switch lands. Two seconds is the engine's measured rebuild window on the owner's Beats
    /// (`AppleAudioInput.rebuildRetries` 8 × `rebuildRetryDelay` 250 ms).
    static let bluetoothFirstSampleGrace: Duration = .seconds(2)

    static func firstSampleTimeout(isBluetooth: Bool) -> Duration {
        isBluetooth ? firstSampleTimeout + bluetoothFirstSampleGrace : firstSampleTimeout
    }

    private let session = AVCaptureSession()
    private let sampleQueue = DispatchQueue(label: "com.mikeben.vikyvoice.vad-monitor")
    private var output: AVCaptureAudioDataOutput?
    private var currentInput: AVCaptureDeviceInput?
    private var pollTask: Task<Void, Never>?
    private var firstSampleContinuation: CheckedContinuation<Bool, Never>?
    private var firstSampleTimeoutTask: Task<Void, Never>?
    private var hasReceivedSample = false
    /// Cross-actor one-shot: only the first delivered buffer hops to the main actor to resolve
    /// `waitForFirstSample`. Every later `captureOutput` call returns immediately, so an armed
    /// session doesn't allocate a main-actor `Task` at buffer rate for its whole lifetime.
    private let firstSampleSignaled = OSAllocatedUnfairLock(initialState: false)
    /// Live average power (dBFS) computed from each delivered audio buffer on `sampleQueue` and read
    /// by the main-actor poll loop. Derived from the buffer's own samples rather than the capture
    /// connection's `audioChannels` metering, which AVFoundation does not populate for a non-writing
    /// `AVCaptureAudioDataOutput` — the reason Voice Activated mode never detected speech.
    private let levelStore = OSAllocatedUnfairLock<Float>(initialState: AudioLevelMath.unmeteredPeakLevel)
    /// Token for the `wasDisconnectedNotification` observer; removed in `stop()`/`deinit`.
    private var disconnectObserver: (any NSObjectProtocol)?
    private var lidObserver: (any NSObjectProtocol)?

    private var onSpeechStart: (() -> StartSpokenTake)?
    private var onSpeechEnd: (() -> Void)?
    private var isReady: (() -> Bool)?
    /// Fires when the device feeding this monitor is unplugged mid-session — the running capture
    /// graph goes silent without any error, so the poll loop alone can't distinguish it from a quiet
    /// room. Lets `AppState` tear down and arm a reconnect instead of leaving a dead listening tap.
    var onUnavailable: (@MainActor ((any Error)?) -> Void)?
    private var thresholdCrossedAt: ContinuousClock.Instant?
    private var belowThresholdAt: ContinuousClock.Instant?
    private(set) var isSpeaking = false
    private var isHoldingUtterance = false
    private var awaitsSpeechAfterHold = false
    /// Live average power exposed to voice-reactive widgets while Voice Activated mode is armed.
    /// Kept as a plain polled value so 20 Hz metering does not trigger observation renders.
    private(set) var currentLevelDB: Float = AudioLevelMath.unmeteredPeakLevel
    private let clock = ContinuousClock()
    /// Set by `stop()`; checked right after `start()`'s mic-permission suspension so a `stop()`
    /// that lands while `start()` is still awaiting `requestAccess` (e.g. a fast toggle-off during
    /// the first-launch permission dialog) prevents the session from ever being configured/started,
    /// instead of racing ahead into a capture session nothing still references.
    private var invalidated = false

    override init() {
        super.init()
        disconnectObserver = NotificationCenter.default.addObserver(
            forName: AVCaptureDevice.wasDisconnectedNotification, object: nil, queue: nil
        ) { [weak self] notification in
            // Only the `uniqueID` (a `String`) crosses into the `@MainActor` hop; `AVCaptureDevice`
            // isn't `Sendable`. The disconnect callback keeps the same value-only hop.
            guard let uniqueID = (notification.object as? AVCaptureDevice)?.uniqueID else { return }
            Task { @MainActor in self?.handleDeviceDisconnected(uniqueID: uniqueID) }
        }
        lidObserver = NotificationCenter.default.addObserver(forName: .macLidMoved, object: nil, queue: nil) {
            [weak self] _ in
            Task { @MainActor in self?.handleLidMoved() }
        }
    }

    isolated deinit {
        if let disconnectObserver { NotificationCenter.default.removeObserver(disconnectObserver) }
        if let lidObserver { NotificationCenter.default.removeObserver(lidObserver) }
    }

    private func handleLidMoved() {
        guard let device = currentInput?.device, MicrophoneCatalog.isCutOff(device) else { return }
        handleDeviceDisconnected(uniqueID: device.uniqueID)
    }

    private func handleDeviceDisconnected(uniqueID: String) {
        guard !invalidated, currentInput?.device.uniqueID == uniqueID else { return }
        onUnavailable?(nil)
    }

    /// Starts listening. `onSpeechStart` fires once per utterance after `attackDuration` of
    /// above-threshold audio and `isReady()` returns true; `onSpeechEnd` fires once after
    /// `hangoverDuration` of silence, after which the monitor keeps running and immediately starts
    /// watching for the next utterance.
    func start(
        deviceID: String?, modelID: String?, isReady: @escaping () -> Bool,
        onSpeechStart: @escaping () -> StartSpokenTake, onSpeechEnd: @escaping () -> Void
    ) async throws {
        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            throw EngineFailure(
                module: .audioInput, kind: .recoverable, code: "mic-denied",
                message: EngineFailureMessages.micDeniedMessage)
        }
        guard !invalidated else { return }
        guard let device = MicrophoneCatalog.device(for: deviceID, modelID: modelID) else {
            guard !BuiltInMicrophone.isBehindClosedLid else {
                throw EngineFailureMessages.error(for: BuiltInMicrophone.lidClosedFailure)
            }
            throw EngineFailure(
                module: .audioInput, kind: .recoverable, code: "no-input-device",
                message: EngineFailureMessages.noInputDeviceMessage)
        }
        let input = try AVCaptureDeviceInput(device: device)

        session.beginConfiguration()
        guard session.canAddInput(input) else {
            session.commitConfiguration()
            throw MicrophoneError.cannotAddInput
        }
        session.addInput(input)
        currentInput = input

        let output = AVCaptureAudioDataOutput()
        // Force interleaved Float32 PCM so `averagePowerLevel(of:)` reads samples without branching
        // on the device's native format.
        output.audioSettings = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        output.setSampleBufferDelegate(self, queue: sampleQueue)
        guard session.canAddOutput(output) else {
            session.removeInput(input)
            currentInput = nil
            session.commitConfiguration()
            throw MicrophoneError.cannotAddInput
        }
        session.addOutput(output)
        self.output = output
        session.commitConfiguration()

        self.onSpeechStart = onSpeechStart
        self.onSpeechEnd = onSpeechEnd
        self.isReady = isReady
        thresholdCrossedAt = nil
        belowThresholdAt = nil
        isSpeaking = false
        currentLevelDB = AudioLevelMath.unmeteredPeakLevel
        hasReceivedSample = false
        firstSampleSignaled.withLock { $0 = false }

        // Apple documents startRunning() as a blocking call that can take considerable time; run it
        // off the main actor so arming Voice Activated mode never hitches the UI. The monitor awaits
        // the hop before touching the session again, so the two never overlap.
        // The transfer is safe: the monitor awaits the helper before any further session work,
        // so the call cannot overlap main-actor use of the same session.
        nonisolated(unsafe) let sessionToStart = session
        await Self.startSessionOffMain(sessionToStart)
        guard session.isRunning else {
            stop()
            throw MicrophoneError.cannotAddInput
        }
        let isBluetooth = MicrophoneCatalog.isBluetooth(uniqueID: device.uniqueID)
        let receivedAudio = await waitForFirstSample(
            timeout: Self.firstSampleTimeout(isBluetooth: isBluetooth))
        guard !invalidated else { return }
        guard receivedAudio else {
            stop()
            throw MicrophoneError.noAudioSamples
        }
        startPolling()
        Log.event(.recorder, .info, "vad.started")
    }

    /// Ends the current utterance immediately, without waiting for the hangover timer — used when
    /// the user toggles listening off mid-take, so the in-flight recording is delivered instead of
    /// silently abandoned. No-op if no utterance is in progress.
    func finishUtteranceIfSpeaking() {
        guard isSpeaking else { return }
        isSpeaking = false
        Log.event(.recorder, .info, "vad.speechEnd reason=toggledOff")
        onSpeechEnd?()
    }

    func holdUtterance() {
        isHoldingUtterance = true
        thresholdCrossedAt = nil
        belowThresholdAt = nil
    }

    func continueUtterance() {
        receive(level: AudioLevelMath.unmeteredPeakLevel)
        isHoldingUtterance = false
        awaitsSpeechAfterHold = isSpeaking
    }

    func dropHeldUtterance() {
        guard isHoldingUtterance || awaitsSpeechAfterHold else { return }
        isHoldingUtterance = false
        awaitsSpeechAfterHold = false
        isSpeaking = false
    }

    func waitUntilClosed() async {}

    func stop() {
        invalidated = true
        if let disconnectObserver {
            NotificationCenter.default.removeObserver(disconnectObserver)
            self.disconnectObserver = nil
        }
        if let lidObserver {
            NotificationCenter.default.removeObserver(lidObserver)
            self.lidObserver = nil
        }
        onUnavailable = nil
        pollTask?.cancel()
        pollTask = nil
        resumeFirstSample(received: false)
        session.stopRunning()
        if let currentInput { session.removeInput(currentInput) }
        currentInput = nil
        if let output { session.removeOutput(output) }
        output = nil
        onSpeechStart = nil
        onSpeechEnd = nil
        isReady = nil
        isSpeaking = false
        thresholdCrossedAt = nil
        belowThresholdAt = nil
        hasReceivedSample = false
        currentLevelDB = AudioLevelMath.unmeteredPeakLevel
        levelStore.withLock { $0 = AudioLevelMath.unmeteredPeakLevel }
    }

    /// `startRunning()` is a synchronous, potentially slow call (device enumeration, IO-proc
    /// spin-up). The session reference is `nonisolated(unsafe)` because the caller awaits this
    /// helper before issuing any further session work — the call never overlaps main-actor use.
    private nonisolated static func startSessionOffMain(_ session: AVCaptureSession) async {
        nonisolated(unsafe) let unsafeSession = session
        await Task.detached(priority: .userInitiated) {
            unsafeSession.startRunning()
        }.value
    }

    /// A running capture session is not enough to claim Listening: wait until the delegate proves
    /// that audio buffers actually arrive. Silent rooms still produce buffers, while an unavailable
    /// or wedged device does not. Cancellation resumes immediately instead of waiting for timeout.
    private func waitForFirstSample(timeout: Duration) async -> Bool {
        if hasReceivedSample { return true }
        return await withCheckedContinuation { continuation in
            firstSampleContinuation = continuation
            firstSampleTimeoutTask?.cancel()
            firstSampleTimeoutTask = Task { [weak self] in
                try? await Task.sleep(for: timeout)
                guard !Task.isCancelled else { return }
                self?.resumeFirstSample(received: false)
            }
        }
    }

    private func resumeFirstSample(received: Bool) {
        guard let continuation = firstSampleContinuation else { return }
        firstSampleContinuation = nil
        firstSampleTimeoutTask?.cancel()
        firstSampleTimeoutTask = nil
        continuation.resume(returning: received)
    }

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while let self, !Task.isCancelled {
                self.evaluateLevel()
                try? await Task.sleep(for: Self.pollInterval)
            }
        }
    }

    nonisolated func receive(level: Float) {
        levelStore.withLock { $0 = level }
    }

    func evaluateLevel() {
        evaluate(level: levelStore.withLock { $0 }, at: clock.now)
    }

    func evaluate(level: Float, at now: ContinuousClock.Instant) {
        currentLevelDB = level
        guard !isHoldingUtterance else { return }

        if isSpeaking {
            guard level < Self.speechThreshold else {
                belowThresholdAt = nil
                awaitsSpeechAfterHold = false
                return
            }
            guard !awaitsSpeechAfterHold else { return }
            let since = belowThresholdAt ?? now
            belowThresholdAt = since
            if now - since >= Self.hangoverDuration {
                isSpeaking = false
                belowThresholdAt = nil
                Log.event(.recorder, .info, "vad.speechEnd reason=hangover")
                onSpeechEnd?()
            }
        } else {
            guard level >= Self.speechThreshold else {
                thresholdCrossedAt = nil
                return
            }
            let since = thresholdCrossedAt ?? now
            thresholdCrossedAt = since
            if now - since >= Self.attackDuration {
                // Keeps `thresholdCrossedAt` set (rather than firing or resetting) while the
                // pipeline is still busy with the previous utterance, so this poll loop keeps
                // re-checking every `pollInterval` and fires the instant it's free — instead of
                // starting a recording `AppState` will just no-op and the utterance being lost.
                guard isReady?() ?? true else { return }
                isSpeaking = true
                thresholdCrossedAt = nil
                Log.event(.recorder, .info, "vad.speechStart")
                onSpeechStart?()(nil)
            }
        }
    }
}

extension VoiceActivityMonitor: AVCaptureAudioDataOutputSampleBufferDelegate {
    // Required to activate the output's audio connection (and thus `audioChannels` metering) —
    // levels are read separately via the poll loop above, so the delivered buffers aren't needed.
    nonisolated func captureOutput(
        _ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection
    ) {
        // Compute the level from the buffer itself — the connection's `audioChannels` metering isn't
        // populated for a non-writing data output. Cheap: one vDSP pass over a single buffer.
        if let level = Self.averagePowerLevel(of: sampleBuffer) {
            receive(level: level)
        }
        // Only the first buffer needs to reach the main actor (to prove audio is flowing). Latch here
        // so a session armed for minutes doesn't allocate a `Task` per buffer for its whole lifetime.
        let alreadySignaled = firstSampleSignaled.withLock { signaled in
            defer { signaled = true }
            return signaled
        }
        guard !alreadySignaled else { return }
        Task { @MainActor in
            self.hasReceivedSample = true
            self.resumeFirstSample(received: true)
        }
    }

    /// Average power (dBFS) of one Float32 PCM buffer across all samples/channels. Reads via
    /// `CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer` (16-byte alignment assured) so the
    /// data is a single contiguous, vDSP-aligned run — `CMSampleBufferGetDataBuffer`'s pointer only
    /// covers the first segment of a possibly-segmented block buffer, which would over-read. The
    /// forced interleaved-Float32 `audioSettings` means one buffer holding every channel, no
    /// per-format branching. Returns the silence floor for an empty/silent buffer; `nil` only if the
    /// list can't be read.
    nonisolated private static func averagePowerLevel(of sampleBuffer: CMSampleBuffer) -> Float? {
        var blockBuffer: CMBlockBuffer?
        var audioBufferList = AudioBufferList()
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer, bufferListSizeNeededOut: nil, bufferListOut: &audioBufferList,
            bufferListSize: MemoryLayout<AudioBufferList>.size, blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment, blockBufferOut: &blockBuffer)
        guard status == noErr, blockBuffer != nil else { return nil }
        let buffers = UnsafeMutableAudioBufferListPointer(&audioBufferList)
        guard let buffer = buffers.first, let data = buffer.mData else { return nil }
        let sampleCount = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
        guard sampleCount > 0 else { return AudioLevelMath.unmeteredPeakLevel }
        var rms: Float = 0
        vDSP_rmsqv(data.assumingMemoryBound(to: Float.self), 1, &rms, vDSP_Length(sampleCount))
        guard rms > 0 else { return AudioLevelMath.unmeteredPeakLevel }
        return max(AudioLevelMath.unmeteredPeakLevel, 20 * log10(rms))
    }
}

import AppKit
import Foundation
import Observation
import SwiftUI
import VikyEngineAppleSTT
import VikyEngineCore

/// The dictation pipeline's state machine: idle → recording → transcribing →
/// transforming → delivering → idle. Drives the menu-bar status and widget.
@MainActor
@Observable
final class AppState {
    enum Status: Equatable {
        case idle, recording, transcribing, transforming, delivering
    }

    enum CaptureState: Equatable {
        case idle, recording
    }

    enum MicrophoneState: Equatable {
        case ready
        case starting
        case unavailable(String)

        var errorMessage: String? {
            if case .unavailable(let message) = self { message } else { nil }
        }
    }

    enum PresentationState: Equatable {
        case idle
        case starting
        case listening
        case recording
        case processing
        case processingStalled
        case paused
        case microphoneUnavailable
    }

    /// Capture is exclusive (one `AVCaptureSession`): idle, or holding one live take. Split out of
    /// the old five-phase `status` so a new recording can begin the instant the previous take's file
    /// is finalized, while that take keeps processing in `processingJobs`.
    private(set) var captureState: CaptureState = .idle
    /// Takes past capture, in strict capture order (appended at stop, removed at settlement). Each
    /// runs its transcribe/transform concurrently, but commits its tail — paste, sound, persist —
    /// only after its predecessor's, via the per-job `SettlementLatch`. Private because its element
    /// type is file-private; the widget reads `queuedProcessingCount`/`processingStalled`/`status` instead.
    private var processingJobs: [TakeJob] = []
    /// Jobs processing from takes that predate the live capture: excludes the job that is itself
    /// finalizing the current capture (`capturingJob`), because `status` stays `.recording` through the
    /// capture teardown window and counting the just-handed-off take there would flash the
    /// widget's queue badge on a first, queue-less recording.
    var queuedProcessingCount: Int { processingJobs.count { $0 !== capturingJob } }

    /// The five-phase status the menu bar and widget still consume, now DERIVED: a live recording
    /// outranks processing (the widget's precedence), otherwise the oldest in-flight job's phase,
    /// otherwise idle. Reading it registers Observation dependencies on `captureState`,
    /// `processingJobs`, and the oldest job's `phase`, so every transition still drives a re-render.
    var status: Status {
        Self.resolveStatus(capturing: captureState == .recording, oldestPhase: processingJobs.first?.phase)
    }

    /// Pure derivation of the five-phase status from the capture state and the oldest job's phase
    /// (unit-tested directly, like `resolvePresentationState`). A live recording outranks processing;
    /// otherwise the oldest in-flight job's phase; otherwise idle.
    static func resolveStatus(capturing: Bool, oldestPhase: TakeJob.Phase?) -> Status {
        if capturing { return .recording }
        switch oldestPhase {
        case .transcribing: return .transcribing
        case .transforming: return .transforming
        case .delivering: return .delivering
        case nil: return .idle
        }
    }

    /// A take resuming after its capture finalize may proceed only if it still owns capture:
    /// both the generation captured at entry and the live capture flag must hold.
    static func stillOwnsCapture(entryGeneration: Int, currentGeneration: Int, capturing: Bool) -> Bool {
        entryGeneration == currentGeneration && capturing
    }

    /// Whether a stop event (`beginDelivery`) may hand its take off to a fresh `TakeJob`. True only
    /// while capture is live AND no job is already finalizing it: a take mid-`stop()` finalize
    /// (`capturingJob` set) already owns the hand-off, so a SECOND stop event inside that window — key
    /// chatter on the bare, modifier-less dictate key, or a device-disconnect racing a manual stop —
    /// must no-op rather than create a duplicate job whose `freeCapture()` makes the first job read its
    /// own finalized take as superseded and delete it (the regression this restores the guard against).
    /// Body mirrors `shouldSalvageLiveRecording` yet has a DISTINCT intent —
    /// don't "deduplicate" the two into one mis-named predicate. Unit-tested.
    static func canBeginDelivery(capturing: Bool, hasCapturingJob: Bool) -> Bool {
        capturing && !hasCapturingJob
    }

    static func shouldHandleDeviceDisconnect(
        capturing: Bool, hasCapturingJob: Bool, deviceMatches: Bool
    ) -> Bool {
        capturing && !hasCapturingJob && deviceMatches
    }

    /// What a cancel does given who owns the live capture. Extracted pure so the cancel-during-finalize
    /// decision is unit-pinned without driving the session/network. A take mid-`stop()` finalize
    /// (`capturingJob` set) must be marked cancelled — NOT discarded — so its finalized audio persists;
    /// a genuine pre-hand-off recording is discarded; nothing capturing falls through to the newest job.
    enum CaptureCancelAction: Equatable {
        case cancelCapturingJob, discardLiveTake, cancelNewestJob
    }

    static func captureCancelAction(capturing: Bool, hasCapturingJob: Bool) -> CaptureCancelAction {
        guard capturing else { return .cancelNewestJob }
        return hasCapturingJob ? .cancelCapturingJob : .discardLiveTake
    }

    /// Whether quit-salvage should claim and finalize the live recording itself. It must NOT when a take
    /// is already mid-`stop()` finalize (`capturingJob` set): that job completes and persists under
    /// `settleInFlightDelivery`'s bounded wait, whereas racing its capture teardown returns nil (the job
    /// already stopped it) and leaves the finalized file to be deleted as superseded. Pure, unit-tested.
    /// Body mirrors `canBeginDelivery` yet has a DISTINCT intent (that one gates
    /// the delivery hand-off) — don't merge the two into one mis-named predicate.
    static func shouldSalvageLiveRecording(capturing: Bool, hasCapturingJob: Bool) -> Bool {
        capturing && !hasCapturingJob
    }

    /// True once any in-flight job's cloud transcribe/transform has run past `stallWarningDelay`
    /// without resolving — a normal Groq round trip finishes in under 2 s, so this means the network
    /// or provider is stuck, not merely slow. Purely a UI signal: each job's call keeps running until
    /// it succeeds, fails, or `HTTPClient`'s hard deadline fires. Derived over the jobs' `stalled`.
    var processingStalled: Bool { processingJobs.contains { $0.stalled } }
    /// Whether a Voice Activated listening session is armed. Orthogonal to `status`: listening can
    /// be true while `status` cycles idle → recording → …→ idle across each detected utterance.
    private(set) var isListening = false
    /// True only while Voice Activated mode is acquiring a capture session. `isListening` remains
    /// false until that acquisition succeeds, so the UI never promises a live microphone early.
    private(set) var isStartingListening = false
    private(set) var microphoneState: MicrophoneState = .ready {
        didSet { microphoneNotice = .status }
    }
    private enum MicrophoneNotice: Equatable {
        case status
        case statusForTake(UUID)
        case errorCard
    }
    private var microphoneNotice = MicrophoneNotice.status
    var widgetMicrophoneFailure: String? {
        microphoneNotice == .errorCard ? nil : microphoneState.errorMessage
    }
    private(set) var captureHearing = CaptureHearing.nothing
    /// True while a local-model warmup (`prepare()`) is in flight — the widget's warm-up tint reads
    /// this. Set by `prewarmLocalModelIfNeeded`, cleared when the prewarm task finishes.
    private(set) var sttModelWarming = false
    var sttModelPreparing: Bool { preparingNotice.isShowing }
    private let preparingNotice: ModelPreparingNotice
    private var warmGeneration = 0
    /// Which model the in-flight warm is loading, so a model switch *during* a warm re-arms for the
    /// new model instead of being swallowed by a bare "already warming" boolean — the caches are
    /// single-entry and folder-keyed, so the abandoned warm is evicted by the new model's first
    /// take and the user pays the cold load inside the take the prewarm exists to protect.
    private var warmingModelID: String?
    /// The real error from the most recent voice-sample start/finish, surfaced to the clone sheet
    /// so it shows the actual failure (e.g. "No microphone input device is available.") instead of a
    /// hardcoded permission/shortness line. Cleared on a successful sample.
    private(set) var voiceSampleError: String?
    /// Session-only mute: while paused, the dictation hotkey and Voice Activated listening are
    /// inert. Not persisted — a temporary "don't listen right now" toggled from the status widget.
    private(set) var isPaused = false
    private var resumeListeningOnUnpause = false
    private var resumeListeningOnReconnect = false
    private var resumeListeningAfterVoiceSample = false
    @ObservationIgnored private var deviceObserver: CaptureDeviceObserver?
    let captureOwner = CaptureOwner()
    let bluetoothMicReuse = BluetoothMicReuse()
    var isBluetoothMicWarm: Bool { captureState == .idle && bluetoothMicReuse.isHolding }
    let voiceSampleFiles: VoiceSampleFiles
    let store: Store
    private let makeDictationSession: OpenDictationSession
    private let makeVoiceMonitor: @MainActor () -> any VoiceMonitor
    private let writeTakeAudio: @Sendable ([Float], URL) async throws -> Void
    let runTransformation: @Sendable (TransformProviderKind, String, String, String) async throws -> String
    private let playSystemSound: @MainActor @Sendable (String) -> Void
    private let captureCueRouteForInput: @MainActor (String?) -> CaptureCueRoute
    private let captureDeliveryOrigin: @MainActor () -> DeliveryOrigin?
    /// How long `processTake` waits for a take's terminal event, given the take's config and an upper
    /// bound on its audio length in seconds. Injected so a test can wedge a session and see the
    /// timeout without waiting out the production deadline.
    private let terminalDeadline: @MainActor (DictationConfig, Double) -> Duration?
    /// Builds the STT engine `retranscribe` and the local-model prewarm run. Injected so a test
    /// retranscribes or warms without reaching a provider or a model.
    private let makeSTTEngine: @MainActor (DictationConfig) throws -> any STTEngine
    /// The long-take clock's sleep. Injected so a test can step through the warning, countdown, and
    /// auto-stop marks without waiting out two hours.
    private let longTakeSleep: @MainActor (Duration) async throws -> Void
    /// The dictation route. Asked before every paste: while an MCP client holds it, a settled take is
    /// its result instead of being delivered. Injected so a test drives its own route.
    let dictationRouter: DictationRouter
    let speech: SpeechCoordinator
    let modelLifecycle: ModelLifecycle
    let practice = PracticeDictation()
    private static let defaultSpeech = SpeechCoordinator()
    /// IDs of recordings currently being re-transcribed from the Recordings pane — drives the
    /// retry button's spinner there. Unrelated to the dictation pipeline's `status`/
    /// `takeGeneration`: retranscribing a saved, already-failed take never touches either.
    private(set) var retranscribingIDs: Set<UUID> = []
    private var retranscriptionModelIDs: [UUID: String] = [:]
    private var claimingTake: (config: DictationConfig, isVoiceSample: Bool)?
    private var liveTake: LiveTake?
    private var voiceSampleID: UUID?
    private var voiceSampleTake: LiveTake?
    private var capturingTake: LiveTake? {
        captureState == .recording && liveTake?.trace.id == liveTrace?.id ? liveTake : nil
    }
    private var voiceSampleOwnsCapture: Bool { voiceSampleID != nil && voiceSampleID == liveTrace?.id }
    private var stopRequested = false
    private var pendingCancellation: TakeDisposition?
    private var captureTeardownTask: Task<Void, Never>?
    var pendingStartToken: UUID?
    private var hotkeyController: HotkeyController?
    private var vadMonitor: (any VoiceMonitor)?
    private var closingVoiceMonitor: (any VoiceMonitor)?
    /// In-flight capture start-up work. `processTake` awaits this before stopping, so a fast tap
    /// can't run its stop during start's suspension (the mic-permission await) — which would find
    /// nothing to stop, reset to idle, and leave the session's capture running forever once start
    /// resumed.
    private var startTask: Task<Void, Never>?
    /// Guards the CAPTURE half only — the start/stop/discard/salvage races on the shared capture claim.
    /// Bumped in `startRecording()` (and at quit salvage); `runTake`'s pre/post-stop guards re-check
    /// it so a discard-then-immediate-restart can't make one take's stop tear down the take that
    /// replaced it. Everything past capture guards on its own `job.cancelled` instead, so a new take
    /// starting never invalidates an older take mid-flight. Complements the `startTask` serialization.
    private var takeGeneration = 0
    /// The job finalizing the live capture — set in `beginDelivery` (the take is handed off while
    /// `captureState` is still `.recording`, capture mid-teardown), cleared by `freeCapture()` on
    /// every transition back to `.idle`, so it names a job ONLY during that stop-finalize window. A
    /// cancel arriving in that window marks THIS job cancelled (see `captureCancelAction`) — its
    /// finalized audio then persists with the cancelled wording through the ordered tail rather than
    /// being deleted as a superseded take; a genuine pre-hand-off recording (no capturing job) is still
    /// discarded. Plain stored (like `takeGeneration`): no view reads it.
    private var capturingJob: TakeJob?
    /// The record-start context capture launched (non-blocking) by `startRecording`, held only until
    /// `beginDelivery` hands it to the take's `TakeJob`. Re-cleared at the top of every
    /// `startRecording` so a take that captures nothing can never inherit a prior discarded take's
    /// snapshot. `@ObservationIgnored` — no view reads it.
    @ObservationIgnored private var pendingContextCapture: Task<RecordStartContext, Never>?
    /// The app that was frontmost when `startRecording` ran, held only until `beginDelivery` hands it
    /// to the take's `TakeJob`. Nil whenever the setting is off or the frontmost app isn't somewhere
    /// the user was typing. Re-cleared at the top of every `startRecording` so a discarded take's
    /// origin can never redirect a later take's paste. `@ObservationIgnored` — no view reads it.
    @ObservationIgnored private var pendingDeliveryOrigin: DeliveryOrigin?
    /// A live take stopped at quit by `salvageActiveRecordingForQuit`, held until `settleInFlightDelivery`
    /// has drained the pending jobs — so this newest take persists LAST (`Store.addRecording` inserts at
    /// index 0), keeping newest-first order at quit instead of landing it ahead of the older takes still
    /// settling. Nil unless a quit caught a recording mid-flight.
    private var isQuitting = false
    private var meetingLeaseHeld = false
    private var restoreListeningAfterMeeting = false
    /// Configured by AppDelegate after both app coordinators exist; kept here so existing window and
    /// widget owners can reach meetings without introducing a second global state owner.
    @ObservationIgnored private(set) var meetingCoordinator: MeetingCoordinator?

    func configureMeetingCoordinator(_ coordinator: MeetingCoordinator) {
        meetingCoordinator = coordinator
    }

    var isMeetingCaptureLeased: Bool { meetingLeaseHeld }

    var dictationLocalModelIDsInUse: Set<String>? {
        let takeConfigs = [claimingTake, liveTake.map { ($0.config, $0.isVoiceSample) }]
            .compactMap { $0 }
            .filter { !$0.isVoiceSample }
            .map(\.config)
        return Self.dictationLocalModelIDs(
            awaitingConfig: captureState == .recording && liveTake == nil && claimingTake == nil,
            configs: takeConfigs + processingJobs.compactMap { $0.liveTake?.config },
            hasJobWithoutConfig: processingJobs.contains { $0.liveTake == nil },
            warming: warmingModelID,
            retranscribing: Array(retranscriptionModelIDs.values))
    }

    static func mayStartListening(whileMeetingLeaseHeld leaseHeld: Bool) -> Bool { !leaseHeld }

    /// Grants the meeting pipeline exclusive capture ownership. AppState owns the interlock so no
    /// private Voice Activated methods leak into the meeting coordinator.
    func acquireMeetingCaptureLease() async throws -> MeetingCaptureLease {
        guard !meetingLeaseHeld else { throw MeetingCaptureLeaseError.alreadyHeld }
        guard captureState == .idle, capturingJob == nil else { throw MeetingCaptureLeaseError.dictationActive }
        bluetoothMicReuse.cancel()
        // Mark before the suspension: a hotkey, VAD callback, or voice sample arriving while the
        // old capture teardown drains must see the lease and be rejected immediately.
        meetingLeaseHeld = true
        restoreListeningAfterMeeting = isListening || isStartingListening
        if restoreListeningAfterMeeting { stopListening() }
        if let teardown = captureTeardownTask { await teardown.value }
        await closingVoiceMonitor?.waitUntilClosed()
        guard captureState == .idle, capturingJob == nil else {
            meetingLeaseHeld = false
            restoreListeningAfterMeeting = false
            throw MeetingCaptureLeaseError.dictationActive
        }
        return MeetingCaptureLease { @MainActor [weak self] in
            guard let self else { return }
            guard self.meetingLeaseHeld else { return }
            self.meetingLeaseHeld = false
            let restore = self.restoreListeningAfterMeeting
            self.restoreListeningAfterMeeting = false
            if restore { self.startListening() }
        }
    }

    private var recordingTake: TimedTake?
    var recordingStartedAt: Date? { recordingTake?.startedAt }
    var takeAutoStopAt: Date? { recordingTake?.stopsAt }
    private(set) var lastNoSpeechTakeID: UUID?
    private(set) var lastCancelledTakeID: UUID? {
        didSet { if let lastCancelledTakeID { LiveTranscriptCenter.shared.cancel(lastCancelledTakeID) } }
    }

    init(
        makeDictationSession: @escaping @MainActor (DictationConfig) async throws -> any DictationSessionProtocol = {
            try await DictationSessionFactory.make($0)
        },
        makeVoiceMonitor: @escaping @MainActor () -> any VoiceMonitor = { VoiceActivityMonitor() },
        writeTakeAudio: @escaping @Sendable ([Float], URL) async throws -> Void = {
            try await TakeAudioFile.write($0, to: $1)
        },
        runTransformation: @escaping @Sendable (TransformProviderKind, String, String, String) async throws -> String =
            {
                try await LLMClient.run(
                    provider: $0, model: $1, systemPrompt: $2, transcript: $3)
            },
        playSystemSound: @escaping @MainActor @Sendable (String) -> Void = { SystemSounds.play($0) },
        captureCueRouteForInput: @escaping @MainActor (String?) -> CaptureCueRoute = CaptureCueRoute.init(inputUID:),
        captureDeliveryOrigin: @escaping @MainActor () -> DeliveryOrigin? = { DeliveryOrigin.current() },
        terminalDeadline: @escaping @MainActor (DictationConfig, Double) -> Duration? = {
            AppState.terminalDeadline(for: $0, audioSeconds: $1)
        },
        longTakeSleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        makeSTTEngine: @escaping @MainActor (DictationConfig) throws -> any STTEngine = {
            try STTEngineFactory.make($0)
        },
        preparingNoticeSleep: @escaping @MainActor (Duration) async throws -> Void = {
            try await Task.sleep(for: $0)
        },
        dictationRouter: DictationRouter = .shared,
        store: Store = Store(),
        speech: SpeechCoordinator? = nil,
        modelLifecycle: ModelLifecycle = .production,
        voiceSampleFiles: VoiceSampleFiles = VoiceSampleFiles()
    ) {
        self.makeDictationSession = makeDictationSession
        self.makeVoiceMonitor = makeVoiceMonitor
        self.writeTakeAudio = writeTakeAudio
        self.runTransformation = runTransformation
        self.playSystemSound = playSystemSound
        self.captureCueRouteForInput = captureCueRouteForInput
        self.captureDeliveryOrigin = captureDeliveryOrigin
        self.terminalDeadline = terminalDeadline
        self.longTakeSleep = longTakeSleep
        self.makeSTTEngine = makeSTTEngine
        self.preparingNotice = ModelPreparingNotice(sleep: preparingNoticeSleep)
        self.dictationRouter = dictationRouter
        self.store = store
        self.speech = speech ?? AppState.defaultSpeech
        self.modelLifecycle = modelLifecycle
        self.voiceSampleFiles = voiceSampleFiles
        Task { @MainActor [weak self, store] in
            await store.whenLoaded()
            guard self != nil, let failure = store.startupPersistenceError else { return }
            WidgetCardCenter.shared.postError(failure)
        }
    }
    /// Correlation trace for the live take — minted with the capture claim in `startRecording`,
    /// copied onto the `TakeJob` at hand-off so every downstream log line shares one `take=` id,
    /// cleared by `freeCapture()`. `@ObservationIgnored`: no view reads it.
    @ObservationIgnored private var liveTrace: TakeTrace? {
        didSet { captureOwner.set(liveTrace?.id) }
    }
    private(set) var longTakeWarningActive = false
    @ObservationIgnored private var longTakeTask: Task<Void, Never>?

    private(set) var processingFailureFlashActive = false
    @ObservationIgnored private var failureFlashTask: Task<Void, Never>?

    var presentationState: PresentationState {
        let status = self.status
        if status == .recording, captureHearing != .sound { return .starting }
        return Self.resolvePresentationState(
            status: status, isPaused: isPaused, isListening: isListening,
            microphoneState: microphoneState, processingStalled: processingStalled)
    }

    static func resolvePresentationState(
        status: Status, isPaused: Bool, isListening: Bool, microphoneState: MicrophoneState,
        processingStalled: Bool
    ) -> PresentationState {
        if status == .recording { return .recording }
        if status == .transcribing || status == .transforming || status == .delivering {
            return processingStalled ? .processingStalled : .processing
        }
        if isPaused { return .paused }
        switch microphoneState {
        case .starting: return .starting
        case .unavailable: return .microphoneUnavailable
        case .ready: return isListening ? .listening : .idle
        }
    }

    var currentMicrophoneLevelDB: Float {
        if recordingTake?.isPaused == true || isRecordingMicMuted { return AudioLevelMath.unmeteredPeakLevel }
        if status == .recording { return liveTake?.currentMicrophoneLevelDB ?? AudioLevelMath.unmeteredPeakLevel }
        return vadMonitor?.currentLevelDB ?? AudioLevelMath.unmeteredPeakLevel
    }

    /// Toggles the session mute. Pausing stops any Voice Activated session and discards a live
    /// recording; takes already processing keep transcribing but persist "Paused — not delivered"
    /// instead of pasting (each re-checks `isPaused` before delivery), so nothing leaks to the focused
    /// app. Unpausing resumes Voice Activated listening if it was active when pause began. The VAD
    /// teardown/restore is synchronous so a rapid pause→unpause can't strand the mic.
    func togglePause() {
        pendingStartToken = nil
        isPaused.toggle()
        if isPaused {
            bluetoothMicReuse.cancel()
            // Capture the resume intent (incl. a pending post-disconnect reconnect) before
            // `stopListening()` clears the reconnect flag, so unpause restores whatever was armed.
            resumeListeningOnUnpause = isListening || isStartingListening || resumeListeningOnReconnect
            if captureState == .recording {
                switch Self.captureCancelAction(
                    capturing: true, hasCapturingJob: capturingJob != nil)
                {
                case .cancelCapturingJob:
                    guard let job = capturingJob else { break }
                    job.cancelled = true
                    job.task?.cancel()
                    Task { await job.liveTake?.cancel(disposition: .cancelButSave) }
                case .discardLiveTake:
                    discardActiveTakeClaimingPipeline()
                case .cancelNewestJob:
                    cancelNewestJob()
                }
            }
            // Processing jobs are left running deliberately: while paused, each re-checks `isPaused`
            // synchronously on the @MainActor before its paste (`runTake`/`processTake`), so no take can
            // paste into the focused app WHILE paused. This is a live session-mute, not a per-take
            // suppression: an unpause resumes normal delivery of any take still in flight — permanently
            // suppressing one take is the cancel path, which tags it "Cancelled…" rather than the
            // "Paused — not delivered" wording a still-paused persist uses.
            stopListening()
        } else {
            let resume = Self.shouldResumeListening(resumeFlag: resumeListeningOnUnpause, mode: hotkeyMode)
            resumeListeningOnUnpause = false
            if resume { startListening() }
        }
    }
    static func shouldResumeListening(resumeFlag: Bool, mode: HotkeyMode) -> Bool {
        resumeFlag && mode == .voiceActivated
    }

    var activeTake: TimedTake? {
        guard captureState == .recording, capturingJob == nil else { return nil }
        return recordingTake
    }

    var timedTake: TimedTake? { longTakeWarningActive ? activeTake : nil }

    @discardableResult
    func pauseTake(_ id: UUID) -> Bool {
        guard activeTake?.id == id, captureHearing != .nothing,
            capturingTake?.setPaused(true) == true
        else { return false }
        bluetoothMicReuse.cancel()
        recordingTake?.pausedAt = Date()
        longTakeTask?.cancel()
        vadMonitor?.holdUtterance()
        Log.event(.pipeline, .info, "take.pause", take: liveTrace)
        return true
    }

    @discardableResult
    func resumeTake(_ id: UUID) -> Bool {
        guard activeTake?.id == id, let liveTake = capturingTake, liveTake.setPaused(false) else { return false }
        let recorded = liveTake.recordedSeconds
        recordingTake?.resume(at: Date(), recorded: recorded)
        if !isRecordingMicMuted { vadMonitor?.continueUtterance() }
        startLongTakeClock(recorded: .seconds(recorded))
        Log.event(.pipeline, .info, "take.resume", take: liveTrace)
        return true
    }

    func toggleRecordingMicMute() {
        guard let take = activeTake, captureHearing != .nothing,
            capturingTake?.setMicMuted(!take.isMicMuted) == true
        else { return }
        if !take.isMicMuted { bluetoothMicReuse.cancel() }
        recordingTake?.isMicMuted.toggle()
        guard !take.isPaused else { return }
        if take.isMicMuted { vadMonitor?.continueUtterance() } else { vadMonitor?.holdUtterance() }
    }

    @discardableResult
    func stopTake(_ id: UUID) -> Bool {
        guard activeTake?.id == id else { return false }
        beginDelivery()
        return true
    }

    @discardableResult
    func cancelTake(_ id: UUID) -> Bool {
        guard activeTake?.id == id else { return false }
        bluetoothMicReuse.cancel()
        Log.event(.pipeline, .notice, "take.cancel action=discardCapture phase=recording", take: liveTrace)
        discardActiveTakeClaimingPipeline()
        lastCancelledTakeID = id
        return true
    }

    func releaseBluetoothMicWarmth() {
        guard captureState == .idle else { return }
        bluetoothMicReuse.cancel()
    }

    var processingTakeID: UUID? {
        guard captureState == .idle, let newest = processingJobs.last(where: { !$0.cancelled }),
            newest.phase != .delivering
        else { return nil }
        return newest.trace.id
    }

    @discardableResult
    func cancelProcessingTake(_ id: UUID) -> Bool {
        guard processingTakeID == id else { return false }
        cancelNewestJob()
        return true
    }

    func beginDeliveryForTesting() {
        beginDelivery()
    }

    func dictationConfigForTesting() -> DictationConfig {
        dictationConfig(snippets: [])
    }

    func capturingJobDeliveryOriginForTesting() -> DeliveryOrigin? {
        capturingJob?.deliveryOrigin
    }

    /// Stopping a recording (hold key-up, VAD end-of-utterance, toggle) hands it off as a `TakeJob`:
    /// the job runs `runTake` concurrently while capture frees for the next take. Its `predecessorLatch`
    /// is the previous job's latch, so the ordered tail commits in capture order. `suppressNoSpeechNotice`
    /// is set only by the device-disconnect path, which posts its own notice for the same event.
    private func beginDelivery(suppressNoSpeechNotice: Bool = false) {
        pendingStartToken = nil
        guard !voiceSampleOwnsCapture else { return }
        // Re-entry guard (restores the pre-refactor "a concurrent stop already claimed the pipeline"
        // invariant lost in commit 1aa557c): a second stop event arriving while a job already owns the
        // still-`.recording` capture must no-op, not spawn a duplicate job that deletes the first take's
        // finalized audio as superseded. A rejected disconnect delivery still upgrades the owning job's
        // suppression flag — the disconnect posts its own notice, so that job's gates must not double up.
        guard Self.canBeginDelivery(capturing: captureState == .recording, hasCapturingJob: capturingJob != nil) else {
            if suppressNoSpeechNotice { capturingJob?.suppressNoSpeechNotice = true }
            // The chatter smoking gun: a second stop event blocked from spawning a duplicate job that
            // would have deleted the first take's finalized audio as superseded.
            Log.event(
                .pipeline, .notice,
                "take.handoff accepted=false reason=reentry capturing=\(captureState == .recording) hasCapturingJob=\(capturingJob != nil)",
                take: capturingJob?.trace)
            return
        }
        if let id = liveTrace?.id { bluetoothMicReuse.stop(for: id) }
        guard let liveTake = capturingTake else {
            stopRequested = true
            return
        }
        // The stop tone marks the end of RECORDING. It used to fire from the `.completed` branch of
        // `processTake`, i.e. when the transcript arrived — one to two seconds late on a cloud
        // provider, and never at all for a take the gates discarded or a turn that failed, which
        // left the user with a start tone and then silence.
        if liveTake.disposition == .normal { playSound(stopSoundName) }
        let isPractice = practice.owns(liveTake.trace.id)
        let job = TakeJob(
            liveTake: liveTake,
            predecessorLatch: processingJobs.last?.latch,
            trace: liveTrace ?? liveTake.trace,
            snippets: store.snippets,
            transformation: isPractice ? nil : store.activeTransformation,
            removeFillerWords: removeFillerWords || isPractice,
            deliveryOrigin: pendingDeliveryOrigin)
        job.suppressNoSpeechNotice = suppressNoSpeechNotice || isPractice
        job.contextCapture = pendingContextCapture
        pendingContextCapture = nil
        pendingDeliveryOrigin = nil
        processingJobs.append(job)
        capturingJob = job
        Log.event(
            .pipeline, .info,
            "take.handoff accepted=true queueDepth=\(processingJobs.count) suppressNoSpeechNotice=\(suppressNoSpeechNotice)",
            take: job.trace)
        Log.event(.pipeline, .info, "pipeline.transition from=recording to=transcribing", take: job.trace)
        job.task = Task { [weak self, weak liveTake] in
            guard let self, let liveTake else { return }
            await liveTake.session.send(.stopTurn)
            await self.runTake(job)
        }
    }

    /// Frees the exclusive capture slot and forgets the job that was finalizing it. Every transition of
    /// `captureState` back to `.idle` routes through here, so `capturingJob` can never outlive the
    /// stop-finalize window it names — a stale reference would misroute a later cancel. It is also the
    /// one place the speech hold set with each `captureState = .recording` is released.
    private func freeCapture() {
        captureState = .idle
        captureHearing = .nothing
        if microphoneState == .starting, !isStartingListening { microphoneState = .ready }
        speech.releaseCaptureHold()
        capturingJob = nil
        longTakeTask?.cancel()
        longTakeTask = nil
        recordingTake = nil
        vadMonitor?.dropHeldUtterance()
        liveTrace = nil
        longTakeWarningActive = false
        // The failure flash belongs to the capture it fired over — clear it so a still-ticking
        // flash can't bleed a red badge into the next take's fresh queue.
        failureFlashTask?.cancel()
        failureFlashTask = nil
        processingFailureFlashActive = false
    }

    /// Cancels `job`'s stall timer, releases its settlement latch (freeing its successor's tail), and
    /// drops it from `processingJobs`. Every exit path of `runTake` reaches this via one top-level
    /// `defer`, so no job can leave the queue while a successor still waits on its latch forever.
    private func settleAndRemove(_ job: TakeJob) {
        job.stallTask?.cancel()
        // Covers discard/supersede (the capture was never consumed) as well as deliver (the transform
        // already read its `.value`, so this is a no-op). Cheap — the task is `Never`-throwing.
        job.contextCapture?.cancel()
        job.latch.settle()
        processingJobs.removeAll { $0 === job }
    }

    /// Arms (or re-arms) `job`'s stall warning for the transforming phase: cancels any pending timer,
    /// clears the flag, then starts a fresh timer. Cloud-STT stalls are the engine's job now
    /// (`stallReportSeconds` → `.turnProgress`); only the transform stage — invisible to the engine —
    /// still needs an app-side timer.
    private func armStall(_ job: TakeJob) {
        clearStall(job)
        guard job.phase == .transforming else { return }
        job.stallTask = Task { [weak job] in
            try? await Task.sleep(for: Self.stallWarningDelay)
            guard !Task.isCancelled else { return }
            job?.stalled = true
        }
    }

    /// Quit while a recording is still open (hold-key held, VAD mid-utterance): finalize and index
    /// the audio as a history entry — with an explanatory error instead of a transcript, since
    /// transcription needs network time a terminating app doesn't have — rather than abandoning an
    /// unfinalized or orphaned file. Claims capture synchronously (captureState + generation bump) so a
    /// racing key-up delivery or discard no-ops.
    func salvageActiveRecordingForQuit() async {
        isQuitting = true
        bluetoothMicReuse.suspendAdmission()
        if let voiceSampleID { cancelVoiceSample(voiceSampleID) }
        guard
            Self.shouldSalvageLiveRecording(
                capturing: captureState == .recording,
                hasCapturingJob: capturingJob != nil)
        else { return }
        // Invalidate in-flight capture guards so a racing key-up discard/delivery no-ops against the
        // salvaged take — the doc contract above.
        takeGeneration += 1
        if let startTask {
            guard await waitForStart(startTask, deadline: .seconds(2)) else {
                Log.event(.pipeline, .error, "app.quit.captureBarrier outcome=timedOut")
                return
            }
            self.startTask = nil
        }
        guard let live = liveTake else { return }
        live.disposition = .quitSalvage
        if capturingJob == nil { beginDelivery() }
        await live.session.send(.cancelTurn(reason: .user))
    }

    func reopenAfterDeclinedQuit() {
        isQuitting = false
        bluetoothMicReuse.resumeAdmission()
        restoreListeningAfterVoiceSample()
    }

    /// Bounded wait for in-flight dictation — called at quit so takes mid-pipeline persist instead of
    /// being silently dropped (transcript lost, audio orphaned on disk). Awaits the LAST job's latch:
    /// FIFO settlement means the tail latch settling implies every earlier job settled too. Bounded
    /// because a wedged provider call must not hold app termination hostage: past the deadline the
    /// takes are abandoned, exactly as an unguarded quit always did.
    func settleInFlightDelivery(deadline: Duration = .seconds(10)) async {
        isQuitting = true
        if let liveTake, !liveTake.didHandleTerminal, liveTake.disposition != .discardLive {
            liveTake.disposition = .quitSalvage
            if capturingJob == nil, captureState == .recording { beginDelivery() }
            await liveTake.cancel(disposition: .quitSalvage)
        }
        let jobs = processingJobs
        for job in jobs {
            job.cancelled = true
            job.task?.cancel()
            await job.liveTake?.cancel(disposition: .quitSalvage)
        }
        if let latch = processingJobs.last?.latch {
            let settled = await waitForSettlement(latch, deadline: deadline)
            if !settled {
                Log.event(
                    .pipeline, .error,
                    "app.quit.takeBarrier outcome=timedOut activeJobs=\(processingJobs.count)")
            }
        }
        // The clipboard restore is deferred by seconds now, so quitting right after a dictation
        // would otherwise leave the transcript on the clipboard and lose what was there before.
        Paster.flushPendingRestore()
        await store.flush()
    }

    private func waitForStart(_ task: Task<Void, Never>, deadline: Duration) async -> Bool {
        let gate = SettlementDeadlineGate()
        Task {
            await task.value
            gate.resolve(true)
        }
        Task {
            try? await Task.sleep(for: deadline)
            gate.resolve(false)
        }
        return await gate.wait()
    }

    private func waitForSettlement(_ latch: SettlementLatch, deadline: Duration) async -> Bool {
        let gate = SettlementDeadlineGate()
        Task {
            await latch.wait()
            gate.resolve(true)
        }
        Task {
            try? await Task.sleep(for: deadline)
            gate.resolve(false)
        }
        return await gate.wait()
    }

    @ObservationIgnored @AppStorage(SettingsKeys.copyToClipboard, store: SettingsPreferences.defaults) private
        var copyToClipboard = SettingsDefaults.copyToClipboard
    @ObservationIgnored @AppStorage(SettingsKeys.pasteAtCursor, store: SettingsPreferences.defaults) private
        var pasteAtCursor = SettingsDefaults.pasteAtCursor
    @ObservationIgnored @AppStorage(SettingsKeys.pressEnterAfterPaste, store: SettingsPreferences.defaults) private
        var pressEnterAfterPaste = SettingsDefaults.pressEnterAfterPaste
    @ObservationIgnored @AppStorage(SettingsKeys.restoreClipboard, store: SettingsPreferences.defaults) private
        var restoreClipboard = SettingsDefaults.restoreClipboard
    @ObservationIgnored @AppStorage(SettingsKeys.pasteIntoOriginApp, store: SettingsPreferences.defaults) private
        var pasteIntoOriginApp = SettingsDefaults.pasteIntoOriginApp
    @ObservationIgnored @AppStorage(SettingsKeys.hotkeyMode, store: SettingsPreferences.defaults) private
        var hotkeyMode: HotkeyMode = SettingsDefaults.hotkeyMode
    @ObservationIgnored @AppStorage(SettingsKeys.inputDeviceID, store: SettingsPreferences.defaults) private
        var inputDeviceID = SettingsDefaults.inputDeviceID
    @ObservationIgnored @AppStorage(SettingsKeys.inputDeviceModelID, store: SettingsPreferences.defaults) private
        var inputDeviceModelID = SettingsDefaults.inputDeviceModelID
    @ObservationIgnored @AppStorage(SettingsKeys.sttProvider, store: SettingsPreferences.defaults) private
        var sttProvider: STTProviderKind = SettingsDefaults.sttProvider
    @ObservationIgnored @AppStorage(SettingsKeys.sttModel, store: SettingsPreferences.defaults) private var sttModel =
        SettingsDefaults.sttModel
    @ObservationIgnored @AppStorage(SettingsKeys.customBaseURL, store: SettingsPreferences.defaults) private
        var customBaseURL = SettingsDefaults.customBaseURL
    @ObservationIgnored @AppStorage(SettingsKeys.customModelID, store: SettingsPreferences.defaults) private
        var customModelID = SettingsDefaults.customModelID
    @ObservationIgnored @AppStorage(SettingsKeys.languageHint, store: SettingsPreferences.defaults) private
        var languageHint: LanguageHint = SettingsDefaults.languageHint
    private var sttVocabulary: String { SharedVocabulary.read() }
    @ObservationIgnored @AppStorage(SettingsKeys.sttContextPrompt, store: SettingsPreferences.defaults) private
        var sttContextPrompt = SettingsDefaults.sttContextPrompt
    @ObservationIgnored @AppStorage(SettingsKeys.contextUseSelectedText, store: SettingsPreferences.defaults) private
        var contextUseSelectedText = SettingsDefaults.contextUseSelectedText
    @ObservationIgnored @AppStorage(SettingsKeys.contextUseClipboard, store: SettingsPreferences.defaults) private
        var contextUseClipboard = SettingsDefaults.contextUseClipboard
    @ObservationIgnored @AppStorage(SettingsKeys.removeFillerWords, store: SettingsPreferences.defaults) private
        var removeFillerWords = SettingsDefaults.removeFillerWords
    @ObservationIgnored @AppStorage(SettingsKeys.soundsEnabled, store: SettingsPreferences.defaults) private
        var soundsEnabled = SettingsDefaults.soundsEnabled
    @ObservationIgnored @AppStorage(SettingsKeys.startSoundName, store: SettingsPreferences.defaults) private
        var startSoundName = SettingsDefaults.startSoundName
    @ObservationIgnored @AppStorage(SettingsKeys.stopSoundName, store: SettingsPreferences.defaults) private
        var stopSoundName = SettingsDefaults.stopSoundName
    @ObservationIgnored @AppStorage(SettingsKeys.completeSoundName, store: SettingsPreferences.defaults) private
        var completeSoundName = SettingsDefaults.completeSoundName
    @ObservationIgnored @AppStorage(SettingsKeys.compressUploads, store: SettingsPreferences.defaults) private
        var compressUploads = SettingsDefaults.compressUploads
    @ObservationIgnored @AppStorage(SettingsKeys.deleteToTrash, store: SettingsPreferences.defaults) private
        var deleteToTrash = SettingsDefaults.deleteToTrash

    /// How long a job's cloud transcribe/transform may run before the widget/menu bar warn that
    /// something's stuck — a normal Groq round trip finishes in well under 2 s.
    private static let stallWarningDelay: Duration = .seconds(10)

    /// How long a recording runs before the widget's long-take warning appears (10 minutes).
    static let longTakeWarningDelay: Duration = .seconds(600)
    /// Longest a take records before it stops and processes on its own — 2 hours, the user's
    /// 2026-09-27 decision. Driven by the app through `beginDelivery()`, the stop path every trigger
    /// mode already takes; the engine's `maxTakeSeconds` stays 0.
    static let maximumTakeDuration: Duration = .seconds(7_200)
    /// How long before `maximumTakeDuration` the long-take card switches to its countdown —
    /// 10 minutes, the user's 2026-09-27 decision.
    static let maximumTakeWarningLead: Duration = .seconds(600)
    /// Takes shorter than this (hotkey tapped, not held) are discarded rather than transcribed.
    private static let minimumTakeDuration: TimeInterval = 0.3
    /// Peak dBFS below which a take is treated as silence (no speech) and discarded before
    /// transcription. Conservative — real speech peaks far above this — so quiet-but-real
    /// utterances still go through.
    private static let silenceFloor: Float = -45
    /// Voice samples bypass the silence gate; the meter sentinel is below any real input.
    private static let noSilenceGateLevel = AudioLevelMath.unmeteredPeakLevel

    func configureHotkey() {
        guard hotkeyController == nil else { return }
        hotkeyController = HotkeyController(
            modeProvider: { [weak self] in self?.hotkeyMode ?? .hold },
            isRecording: { [weak self] in self?.captureState == .recording },
            onStart: { [weak self] in self?.startRecording() },
            onStop: { [weak self] in self?.beginDelivery() },
            onReleaseHold: { [weak self] in self?.releaseHold(of: $0) },
            onToggleListening: { [weak self] in self?.toggleListening() },
            onCancel: { [weak self] in Task { await self?.cancelDictation() } },
            onTogglePause: { [weak self] in self?.togglePause() }, onOpenMainWindow: { WindowManager.shared.show() },
            onToggleRecordingPause: { [weak self] in self?.toggleRecordingPause() },
            onStopRecording: { [weak self] in self?.stopRecordingFromShortcut() })
        deviceObserver = CaptureDeviceObserver(
            owner: captureOwner, onLoss: { [weak self] in self?.handleDeviceLoss($0) },
            onConnect: { [weak self] in self?.handleDeviceReconnected() })
    }

    /// Voice Activated mode's hotkey action: arms/disarms continuous listening. Each detected
    /// utterance still flows through the normal `startRecording()` / `beginDelivery()` pipeline (and
    /// its `startTask` serialization), so listening only ever *drives* those entry points — it never
    /// bypasses them. `isReady` gates on capture, not the whole pipeline, so the next utterance can
    /// record the moment the previous take's file finalizes while it keeps processing.
    func toggleListening() {
        (isListening || isStartingListening) ? stopListening() : startListening()
    }

    private func startListening() {
        guard hotkeyMode == .voiceActivated, Self.mayStartListening(whileMeetingLeaseHeld: meetingLeaseHeld),
            !isPaused, !isQuitting, !isListening, !isStartingListening
        else { return }
        bluetoothMicReuse.cancel()
        isStartingListening = true
        microphoneState = .starting
        prewarmLocalModelIfNeeded()
        let monitor = makeVoiceMonitor()
        vadMonitor = monitor
        monitor.onUnavailable = { [weak self, weak monitor] reason in
            guard let self, self.vadMonitor === monitor else { return }
            self.handleListeningLost(reason)
        }
        Task { [self] in
            do {
                try await monitor.start(
                    deviceID: inputDeviceID.isEmpty ? nil : inputDeviceID,
                    modelID: inputDeviceModelID.isEmpty ? nil : inputDeviceModelID,
                    isReady: { [weak self] in self?.captureState == .idle },
                    onSpeechStart: { [weak self] in
                        guard let self else { return { _ in } }
                        let selection = TakeSelection(forSpeechBeginningNow: self.dictationConfig(snippets: []))
                        return { [weak self] in
                            self?.startRecording(selection: selection, openSession: $0, isVoiceActivated: true)
                        }
                    },
                    onSpeechEnd: { [weak self] in self?.beginDelivery() })
                guard vadMonitor === monitor, !isPaused else { return }
                isStartingListening = false
                isListening = true
                microphoneState = .ready
                resumeListeningOnReconnect = false  // a live session supersedes any pending resume
            } catch {
                guard vadMonitor === monitor else { return }
                (isListening, isStartingListening) = (false, false)
                resumeListeningOnReconnect = EngineFailureMessages.isClosedLid(error)
                microphoneState = .unavailable(error.localizedDescription)
                releaseVoiceMonitor()
                await Notifier.notifyFailure(error)
            }
        }
    }

    func hotkeyModeDidChange(to mode: HotkeyMode) {
        guard mode != .voiceActivated else { return bluetoothMicReuse.cancel() }
        resumeListeningOnUnpause = false
        resumeListeningAfterVoiceSample = false
        restoreListeningAfterMeeting = false
        stopListening()
    }

    func stopListening() {
        // Cancel any pending post-disconnect auto-resume first — this runs even when a disconnect has
        // already dropped both listening flags, so switching hotkey modes truly disarms listening.
        resumeListeningOnReconnect = false
        guard isListening || isStartingListening else { return }
        isListening = false
        isStartingListening = false
        if microphoneState == .starting, captureState == .idle { microphoneState = .ready }
        vadMonitor?.finishUtteranceIfSpeaking()
        releaseVoiceMonitor()
    }

    private func releaseVoiceMonitor() {
        guard let vadMonitor else { return }
        vadMonitor.stop()
        closingVoiceMonitor = vadMonitor
        self.vadMonitor = nil
    }

    /// Re-arms Voice Activated listening on the current settings so a device pick takes effect
    /// immediately instead of stranding the session on the old mic until the next manual toggle.
    /// No-op when listening isn't armed — a running take keeps its mic by design (mid-take
    /// re-pinning would be wrong).
    func restartListening() {
        guard isListening || isStartingListening else { return }
        stopListening()
        startListening()
    }

    private func handleListeningLost(_ reason: (any Error)?) {
        guard isListening || isStartingListening else { return }
        releaseVoiceMonitor()
        (isListening, isStartingListening) = (false, false)
        resumeListeningOnReconnect = reason == nil
        let message = reason?.localizedDescription ?? "Microphone disconnected"
        microphoneState = .unavailable(message)
        Task { await Notifier.notify(title: "Viky-voice", body: "\(message) — listening paused") }
    }

    private func handleDeviceReconnected() {
        guard resumeListeningOnReconnect, !isPaused, !isListening, !isStartingListening else { return }
        resumeListeningOnReconnect = false
        startListening()
    }

    /// Synchronous entry point: claims capture (`captureState = .recording`) before any suspension,
    /// then runs the actual session start-up as `startTask`. Gates only on capture being idle — a
    /// previous take still transcribing in `processingJobs` no longer blocks a new recording.
    @discardableResult
    func startRecording(
        id: UUID = UUID(), pressedAt: ContinuousClock.Instant = .now, selection: TakeSelection? = nil,
        openSession: OpenDictationSession? = nil, isVoiceActivated: Bool = false
    ) -> UUID? {
        practice.admit(id)
        guard !meetingLeaseHeld else {
            Log.event(.pipeline, .notice, "recording.rejected reason=meetingCaptureLease")
            return nil
        }
        if let barrier = captureTeardownTask {
            pendingStartToken = id
            Task { [weak self] in
                await barrier.value
                guard let self, self.pendingStartToken == id else { return }
                self.pendingStartToken = nil
                self.startRecording(
                    id: id, pressedAt: pressedAt, selection: selection, openSession: openSession,
                    isVoiceActivated: isVoiceActivated)
            }
            return id
        }
        guard !isQuitting, !isPaused, captureState == .idle else {
            Log.event(
                .pipeline, .notice,
                "recording.rejected reason=\(isPaused ? "paused" : "captureBusy") provider=\(sttProvider.label) model=\(sttProvider == .custom ? customModelID : sttModel)"
            )
            return nil
        }
        pendingStartToken = nil
        // Barge-in: the moment the user starts a take (hold / toggle / voice-activated all land here),
        // silence any agent speech and flush its queue so we don't record over the reply.
        speech.stop()
        let selected = selection ?? currentSelection()
        if let error = selected.preflightError {
            bluetoothMicReuse.cancel()
            Log.event(
                .pipeline, .notice,
                "recording.rejected reason=preflight provider=\(selected.config.provider.label) model=\(selected.modelLabel) errorType=\(String(describing: type(of: error)))"
            )
            if !practice.absorb(error) { WidgetCardCenter.shared.postError(error) }
            return nil
        }
        WidgetCardCenter.shared.clearOnPreflightPass()
        stopRequested = false
        pendingCancellation = nil
        captureState = .recording
        speech.holdForCapture()
        microphoneState = .starting
        let trace = TakeTrace(id: id, generation: takeGeneration + 1, pressedAt: pressedAt)
        liveTrace = trace
        if openSession == nil, !isListening, !isStartingListening { bluetoothMicReuse.startManualTake(trace.id) }
        recordingTake = TimedTake(id: trace.id, startedAt: Date())
        startLongTakeClock()
        Log.event(
            .pipeline, .info,
            "take.created gen=\(trace.generation) provider=\(selected.config.provider.label) model=\(selected.modelLabel)",
            take: trace)
        Log.event(.pipeline, .info, "pipeline.transition from=idle to=recording", take: trace)
        let destinationURL = Store.recordingsDirectory.appending(path: "\(UUID().uuidString).m4a")
        // Snapshot what the user was looking at (selection + clipboard) the instant they start
        // speaking, so an active transform can spell names/references correctly. Non-blocking: both
        // reads run off-main (the clipboard via a brief main-actor hop inside the capture task, so a
        // lazy/promised provider can't block record start) and recording start never awaits them.
        // Cleared first so a prior take's capture (discarded before delivery) can't carry into this
        // one. Gated on the sync `activeTransformationID`, not the async-merged `activeTransformation`,
        // so a first-dictation-at-launch race can't skip capture with a preset configured.
        pendingContextCapture?.cancel()
        pendingContextCapture = nil
        // The app to paste back into, read now rather than at delivery: by the time the transcript
        // is ready the user may well have switched away, which is the whole point of the setting.
        pendingDeliveryOrigin = pasteIntoOriginApp ? captureDeliveryOrigin() : nil
        Log.event(
            .delivery, .info,
            "delivery.origin captured=\(pendingDeliveryOrigin != nil) app=\(pendingDeliveryOrigin?.name ?? "none")",
            take: trace)
        let useSelectedText = contextUseSelectedText
        let useClipboard = contextUseClipboard
        if store.activeTransformationID != nil, useSelectedText || useClipboard {
            Log.event(
                .context, .info,
                "context.capture.start selected=\(useSelectedText) clipboard=\(useClipboard)", take: trace)
            pendingContextCapture = Task {
                await RecordStartContext.capture(
                    useSelectedText: useSelectedText, useClipboard: useClipboard, trace: trace)
            }
        }
        prewarmLocalModelIfNeeded()
        if isVoiceActivated { playSound(startSoundName) }
        startTask = Task { [weak self] in
            guard let self else { return }
            await self.store.whenDictationSettingsLoaded()
            let snippets = self.store.snippets
            let config =
                selection?.config.recognizingTriggers(of: snippets) ?? self.dictationConfig(snippets: snippets)
            guard
                let live = await self.claimCapture(
                    config: config, destination: destinationURL, key: selected.key, openSession: openSession,
                    isVoiceActivated: isVoiceActivated)
            else { return }
            guard self.liveTake === live else { return }
            if self.stopRequested {
                self.stopRequested = false
                self.beginDelivery()
            } else if let disposition = self.pendingCancellation {
                self.pendingCancellation = nil
                await live.cancel(disposition: disposition)
            }
        }
        return id
    }

    private func startLongTakeClock(recorded: Duration = .zero) {
        let countdownStart = Self.maximumTakeDuration - Self.maximumTakeWarningLead
        longTakeTask = Task { [weak self, sleep = longTakeSleep] in
            var recorded = recorded
            for mark in [Self.longTakeWarningDelay, countdownStart, Self.maximumTakeDuration] {
                if mark == Self.longTakeWarningDelay, self?.longTakeWarningActive == true { continue }
                if mark == countdownStart, self?.takeAutoStopAt != nil { continue }
                guard (try? await sleep(max(.zero, mark - recorded))) != nil, !Task.isCancelled else { return }
                recorded = max(recorded, mark)
                self?.reachLongTakeMark(mark)
            }
        }
    }

    private func reachLongTakeMark(_ mark: Duration) {
        guard let take = activeTake else { return }
        switch mark {
        case Self.longTakeWarningDelay: longTakeWarningActive = true
        case Self.maximumTakeDuration:
            Log.event(
                .pipeline, .notice,
                "take.autoStop limitSeconds=\(Self.maximumTakeDuration.components.seconds)", take: liveTrace)
            beginDelivery()
        default: recordingTake?.stopsAt = take.startedAt + TimeInterval(Self.maximumTakeDuration.components.seconds)
        }
    }

    private func claimCapture(
        config: DictationConfig,
        destination: URL,
        key: STTEngineFactory.TakeKey? = nil,
        openSession: OpenDictationSession? = nil, isVoiceActivated: Bool = false
    ) async -> LiveTake? {
        let isVoiceSample = config.intent == .voiceSample
        claimingTake = (config, isVoiceSample)
        defer { claimingTake = nil }
        takeGeneration += 1
        let generation = takeGeneration
        let trace = liveTrace ?? TakeTrace(id: UUID(), generation: generation)
        liveTrace = trace
        do {
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            let openSession = openSession ?? makeDictationSession
            let session = try await STTEngineFactory.$takeKey.withValue(key) { try await openSession(config) }
            guard
                Self.stillOwnsCapture(
                    entryGeneration: generation,
                    currentGeneration: takeGeneration,
                    capturing: captureState == .recording), !isQuitting
            else {
                await session.shutdown()
                return nil
            }
            let live = LiveTake(
                session: session,
                config: config,
                trace: trace,
                destinationURL: destination, isVoiceActivated: isVoiceActivated)
            liveTake = live
            if isVoiceSample { voiceSampleTake = live }
            live.startPump { [weak self] live, event in
                await self?.handle(liveTake: live, event: event)
            }
            if !isVoiceSample { LiveTranscriptCenter.shared.beginTake(id: trace.id) }
            await live.startTurn()
            guard await live.waitForStartOutcome() else {
                await live.terminalLatch.wait()
                return nil
            }
            let boundUID = await session.boundInputDeviceUID()
            guard
                Self.stillOwnsCapture(
                    entryGeneration: generation,
                    currentGeneration: takeGeneration,
                    capturing: captureState == .recording), !isQuitting, liveTake === live
            else { return nil }
            if !live.didHandleTerminal { microphoneState = .ready }
            if let loss = live.finishOpening(boundUID: boundUID, cueRoute: captureCueRouteForInput) {
                handleDeviceLoss(loss)
            } else {
                bluetoothMicReuse.didBind(boundUID, for: trace.id)
                await publishCaptureReadiness(live)
            }
            return live
        } catch {
            guard generation == takeGeneration else { return nil }
            bluetoothMicReuse.invalidate(takeID: trace.id)
            freeCapture()
            liveTake = nil
            microphoneState = isListening ? .ready : .unavailable(error.localizedDescription)
            if isVoiceSample {
                voiceSampleError = error.localizedDescription
                Log.event(
                    .pipeline, .error,
                    "voiceSample.start outcome=failed error=\(LogRedact.message(error.localizedDescription))",
                    take: trace)
            } else {
                if !isListening { microphoneNotice = .errorCard }
                await surfaceFailure(error, phase: .transcription, account: config.keychainAccount)
            }
            return nil
        }
    }

    func dictationConfig(snippets: [Snippet], voiceSample: Bool = false) -> DictationConfig {
        var policy = DictationConfig.everyBufferMeteredPolicy
        policy.silenceFloorDBFS = voiceSample ? Self.noSilenceGateLevel : Self.silenceFloor
        policy.minTakeSeconds = voiceSample ? 0 : Self.minimumTakeDuration
        policy.maxTakeSeconds = 0
        // Receipts: the shipped cloud backstop is 330 s and cloud stall reporting is 10 s. Local
        // models have neither wall-clock limit because their work is on-device.
        policy.sttTimeoutSeconds = voiceSample || sttProvider == .local ? 0 : 330
        if policy.sttTimeoutSeconds > 0 { policy.sttTimeoutAudioSpanSeconds = Self.sttTimeoutAudioSpan }
        policy.retainTakeAudio = true
        policy.stallReportSeconds = voiceSample || sttProvider == .local ? 0 : 10
        let selection: AudioDeviceSelection =
            inputDeviceID.isEmpty
            ? .systemDefault
            : .device(uid: inputDeviceID, modelID: inputDeviceModelID.isEmpty ? nil : inputDeviceModelID)
        if voiceSample { return .captureOnly(inputDevice: selection, policy: policy) }
        let localEngine = LocalModelClassification.engine(for: sttModel)
        let hints = STTHints(
            language: sttProvider.effectiveLanguageCode(for: languageHint, model: sttModel),
            context: sttContextPrompt,
            terms: VocabularyTerms.parse(sttVocabulary))
        return DictationConfig(
            provider: sttProvider,
            model: TranscriptionCatalog.migratedModel(for: sttProvider, saved: sttModel),
            customBaseURL: customBaseURL,
            customModelID: customModelID,
            compressUploads: compressUploads,
            localModelDirectory: sttProvider == .local
                ? LocalModelPaths.folderURL(for: sttModel, engine: localEngine) : nil,
            localEngine: localEngine,
            localModelIsDownloaded: sttProvider == .local && LocalModelStore.isDownloaded(sttModel),
            inputDevice: selection,
            languageHint: languageHint,
            hints: hints,
            vocabulary: sttVocabulary,
            contextPrompt: sttContextPrompt,
            policy: policy,
            sttStreaming: widgetLiveTranscript
        ).recognizingTriggers(of: snippets)
    }

    @ObservationIgnored @AppStorage(SettingsKeys.widgetLiveTranscript, store: SettingsPreferences.defaults) private
        var widgetLiveTranscript = SettingsDefaults.widgetLiveTranscript

    private func ownsStartupFeedback(_ take: LiveTake) -> Bool {
        capturingTake === take && capturingJob == nil && !stopRequested && pendingCancellation == nil && !isQuitting
    }

    private func publishCaptureReadiness(_ take: LiveTake) async {
        guard captureHearing != .sound, ownsStartupFeedback(take) else { return }
        let confirmSignal = soundsEnabled || bluetoothMicReuse.needsConfirmedAudio(for: take.trace.id)
        guard
            let ready = await take.resolveStartupHearing(
                after: captureHearing, confirmSignal: confirmSignal, cueRoute: captureCueRouteForInput,
                stillOwnsCapture: { self.ownsStartupFeedback(take) }),
            ownsStartupFeedback(take), ready.hearing > captureHearing
        else { return }
        captureHearing = ready.hearing
        if ready.hearing == .sound || (ready.hearing == .settlingNoise && ready.verifiedUID == nil) {
            bluetoothMicReuse.confirmAudio(
                boundUID: ready.verifiedUID, for: take.trace.id, selection: take.config.inputDevice)
        }
        if ready.canPlayCue, soundsEnabled { take.playStartCue(startSoundName, playOrdinary: playSystemSound) }
    }

    private func handle(liveTake: LiveTake, event: EngineEvent) async {
        switch event {
        case .turnStarted(let turn, _):
            liveTake.turnID = turn
            liveTake.markStartAccepted()
        case .sttPartial(let turn, let text, let state, _):
            guard self.liveTake === liveTake, liveTake.turnID == turn else { return }
            LiveTranscriptCenter.shared.ingest(partialText: text, state: state)
        case .audioLevel(let rms, _, .capture):
            guard capturingTake === liveTake else { return }
            liveTake.hear(rms: rms)
            await publishCaptureReadiness(liveTake)
        case .sessionState(.transcribing):
            if self.liveTake === liveTake, captureState == .recording { freeCapture() }
        case .turnProgress(let turn, .stt, _):
            guard liveTake.turnID == turn else { return }
            if let job = processingJobs.first(where: { $0.liveTake === liveTake }) {
                job.stalled = true
            }
        case .inputDeviceEvent(.deviceLost(let device)):
            handleDeviceLoss(CaptureDeviceLoss(deviceUID: device.id, takeID: liveTake.trace.id))
        case .turnCompleted(let turn, let transcript, _):
            liveTake.turnID = turn
            liveTake.markStartFailed()
            ensureTakeJobForTerminal(liveTake)
            await finish(liveTake: liveTake, event: .completed(transcript))
        case .turnFailed(let turn, let failure, _):
            liveTake.turnID = turn
            liveTake.markStartFailed()
            if failure.module == .audioInput, self.liveTake === liveTake {
                microphoneState = .unavailable(EngineFailureMessages.userMessage(for: failure))
                microphoneNotice = .statusForTake(liveTake.trace.id)
            }
            ensureTakeJobForTerminal(liveTake)
            await finish(liveTake: liveTake, event: .failed(failure))
        case .turnCancelled(let turn, let reason, let verdict):
            liveTake.turnID = turn
            liveTake.markStartFailed()
            ensureTakeJobForTerminal(liveTake)
            await finish(liveTake: liveTake, event: .cancelled(reason, verdict))
        default:
            break
        }
    }

    private func ensureTakeJobForTerminal(_ liveTake: LiveTake) {
        guard !liveTake.isVoiceSample, capturingJob == nil,
            capturingTake === liveTake
        else { return }
        bluetoothMicReuse.invalidate(takeID: liveTake.trace.id)
        beginDelivery()
    }

    private func finish(liveTake: LiveTake, event: LiveTakeTerminalEvent) async {
        guard liveTake.beginTerminal() else { return }
        switch event {
        case .failed, .cancelled: bluetoothMicReuse.invalidate(takeID: liveTake.trace.id)
        case .completed: break
        }
        LiveTranscriptCenter.shared.finish(liveTake.trace.id, linger: liveTake.disposition == .normal)
        // The terminal event is emitted only after EngineSession retained the take audio.
        let samples: [Float]?
        if let turn = liveTake.turnID {
            samples = await liveTake.session.takeAudio(for: turn)
        } else {
            samples = nil
        }
        var audioFileURL: URL?
        var audioError: Error?
        if shouldSaveAudio(liveTake: liveTake, event: event) {
            guard let samples else {
                bluetoothMicReuse.invalidate(takeID: liveTake.trace.id)
                audioError = TakeSamplesError.conversionFailed
                Log.event(.storage, .error, "recording.encode outcome=missingRetainedAudio", take: liveTake.trace)
                if capturingTake === liveTake { freeCapture() }
                liveTake.resolve(
                    LiveTakeResult(
                        event: event, audioFileURL: nil, audioError: audioError, sampleCount: 0))
                await liveTake.session.shutdown()
                if self.liveTake === liveTake { self.liveTake = nil }
                return
            }
            do {
                if liveTake.isVoiceSample {
                    try await voiceSampleFiles.write(samples, to: liveTake.destinationURL, using: writeTakeAudio)
                } else {
                    try await writeTakeAudio(samples, liveTake.destinationURL)
                }
                audioFileURL = liveTake.destinationURL
            } catch {
                bluetoothMicReuse.invalidate(takeID: liveTake.trace.id)
                audioError = error
                Log.event(
                    .storage, .error,
                    "recording.encode outcome=failed errorType=\(String(describing: type(of: error))) domain=\((error as NSError).domain) code=\((error as NSError).code) message=\(LogRedact.message(error.localizedDescription))",
                    take: liveTake.trace)
            }
        }
        if liveTake.disposition == .discardLive, let discarded = audioFileURL {
            voiceSampleFiles.discard(discarded)
            audioFileURL = nil
        }
        if capturingTake === liveTake { freeCapture() }
        liveTake.resolve(
            LiveTakeResult(
                event: event,
                audioFileURL: audioFileURL,
                audioError: audioError,
                sampleCount: samples?.count ?? 0))
        await liveTake.session.shutdown()
        if self.liveTake === liveTake { self.liveTake = nil }
    }

    private func shouldSaveAudio(liveTake: LiveTake, event: LiveTakeTerminalEvent) -> Bool {
        switch liveTake.disposition {
        case .discardLive:
            return false
        case .cancelButSave, .quitSalvage, .voiceSample:
            return true
        case .normal:
            if case .cancelled(_, let verdict) = event, verdict != nil { return false }
            return true
        }
    }

    /// Cheap, synchronous readiness check run before the pipeline is claimed: a missing API key,
    /// a never-downloaded local model, or an unusable custom base URL would otherwise record a
    /// full take and fail only at the transcription step — a wasted take and a late notification.
    func providerPreflightError() -> (any Error)? { currentSelection().preflightError }

    private func currentSelection() -> TakeSelection {
        TakeSelection(config: dictationConfig(snippets: []), key: .init(provider: sttProvider))
    }

    /// Commits one transcription provider/model selection. Every caller uses this normalization so
    /// a provider switch, MCP change, and onboarding choice cannot disagree about the model that will
    /// reach the pipeline. The instance method also warms a newly selected local model.
    @discardableResult
    func commitTranscriptionSelection(provider: STTProviderKind, model: String?) -> String {
        let normalized = Self.commitTranscriptionSelection(
            provider: provider, model: model, defaults: SettingsPreferences.defaults)
        prewarmLocalModelIfNeeded()
        return normalized
    }

    /// The same selection writer for callers that operate on an injected defaults domain, such as
    /// the MCP tool tests. Production callers with an AppState use the instance method above.
    @discardableResult
    static func commitTranscriptionSelection(
        provider: STTProviderKind, model: String?, defaults: UserDefaults
    ) -> String {
        let currentProvider =
            defaults.string(forKey: SettingsKeys.sttProvider)
            .flatMap(STTProviderKind.init(rawValue:)) ?? SettingsDefaults.sttProvider
        let currentModel = defaults.string(forKey: SettingsKeys.sttModel) ?? SettingsDefaults.sttModel
        let currentCustomModel =
            defaults.string(forKey: SettingsKeys.customModelID)
            ?? SettingsDefaults.customModelID
        let requested =
            model?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? (provider == .custom
                ? currentCustomModel
                : currentProvider == provider ? currentModel : "")
        let normalized = normalizedTranscriptionModel(provider: provider, requested: requested)

        defaults.set(provider.rawValue, forKey: SettingsKeys.sttProvider)
        if provider == .custom {
            defaults.set(normalized, forKey: SettingsKeys.customModelID)
        } else {
            defaults.set(normalized, forKey: SettingsKeys.sttModel)
        }
        return normalized
    }

    private static func normalizedTranscriptionModel(
        provider: STTProviderKind, requested: String
    ) -> String {
        if provider == .local {
            let validIDs = Set(
                (LocalModelStore.models + LocalModelStore.shared.customModels + LocalModelStore.shared.orphanedModels)
                    .map(\.id))
            return validIDs.contains(requested) ? requested : TranscriptionCatalog.defaultModel(for: provider)
        }
        return TranscriptionCatalog.resolveModel(for: provider, requested: requested)
    }

    /// Whether the selected STT model is usable as-is, so preflight can reject a stale catalog id or
    /// an unconfigured custom endpoint before a full take is recorded and fails late. Pure and
    /// unit-tested.
    static func sttModelConfigured(provider: STTProviderKind, model: String, customModelID: String) -> Bool {
        let candidate = (provider == .custom ? customModelID : model)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !candidate.isEmpty else { return false }
        return normalizedTranscriptionModel(provider: provider, requested: candidate) == candidate
    }

    private func surfaceFailure(
        _ error: any Error, phase: FailurePhase? = nil, account: String? = nil, take: TakeTrace? = nil
    ) async {
        guard !practice.absorb(error) else { return }
        WidgetCardCenter.shared.postError(error, phase: phase, account: account, take: take)
        guard SettingsPaneRoute.pane(for: error) == nil else { return }
        if let phase {
            await Notifier.notifyFailure(error, phase: phase)
        } else {
            await Notifier.notifyFailure(error)
        }
    }

    private func flashProcessingFailure() {
        guard captureState == .recording else { return }
        failureFlashTask?.cancel()
        processingFailureFlashActive = true
        failureFlashTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            self?.processingFailureFlashActive = false
        }
    }

    /// One take's pipeline, run as its `TakeJob`'s `Task`: `processTake` (finalize → gates →
    /// transcribe → transform, concurrent across jobs), then the ordered tail (paste → completion
    /// sound → persist) gated behind the predecessor's settlement latch. Every `guard generation ==
    /// takeGeneration` of the old single-take path becomes `guard !job.cancelled` past capture — a new
    /// take starting can no longer invalidate this one.
    private func runTake(_ job: TakeJob) async {
        let t0 = Date()
        let outcome = await practice.settle(job, processTake(job))

        // Capture-order tail: hold until the predecessor's tail has settled, so paste AND history land
        // in the order takes were recorded even when a later take transcribed first — and a discard
        // waits here too before releasing its successor, so a fast discard can't leapfrog a slow
        // predecessor's persist. The `defer` settles THIS job's latch (freeing its successor) and drops
        // it from the queue, but only AFTER that ordering is honored — total across every outcome, so
        // no successor is ever left waiting on an unsettled latch. Placed after the wait deliberately.
        await job.predecessorLatch?.wait()
        defer { settleAndRemove(job) }
        var settledOutcome = "discarded"
        switch outcome {
        case .discard:
            if practice.didType(job.trace.id) { playSound(completeSoundName) }
        case .persist(let entry):
            settledOutcome = "persisted"
            if await persistReconciled(entry, fileURL: job.takeFileURL, job: job) == false {
                settledOutcome = "notPersisted"
            }
        case .deliver(var entry):
            // Pause or cancel could have landed during the predecessor wait above — re-check before
            // pasting so a take the user just paused/cancelled doesn't leak into the focused app.
            if job.cancelled {
                settledOutcome = "persisted"
                entry.appendNote(
                    Self.cancelledMessage(
                        stalled: job.stalled, phase: job.phase, audioSaved: job.takeFileURL != nil))
                if await persistReconciled(entry, fileURL: job.takeFileURL, job: job) == false {
                    settledOutcome = "notPersisted"
                }
            } else if isPaused {
                settledOutcome = "persisted"
                entry.appendNote("Paused — not delivered")
                if await persistReconciled(entry, fileURL: job.takeFileURL, job: job) == false {
                    settledOutcome = "notPersisted"
                }
            }
            // An MCP client holds the dictation route and `offer` handed this take to it. The route
            // is a delivery target, not a mirror: the take is persisted and chimes while nothing
            // touches the clipboard and no ⌘V is posted, whatever the delivery mode. Both calls are
            // synchronous on the main actor with nothing suspending between them, so the pair is
            // atomic and the condition reads as the single check it is.
            else if dictationRouter.isRouting,
                dictationRouter.offer(
                    RoutedTake(
                        id: entry.id, date: entry.date,
                        // Exactly what the paste path would have delivered: the preset's output when
                        // one ran, else the already snippet-expanded transcript.
                        text: entry.transformedText ?? entry.transcript,
                        originApp: job.deliveryOrigin?.name))
            {
                job.phase = .delivering
                settledOutcome = "routed"
                let client = dictationRouter.holder?.clientLabel ?? "none"
                Log.event(
                    .delivery, .info,
                    "delivery.start mode=route chars=\((entry.transformedText ?? entry.transcript).count) client=\(LogRedact.message(client))",
                    take: job.trace)
                Log.event(.delivery, .info, "delivery.end outcome=routed", take: job.trace)
                playSound(completeSoundName)
                if await persistReconciled(entry, fileURL: job.takeFileURL, job: job, delivered: true) == false {
                    settledOutcome = "notPersisted"
                }
            } else {
                job.phase = .delivering
                settledOutcome = "delivered"
                let deliveryStart = Date()
                let deliveryMode =
                    pasteAtCursor
                    ? (restoreClipboard ? "pasteRestore" : "pasteKeep")
                    : "copyOnly"
                let deliveryText = entry.transformedText ?? entry.transcript
                Log.event(
                    .delivery, .info,
                    "delivery.start mode=\(deliveryMode) chars=\(deliveryText.count) origin=\(job.deliveryOrigin?.name ?? "none")",
                    take: job.trace)
                var completedDelivery = false
                do {
                    try await Paster.deliver(
                        text: deliveryText, copyToClipboard: copyToClipboard,
                        pasteAtCursor: pasteAtCursor, pressEnterAfterPaste: pressEnterAfterPaste,
                        restoreClipboard: restoreClipboard, origin: job.deliveryOrigin,
                        isRecording: { [weak self] in self?.captureState == .recording })
                    // A stale auth/config card must not outlive a take that just delivered clean.
                    if job.takeFileURL != nil { WidgetCardCenter.shared.delivered(job.trace, latest: takeGeneration) }
                    Log.event(
                        .delivery, .info,
                        "delivery.end outcome=pasted latencyMs=\(Log.elapsedMs(since: deliveryStart))",
                        take: job.trace)
                    completedDelivery = true
                } catch {
                    Log.event(
                        .delivery, .error,
                        "delivery.end outcome=failed latencyMs=\(Log.elapsedMs(since: deliveryStart)) errorType=\(String(describing: type(of: error))) message=\(LogRedact.message(error.localizedDescription))",
                        take: job.trace)
                    entry.appendNote(FailurePhase.delivery.historyMessage(error))
                    await surfaceFailure(error, phase: .delivery)
                }
                // Rings only when the delivery actually landed — a hard paste failure mustn't chime
                // over a delivery that didn't happen.
                if completedDelivery { playSound(completeSoundName) }
                if await persistReconciled(
                    entry, fileURL: job.takeFileURL, job: job, delivered: completedDelivery) == false
                {
                    settledOutcome = "notPersisted"
                }
            }
        }
        Log.event(
            .pipeline, .info,
            "take.settled outcome=\(settledOutcome) queueDepth=\(processingJobs.count { $0 !== job }) totalMs=\(Log.elapsedMs(since: t0))",
            take: job.trace)
    }

    /// The processing half of `runTake`: finalize the recording, run the four discard gates,
    /// transcribe, and transform. Returns what the ordered tail should do with the result. The
    /// capture-half guards (generation + `captureState`) stay in generation form — they protect the
    /// shared capture claim against a discard/salvage/new-take racing this stop; everything past capture
    /// guards on `job.cancelled`, so a new take can't invalidate this one mid-flight.
    private func processTake(_ job: TakeJob) async -> TakeOutcome {
        guard let liveTake = job.liveTake else { return .discard }
        let heardBeforeSession = liveTake.trace.pressedAt.duration(to: liveTake.startedAt) / .seconds(1)
        let audioSeconds = liveTake.recordedSeconds + heardBeforeSession
        let deadline = terminalDeadline(liveTake.config, audioSeconds)
        let result = await liveTake.waitForTerminal(deadline: deadline)
        if result.timedOut, let deadline {
            abandonTimedOutTake(liveTake, deadline: deadline, ownsCapture: capturingJob === job)
        }
        job.takeFileURL = result.audioFileURL
        let config = liveTake.config
        let provider = config.provider
        let model = config.model
        let customModel = config.customModelID
        let duration = TakeAudioFile.duration(sampleCount: result.sampleCount)
        let audioError = result.audioError
        var entry = RecordingEntry(
            id: UUID(), date: Date(), duration: duration, transcript: "", transformedText: nil,
            provider: provider.label,
            model: provider == .custom ? customModel : model,
            errorMessage: audioError.map {
                "Recording audio history failed — \(ErrorPresenter.transcriptionMessage(for: $0))"
            },
            fileName: liveTake.destinationURL.lastPathComponent)
        // Surface the audio-save failure once. If the turn also failed (the `.failed` case below),
        // that terminal failure owns the surfacing — don't double-post a card for the same take.
        if let audioError, !result.event.isFailure {
            await surfaceFailure(audioError, phase: .transcription, take: job.trace)
        }

        switch result.event {
        case .cancelled(_, let verdict):
            if liveTake.disposition == .discardLive || verdict != nil {
                // The engine hands over a fully detailed verdict; matching only the case name used
                // to throw the numbers away, which made four weeks of takes discarded at a silent
                // mic indistinguishable from "the user said nothing" in the log.
                if let line = Self.discardLogLine(for: verdict) {
                    Log.event(.pipeline, .notice, line, take: job.trace)
                }
                if case .tooQuiet = verdict { await notifyNoSpeech(for: job) }
                // The engine may have finalized audio to disk before the cancel verdict landed —
                // dispose it so it doesn't orphan, matching the empty-transcript discard path below.
                if let fileURL = job.takeFileURL {
                    Task { await TakeFileIO.dispose(fileURL, toTrash: deleteToTrash) }
                }
                return .discard
            }
            if liveTake.disposition == .quitSalvage {
                entry.errorMessage = "Recording saved, but the app quit before it could be transcribed."
            } else {
                entry.errorMessage = Self.cancelledMessage(stalled: job.stalled, phase: job.phase)
            }
            return .persist(entry)
        case .failed(let failure):
            if job.cancelled { return cancelledOutcome(entry, job, stalled: job.stalled) }
            let error = EngineFailureMessages.error(for: failure)
            if liveTake.isRecordingFailure(failure) {
                if microphoneNotice == .statusForTake(job.trace.id) { microphoneNotice = .errorCard }
                entry.errorMessage = "Recording failed — \(EngineFailureMessages.userMessage(for: failure))"
                flashProcessingFailure()
                await surfaceFailure(error)
            } else {
                entry.errorMessage = FailurePhase.transcription.historyMessage(error)
                flashProcessingFailure()
                await surfaceFailure(error, phase: .transcription, account: config.provider.keychainAccount)
            }
            return .persist(entry)
        case .completed(let transcriptResult):
            let rawTranscript = transcriptResult.text
            let transcribeStalled = job.stalled
            clearStall(job)
            guard !job.cancelled else { return cancelledOutcome(entry, job, stalled: transcribeStalled) }
            let transcript = TranscriptionOutputFilter.filter(rawTranscript, removeFillerWords: job.removeFillerWords)
            guard !transcript.isEmpty else {
                Log.event(
                    .stt, .notice,
                    "stt.filtered rawChars=\(rawTranscript.count) finalChars=0 decision=discard reason=emptyAfterFilter",
                    take: job.trace)
                await notifyNoSpeech(for: job)
                if let fileURL = job.takeFileURL {
                    Task { await TakeFileIO.dispose(fileURL, toTrash: deleteToTrash) }
                }
                return .discard
            }
            let snippets = job.snippets
            let (expanded, firedSnippets) = SnippetExpander.expand(transcript, snippets: snippets)
            entry.transcript = expanded
            entry.parts = RecordingPart.parts(
                from: transcriptResult.segments, removeFillerWords: job.removeFillerWords)
            // A long take with parts that failed still delivers, gap markers in place; the note names
            // the first failed part and the card says so once.
            let partsMessage = RecordingPart.failureMessage(for: entry.parts)
            if let partsMessage {
                entry.appendNote(partsMessage)
                flashProcessingFailure()
                await surfaceFailure(
                    PartialTranscriptionError(message: partsMessage), phase: .transcription, take: job.trace)
            }
            Log.event(
                .stt, .info,
                "stt.filtered rawChars=\(rawTranscript.count) finalChars=\(expanded.count) fillerRemoval=\(job.removeFillerWords) snippetsFired=\(firedSnippets.count)",
                take: job.trace)
            guard !job.cancelled else { return cancelledOutcome(entry, job, stalled: transcribeStalled) }

            if isPaused {
                entry.appendNote("Paused — not delivered")
                return .persist(entry)
            }

            if let transformation = job.transformation {
                let context = await job.contextCapture?.value
                job.phase = .transforming
                armStall(job)
                let transformStart = Date()
                Log.event(
                    .transform, .info,
                    "transform.start presetID=\(transformation.id) provider=\(transformation.providerLabel) model=\(transformation.model) inputChars=\(expanded.count) contextChars=\((context?.selectedText?.count ?? 0) + (context?.clipboard?.count ?? 0))",
                    take: job.trace)
                do {
                    let prompt = composedSystemPrompt(
                        transformation.systemPrompt, preserving: firedSnippets, config: config, context: context)
                    let transformed = try await runTransformation(
                        transformation.runnableProvider(), transformation.model, prompt, expanded)
                    if !TransformationContract.missingGapMarkers(output: transformed, transcript: expanded).isEmpty {
                        throw LLMError.droppedGapMarkers
                    }
                    let transformStalled = job.stalled
                    clearStall(job)
                    guard !job.cancelled else { return cancelledOutcome(entry, job, stalled: transformStalled) }
                    entry.transformedText = transformed
                    Log.event(
                        .transform, .info,
                        "transform.end latencyMs=\(Log.elapsedMs(since: transformStart)) outputChars=\(transformed.count)",
                        take: job.trace)
                } catch {
                    let transformStalled = job.stalled
                    clearStall(job)
                    guard !job.cancelled else { return cancelledOutcome(entry, job, stalled: transformStalled) }
                    Log.event(
                        .transform, .error,
                        "transform.failed fallback=rawTranscript latencyMs=\(Log.elapsedMs(since: transformStart)) errorType=\(String(describing: type(of: error))) message=\(LogRedact.message(error.localizedDescription))",
                        take: job.trace)
                    entry.appendNote(FailurePhase.transformation.historyMessage(error))
                    await surfaceFailure(
                        error, phase: .transformation,
                        account: (try? transformation.runnableProvider())?.keychainAccount, take: job.trace)
                }
            }
            return .deliver(entry)
        }
    }

    /// The cancelled-take outcome: index the take with the wording for the phase it was cancelled in,
    /// without pasting. Audio is kept, so the cancelled recording still lands in history in order.
    private func cancelledOutcome(_ entry: RecordingEntry, _ job: TakeJob, stalled: Bool) -> TakeOutcome {
        var cancelled = entry
        cancelled.appendNote(
            Self.cancelledMessage(stalled: stalled, phase: job.phase, audioSaved: job.takeFileURL != nil))
        return .persist(cancelled)
    }

    /// History wording for a cancelled take. A cancel while the stall warning showed is the user giving
    /// up on a hung connection — say so, rather than blaming them for a network failure; otherwise the
    /// wording names the phase the cancel landed in. `.delivering` isn't cancellable (the paste is
    /// committed), so it maps to the transcription wording defensively. Pure and unit-tested — `stalled`
    /// is passed in (captured before `clearStall` resets it) so the stalled wording is actually reachable.
    static func cancelledMessage(stalled: Bool, phase: TakeJob.Phase, audioSaved: Bool = true) -> String {
        let savedSuffix = audioSaved ? " — audio saved" : ""
        if stalled { return "Cancelled while the connection was stalled\(savedSuffix)" }
        switch phase {
        case .transforming: return "Cancelled during transformation"
        case .transcribing, .delivering: return "Cancelled during transcription\(savedSuffix)"
        }
    }

    /// Cancels a job's stall timer and clears its stalled flag — the network call it was timing has
    /// resolved (or is about to), so the job is no longer the thing that could be stuck.
    private func clearStall(_ job: TakeJob) {
        job.stallTask?.cancel()
        job.stalled = false
    }

    /// Re-runs transcription for a recording whose cloud attempt failed, against its already-saved
    /// audio file and the CURRENT provider settings (which may differ from the original attempt).
    /// No transformation step — recovering the raw words is the whole point, and any transformation
    /// the entry carried is cleared with the transcript it was a rewrite of. Fully independent of
    /// the live dictation pipeline: never touches `captureState`, `processingJobs`, `takeGeneration`,
    /// the widget, or paste.
    func retranscribe(_ id: UUID, using fixedConfig: DictationConfig? = nil) async {
        guard !retranscribingIDs.contains(id) else { return }
        guard var entry = store.recordings.first(where: { $0.id == id }) else { return }
        let config = fixedConfig ?? dictationConfig(snippets: store.snippets)
        if let error = TakeSelection(config: config, key: .init(provider: config.provider)).preflightError {
            WidgetCardCenter.shared.postError(error)
            return
        }
        guard FileManager.default.fileExists(atPath: entry.fileURL.path) else {
            entry.errorMessage = "Audio file is missing — nothing to retranscribe"
            store.replaceRecording(entry)
            return
        }
        retranscribingIDs.insert(id)
        defer { retranscribingIDs.remove(id) }
        // The app's own decode-memory gate, not the provider's upload ceiling — that one lives in
        // the engine descriptor and raises its own error further down.
        if config.provider != .local,
            let fileSize = await TakeFileIO.size(entry.fileURL), fileSize > maxRetranscribeFileBytes
        {
            entry.errorMessage = TranscriptionError.fileTooLarge.localizedDescription
            store.replaceRecording(entry)
            return
        }

        if config.provider == .local { retranscriptionModelIDs[id] = config.model }
        defer { retranscriptionModelIDs[id] = nil }
        do {
            let samples = try await TakeSamples.decode(fileURL: entry.fileURL)
            let engine = try makeSTTEngine(config)
            let start = Date()
            let results = engine.transcribe(.samples(samples, sampleRate: TakeSamples.sampleRate))
            var final: STTResult?
            for try await result in results where result.state == .final { final = result }
            guard let final else { throw TakeSamplesError.conversionFailed }
            Log.event(
                .stt, .info,
                "stt.end operation=retranscribe recordingID=\(entry.id) latencyMs=\(Log.elapsedMs(since: start)) rawChars=\(final.text.count)"
            )
            let transcript = TranscriptionOutputFilter.filter(final.text, removeFillerWords: removeFillerWords)
            guard !transcript.isEmpty else {
                entry.errorMessage = "Nothing transcribed — no speech detected"
                store.replaceRecording(entry)
                return
            }
            let (expanded, _) = SnippetExpander.expand(transcript, snippets: store.snippets)
            // The old transformed text belongs to the *old* transcript — keeping it would leave the
            // entry showing a rewrite of words that are no longer there. Retranscription recovers
            // the raw words and nothing else (no transformation step runs here).
            entry = RecordingEntry(
                id: entry.id, date: entry.date, duration: entry.duration, transcript: expanded,
                transformedText: nil, provider: config.provider.label,
                model: config.provider == .custom ? config.customModelID : config.model,
                errorMessage: nil, fileName: entry.fileName,
                parts: RecordingPart.parts(from: final.segments, removeFillerWords: removeFillerWords))
            entry.errorMessage = RecordingPart.failureMessage(for: entry.parts)
            store.replaceRecording(entry)
        } catch {
            Log.event(
                .stt, .error,
                "stt.failed operation=retranscribe recordingID=\(entry.id) errorType=\(String(describing: type(of: error))) domain=\((error as NSError).domain) code=\((error as NSError).code) message=\(LogRedact.message(error.localizedDescription))"
            )
            entry.errorMessage = FailurePhase.transcription.historyMessage(error)
            store.replaceRecording(entry)
            flashProcessingFailure()
            await surfaceFailure(error, phase: .transcription, account: config.provider.keychainAccount)
        }
    }

    /// Cancels the in-flight take — the live recording or the newest still-processing take — WITHOUT
    /// disarming a Voice Activated listening session, so a widget "stop this take" leaves hands-free
    /// listening running (it drops back to Listening for the next utterance). The cancel *hotkey* uses
    /// `cancelDictation`, which also tears listening down. Older jobs keep processing and deliver.
    func cancelActiveTake() async {
        await cancelLiveCaptureOrNewestJob()
    }

    // MARK: - Voice sampling

    func startVoiceSample(_ id: UUID = UUID()) async -> Bool {
        guard !meetingLeaseHeld, !isQuitting else {
            Log.event(
                .pipeline, .notice,
                "voiceSample.rejected reason=\(isQuitting ? "quitting" : "meetingCaptureLease")")
            return false
        }
        bluetoothMicReuse.cancel()
        if let voiceSampleID { cancelVoiceSample(voiceSampleID) }
        voiceSampleID = id
        pendingStartToken = nil
        speech.stop()
        if isListening || isStartingListening {
            resumeListeningAfterVoiceSample = true
            stopListening()
        }
        if Self.captureCancelAction(
            capturing: captureState == .recording, hasCapturingJob: capturingJob != nil) == .discardLiveTake
        {
            Log.event(
                .pipeline, .notice, "take.cancel action=discardCapture phase=recording reason=voiceSample",
                take: liveTrace)
            await discardActiveTake()
        }
        if let barrier = captureTeardownTask { await barrier.value }
        guard voiceSampleID == id, !meetingLeaseHeld, !isPaused, captureState == .idle else {
            cancelVoiceSample(id)
            return false
        }
        speech.stop()
        stopRequested = false
        pendingCancellation = nil
        captureState = .recording
        speech.holdForCapture()
        microphoneState = .starting
        voiceSampleError = nil
        let trace = TakeTrace(id: id, generation: takeGeneration + 1)
        liveTrace = trace
        let destination = Store.recordingsDirectory.appending(path: "\(UUID().uuidString)-inprogress.m4a")
        Log.event(.pipeline, .info, "voiceSample.start gen=\(trace.generation)", take: trace)
        startTask = Task { [weak self] in
            guard let self, self.voiceSampleID == id else { return }
            let config = self.dictationConfig(snippets: [], voiceSample: true)
            guard
                let live = await self.claimCapture(
                    config: config, destination: destination), self.voiceSampleTake === live
            else { return }
        }
        await startTask?.value
        let started = voiceSampleTake?.trace.id == id && capturingTake === voiceSampleTake
        if !started { cancelVoiceSample(id) }
        return started
    }

    private func restoreListeningAfterVoiceSample() {
        guard resumeListeningAfterVoiceSample, voiceSampleID == nil, !isQuitting else { return }
        resumeListeningAfterVoiceSample = false
        if meetingLeaseHeld { restoreListeningAfterMeeting = true } else { startListening() }
    }

    func cancelVoiceSample(_ id: UUID) {
        guard voiceSampleID == id else { return }
        voiceSampleID = nil
        voiceSampleTake?.disposition = .discardLive
        if let file = voiceSampleTake?.result?.audioFileURL { voiceSampleFiles.discard(file) }
        voiceSampleTake = nil
        if captureState == .recording, liveTrace?.id == id {
            Log.event(.pipeline, .notice, "voiceSample.discard", take: liveTrace)
            discardActiveTakeClaimingPipeline()
        }
        guard let captureTeardownTask else { return restoreListeningAfterVoiceSample() }
        Task {
            await captureTeardownTask.value
            restoreListeningAfterVoiceSample()
        }
    }

    func finishVoiceSample(_ id: UUID? = nil) async -> URL? {
        guard let live = voiceSampleTake, id == nil || live.trace.id == id else { return nil }
        if capturingTake === live { await live.session.send(.stopTurn) }
        let deadline: Duration = .seconds(10)
        let result = await live.waitForTerminal(deadline: deadline)
        guard voiceSampleTake === live else { return nil }
        voiceSampleID = nil
        voiceSampleTake = nil
        defer { restoreListeningAfterVoiceSample() }
        if capturingTake === live { freeCapture() }
        if self.liveTake === live { self.liveTake = nil }
        if result.timedOut {
            live.disposition = .discardLive
            abandonTimedOutTake(live, deadline: deadline, ownsCapture: false)
        }
        Log.event(.pipeline, .info, "voiceSample.stop captured=\(result.audioFileURL != nil)", take: live.trace)
        guard result.audioFileURL != nil,
            TakeAudioFile.duration(sampleCount: result.sampleCount) >= ClonedVoiceStore.minSampleSeconds
        else {
            if let url = result.audioFileURL { voiceSampleFiles.discard(url) }
            voiceSampleError =
                result.audioFileURL == nil
                ? "Recording didn't produce any audio — try again."
                : "That sample was too short — PocketTTS needs at least a second of speech."
            return nil
        }
        voiceSampleError = nil
        return result.audioFileURL
    }

    /// Seconds of audio per multiple of the 330 s STT watchdog, so the backstop grows with the take:
    /// 20 s keeps 330 s, 600 s gets 660 s, 50 minutes 3,300 s, 2 hours 7,920 s.
    ///
    /// Derivation: one upload attempt's deadline is `d = STTHTTP.timeout(forUploadBytes:)` and the
    /// HTTP layer may spend `2d` on it (its stale-connection retry). A part of a segmented take may
    /// add two `Retry-After` waits of at most `STTSegmentedRun.maxRetryAfterSeconds` (60 s) plus
    /// ~10 s of encoding, so its worst case is `2d + 130`. The worst parts: a 600 s uncompressed WAV
    /// part (19.2 MB, `d` = 237 s) costs 604 s, a 1,200 s ElevenLabs WAV part (38.4 MB, `d` = 300 s)
    /// 730 s. Parts run `STTSegmentedRun.maxConcurrentSegments` (4) at a time, so a take of `k`
    /// 600 s parts runs `ceil(k/4)` waves of 604 s against a budget of `2k × 330` s; a one-part
    /// 600 s take has no part retries and needs `2 × 237` = 474 s against 660 s, which the flat
    /// 330 s did not cover with compression off. `TimeoutHierarchyTests` recomputes this from the
    /// engine's constants.
    static let sttTimeoutAudioSpan: Double = 300

    /// The app-side wait for a take's terminal event: the engine's watchdog for this much audio plus
    /// 30 s for the terminal to arrive, so the engine always reports its own timeout first. Nil for
    /// takes with no watchdog (local models, voice samples). `audioSeconds` must not undercount the
    /// take, or this would fire before the engine's watchdog.
    static func terminalDeadline(for config: DictationConfig, audioSeconds: Double) -> Duration? {
        guard config.policy.sttTimeoutSeconds > 0 else { return nil }
        return .seconds(config.policy.sttTimeoutSeconds(forAudioSeconds: audioSeconds) + 30)
    }

    /// Cancels whatever is in flight, newest-first: a take mid-`stop()` finalize is marked cancelled (kept
    /// and persisted with the cancelled wording — its `runTake` still owns capture, so the finalized file
    /// is neither deleted nor left orphaned), a genuine pre-hand-off recording is discarded, and with
    /// nothing capturing the newest still-processing job is cancelled. Shared by `cancelActiveTake` (which
    /// leaves listening armed) and `cancelDictation` (which tears it down first).
    /// `keepLiveAudio` flips the pre-hand-off branch from discard to keep: a system sleep ends the
    /// capture on the user's behalf, so the samples already recorded are the only copy and must not
    /// be thrown away the way a deliberate cancel throws them away.
    private func cancelLiveCaptureOrNewestJob(keepLiveAudio: Bool = false) async {
        bluetoothMicReuse.cancel()
        switch Self.captureCancelAction(
            capturing: captureState == .recording, hasCapturingJob: capturingJob != nil)
        {
        case .cancelCapturingJob:
            guard let job = capturingJob else { return }
            Log.event(.pipeline, .notice, "take.cancel action=cancelCapturingJob phase=\(job.phase)", take: job.trace)
            if !keepLiveAudio, !job.cancelled { lastCancelledTakeID = job.trace.id }
            job.cancelled = true
            job.task?.cancel()
            Task { await job.liveTake?.cancel(disposition: .cancelButSave) }
        case .discardLiveTake:
            guard keepLiveAudio else {
                Log.event(.pipeline, .notice, "take.cancel action=discardCapture phase=recording", take: liveTrace)
                if let id = recordingTake?.id { lastCancelledTakeID = id }
                await discardActiveTake()
                return
            }
            // Hand off first so the take gets a job (and a history row), then cancel that job —
            // the same cancel-but-save shape as the branch above.
            Log.event(
                .pipeline, .notice, "take.cancel action=cancelCapture phase=recording keepAudio=true", take: liveTrace)
            beginDelivery()
            guard let job = capturingJob else { return }
            job.cancelled = true
            job.task?.cancel()
            Task { await job.liveTake?.cancel(disposition: .cancelButSave) }
        case .cancelNewestJob:
            cancelNewestJob()
        }
    }

    /// The machine is about to suspend. The capture graph does not survive sleep — the take would
    /// run to the engine's own terminal on wake with whatever it managed to record and no
    /// explanation — so stop it here and KEEP its audio, and disarm voice-activated listening
    /// rather than leave it holding the shared input across the suspend.
    ///
    /// Deliberately scoped to capture: a take already transcribing is left alone, because
    /// cancelling a network call the system is about to pause loses words for no gain.
    func handleSystemSleep() async {
        bluetoothMicReuse.cancel()
        let wasListening = isListening || isStartingListening
        guard captureState == .recording || wasListening else { return }
        Log.event(
            .pipeline, .notice,
            "app.sleep capturing=\(captureState == .recording) listening=\(wasListening)")
        if wasListening { stopListening() }
        // `stopListening()` can hand a mid-utterance take off, which leaves capture claimed by a
        // job — that case falls to the cancel-but-save branch below, exactly as a cancel press does.
        guard captureState == .recording else { return }
        await cancelLiveCaptureOrNewestJob(keepLiveAudio: true)
    }

    /// Cancels an in-flight dictation — the global "cancel" hotkey's action. Newest-first, one item
    /// per press: an armed Voice Activated session and the live recording are torn down; otherwise the
    /// newest still-processing job is marked cancelled and its `Task` cancelled (the pending STT/LLM
    /// `URLSession` call unwinds), then it persists in capture order with the cancelled wording. Older
    /// jobs keep processing. A no-op with nothing in flight.
    func cancelDictation() async {
        pendingStartToken = nil
        // The cancel hotkey aborts everything in flight — silence agent speech too.
        speech.stop()
        if isListening || isStartingListening {
            // Mid-utterance, `stopListening()`'s `finishUtteranceIfSpeaking` synchronously fires
            // `onSpeechEnd` → `beginDelivery`, which — `captureState` still `.recording` — creates the
            // capturing job and hands the take off. `cancelLiveCaptureOrNewestJob` below then marks THAT
            // job cancelled (the cancel-during-finalize path), so the utterance persists with the
            // cancelled wording rather than being discarded. With no utterance in flight capture is
            // already idle, so the cancel falls through to the newest processing job.
            stopListening()
        }
        await cancelLiveCaptureOrNewestJob()
    }

    /// Marks the newest not-yet-cancelled job cancelled and cancels its `Task` so its pending network
    /// call unwinds; the job persists in order through its own ordered tail. One job per call, so a
    /// cancel press never reaches past the newest in-flight take.
    private func cancelNewestJob() {
        guard let newest = processingJobs.last(where: { !$0.cancelled }) else { return }
        bluetoothMicReuse.invalidate(takeID: newest.trace.id)
        Log.event(.pipeline, .notice, "take.cancel action=cancelNewest phase=\(newest.phase)", take: newest.trace)
        if newest.phase != .delivering { lastCancelledTakeID = newest.trace.id }
        newest.cancelled = true
        newest.task?.cancel()
        Task { await newest.liveTake?.cancel(disposition: .cancelButSave) }
    }

    /// Stops the capture and deletes its take, if a recording is in progress. Setting `captureState =
    /// .idle` before the first `await` makes any racing `beginDelivery`/`processTake` (hold-mode
    /// key-up, or a VAD `onSpeechEnd`) no-op at its `guard captureState == .recording`.
    private func discardActiveTake() async {
        guard captureState == .recording else { return }
        let generation = takeGeneration
        let live = capturingTake
        freeCapture()
        let task = Task { await self.finishDiscard(generation: generation, liveTake: live) }
        captureTeardownTask = task
        await task.value
    }

    /// `discardActiveTake` for synchronous callers (`togglePause`): the capture claim must land in the
    /// same run-loop turn — before `stopListening()` can fire a VAD end-of-utterance `beginDelivery` —
    /// so only the capture teardown moves into a task of its own.
    private func discardActiveTakeClaimingPipeline() {
        guard captureState == .recording else { return }
        let generation = takeGeneration
        let live = capturingTake
        freeCapture()
        let task = Task { await self.finishDiscard(generation: generation, liveTake: live) }
        captureTeardownTask = task
    }

    /// The `startTask` serialization matches `processTake`'s: a discard landing during session construction
    /// would otherwise find nothing to stop and leave the capture running once `start` resumed.
    private func finishDiscard(generation: Int, liveTake: LiveTake?) async {
        await startTask?.value
        guard generation == takeGeneration else {
            captureTeardownTask = nil
            return
        }
        startTask = nil
        guard let liveTake else {
            captureTeardownTask = nil
            return
        }
        await liveTake.cancel(disposition: .discardLive)
        let deadline: Duration = .seconds(10)
        let result = await liveTake.waitForTerminal(deadline: deadline)
        if self.liveTake === liveTake { self.liveTake = nil }
        if result.timedOut { abandonTimedOutTake(liveTake, deadline: deadline, ownsCapture: false) }
        captureTeardownTask = nil
    }

    /// A terminal wait ran out its deadline, so the take's engine session is wedged. Capture goes
    /// back first (when this take still holds it) so the hotkey works again, then the session shuts
    /// down in a task of its own. Never await that shutdown here: it waits on the input's lifecycle
    /// lock, and `runTake` settles this job's latch for its successor only after `processTake`
    /// returns.
    private func abandonTimedOutTake(_ live: LiveTake, deadline: Duration, ownsCapture: Bool) {
        bluetoothMicReuse.invalidate(takeID: live.trace.id)
        if ownsCapture { freeCapture() }
        if self.liveTake === live { self.liveTake = nil }
        if voiceSampleTake === live { voiceSampleTake = nil }
        Log.event(
            .pipeline, .error,
            "take.terminal outcome=timeout deadlineSeconds=\(deadline.components.seconds)", take: live.trace)
        let session = live.session
        Task { await session.shutdown() }
    }

    private func persistReconciled(
        _ take: RecordingEntry, fileURL: URL?, job: TakeJob, delivered: Bool = false
    ) async -> Bool {
        var entry = take
        guard fileURL != nil || !entry.transcript.isEmpty else { return false }
        if let fileURL {
            do {
                try await TakeFileIO.relocate(fileURL, into: Store.recordingsDirectory)
            } catch {
                Log.event(
                    .storage, .error,
                    "recording.relocate outcome=failed error=\(LogRedact.message(error.localizedDescription))",
                    take: job.trace)
                await surfaceFailure(error, phase: .transcription)
                guard !entry.transcript.isEmpty else { return false }
                entry.appendNote("Recording audio history failed — \(error.localizedDescription)")
            }
        }
        // Insert into memory — the session shows the take regardless of disk outcome.
        store.addRecording(entry)
        // Synchronous write — propagate failures distinctly from a relocation failure.
        do {
            try await store.persist()
            return true
        } catch {
            let message = error.localizedDescription
            var updated = entry
            updated.appendNote(
                delivered
                    ? "Delivered, but couldn't save to history — \(message)"
                    : "Couldn't save to history — \(message)")
            store.replaceRecording(updated)
            Log.event(
                .storage, .fault,
                "recording.persist outcome=failed error=\(LogRedact.message(message))",
                take: job.trace)
            WidgetCardCenter.shared.postError(error, headline: "History couldn’t be saved")
            await Notifier.notifyFailure(error)
            return false
        }
    }

    /// Whether a prewarm should start now. Pure so the latch is testable without loading a model:
    /// the guard that matters is `warmingModelID`, an *identity* latch rather than a boolean — a
    /// warm already running for this exact model is the only one worth skipping.
    static func shouldPrewarm(
        provider: STTProviderKind, model: String, downloaded: @autoclosure () -> Bool, warmingModelID: String?
    ) -> Bool {
        provider == .local && warmingModelID != model && downloaded()
    }

    /// Fires a fire-and-forget engine adapter warmup through the same cache the next take uses
    /// with, so a real transcription later in this take finds the model already warm instead of
    /// paying its cold-load cost on top of the take itself: seconds from CoreML's compile cache,
    /// minutes when the model must first be compiled for this Mac. `sttModelPreparing` follows
    /// `ModelPreparingNotice`: the selected model's own load past its delay, not the warmup decode.
    /// No-op for cloud providers, a model that isn't downloaded, or a warm already in flight *for
    /// that same model* (the engine's `SingleEntryCache` dedupes concurrent loads anyway; this just
    /// avoids Task spam).
    /// A switch to a different model while one is warming starts the new warm immediately, and the
    /// task re-checks the selection once it finishes so a switch that lands mid-`prepare()` is
    /// picked up too. Never awaited — a slow or failing load must not delay or fail the pipeline;
    /// errors are swallowed here. Called from launch, provider/model changes in Settings, and
    /// record start so every path into local dictation finds the resident model already loaded.
    func prewarmLocalModelIfNeeded() {
        let provider = sttProvider
        let model = sttModel
        if provider != .local || model != warmingModelID {
            preparingNotice.withdraw()
        } else {
            preparingNotice.admit(warmGeneration)
        }
        guard
            Self.shouldPrewarm(
                provider: provider, model: model,
                downloaded: LocalModelStore.isDownloaded(model), warmingModelID: warmingModelID)
        else { return }
        warmGeneration += 1
        let generation = warmGeneration
        preparingNotice.admit(generation)
        warmingModelID = model
        sttModelWarming = true
        let config = dictationConfig(snippets: store.snippets)
        Task {
            defer {
                // Only the newest warm may clear the latch: an older one — even for the same model,
                // after an A → B → A switch — has been superseded.
                if self.warmGeneration == generation {
                    self.warmingModelID = nil
                    self.sttModelWarming = false
                    // The selection may have changed while `prepare()` ran — that call saw the old
                    // guard and returned, so re-arm for whatever is selected now.
                    if self.sttModel != model { self.prewarmLocalModelIfNeeded() }
                }
            }
            do {
                let engine = try makeSTTEngine(config)
                if let loader = engine as? any LocalModelLoading {
                    preparingNotice.watch(loader, generation: generation)
                }
                try await engine.prepare()
            } catch {
                Log.event(
                    .stt, .notice,
                    "stt.local.prewarm outcome=failed error=\(LogRedact.message(error.localizedDescription))")
            }
        }
    }

    /// Appends a spelling-preservation hint to a transformation's system prompt when the user has
    /// vocabulary terms configured — the same terms that bias STT decoding (`VocabularyTerms`)
    /// also steer the LLM away from "correcting" a name or acronym it doesn't recognize. When
    /// snippets fired on this transcript, a second suffix lists those inserted passages and tells the
    /// model to reproduce them verbatim, so a cross-language transform can't reword an expansion.
    private func composedSystemPrompt(
        _ base: String, preserving fired: [String], config: DictationConfig,
        context: RecordStartContext? = nil
    ) -> String {
        var result = base
        let terms = VocabularyTerms.parse(config.vocabulary)
        if !terms.isEmpty {
            result += "\n\nPreserve these exact spellings: \(terms.joined(separator: ", "))"
        }
        if !fired.isEmpty {
            let list = fired.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
            result +=
                "\n\nSome passages in the text were inserted verbatim from the user's saved snippets. "
                + "Reproduce each of the following passages exactly as written — do not translate, "
                + "rephrase, shorten, or reformat them:\n\(list)"
        }
        // The user's predefined transform context (always, when set) plus this take's captured
        // selection/clipboard, as an untrusted-reference `<context>` block. Nil when all are empty.
        if let block = RecordStartContext.contextBlock(userContext: config.contextPrompt, snapshot: context) {
            result += "\n\n" + block
        }
        return result
    }

    private func playSound(_ name: String) {
        guard soundsEnabled else { return }
        playSystemSound(name)
    }

    /// Posted when a take is discarded before delivery because there's nothing worth transcribing —
    /// the silence gate, the zero-byte/torn-file guard, or an empty transcript after output
    /// filtering. Deliberately excludes the sub-`minimumTakeDuration` tap discard, which is ordinary
    /// "changed my mind" user behavior, not something worth a notification. Suppressed per job by the
    /// device-disconnect path, which posts its own notice for the same event — one notice, not two.
    /// One line per discarded take, carrying the engine's own numbers. `nil` for a take dropped
    /// without a policy verdict (a user cancel) — that path logs its own reason.
    static func discardLogLine(for verdict: PolicyVerdict?) -> String? {
        switch verdict {
        case .tooQuiet(let peakDBFS, let floorDBFS):
            "take.discarded reason=tooQuiet peakDBFS=\(peakDBFS) floorDBFS=\(floorDBFS)"
        case .tooShort(let seconds, let minimum):
            "take.discarded reason=tooShort seconds=\(seconds) minimum=\(minimum)"
        case nil: nil
        }
    }

    private func notifyNoSpeech(for job: TakeJob) async {
        guard !job.suppressNoSpeechNotice else { return }
        lastNoSpeechTakeID = job.trace.id
        await Notifier.notifyNoSpeech()
    }

    func handleDeviceLoss(_ loss: CaptureDeviceLoss) {
        bluetoothMicReuse.deviceLost(loss.deviceUID, for: loss.takeID)
        guard let take = capturingTake, take.trace.id == loss.takeID, !take.holdWhileOpening(loss),
            Self.shouldHandleDeviceDisconnect(
                capturing: captureState == .recording,
                hasCapturingJob: capturingJob != nil,
                deviceMatches: take.deviceUID == loss.deviceUID),
            !take.continueOnReplacement(of: loss)
        else { return }
        bluetoothMicReuse.invalidate(takeID: loss.takeID)
        let wasListening = isListening || isStartingListening
        (isListening, isStartingListening) = (false, false)
        resumeListeningOnUnpause = false
        resumeListeningOnReconnect = resumeListeningOnReconnect || wasListening
        releaseVoiceMonitor()
        microphoneState = .unavailable(loss.message)
        beginDelivery(suppressNoSpeechNotice: true)
        Task { await Notifier.notify(title: "Viky-voice", body: "\(loss.message) — recording stopped") }
    }
}

/// What `processTake` concluded a take needs from `runTake`'s ordered tail: drop it, index it without
/// pasting (cancelled / paused / failed), or paste-then-index (a clean transcript, or one whose
/// transform failed but whose raw words still deliver).
enum TakeOutcome {
    case discard
    case persist(RecordingEntry)
    case deliver(RecordingEntry)
}

/// A long take delivered with parts that failed: the error card's detail carries the history note.
struct PartialTranscriptionError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

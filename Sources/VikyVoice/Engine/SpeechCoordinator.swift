import Foundation
import Observation
import Synchronization
import VikyEngineAppleAudio
import VikyEngineCore
import VikyRust

/// Routes each request to the TTS adapter built from that request's snapshot.
///
/// EngineSession owns one TTSEngine for its lifetime. The dispatcher keeps that session alive while
/// allowing the app to enqueue requests that use different providers, models, and voices.
final class DispatchingTTSEngine: TTSEngine, @unchecked Sendable {
    let id = ModuleID(rawValue: "dispatching-tts")
    let capabilities = TTSCapabilities(
        voices: [], streamingAudioOut: true, outputSampleRate: 24_000)

    private let routes = Mutex<[TTSRequestID: any TTSEngine]>([:])
    private let output: ReportingAudioOutput

    init(output: ReportingAudioOutput) {
        self.output = output
    }

    func register(_ engine: any TTSEngine, for request: TTSRequestID) {
        routes.withLock { $0[request] = engine }
    }

    func remove(_ request: TTSRequestID) {
        _ = routes.withLock { $0.removeValue(forKey: request) }
    }

    func isAvailable() async -> Bool { true }

    func prepare() async throws(EngineFailure) {}

    func synthesize(_ request: TTSRequest) -> AsyncThrowingStream<TTSChunk, Error> {
        guard let engine = routes.withLock({ $0[request.id] }) else {
            return AsyncThrowingStream { continuation in
                continuation.finish(
                    throwing: EngineFailure(
                        module: .tts,
                        kind: .recoverable,
                        code: "speech-route-missing",
                        message: "no TTS adapter was registered for request \(request.id.rawValue)"))
            }
        }
        output.arm(request.id)
        return engine.synthesize(request)
    }

    func cancel(_ id: TTSRequestID) async {
        let engine = routes.withLock { $0[id] }
        await engine?.cancel(id)
    }
}

/// Decorates the real output with the one playback acknowledgement the engine does not expose.
final class ReportingAudioOutput: AudioOutput, @unchecked Sendable {
    private let output: any AudioOutput
    private let armedRequest = Mutex<TTSRequestID?>(nil)
    private let onPlaybackStarted: @Sendable (TTSRequestID) -> Void

    init(
        _ output: any AudioOutput,
        onPlaybackStarted: @escaping @Sendable (TTSRequestID) -> Void
    ) {
        self.output = output
        self.onPlaybackStarted = onPlaybackStarted
    }

    func arm(_ request: TTSRequestID) {
        armedRequest.withLock { $0 = request }
    }

    func devices() async throws(EngineFailure) -> [AudioDevice] {
        try await output.devices()
    }

    func setPreferredDevice(_ selection: AudioDeviceSelection) async {
        await output.setPreferredDevice(selection)
    }

    func beginUtterance(sampleRate: Double) async throws(EngineFailure) {
        try await output.beginUtterance(sampleRate: sampleRate)
        let request = armedRequest.withLock { request -> TTSRequestID? in
            defer { request = nil }
            return request
        }
        if let request { onPlaybackStarted(request) }
    }

    func enqueue(_ samples: [Float], sampleRate: Double) async throws(EngineFailure) {
        try await output.enqueue(samples, sampleRate: sampleRate)
    }

    func finishUtterance() async throws(EngineFailure) -> UtteranceOutcome {
        try await output.finishUtterance()
    }

    @discardableResult
    func flush() async -> Double {
        await output.flush()
    }

    func stop() async {
        armedRequest.withLock { $0 = nil }
        await output.stop()
    }

    func levelEvents() -> AsyncStream<AudioLevelSample> {
        output.levelEvents()
    }
}

@MainActor
private final class SpeechPlaybackAcknowledger: @unchecked Sendable {
    weak var coordinator: SpeechCoordinator?

    func acknowledge(_ request: TTSRequestID) {
        coordinator?.playbackStarted(for: request)
    }
}

@MainActor
private final class SpeechEventSink: @unchecked Sendable {
    weak var coordinator: SpeechCoordinator?

    func handle(_ event: EngineEvent) {
        coordinator?.handle(event)
    }
}

@MainActor
private final class SpeakWaiter {
    private var result: Result<SpeakResult, any Error>?
    private var continuation: CheckedContinuation<SpeakResult, any Error>?

    func wait() async throws -> SpeakResult {
        if let result { return try result.get() }
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
        }
    }

    @discardableResult
    func resolve(_ result: Result<SpeakResult, any Error>) -> Bool {
        guard self.result == nil else { return false }
        self.result = result
        guard let continuation else { return true }
        self.continuation = nil
        continuation.resume(with: result)
        return true
    }
}

@MainActor
private final class SpeechTerminal {
    private var isSettled = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isSettled { return }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func settle() {
        guard !isSettled else { return }
        isSettled = true
        let parked = waiters
        waiters.removeAll()
        for waiter in parked { waiter.resume() }
    }
}

@MainActor
private final class SpeechLedgerEntry {
    let sourceLabel: String?
    let playbackWaiter: SpeakWaiter?
    let terminal = SpeechTerminal()
    var playbackStarted = false
    var superseded = false
    let account: String?

    init(sourceLabel: String?, waitsForPlayback: Bool, account: String?) {
        self.account = account
        self.sourceLabel = sourceLabel
        playbackWaiter = waitsForPlayback ? SpeakWaiter() : nil
    }
}

@MainActor
private struct EngineSpeechRoute {
    let session: EngineSession
    let speechQueueLimit: Int
    let dispatcher: DispatchingTTSEngine
    let eventsReady: Task<AsyncStream<EngineEvent>, Never>
    let makeEngine: (ResolvedTTSSelection, String) throws -> any TTSEngine
    let makeEngineWithKey: ((ResolvedTTSSelection, String, String) throws -> any TTSEngine)?

    init(
        makeEngine: @escaping (ResolvedTTSSelection, String) throws -> any TTSEngine,
        makeEngineWithKey: ((ResolvedTTSSelection, String, String) throws -> any TTSEngine)? = nil,
        audioOutput: any AudioOutput, policy: SessionPolicy,
        acknowledger: SpeechPlaybackAcknowledger, eventSink: SpeechEventSink
    ) throws(EngineFailure) {
        let output = ReportingAudioOutput(
            audioOutput,
            onPlaybackStarted: { request in
                Task { @MainActor in acknowledger.acknowledge(request) }
            })
        let dispatcher = DispatchingTTSEngine(output: output)
        let session = try EngineSession(
            modules: EngineModules(tts: dispatcher, audioOutput: output), policy: policy)
        let eventsReady = Task { await session.events() }
        Task { @MainActor in
            for await event in await eventsReady.value {
                eventSink.handle(event)
            }
        }
        self.session = session
        self.dispatcher = dispatcher
        self.eventsReady = eventsReady
        self.makeEngine = makeEngine
        self.makeEngineWithKey = makeEngineWithKey
        speechQueueLimit = policy.speechQueueLimit
    }
}

private enum SpeechRuntime {
    case engine(EngineSpeechRoute)
    case rust(RustSpeechRoute)
    case unavailable(EngineFailure)
}

/// Owns the long-lived speech session and preserves the app's speech observable surface.
@MainActor
@Observable
final class SpeechCoordinator {
    private(set) var isSpeaking = false {
        didSet {
            if isSpeaking && !oldValue {
                NotificationCenter.default.post(name: BluetoothMicReuse.playbackStarting, object: nil)
            }
        }
    }
    @ObservationIgnored private(set) var speechLevel: Float = 0
    private(set) var sourceLabel: String?

    private let runtime: SpeechRuntime
    @ObservationIgnored var findClonedVoice: @Sendable (String) async -> URL? = { voice in
        await Task.detached(priority: .userInitiated) { ClonedVoiceStore.clonedVoiceURL(forID: voice) }.value
    }
    @ObservationIgnored private(set) var acceptingRequests = true
    @ObservationIgnored private var entries: [TTSRequestID: SpeechLedgerEntry] = [:]
    @ObservationIgnored private var queuedRequests: [TTSRequestID] = []
    @ObservationIgnored private var activeRequest: TTSRequestID?
    @ObservationIgnored private var preparingRequests: [(request: TTSRequestID, cancelled: Bool)] = []

    /// The in-flight `stop()` cancellation task. `speak()` awaits it before admission so a new
    /// request never registers while the previous one's cancellations are still being sent — the
    /// barge-in race where `stop()` supersedes and `speak()` then re-adds across the same snapshot.
    @ObservationIgnored private var cancelBarrier: Task<Void, Never>?

    /// True while a take records. Requests admitted meanwhile register in the ledger but wait in
    /// `heldSpeech` instead of reaching the engine, so a reply is neither transcribed into the take
    /// nor played over it. The engine never hears of a held request, so every path that drops one
    /// settles it here (`settleHeldRequests`) rather than through a `cancelSpeech` it would ignore.
    @ObservationIgnored private var captureHeld = false
    @ObservationIgnored private var heldSpeech: [(request: TTSRequestID, command: EngineCommand)] = []
    /// The task sending held requests after a release. `speak()` waits it out so a new request
    /// cannot overtake the ones held before it, and a stop waits it out so its cancellations reach
    /// the engine after the speaks they cancel.
    @ObservationIgnored private var releaseTask: Task<Void, Never>?

    var requestIDsForTesting: (active: TTSRequestID?, queued: [TTSRequestID]) {
        (activeRequest, queuedRequests)
    }
    /// Test seam: how many ledger entries (active + queued + interrupt-pending) currently exist.
    var pendingCountForTesting: Int { entries.count }

    /// Whether any speech request is in flight — registered in the ledger (queued, active, or
    /// awaiting teardown) or already audible. Broader than `isSpeaking`, which only turns true once
    /// the first audio arrives: a request whose local TTS model is still loading has no sound yet,
    /// and unloading that model mid-load would cancel the load out from under it.
    var hasLiveSpeechRequest: Bool {
        if !preparingRequests.isEmpty { return true }
        if case .rust(let route) = runtime { return route.hasLiveRequests || isSpeaking }
        return !entries.isEmpty || isSpeaking
    }

    /// How many ledger entries are still live (not superseded and awaiting teardown). The capacity
    /// cap counts these, so entries that `stop()` has already superseded but whose engine
    /// cancellation hasn't completed yet don't keep new enqueues from being admitted.
    private func liveRequestCount() -> Int {
        var count = 0
        for entry in entries.values where !entry.superseded { count += 1 }
        return count
    }

    /// The builder and output seams let behavior tests exercise the ledger without network calls or
    /// a real speaker. Production uses the engine factories and Apple output by default.
    init(
        makeEngine: ((ResolvedTTSSelection, String) throws -> any TTSEngine)? = nil,
        audioOutput: (any AudioOutput)? = nil,
        policy: SessionPolicy = SpeechCoordinator.policy(speechQueueLimit: 16)
    ) {
        let acknowledger = SpeechPlaybackAcknowledger()
        let eventSink = SpeechEventSink()
        let resolvedMakeEngine: (ResolvedTTSSelection, String) throws -> any TTSEngine =
            makeEngine ?? { try TTSEngineFactory.make(selection: $0, instructions: $1) }
        let resolvedMakeEngineWithKey: ((ResolvedTTSSelection, String, String) throws -> any TTSEngine)? =
            makeEngine == nil ? { try TTSEngineFactory.make(selection: $0, instructions: $1, apiKey: $2) } : nil
        runtime = SpeechCoordinator.start { () throws(EngineFailure) in
            .engine(
                try EngineSpeechRoute(
                    makeEngine: resolvedMakeEngine, makeEngineWithKey: resolvedMakeEngineWithKey,
                    audioOutput: audioOutput ?? AppleAudioOutput(), policy: policy,
                    acknowledger: acknowledger, eventSink: eventSink))
        }
        acknowledger.coordinator = self
        eventSink.coordinator = self
    }

    init(
        makeAdapter: @escaping RustSpeechRoute.MakeAdapter,
        makeAdapterWithKey: RustSpeechRoute.MakeAdapterWithKey? = nil,
        audioOutput: (any AudioOutput)? = nil,
        policy: SessionPolicy = SpeechCoordinator.policy(speechQueueLimit: 15)
    ) {
        runtime = SpeechCoordinator.start { () throws(EngineFailure) in
            .rust(
                try RustSpeechRoute(
                    makeAdapter: makeAdapter, makeAdapterWithKey: makeAdapterWithKey,
                    audioOutput: audioOutput ?? AppleAudioOutput(), policy: policy))
        }
        if case .rust(let route) = runtime { route.coordinator = self }
    }

    static func rust(
        lifecycle: ModelLifecycle,
        audioOutput: (any AudioOutput)? = nil
    ) -> SpeechCoordinator {
        SpeechCoordinator(
            makeAdapter: {
                try TTSEngineFactory.makeAdapter(selection: $0, instructions: $1, lifecycle: lifecycle)
            },
            makeAdapterWithKey: {
                try TTSEngineFactory.makeAdapter(selection: $0, instructions: $1, apiKey: $2, lifecycle: lifecycle)
            },
            audioOutput: audioOutput)
    }

    func checkInitialization() throws(EngineFailure) {
        if case .unavailable(let failure) = runtime { throw failure }
    }

    nonisolated static func policy(speechQueueLimit: Int) -> SessionPolicy {
        var policy = SessionPolicy()
        policy.speechQueueLimit = speechQueueLimit
        return policy
    }

    private static func start(_ open: () throws(EngineFailure) -> SpeechRuntime) -> SpeechRuntime {
        do throws(EngineFailure) {
            return try open()
        } catch {
            return .unavailable(error)
        }
    }

    @discardableResult
    func speak(
        selection: ResolvedTTSSelection,
        instructions: String,
        text: String,
        sourceLabel: String? = nil,
        requestID: TTSRequestID? = nil,
        apiKey: String? = nil,
        mode: SpeechRequestMode
    ) async throws -> SpeakResult {
        let request = requestID ?? TTSRequestID(rawValue: UUID().uuidString)
        preparingRequests.append((request, false))
        defer { preparingRequests.removeAll { $0.request == request } }
        switch runtime {
        case .engine(let route):
            return try await speak(
                through: route, selection: selection, instructions: instructions, text: text,
                sourceLabel: sourceLabel, request: request, apiKey: apiKey, mode: mode)
        case .rust(let route):
            guard acceptingRequests else { throw SpeechPlaybackError.admissionClosed }
            let resolved = await resolveSnapshot(of: selection)
            guard acceptingRequests else { throw SpeechPlaybackError.admissionClosed }
            return try await route.speak(
                resolved, instructions: instructions, text: text, sourceLabel: sourceLabel,
                request: request, apiKey: apiKey, mode: mode,
                confirmAdmission: { try self.finishPreparing(request, mode: mode) })
        case .unavailable(let failure):
            throw EngineFailureMessages.error(for: failure)
        }
    }

    private func finishPreparing(_ request: TTSRequestID, mode: SpeechRequestMode) throws {
        guard acceptingRequests else { throw SpeechPlaybackError.admissionClosed }
        guard let index = preparingRequests.firstIndex(where: { $0.request == request }),
            !preparingRequests[index].cancelled
        else { throw SpeechPlaybackError.superseded }
        if mode == .interrupt {
            for earlier in 0..<index { preparingRequests[earlier].cancelled = true }
        }
        preparingRequests.remove(at: index)
    }

    private func cancelPreparation(of request: TTSRequestID) -> Bool {
        guard let index = preparingRequests.firstIndex(where: { $0.request == request }) else { return false }
        preparingRequests[index].cancelled = true
        return true
    }

    private func cancelAllPreparations() {
        for index in preparingRequests.indices { preparingRequests[index].cancelled = true }
    }

    private func resolveSnapshot(of selection: ResolvedTTSSelection) async -> ResolvedTTSSelection {
        let languageRaw = SettingsPreferences.defaults.setting(
            SettingsKeys.languageHint, default: SettingsDefaults.languageHint.rawValue)
        let clonedURL: URL?
        if let existing = selection.clonedVoiceURL {
            clonedURL = existing
        } else if selection.provider == .local, selection.model == LocalTTSBackend.pocketTts.id {
            clonedURL = await findClonedVoice(selection.voice)
        } else {
            clonedURL = nil
        }
        return ResolvedTTSSelection(
            provider: selection.provider,
            model: selection.model,
            voice: selection.voice,
            languageHint: LanguageHint(rawValue: languageRaw) ?? SettingsDefaults.languageHint,
            clonedVoiceURL: clonedURL)
    }

    private func speak(
        through route: EngineSpeechRoute,
        selection: ResolvedTTSSelection,
        instructions: String,
        text: String,
        sourceLabel: String?,
        request: TTSRequestID,
        apiKey: String?,
        mode: SpeechRequestMode
    ) async throws -> SpeakResult {
        // The first command is never sent until the event subscription exists. Engine events are not
        // replayed, so waiting here is part of the session contract, not just startup housekeeping.
        _ = await route.eventsReady.value
        // Wait out any in-flight `stop()` before admitting: its cancellations must be sent before a
        // new request registers, or the new request lands on the same snapshot the stop() just
        // superseded and gets torn down by a cancel that hasn't been sent yet.
        await cancelBarrier?.value
        await releaseTask?.value
        guard acceptingRequests else { throw SpeechPlaybackError.admissionClosed }

        let snapshot = await resolveSnapshot(of: selection)
        guard acceptingRequests else { throw SpeechPlaybackError.admissionClosed }
        // Capacity is checked before the engine is built: loading a TTS model is the expensive
        // part, so an over-cap enqueue must be rejected without paying for it. Superseded entries
        // that haven't been torn down yet don't count against the live cap.
        if mode == .enqueue, liveRequestCount() >= route.speechQueueLimit {
            return .queueFull
        }

        let engine: any TTSEngine
        if let makeWithKey = route.makeEngineWithKey {
            let resolvedKey: String
            if let apiKey {
                resolvedKey = apiKey
            } else if snapshot.provider.needsAPIKey {
                resolvedKey = await KeyPresenceStore.currentStore().loadSecret(
                    for: snapshot.provider.keychainAccount)
            } else {
                resolvedKey = ""
            }
            engine = try makeWithKey(snapshot, instructions, resolvedKey)
        } else {
            engine = try route.makeEngine(snapshot, instructions)
        }
        let entry = SpeechLedgerEntry(
            sourceLabel: sourceLabel, waitsForPlayback: mode == .interrupt,
            account: snapshot.provider.keychainAccount)
        try finishPreparing(request, mode: mode)

        if mode == .interrupt {
            supersedeExistingRequests()
            settleHeldRequests()
            queuedRequests.removeAll()
        }

        let ahead = (activeRequest == nil && !isSpeaking ? 0 : 1) + queuedRequests.count
        // While held, the take stands where the playing request would, so the first held request
        // is position 1.
        let heldPosition = queuedRequests.count + 1
        entries[request] = entry
        route.dispatcher.register(engine, for: request)
        if mode == .enqueue { queuedRequests.append(request) }

        let engineMode: SpeakMode = mode == .enqueue ? .enqueue : .interrupt
        let command = EngineCommand.speak(
            text: text, voice: snapshot.voice, request: request, mode: engineMode)
        if captureHeld {
            heldSpeech.append((request, command))
        } else {
            await route.session.send(command)
        }

        if mode == .enqueue {
            if captureHeld { return .queued(position: heldPosition) }
            return ahead == 0 ? .playing : .queued(position: ahead)
        }
        return try await entry.playbackWaiter!.wait()
    }

    func cancel(request: TTSRequestID) {
        if cancelPreparation(of: request) { return }
        if case .rust(let rust) = runtime { return rust.cancel(request) }
        guard case .engine(let route) = runtime else { return }
        if let heldIndex = heldSpeech.firstIndex(where: { $0.request == request }) {
            heldSpeech.remove(at: heldIndex)
            queuedRequests.removeAll { $0 == request }
            removeRoute(of: request)
            if let entry = entries.removeValue(forKey: request) {
                entry.superseded = true
                entry.playbackWaiter?.resolve(.failure(SpeechPlaybackError.superseded))
                entry.terminal.settle()
            }
            return
        }
        guard let entry = entries[request] else { return }
        if !entry.superseded {
            entry.superseded = true
            entry.playbackWaiter?.resolve(.failure(SpeechPlaybackError.superseded))
        }
        queuedRequests.removeAll { $0 == request }
        let previousCancel = cancelBarrier
        let release = releaseTask
        cancelBarrier = Task {
            await previousCancel?.value
            await release?.value
            await route.session.send(.cancelSpeech(request: request))
        }
    }

    /// Synchronous UI seam. The actual engine cancellation runs in a task tracked by `cancelBarrier`
    /// so a following `speak()` can await it and avoid registering against a still-cancelling
    /// snapshot; `stopAndWait()` is the certainty path for barge-in and teardown.
    func stop() {
        cancelAllPreparations()
        if case .rust(let rust) = runtime { return rust.stop() }
        guard case .engine(let route) = runtime else { return }
        settleHeldRequests()
        let requests = Array(entries.keys)
        supersedeExistingRequests()
        let release = releaseTask
        cancelBarrier = Task {
            await release?.value
            for request in requests {
                await route.session.send(.cancelSpeech(request: request))
            }
        }
    }

    /// A take started recording: requests from now on wait until `releaseCaptureHold()`.
    func holdForCapture() {
        if case .rust(let route) = runtime { return route.holdForCapture() }
        captureHeld = true
    }

    /// Capture ended: send the held requests to the engine in the order they arrived. A new hold
    /// that begins while they are going out keeps the rest held for its own release.
    func releaseCaptureHold() {
        if case .rust(let route) = runtime { return route.releaseCaptureHold() }
        guard case .engine(let route) = runtime, captureHeld else { return }
        captureHeld = false
        guard releaseTask == nil, !heldSpeech.isEmpty else { return }
        releaseTask = Task { [weak self] in
            while let self, !self.captureHeld, !self.heldSpeech.isEmpty {
                let next = self.heldSpeech.removeFirst()
                guard self.entries[next.request]?.superseded == false else { continue }
                await route.session.send(next.command)
            }
            self?.releaseTask = nil
        }
    }

    func beginQuiescing() {
        acceptingRequests = false
    }

    func stopAndWait() async {
        // Close admission before taking the snapshot. A handler that was suspended in `speak()`
        // must fail the boundary check rather than register after this drain starts.
        beginQuiescing()
        cancelAllPreparations()
        if case .rust(let rust) = runtime { return await rust.stopAndWait() }
        guard case .engine(let route) = runtime else { return }
        settleHeldRequests()
        await releaseTask?.value
        let requests = Array(entries.keys)
        let terminals = requests.compactMap { entries[$0]?.terminal }
        supersedeExistingRequests()
        for request in requests {
            await route.session.send(.cancelSpeech(request: request))
        }
        for terminal in terminals { await terminal.wait() }
    }

    /// Reopens admission after MCP has stopped accepting and drained its in-flight handlers.
    func resumeAdmission() {
        acceptingRequests = true
    }

    /// Drops every held request without the engine: it never received them, so no `speechEnded`
    /// will ever settle them.
    private func settleHeldRequests() {
        let held = heldSpeech
        heldSpeech.removeAll()
        for (request, _) in held {
            queuedRequests.removeAll { $0 == request }
            removeRoute(of: request)
            guard let entry = entries.removeValue(forKey: request) else { continue }
            entry.superseded = true
            entry.playbackWaiter?.resolve(.failure(SpeechPlaybackError.superseded))
            entry.terminal.settle()
        }
    }

    private func removeRoute(of request: TTSRequestID) {
        guard case .engine(let route) = runtime else { return }
        route.dispatcher.remove(request)
    }

    private func supersedeExistingRequests() {
        for entry in entries.values {
            guard !entry.superseded else { continue }
            entry.superseded = true
            entry.playbackWaiter?.resolve(.failure(SpeechPlaybackError.superseded))
        }
    }

    func playbackStarted(for request: TTSRequestID) {
        guard let entry = entries[request], !entry.playbackStarted else { return }
        entry.playbackStarted = true
        entry.playbackWaiter?.resolve(.success(.playing))
    }

    func handle(_ event: EngineEvent) {
        switch event {
        case .sessionState(let state):
            switch state {
            case .speaking:
                isSpeaking = true
            case .idle:
                isSpeaking = false
                speechLevel = 0
                sourceLabel = nil
                activeRequest = nil
            case .capturing, .transcribing, .error:
                break
            }
        case .audioLevel(let rms, _, .playback):
            updateSpeechLevel(rms: rms)
        case .audioLevel, .inputDeviceEvent, .turnStarted, .sttPartial, .turnCompleted,
            .turnFailed, .turnCancelled, .turnProgress, .capabilityMissing:
            break
        case .speechStarted(let request, _):
            queuedRequests.removeAll { $0 == request }
            activeRequest = request
            sourceLabel = entries[request]?.sourceLabel
            isSpeaking = true
        case .speechEnded(let request, let reason, _, _):
            handleSpeechEnded(request: request, reason: reason)
        case .engineError(let failure):
            surface(
                EngineFailureMessages.error(for: failure), account: activeRequest.flatMap { entries[$0]?.account })
        case .unknown:
            break
        }
    }

    func handle(_ event: SpeechSessionEvent) {
        guard case .rust(let route) = runtime else { return }
        switch event {
        case .speaking(let speaking):
            isSpeaking = speaking
            guard !speaking else { return }
            speechLevel = 0
            sourceLabel = nil
        case .started(let request, _):
            sourceLabel = route.sourceLabel(for: request)
        case .level(let sample):
            updateSpeechLevel(rms: sample.rms)
        case .failed(let failure):
            surface(EngineFailureMessages.error(for: failure), account: nil)
        case .scheduled, .outputOpened, .firstFrameRendered, .ended:
            break
        }
    }

    private func handleSpeechEnded(request: TTSRequestID, reason: SpeechEndReason) {
        guard let entry = entries.removeValue(forKey: request) else { return }
        defer { entry.terminal.settle() }
        queuedRequests.removeAll { $0 == request }
        if activeRequest == request { activeRequest = nil }
        removeRoute(of: request)

        switch reason {
        case .finished:
            if !entry.playbackStarted {
                entry.playbackWaiter?.resolve(
                    .failure(
                        EngineFailureMessages.error(
                            for: EngineFailure(
                                module: .audioOutput,
                                kind: .recoverable,
                                code: "audio-output-no-utterance",
                                message: "the TTS request ended before playback started"))))
            }
        case .cancelled:
            entry.playbackWaiter?.resolve(.failure(SpeechPlaybackError.superseded))
        case .failed(let failure):
            let error = EngineFailureMessages.error(for: failure)
            let reachedCaller = entry.playbackWaiter?.resolve(.failure(error)) ?? false
            guard !reachedCaller, !entry.superseded else { return }
            surface(error, account: entry.account)
        }
    }

    func surface(_ error: any Error, account: String?) {
        WidgetCardCenter.shared.postError(error, account: account)
        guard SettingsPaneRoute.pane(for: error) == nil else { return }
        Task { await Notifier.notifyFailure(error) }
    }

    private func updateSpeechLevel(rms: Float) {
        speechLevel = AudioLevelMath.normalizeLevel(Self.playbackDBFS(forRMS: rms))
    }

    static func playbackDBFS(forRMS rms: Float) -> Float {
        20 * log10(max(rms, 1e-7))
    }
}

import Foundation
import Observation
import VikyEngineAppleMeeting
import VikyEngineCore

@MainActor @Observable
final class MeetingCoordinator {
    private(set) var state: MeetingCoordinatorState = .idle
    private(set) var activeEntry: MeetingEntry? {
        didSet {
            if let id = activeEntry?.id, id != oldValue?.id { openMeetingID = id }
            if activeEntry == nil {
                captureMicrophone = nil
                recordingControls = nil
                possibleSpeakerPickup = false
            }
        }
    }
    var openMeetingID: UUID?
    private(set) var captureMicrophone: AudioDeviceSelection?
    /// The live transcript of the current meeting, kept after it ends until the next one starts.
    let liveTranscript: MeetingLiveTranscript
    /// The meeting `liveTranscript` shows; its pass replaces the live rows with the saved transcript.
    private(set) var liveMeetingID: UUID?
    /// Called once a meeting has started recording; the live transcript window opens from it.
    @ObservationIgnored var onMeetingStarted: (@MainActor () -> Void)?
    /// Set when live labelling stopped early; the post-meeting pass labels the meeting instead.
    private(set) var labellingNotice: String?
    private(set) var segments: [MeetingTranscriptSegment] = []
    private(set) var sourceStates: [MeetingAudioSource: MeetingSourceState] = [:]
    private(set) var sourceLevels: [MeetingAudioSource: Float] = [:]
    let levelTraces = Dictionary(
        uniqueKeysWithValues: MeetingAudioSource.allCases.map { ($0, MeetingLevelTrace()) })
    private(set) var backend: MeetingCaptureBackend?
    private(set) var lastError: String?
    /// Keyed by meeting id: each pass reports its own stage and fraction.
    private(set) var enhancementProgress: [UUID: (MeetingEnhancementStage, Double)] = [:]
    var quietSeconds: TimeInterval = 0
    private(set) var startedAt: Date?
    private(set) var recordingControls: MeetingRecordingControls?
    private(set) var possibleSpeakerPickup = false
    private var session: (any MeetingSessionProtocol)?
    private var lease: MeetingCaptureLease?
    private var eventTask: Task<Void, Never>?
    private var archiveMonitorTask: Task<Void, Never>?
    @ObservationIgnored var meetingMonitorTask: Task<Void, Never>?
    @ObservationIgnored var detectedCallBundles: Set<String> = []
    @ObservationIgnored var quietSince: Date?
    @ObservationIgnored var lastSystemAudibleAt: Date?
    @ObservationIgnored var quietPrompted = false
    private var enhancementTasks: [UUID: Task<Void, Never>] = [:]
    private var enhancementGenerations: [UUID: UInt64] = [:]
    private var enhancementGeneration: UInt64 = 0
    /// Passes run one after another: they share one decoder and one Neural Engine.
    @ObservationIgnored private var enhancementTail: Task<Void, Never>?
    /// Set when the speaker models arrived while a meeting was live; its end runs the waiting passes.
    @ObservationIgnored private var awaitingPassesDeferred = false
    private var stopping = false
    private var quitting = false
    @ObservationIgnored private var settlement: Task<Void, Never>?
    @ObservationIgnored private var checkpointTask: Task<Void, Never>?
    @ObservationIgnored private var checkpointPending = false
    private var replayingID: UUID?
    var replayingPrimary: Bool { replayingID != nil }
    @ObservationIgnored private var replayTask: Task<MeetingResult, any Error>?
    private(set) var captureStoppedAt: Date?
    private(set) var pendingStart: MeetingStartConfiguration?
    private var starting = false
    private var archivesAudio = false
    private var consentedStartTask: Task<Void, Never>?
    private var speakerObservation: MeetingSpeakerStore.ObservationToken?
    private var generation: UInt64 = 0
    private let appState: AppState
    let store: MeetingStore
    let speakerStore: MeetingSpeakerStore
    private let makeEnhancementRunner: @MainActor (MeetingEnhancementProgressSink) -> any MeetingEnhancementRunning
    private let speakerPasses: MeetingSpeakerPasses
    private let assembly: MeetingAssembly
    private let resolveLabelling: (@MainActor (MeetingProviderSnapshot) async -> MeetingLabellingModules?)?
    let summaries: MeetingSummaryScheduler

    init(
        appState: AppState,
        store: MeetingStore,
        speakerStore: MeetingSpeakerStore,
        speakerPasses: MeetingSpeakerPasses? = nil,
        makeEnhancementRunner: (@MainActor (MeetingEnhancementProgressSink) -> any MeetingEnhancementRunning)? = nil,
        assembly: MeetingAssembly = .production,
        resolveLabelling: (@MainActor (MeetingProviderSnapshot) async -> MeetingLabellingModules?)? = nil,
        summaryRunner: MeetingSummaryRunner? = nil
    ) {
        self.appState = appState
        self.store = store
        self.speakerStore = speakerStore
        let speakerPasses = speakerPasses ?? assembly.speakerPasses
        self.speakerPasses = speakerPasses
        self.makeEnhancementRunner =
            makeEnhancementRunner ?? { sink in
                MeetingEnhancementRunner(
                    progressSink: sink, passes: speakerPasses, makeDecoder: assembly.makeDecoder,
                    lifecycle: assembly.lifecycle)
            }
        self.resolveLabelling = resolveLabelling
        self.assembly = assembly
        liveTranscript = MeetingLiveTranscript(projection: assembly.transcripts)
        summaries = MeetingSummaryScheduler(
            store: store,
            runner: summaryRunner ?? .live(names: { MeetingUIProjection.speakerNames(speakerStore.speakers) }))
        speakerStore.meetingSpeakerLabels = { [weak self] in self?.visibleSpeakerLabelsPerMeeting() ?? [] }
    }

    private func visibleSpeakerLabelsPerMeeting() -> [[String: String]] {
        let names = MeetingUIProjection.speakerNames(speakerStore.speakers)
        let meetings =
            store.entries.map { MeetingUIProjection.speakerOrdinalMap(in: $0.segments) }
            + [MeetingUIProjection.speakerOrdinalMap(inRows: liveTranscript.rows)]
        return meetings.map { ordinals in
            ordinals.reduce(into: [String: String]()) { labels, pair in
                labels[pair.key] = MeetingUIProjection.speakerLabel(
                    source: .system, speakerID: pair.key, names: names, ordinals: ordinals)
            }
        }
    }

    func deleteMeeting(_ entry: MeetingEntry) async throws {
        summaries.cancel(entry.id)
        try await store.delete(entry)
    }

    var isActive: Bool {
        activeEntry != nil && state != .idle && state != .completed && state != .partial && state != .failed
            && state != .cancelled
    }
    /// Stop does something only while the meeting prepares or records; once it settles or replays,
    /// there is nothing left to stop.
    var canStop: Bool { activeEntry != nil && !stopping && (state == .preparing || state == .recording) }
    /// Remains false while a terminal engine result is still settling into durable storage.
    var canStartMeeting: Bool {
        pendingStart == nil && !starting && !stopping && !replayingPrimary && session == nil && activeEntry == nil
            && lease == nil
    }

    var canRequestRecording: Bool {
        canStartMeeting && appState.captureState == .idle && !appState.isMeetingCaptureLeased
    }
    /// True while a meeting records or settles, a replay runs, or a speaker pass runs — each keeps
    /// a resident model in use, so a memory-pressure unload would break it.
    var holdsResidentModels: Bool { !canStartMeeting || !enhancementTasks.isEmpty }

    var modelDemand: MeetingModelDemand? {
        var snapshots: [(MeetingProviderSnapshot, MeetingProcessingSnapshot)] = []
        if let activeEntry {
            snapshots.append((activeEntry.provider, activeEntry.processing ?? .legacy(for: activeEntry.provider)))
        } else if let pendingStart {
            snapshots.append((pendingStart.provider, pendingStart.processing))
        } else if !canStartMeeting {
            return nil
        }
        for id in enhancementTasks.keys {
            guard let entry = store.entries.first(where: { $0.id == id }) else { continue }
            snapshots.append((entry.provider, entry.processing ?? .legacy(for: entry.provider)))
        }
        return MeetingModelDemand(snapshots: snapshots)
    }
    var providerSnapshot: MeetingProviderSnapshot? { activeEntry?.provider }

    /// The ten-second tick matches daisy's gated evaluator cadence, so meeting detection and the
    /// quiet gate share one timer rather than adding a second polling loop.
    static let meetingMonitorInterval: Duration = .seconds(10)

    /// Ten minutes of total silence is daisy's measured pre-end gate: dead air this long is more
    /// likely a finished meeting than a pause, but this gate only asks and never stops by itself.
    static let quietGateSeconds: TimeInterval = 600

    /// The microphone uses RMS above -50 dBFS. A peak gate let keyboard clicks, chair creaks, and
    /// fans reset the silence clock, so this floor is the measured bug-fix boundary.
    static let microphoneAudibleThresholdDBFS: Float = -50

    /// The system lane uses the same -50 dBFS RMS floor, but its audibility is by recency: ScreenCaptureKit
    /// can stop delivering buffers when a call goes quiet, freezing the last loud level. Fifteen seconds
    /// is the recency window that prevents that stale level from keeping a finished meeting audible.
    static let systemAudibleRecencySeconds: TimeInterval = 15

    /// Reloads the store from disk, resumes interrupted passes, and runs waiting passes whose
    /// models are now installed. A failed pass waits for Retry. A no-op while a meeting records
    /// or settles: a reload then would see the active entry's `.recording` marker and mark it
    /// partial.
    func load() async {
        guard canStartMeeting else { return }
        await store.load()
        var diarizerInstalled: Bool?
        for entry in store.entries {
            switch entry.enhancement {
            case .pending:
                if shouldRunEnhancement(for: entry) {
                    startEnhancement(for: entry)
                } else {
                    await settleUnsupported(entry, message: unsupportedMessage(for: entry))
                }
            case .awaitingModels:
                if diarizerInstalled == nil { diarizerInstalled = await speakerPasses.diarizerInstalled() }
                if diarizerInstalled == true { await requeueEnhancement(entry) }
            case nil
            where entry.primaryTranscriptionComplete == true
                || (entry.state == .partial && hasRecoveryArchive(for: entry)):
                await settleEnhancement(for: entry)
            default:
                break
            }
        }
        for entry in store.entries where entry.cleanupNeedsWork { startEnhancement(for: entry) }
        summaries.resumeAll()
        startMeetingMonitor()
    }

    /// The speaker models finished installing: every meeting waiting for them gets its pass. While a
    /// meeting records or settles the passes wait for it to end, so they never compete with its live
    /// labeller for the decoder and the Neural Engine.
    func runAwaitingPasses() async {
        guard canStartMeeting else {
            awaitingPassesDeferred = true
            return
        }
        guard await speakerPasses.diarizerInstalled() else { return }
        guard canStartMeeting else {
            awaitingPassesDeferred = true
            return
        }
        for entry in store.entries where entry.enhancement == .awaitingModels {
            await requeueEnhancement(entry)
        }
    }

    private func runDeferredAwaitingPasses() async {
        guard awaitingPassesDeferred, canStartMeeting else { return }
        awaitingPassesDeferred = false
        await runAwaitingPasses()
    }

    /// Runs a failed pass again. The only way a failed pass is retried.
    func retryCleanup(_ entry: MeetingEntry) async {
        guard replayingID != entry.id, var current = store.entries.first(where: { $0.id == entry.id }),
            current.primaryTranscriptSettled, current.cleanupError != nil
        else { return }
        current.cleanupResolution = nil
        do {
            try await store.persist(current)
            startEnhancement(for: current)
        } catch { lastError = MeetingDiagnostics.text(for: error) }
    }

    func retryEnhancement(_ entry: MeetingEntry) async {
        guard replayingID != entry.id, entry.enhancement == .failed else { return }
        await requeueEnhancement(entry)
    }

    @discardableResult
    func start() -> Task<Void, Never>? {
        guard canStartMeeting else { return nil }
        let configuration = MeetingStartConfiguration.current(speakerMemory: speakerStore.memoryEnabled)
        guard MeetingStartConsent.covers(configuration) else {
            pendingStart = configuration
            return nil
        }
        return launch(configuration)
    }

    func cancelStart() { pendingStart = nil }

    @discardableResult
    func confirmStart() -> Task<Void, Never>? {
        guard let configuration = pendingStart else { return nil }
        let current = configuration.withSpeakerMemory(speakerStore.memoryEnabled)
        guard current == configuration else {
            pendingStart = current
            return nil
        }
        pendingStart = nil
        MeetingStartConsent.remember(configuration)
        return launch(configuration)
    }

    private func launch(_ configuration: MeetingStartConfiguration) -> Task<Void, Never> {
        WidgetCardCenter.shared.clearOnPreflightPass()
        starting = true
        speakerObservation = configuration.speakerMemory ? speakerStore.beginObservation() : nil
        let task = Task { await startConsented(configuration) }
        consentedStartTask = task
        return task
    }

    private func startConsented(_ configuration: MeetingStartConfiguration) async {
        defer {
            starting = false
            consentedStartTask = nil
        }
        let provider = configuration.provider
        let microphone = configuration.microphone
        var createdEntry: MeetingEntry?
        var startedSession: (any MeetingSessionProtocol)?
        do {
            let captureLease = try await appState.acquireMeetingCaptureLease()
            lease = captureLease
            try Task.checkCancellation()
            try? await speakerStore.load()
            try Task.checkCancellation()
            var labelling = await liveLabelling(for: configuration)
            if speakerObservation != nil, !speakerStore.accepts(speakerObservation) {
                speakerObservation = nil
                labelling = await liveLabelling(for: configuration)
            }
            try Task.checkCancellation()
            let freeBytes = MeetingDiskSpace.freeBytes(at: MeetingStore.meetingsDirectory)
            let diskVerdict = MeetingDiskSpace.verdict(freeBytes: freeBytes)
            if provider.requiresArchive, diskVerdict != .normal { throw MeetingProviderError.archiveRequired }
            var entry = try await store.begin(provider: provider, processing: configuration.processing)
            if diskVerdict != .normal, let freeBytes {
                let freeGB = String(
                    format: "%.1f", Double(freeBytes) / Double(MeetingDiskSpace.bytesPerGigabyte))
                entry.errorMessage = MeetingDiagnostics.audioNotKept(freeGB: freeGB)
                try await store.persist(entry)
            }
            createdEntry = entry
            var controls = MeetingRecordingControls()
            if SettingsPreferences.defaults.bool(forKey: SettingsKeys.meetingStartMuted) { controls.toggleMute() }
            let newSession = try assembly.makeSession(provider, microphone, labelling, captureGate: controls.gate)
            let stream = await newSession.events()
            try Task.checkCancellation()
            startedSession = newSession
            generation &+= 1
            let eventGeneration = generation
            activeEntry = entry
            recordingControls = controls
            captureMicrophone = microphone
            startedAt = entry.startedAt
            session = newSession
            archivesAudio = diskVerdict == .normal
            state = .preparing
            captureStoppedAt = nil
            segments = []
            sourceStates = [:]
            sourceLevels = [:]
            for trace in levelTraces.values { trace.reset() }
            backend = nil
            lastError = nil
            liveTranscript.reset()
            liveMeetingID = entry.id
            labellingNotice = nil
            eventTask = Task { @MainActor [weak self] in
                for await event in stream { self?.handle(event, generation: eventGeneration) }
            }
            try await newSession.start(
                MeetingStartRequest(
                    systemAudioURL: store.archiveURL(for: entry.id, source: .system),
                    microphoneAudioURL: store.archiveURL(for: entry.id, source: .microphone),
                    microphoneDevice: microphone,
                    archivesAudio: archivesAudio,
                    knownSpeakers: labelling != nil && speakerStore.accepts(speakerObservation)
                        ? speakerStore.known() : []))
        } catch {
            if startedSession != nil, let entry = createdEntry,
                Self.isStartCancelled(error) || stopping || activeEntry?.id != entry.id
            {
                return
            }
            let message = MeetingDiagnostics.text(for: error)
            lastError = message
            if !quitting, !(error is CancellationError) { postRecordingStartFailure(message) }
            clearQuietGate()
            state = .failed
            archiveMonitorTask?.cancel()
            archiveMonitorTask = nil
            eventTask?.cancel()
            eventTask = nil
            let engineResult: MeetingResult
            if let startedSession {
                engineResult = await startedSession.cancel()
            } else {
                engineResult = MeetingResult(state: .failed, durationSeconds: 0, segments: [])
            }
            if startedSession == nil, error is CancellationError, let entry = createdEntry {
                try? await store.delete(entry, toTrash: false)
            } else if let entry = createdEntry {
                let failedResult = MeetingResult(
                    state: .failed,
                    durationSeconds: engineResult.durationSeconds,
                    segments: engineResult.segments,
                    sourceFailures: engineResult.sourceFailures,
                    archiveContainsFrames: engineResult.archiveContainsFrames,
                    laneOutcomes: engineResult.laneOutcomes)
                _ = try? await store.finish(entry, result: failedResult)
                if let persisted = store.entries.first(where: { $0.id == entry.id }) {
                    var annotated = persisted
                    annotated.errorMessage = lastError
                    try? await store.persist(annotated)
                }
            }
            eventTask?.cancel()
            eventTask = nil
            generation &+= 1
            if let entry = createdEntry { publishSaved(for: entry.id) }
            await settleLease()
            session = nil
            activeEntry = nil
            startedAt = nil
            await runDeferredAwaitingPasses()
        }
    }

    private func liveLabelling(for configuration: MeetingStartConfiguration) async -> MeetingLabellingModules? {
        if let resolveLabelling { return await resolveLabelling(configuration.provider) }
        return await MeetingEngineFactory.resolveLabelling(
            for: configuration.provider, speakerLabels: configuration.processing.speakerLabels,
            speakerMemory: speakerObservation != nil, lifecycle: assembly.lifecycle)
    }

    func stop() async {
        if replayingPrimary { return await cancelReplay() }
        guard !stopping, let session, let entry = activeEntry else { return }
        stopping = true
        markCaptureStopped(at: .now)
        state = .stopping
        let ownedGeneration = generation
        let settlement = Task {
            let result = await session.stop()
            guard generation == ownedGeneration, activeEntry?.id == entry.id else { return }
            await settle(result: result, entry: entry)
        }
        self.settlement = settlement
        await settlement.value
    }

    private func cancelReplay() async {
        replayTask?.cancel()
        await settlement?.value
    }

    func cancel() async {
        if replayingPrimary { return await cancelReplay() }
        await cancelCapture(discard: false)
    }

    func discardRecording() async {
        guard canStop else { return }
        await cancelCapture(discard: true)
    }

    private func cancelCapture(discard: Bool) async {
        guard let session, let entry = activeEntry,
            !stopping || (!discard && entry.provider.requiresArchive && state == .transcribing)
        else { return }
        archiveMonitorTask?.cancel()
        archiveMonitorTask = nil
        generation &+= 1
        eventTask?.cancel()
        eventTask = nil
        stopping = true
        markCaptureStopped(at: .now)
        state = .stopping
        if discard { recordingControls?.gate.discard() }
        let settlement = Task {
            let engineResult = await session.cancel()
            let result = recordingControls?.settled(engineResult) ?? engineResult
            if discard {
                await settleDiscard(entry, result: result)
            } else {
                await retainCancelled(entry, result: result)
            }
            state = Self.state(for: result.state)
            clearQuietGate()
            await settleLease()
            stopping = false
            self.session = nil
            activeEntry = nil
            if !quitting { await runDeferredAwaitingPasses() }
        }
        self.settlement = settlement
        await settlement.value
    }

    private func settleDiscard(_ entry: MeetingEntry, result: MeetingResult) async {
        do {
            try await store.delete(entry, toTrash: false)
            if openMeetingID == entry.id { openMeetingID = nil }
            liveMeetingID = nil
            segments = []
            liveTranscript.reset()
        } catch {
            await retainCancelled(entry, result: result)
            postRecordingDiscardFailure()
        }
    }

    private func retainCancelled(_ entry: MeetingEntry, result: MeetingResult) async {
        segments = result.segments
        _ = try? await store.finish(entry, result: result)
        if let persisted = store.entries.first(where: { $0.id == entry.id }) {
            var annotated = persisted
            annotated.errorMessage = Self.cancelledMessage(retainingAudio: persisted.hasRecoveryAudio)
            try? await store.persist(annotated)
        }
        publishSaved(for: entry.id)
    }

    func retryOnDevice(_ entry: MeetingEntry, using provider: MeetingProviderSnapshot) async {
        guard canStartMeeting, enhancementTasks[entry.id] == nil else { return }
        guard store.entries.contains(entry), provider == onDeviceRetryProvider(for: entry),
            provider.processesAudioLocally, LocalModelStore.isDownloaded(provider.model)
        else {
            lastError = "The meeting or model changed. Reopen the meeting and choose a model again."
            state = .failed
            return
        }
        var local = entry
        local.processing = entry.effectiveProcessing
        local.provider = provider
        await retry(local)
    }

    func retry(_ entry: MeetingEntry) async {
        // A queued or running pass reads the same archives the replay may release.
        guard canStartMeeting, enhancementTasks[entry.id] == nil else { return }
        archiveMonitorTask?.cancel()
        archiveMonitorTask = nil
        let system = entry.hasSystemAudio ? store.archiveURL(for: entry.id, source: .system) : nil
        let microphone = entry.hasMicrophoneAudio ? store.archiveURL(for: entry.id, source: .microphone) : nil
        guard let request = MeetingReplayRequest(systemAudioURL: system, microphoneAudioURL: microphone) else { return }
        let sources = Set(
            [
                system != nil ? MeetingAudioSource.system : nil,
                microphone != nil ? MeetingAudioSource.microphone : nil,
            ].compactMap { $0 })
        replayingID = entry.id
        summaries.suspend(entry.id)
        let replay = Task { try await replay(entry, request: request) }
        replayTask = replay
        let settlement = Task { await settleReplay(of: entry, sources: sources, replay: replay) }
        self.settlement = settlement
        await settlement.value
    }

    private func replay(_ entry: MeetingEntry, request: MeetingReplayRequest) async throws -> MeetingResult {
        let newSession = try assembly.makeSession(entry.provider, .meetingInput(), nil)
        let stream = await newSession.events()
        try Task.checkCancellation()
        generation &+= 1
        let eventGeneration = generation
        session = newSession
        activeEntry = entry
        startedAt = entry.startedAt
        state = .transcribing
        segments = []
        if entry.segments.isEmpty { liveTranscript.reset() } else { liveTranscript.replace(with: entry.segments) }
        liveMeetingID = entry.id
        labellingNotice = nil
        eventTask = Task { @MainActor [weak self] in
            for await event in stream { self?.handle(event, generation: eventGeneration) }
        }
        return try await newSession.replay(request)
    }

    private func settleReplay(
        of entry: MeetingEntry, sources: Set<MeetingAudioSource>, replay: Task<MeetingResult, any Error>
    ) async {
        do {
            let result = try await replay.value
            if result.state == .completed, sources.allSatisfy({ result.sourceFailures[$0] == nil }) {
                // MeetingStore performs the source-safe replacement only after every requested lane
                // has settled successfully; a partial replay leaves the original text untouched.
                let runsPass = shouldRunEnhancement(for: entry)
                try await store.replaceReplay(entry, result: result, sources: sources, retainingRecoveryAudio: runsPass)
                state = .completed
                if let replayed = store.entries.first(where: { $0.id == entry.id }) {
                    state = Self.state(for: replayed.state)
                    await settleEnhancement(for: replayed, startsPass: !quitting)
                }
            } else if let problem = result.sourceFailures.first {
                lastError = MeetingDiagnostics.text(forFailure: problem.value, source: problem.key)
                state = .failed
            } else {
                state = .partial
            }
        } catch is CancellationError {
            state = .partial
        } catch {
            lastError = MeetingDiagnostics.text(for: error)
            state = .failed
        }
        eventTask?.cancel()
        eventTask = nil
        generation &+= 1
        publishSaved(for: entry.id)
        session = nil
        activeEntry = nil
        startedAt = nil
        replayTask = nil
        replayingID = nil
        summaries.resume(entry.id)
        if !quitting { await runDeferredAwaitingPasses() }
    }

    /// Bounded to the existing five-second quit window. If a provider wedges, marker and archives
    /// remain on disk and the next launch classifies the meeting as interrupted.
    func prepareForQuit(deadline: Duration = .seconds(5)) async {
        quitting = true
        defer { quitting = false }
        cancelStart()
        cancelEnhancements()
        summaries.cancelAll()
        if activeEntry == nil, let consentedStartTask {
            consentedStartTask.cancel()
            await AppDelegate.bounded(deadline, step: "meetingStart") { await consentedStartTask.value }
            return
        }
        if replayingPrimary {
            await AppDelegate.bounded(deadline, step: "meetingReplay") { await self.cancelReplay() }
            return
        }
        if stopping, let settlement {
            await AppDelegate.bounded(deadline, step: "meetingSettlement") { await settlement.value }
            return
        }
        guard activeEntry != nil, state != .failed, !stopping, let session else { return }
        let entryAtQuit = activeEntry
        stopping = true
        markCaptureStopped(at: .now)
        let controls = recordingControls
        let resultTask = Task { await session.stop() }
        let gate = MeetingQuitGate()
        Task {
            let result = await resultTask.value
            gate.resolve(result)
        }
        Task {
            try? await Task.sleep(for: deadline)
            gate.timeout()
        }
        if let result = await gate.wait() {
            if let entry = activeEntry { await settle(result: result, entry: entry) }
        } else {
            // Do not await a wedged provider after the deadline. The marker and archives remain
            // durable for relaunch recovery; cancellation is best-effort and detached.
            archiveMonitorTask?.cancel()
            archiveMonitorTask = nil
            generation &+= 1
            eventTask?.cancel()
            eventTask = nil
            self.session = nil
            activeEntry = nil
            startedAt = nil
            state = .cancelled
            clearQuietGate()
            stopping = false
            let store = self.store
            Task { @MainActor [store] in
                let engineResult = await session.cancel()
                let result = controls?.settled(engineResult) ?? engineResult
                if let entryAtQuit {
                    _ = try? await store.finish(entryAtQuit, result: result)
                    self.publishSaved(for: entryAtQuit.id)
                }
            }
            await settleLease()
        }
    }

    /// At Viky's measured 489.6 MB/h archive rate, a 60-second poll adds 8.2 MB, at most 0.8%
    /// of the 1 GB critical floor.
    private static let archivePollInterval: Duration = .seconds(60)

    private func startArchiveMonitor() {
        archiveMonitorTask?.cancel()
        archiveMonitorTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.archivePollInterval)
                guard !Task.isCancelled, let self, !self.stopping, self.isActive, let session = self.session else {
                    return
                }
                if MeetingDiskSpace.verdict(
                    freeBytes: MeetingDiskSpace.freeBytes(at: MeetingStore.meetingsDirectory)) == .stopArchives
                {
                    await session.stopArchiving()
                    return
                }
            }
        }
    }

    /// At quit the meeting is saved without encoding its playback audio or starting its pass; the
    /// next launch's `load()` does both.
    private func settle(result engineResult: MeetingResult, entry: MeetingEntry) async {
        archiveMonitorTask?.cancel()
        archiveMonitorTask = nil
        let result = merged(recordingControls?.settled(engineResult) ?? engineResult)
        segments = result.segments
        for source in MeetingAudioSource.allCases { liveTranscript.setPreview("", for: source) }
        var settled: MeetingEntry?
        do { settled = try await store.finish(entry, result: result, derivesPlayback: !quitting) } catch {
            lastError = MeetingDiagnostics.text(for: error)
        }
        if !result.speakers.isEmpty {
            do { try await speakerStore.reinforce(result.speakers, observation: speakerObservation) } catch {
                lastError = MeetingDiagnostics.text(for: error)
            }
        }
        if let settled { await settleEnhancement(for: settled, startsPass: !quitting) }
        state = Self.state(for: result.state)
        clearQuietGate()
        await settleLease()
        session = nil
        activeEntry = nil
        eventTask?.cancel()
        eventTask = nil
        generation &+= 1
        stopping = false
        publishSaved(for: entry.id)
        if !quitting { await runDeferredAwaitingPasses() }
    }

    /// Without `startsPass` the meeting is left `.pending`, also when it has no pass to run but its
    /// playback audio is still pending: `load()` settles it after the store has derived that audio,
    /// so its recovery audio is released only once the playback stems exist.
    private func settleEnhancement(for entry: MeetingEntry, startsPass: Bool = true) async {
        defer { publishSaved(for: entry.id) }
        segments = entry.segments
        guard entry.state == .completed || entry.state == .partial else {
            var settled = entry
            settled.segments = MeetingEchoDedup.apply(entry.segments)
            segments = settled.segments
            do { try await store.persist(settled) } catch { lastError = MeetingDiagnostics.text(for: error) }
            return
        }
        let playbackPending = entry.playbackPendingSources?.isEmpty == false
        guard shouldRunEnhancement(for: entry) || (!startsPass && playbackPending) else {
            await settleUnsupported(entry, message: unsupportedMessage(for: entry))
            return
        }
        var pending = entry
        pending.enhancement = .pending
        pending.enhancementErrorMessage = nil
        do {
            try await store.persist(pending)
            if startsPass { startEnhancement(for: pending) }
        } catch { lastError = MeetingDiagnostics.text(for: error) }
    }

    /// Settles without a pass: echo dedup runs here instead.
    private func settleUnsupported(_ entry: MeetingEntry, message: String?) async {
        defer { publishSaved(for: entry.id) }
        var unsupported = entry
        unsupported.segments = MeetingEchoDedup.apply(entry.segments)
        unsupported.enhancement = entry.labellingComplete == true ? .done : .unsupported
        unsupported.enhancementErrorMessage =
            message
            ?? (entry.effectiveProcessing.speakerLabels && entry.labellingComplete != true
                ? MeetingStatusText.labelsIncomplete.rawValue
                : nil)
        do {
            try await store.persist(unsupported)
            _ = try await store.releaseRecoveryAudio(unsupported)
        } catch { lastError = MeetingDiagnostics.text(for: error) }
        summaries.enqueue(entry.id)
    }

    private func requeueEnhancement(_ entry: MeetingEntry) async {
        var pending = entry
        pending.enhancement = .pending
        pending.enhancementErrorMessage = nil
        do {
            try await store.persist(pending)
            startEnhancement(for: pending)
        } catch { lastError = MeetingDiagnostics.text(for: error) }
    }

    func handleForTesting(_ event: MeetingEvent, at date: Date = .now) {
        handle(event, generation: generation, at: date)
    }

    func waitForEnhancementsForTesting() async {
        while let tail = enhancementTail {
            await tail.value
            if enhancementTail == tail { return }
        }
    }

    func refreshQuietClockForTesting(at date: Date) {
        refreshQuietClock(at: date)
    }

    private func handle(
        _ event: MeetingEvent,
        generation eventGeneration: UInt64,
        at date: Date = .now
    ) {
        guard eventGeneration == generation else { return }
        switch event {
        case .stateChanged(.recording): beginRecording(at: date)
        case .stateChanged(let value):
            if value == .stopping { markCaptureStopped(at: date) }
            state = replayingPrimary && value == .preparing ? .transcribing : Self.state(for: value)
        case .captureBackend(let value): backend = value
        case .sourceState(let source, let value):
            if case .failed(let failure) = value, ignoresMutedMicrophoneSilence(source, failure) { return }
            if case .failed(let failure) = value, failure.module == .stt, sourceStates[source]?.lostCapture == true {
                return
            }
            sourceStates[source] = value
        case .sourceLevel(let source, let value):
            guard !isRecordingPaused, source != .microphone || !isMicrophoneMuted else { return }
            sourceLevels[source] = value
            levelTraces[source]?.append(value)
            if source == .system, value > Self.microphoneAudibleThresholdDBFS {
                lastSystemAudibleAt = max(lastSystemAudibleAt ?? date, date)
            }
            refreshQuietClock(at: date)
            possibleSpeakerPickup = canControlRecording && recordingControls?.gate.possibleSpeakerPickup == true
        case .transcriptPreview(let source, let text): liveTranscript.setPreview(text, for: source)
        case .transcriptSegment(let segment):
            segments.append(segment)
            project { try liveTranscript.add(raw: segment) }
            liveTranscript.setPreview("", for: segment.source)
            checkpointLiveTranscript()
        case .windowLabelled(let window): project { try liveTranscript.add(window: window) }
        case .speakerRemapped(let from, let to, _):
            project { try liveTranscript.remap(from: from, to: to) }
            segments = Self.remapping(segments, from: from, to: to)
        case .labellingStopped(let source, let failure):
            MeetingLog.record(.labellingStopped(source: source, code: failure.code))
            labellingNotice = Self.labellingStoppedNotice
        case .failure(let source, let failure):
            if source == .microphone, ignoresMutedMicrophoneSilence(.microphone, failure) { return }
            lastError = MeetingDiagnostics.text(forFailure: failure, source: source)
        case .finished(let result):
            segments = merged(result).segments
            guard !stopping, !replayingPrimary, let entry = activeEntry else { return }
            let unresolvedStart = result.state == .failed ? consentedStartTask : nil
            stopping = unresolvedStart == nil
            settlement = Task { @MainActor [weak self] in
                await unresolvedStart?.value
                guard let self, self.generation == eventGeneration, self.activeEntry?.id == entry.id,
                    unresolvedStart == nil || !self.stopping
                else { return }
                self.stopping = true
                self.markCaptureStopped(at: date)
                if !self.quitting {
                    self.reportUnexpectedRecordingFailure(self.recordingControls?.settled(result) ?? result)
                }
                await self.settle(result: result, entry: entry)
            }
        }
    }

    func toggleRecordingPause() {
        guard canControlRecording else { return }
        let date = Date()
        recordingControls?.togglePause(at: date)
        possibleSpeakerPickup = false
        if !isRecordingPaused {
            sourceLevels.removeAll()
            resetQuietGate(at: date)
        }
    }

    func toggleMicrophoneMute() {
        guard canControlRecording else { return }
        recordingControls?.toggleMute()
        possibleSpeakerPickup = false
        sourceLevels[.microphone] = nil
        levelTraces[.microphone]?.reset()
    }

    private func markCaptureStopped(at date: Date) {
        if captureStoppedAt == nil { captureStoppedAt = date }
        recordingControls?.captureStopped()
        possibleSpeakerPickup = false
    }

    private func ignoresMutedMicrophoneSilence(_ source: MeetingAudioSource, _ failure: EngineFailure) -> Bool {
        source == .microphone && recordingControls?.gate.microphoneWasExcluded == true
            && MeetingDiagnostics.isSilence(failure)
    }

    private func project(_ update: () throws -> Void) {
        do { try update() } catch { lastError = MeetingDiagnostics.text(for: error) }
    }

    private func merged(_ result: MeetingResult) -> MeetingResult {
        do { return try assembly.transcripts.mergeSaved(result) } catch {
            lastError = MeetingDiagnostics.text(for: error)
            return Self.discardingLabels(result)
        }
    }

    private func beginRecording(at date: Date) {
        guard state == .preparing, !stopping else { return }
        state = .recording
        resetQuietGate(at: date)
        if archivesAudio { startArchiveMonitor() }
        onMeetingStarted?()
    }

    private func checkpointLiveTranscript() {
        guard state == .recording, !stopping, activeEntry != nil else { return }
        activeEntry?.segments = segments
        checkpointPending = true
        guard checkpointTask == nil else { return }
        checkpointTask = Task {
            while checkpointPending, state == .recording, !stopping, let entry = activeEntry {
                checkpointPending = false
                do { try await store.persist(entry) } catch { MeetingLog.record(.checkpointFailed) }
            }
            checkpointTask = nil
        }
    }

    static let labellingStoppedNotice = "Speaker labelling will continue after Stop."

    /// The engine's answer to a start that a stop or cancel overtook. That stop or cancel owns the
    /// meeting's result.
    nonisolated static func isStartCancelled(_ error: any Error) -> Bool {
        (error as? EngineFailure)?.code == "meeting-start-cancelled"
    }

    private func shouldRunEnhancement(for entry: MeetingEntry) -> Bool {
        guard entry.primaryTranscriptionComplete != false else { return false }
        let speakerLabelsEnabled = entry.effectiveProcessing.speakerLabels
        let cleanupEnabled = entry.effectiveProcessing.cleanupEnabled
        if !speakerLabelsEnabled { return cleanupEnabled }
        guard MeetingEngineFactory.batchDecoderSpec(for: entry.provider) != nil else { return cleanupEnabled }
        return entry.labellingComplete == true || hasRecoveryArchive(for: entry) || cleanupEnabled
    }

    private func hasRecoveryArchive(for entry: MeetingEntry) -> Bool {
        MeetingAudioSource.allCases.contains { source in
            let advertised = source == .system ? entry.hasSystemAudio : entry.hasMicrophoneAudio
            return advertised
                && FileManager.default.fileExists(
                    atPath: store.archiveURL(for: entry.id, source: source).path)
        }
    }

    private func startEnhancement(for entry: MeetingEntry) {
        guard enhancementTasks[entry.id] == nil else { return }
        enhancementGeneration &+= 1
        let runGeneration = enhancementGeneration
        enhancementGenerations[entry.id] = runGeneration
        enhancementProgress[entry.id] = (.diarizing, 0)
        let progressSink = MeetingEnhancementProgressSink { [weak self] stage, fraction in
            guard let self, self.enhancementGenerations[entry.id] == runGeneration else { return }
            self.enhancementProgress[entry.id] = (stage, fraction)
        }
        let runner = makeEnhancementRunner(progressSink)
        let store = self.store
        let speakers = self.speakerStore
        let previous = enhancementTail
        let task = Task { @MainActor [weak self] in
            await previous?.value
            if !Task.isCancelled,
                let current = store.entries.first(where: { $0.id == entry.id }),
                current.enhancement == .pending || current.cleanupNeedsWork
            {
                _ = await runner.run(entry: current, store: store, speakers: speakers)
                if !Task.isCancelled {
                    self?.publishSaved(for: entry.id)
                    self?.summaries.enqueue(entry.id)
                }
            }
            guard let self, self.enhancementGenerations[entry.id] == runGeneration else { return }
            self.enhancementTasks[entry.id] = nil
            self.enhancementGenerations[entry.id] = nil
            self.enhancementProgress[entry.id] = nil
        }
        enhancementTasks[entry.id] = task
        enhancementTail = task
    }

    private func publishSaved(for id: UUID) {
        guard liveMeetingID == id, let saved = store.entries.first(where: { $0.id == id }) else { return }
        segments = saved.segments
        liveTranscript.replace(with: saved.segments)
    }

    private func cancelEnhancements() {
        for task in enhancementTasks.values { task.cancel() }
        enhancementTasks.removeAll()
        enhancementGenerations.removeAll()
        enhancementProgress.removeAll()
        enhancementTail = nil
    }

    private func settleLease() async {
        let owned = lease
        lease = nil
        await owned?.release()
    }
}

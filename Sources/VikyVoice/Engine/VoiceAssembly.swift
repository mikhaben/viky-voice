import VikyEngineCore
import VikyRust

@MainActor
struct VoiceAssembly {
    let modelStores: ModelStores
    let dictation: DictationAssembly
    let makeVoiceMonitor: @MainActor () -> any VoiceMonitor
    let speech: SpeechCoordinator
    let meeting: MeetingAssembly

    static func swift() -> VoiceAssembly {
        VoiceAssembly(
            modelStores: .app, dictation: .production, makeVoiceMonitor: { VoiceActivityMonitor() },
            speech: SpeechCoordinator(), meeting: .production)
    }

    static func rustForLaunch() throws(EngineFailure) -> VoiceAssembly {
        let lifecycle = ModelLifecycle.rust(try RustModelCoordinator())
        let stores = ModelStores(lifecycle: lifecycle)
        let arbiter = try InputArbiter()
        let source = InputPacketSource(DictationSessionFactory.sharedInput)
        let sampleRate = TakeAudioFile.sampleRate
        let inputQueueDuration = VoiceActivityMonitor.firstSampleTimeout(isBluetooth: true)
        let inputQueueSamples = Int((inputQueueDuration / .seconds(1)) * sampleRate)
        let overlappingTakes = 2
        let inputQueuesPerTake = 2
        let inputBudget = try AudioSampleBudget(limitSamples: inputQueueSamples * inputQueuesPerTake * overlappingTakes)
        let maximumTakeSamples = Int((AppState.maximumTakeDuration / .seconds(1)) * sampleRate)
        let sessionBuffersPerTake = 2
        let sessionSampleLimit = (maximumTakeSamples + inputQueueSamples) * sessionBuffersPerTake * overlappingTakes
        let sessionBudget = SessionBudget(samples: SampleBudget(limit: sessionSampleLimit))

        let assembly = rust(modelStores: stores) { lifecycle in
            RustDictationRuntime(
                arbiter: arbiter, source: source, capacitySamples: inputQueueSamples,
                inputBudget: inputBudget, sessionBudget: sessionBudget, lifecycle: lifecycle)
        }
        try assembly.speech.checkInitialization()
        return assembly
    }

    static func rust(
        modelStores: ModelStores,
        makeRuntime: @MainActor (ModelLifecycle) throws -> RustDictationRuntime,
        makeSpeech: @MainActor (ModelLifecycle) -> SpeechCoordinator = { .rust(lifecycle: $0) },
        makeMeeting: @MainActor (ModelLifecycle) -> MeetingAssembly = { .rust(lifecycle: $0) }
    ) rethrows -> VoiceAssembly {
        let lifecycle = modelStores.lifecycle
        if case .engine = lifecycle {
            preconditionFailure("the Rust engine needs stores on a Rust lifecycle, or deletion ignores its leases")
        }
        let runtime = try makeRuntime(lifecycle)
        return VoiceAssembly(
            modelStores: modelStores, dictation: runtime.assembly,
            makeVoiceMonitor: { RustVoiceActivityMonitor(runtime: runtime) }, speech: makeSpeech(lifecycle),
            meeting: makeMeeting(lifecycle))
    }

    func makeAppState(dictationRouter: DictationRouter = .shared, store: Store = Store()) -> AppState {
        AppState(
            makeDictationSession: { [dictation] in
                try await DictationSessionFactory.make($0, assembly: dictation)
            },
            makeVoiceMonitor: makeVoiceMonitor,
            makeSTTEngine: { [dictation] in try dictation.makeSTT($0) },
            dictationRouter: dictationRouter,
            store: store,
            speech: speech,
            modelLifecycle: modelStores.lifecycle)
    }

    func makeMeetingCoordinator(
        for appState: AppState, store: MeetingStore = MeetingStore(),
        speakerStore: MeetingSpeakerStore = MeetingSpeakerStore()
    ) -> MeetingCoordinator {
        let coordinator = MeetingCoordinator(
            appState: appState, store: store, speakerStore: speakerStore, assembly: meeting)
        appState.configureMeetingCoordinator(coordinator)
        modelStores.speakers.onInstalled = { [weak coordinator] in await coordinator?.runAwaitingPasses() }
        modelStores.speakers.blockDeletion { [weak appState] in
            appState?.speakerModelDeletionBlockedReason(for: $0)
        }
        modelStores.speech.blockDeletion { [weak appState] in appState?.localModelDeletionBlockedReason(for: $0) }
        return coordinator
    }

    func makeMemoryPressureMonitor(for appState: AppState) -> MemoryPressureMonitor {
        MemoryPressureMonitor(
            isIdle: { [weak appState] in appState?.isIdleForMemoryPressure ?? false },
            unload: { [modelStores] in
                await modelStores.text.unloadIfUnclaimed()
                await modelStores.lifecycle.unloadResidentModels()
            },
            rewarm: { [weak appState] in appState?.prewarmLocalModelIfNeeded() })
    }
}

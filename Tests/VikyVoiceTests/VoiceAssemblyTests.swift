import Foundation
import Synchronization
import Testing
import VikyEngineAppleSTT
import VikyEngineAppleSupport
import VikyEngineCore
import VikyRust

@testable import VikyVoice

@MainActor
@Suite("One assembly for the whole app", .serialized, .timeLimit(.minutes(1)), IsolatedSettings())
struct VoiceAssemblyTests {
    @Test("launch gives the app, its meetings and every shared store the injected candidate")
    func launchUsesTheInjectedCandidate() async {
        await #expect(processExitsWith: .success) { try await launchWithCandidate() }
    }

    @Test("the production Rust launch shares model ownership with the app, meetings and stores")
    func launchUsesProductionRust() async {
        await #expect(processExitsWith: .success) { try await launchWithProductionRust() }
    }

    @Test("each engine's assembly builds that engine's parts", arguments: MeetingRuntime.allCases)
    func partsComeFromOneEngine(runtime: MeetingRuntime) throws {
        TestDataRoot.activate()
        let assembly: VoiceAssembly =
            switch runtime {
            case .swift: .swift()
            case .rust: try makeCandidate()
            }
        let recognizer = try assembly.dictation.makeSTT(
            DictationConfig(provider: .local, model: LocalModelStore.defaultModelID, localModelIsDownloaded: true))
        let listener = assembly.makeVoiceMonitor()
        let keychain = InMemoryKeychain()
        keychain.seed("synthetic", account: KeychainAccounts.openai)
        let meeting = try Keychain.$backend.withValue(keychain) {
            try assembly.meeting.makeSession(
                MeetingProviderSnapshot(provider: .openAIRealtime), .systemDefault, nil)
        }
        let session = try #require(meeting as? LeasedMeetingSession).session

        switch runtime {
        case .swift:
            #expect(assembly.modelStores === ModelStores.app)
            #expect(recognizer is ParakeetSTTEngine)
            #expect(listener is VoiceActivityMonitor)
            #expect(session is EngineMeetingSessionAdapter)
        case .rust:
            #expect((recognizer as? LeasedSTTEngine)?.engine is RustLocalSTTEngine)
            #expect(listener is RustVoiceActivityMonitor)
            #expect(session is RustMeetingSession)
        }
    }

    @Test("a recording being retranscribed keeps its model from deletion")
    func retranscribeHoldsItsModel() async throws {
        TestDataRoot.activate()
        let modelID = "openai_whisper-large-v3_947MB"
        let folder = ModelProvisioners.stt(for: modelID).directory
        try TestDataRoot.requireInside(folder)
        try #require(FileManager.default.fileExists(atPath: folder.path) == false)
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["MelSpectrogram.mlmodelc", "AudioEncoder.mlmodelc", "TextDecoder.mlmodelc"] {
            try FileManager.default.createDirectory(
                at: folder.appending(path: name), withIntermediateDirectories: true)
        }
        let settings = SettingsScratch()
        defer { settings.restore() }
        settings.set(STTProviderKind.local.rawValue, for: SettingsKeys.sttProvider)
        settings.set(modelID, for: SettingsKeys.sttModel)
        let isolated = IsolatedStore()
        defer { isolated.removeFiles() }
        let recognizer = AmplitudeSTT(streaming: false)
        recognizer.hold()
        let candidate = try makeCandidate(recognizer: recognizer)
        let appState = candidate.makeAppState(dictationRouter: DictationRouter(), store: isolated.store)
        await isolated.store.whenLoaded()
        let entry = RecordingEntry(
            id: UUID(), date: Date(), duration: 1, transcript: "", transformedText: nil, provider: "Local",
            model: modelID, errorMessage: "Transcription failed", fileName: "\(UUID().uuidString).caf")
        try writeMeetingPlaybackCAF(to: entry.fileURL, amplitude: AmplitudeSTT.systemAmplitude)
        defer { try? FileManager.default.removeItem(at: entry.fileURL) }
        isolated.store.addRecording(entry)

        let retranscription = Task { await appState.retranscribe(entry.id) }
        #expect(await pollUntil { recognizer.waiting == 1 })
        let models = candidate.modelStores.speech
        await models.delete(modelID)
        #expect(models.downloadErrors[modelID] != nil)
        #expect(LocalModelStore.isDownloaded(modelID))

        recognizer.release()
        await retranscription.value
        #expect(isolated.store.recordings.first { $0.id == entry.id }?.transcript == "heard remotely")
        #expect(
            await pollUntil {
                await models.delete(modelID)
                return models.downloadErrors[modelID] == nil
            })
        #expect(FileManager.default.fileExists(atPath: folder.path) == false)
    }

    @Test("a meeting being retried keeps its speech model from deletion and memory pressure")
    func meetingRetryHoldsItsModel() async throws {
        let isolated = IsolatedStore()
        defer { isolated.removeFiles() }
        let recognizer = AmplitudeSTT()
        recognizer.hold()
        let candidate = try makeCandidate(recognizer: recognizer)
        let store = MeetingStore(rootURL: isolated.directory.appending(path: "Meetings"))
        let coordinator = candidate.makeMeetingCoordinator(
            for: candidate.makeAppState(dictationRouter: DictationRouter(), store: isolated.store), store: store,
            speakerStore: MeetingSpeakerStore(
                fileURL: isolated.directory.appending(path: "speakers.json"), memoryEnabled: false))
        let crashed = try await store.addCrashedMeeting(rootURL: isolated.directory.appending(path: "Meetings"))
        let modelID = crashed.provider.model
        let route = ModelProvisioners.stt(for: modelID)
        try TestDataRoot.requireInside(route.directory)
        let evictions = EvictionCount()
        let resident = ModelProvisioners.ResidentModel(route: route) { evictions.add() }
        let lifecycle = candidate.modelStores.lifecycle

        let retry = Task { await coordinator.retry(crashed) }
        #expect(await pollUntil { recognizer.waiting > 0 })
        await candidate.modelStores.speech.delete(modelID)
        #expect(candidate.modelStores.speech.downloadErrors[modelID] != nil)
        await lifecycle.unload(resident)
        #expect(evictions.value == 0)

        recognizer.release()
        await retry.value
        await coordinator.waitForEnhancementsForTesting()
        #expect(
            await pollUntil {
                await lifecycle.unload(resident)
                return evictions.value > 0
            })
    }

    @Test("the text and speaker stores refuse to delete a model the candidate is using")
    func textAndSpeakerStoresSeeTheSameLeases() async throws {
        TestDataRoot.activate()
        let stores = try makeCandidate().modelStores
        let textID = LocalTextModelCatalog.defaultModel.id
        let textRoot = AppDataLocations.textModelsDirectory
        let textRoute = ModelProvisioners.text(
            for: textID,
            provisioner: GGUFModelProvisioner(artifacts: LocalTextModelCatalog.artifacts, root: textRoot),
            root: textRoot)
        let routes = [textRoute] + ModelProvisioners.speakerRoutes(matchesVoices: true)
        var leases: [ModelLease] = []
        for route in routes {
            try TestDataRoot.requireInside(route.directory)
            leases.append(try #require(try await stores.lifecycle.acquire(route)))
        }

        #expect(await stores.text.delete(textID) == .refusedInUse)
        for model in MeetingSpeakerModelStore.Model.allCases {
            await stores.speakers.remove(model)
            #expect(stores.speakers.error(model) != nil)
        }
        for lease in leases { lease.release() }
    }
}

@MainActor
private func launchWithProductionRust() async throws {
    try await withIsolatedSettings {
        defer { try? FileManager.default.removeItem(at: TestDataRoot.url) }
        let delegate = AppDelegate(assembly: try VoiceAssembly.rustForLaunch())
        let (assembly, appState, coordinator) = delegate.compose()
        await appState.store.whenLoaded()

        let stores = assembly.modelStores
        #expect(LocalModelStore.shared === stores.speech)
        #expect(LocalTTSStore.shared === stores.voices)
        #expect(LocalTextModelStore.shared === stores.text)
        #expect(MeetingSpeakerModelStore.shared === stores.speakers)
        #expect(ClonedVoiceStore.shared === stores.clonedVoices)
        #expect(appState.speech === assembly.speech)
        #expect(appState.meetingCoordinator === coordinator)
        #expect(assembly.makeVoiceMonitor() is RustVoiceActivityMonitor)

        let modelID = LocalModelStore.defaultModelID
        let engine = try assembly.dictation.makeSTT(
            DictationConfig(provider: .local, model: modelID, localModelIsDownloaded: true))
        let recognizer = try #require(engine as? LeasedSTTEngine)
        #expect(recognizer.engine is RustLocalSTTEngine)
        guard case .rust(let sharedModels) = stores.lifecycle,
            case .rust(let appModels) = appState.modelLifecycle,
            case .rust(let dictationModels) = recognizer.lifecycle,
            case .rust(let meetingModels) = assembly.meeting.lifecycle
        else {
            Issue.record("Expected Rust model ownership throughout the launch assembly")
            return
        }
        #expect(appModels === sharedModels)
        #expect(dictationModels === sharedModels)
        #expect(meetingModels === sharedModels)

        try TestDataRoot.requireInside(recognizer.route.directory)
        let lease = try #require(try await recognizer.lifecycle.acquire(recognizer.route))
        await LocalModelStore.shared.delete(modelID)
        #expect(LocalModelStore.shared.downloadErrors[modelID] != nil)
        lease.release()
        #expect(
            await pollUntil {
                await LocalModelStore.shared.delete(modelID)
                return LocalModelStore.shared.downloadErrors[modelID] == nil
            })
    }
}

@MainActor
private func launchWithCandidate() async throws {
    try await withIsolatedSettings {
        defer { try? FileManager.default.removeItem(at: TestDataRoot.url) }
        let candidate = try makeCandidate()
        let stores = candidate.modelStores
        let delegate = AppDelegate(assembly: candidate)

        let (_, appState, coordinator) = delegate.compose()

        #expect(LocalModelStore.shared === stores.speech)
        #expect(LocalTTSStore.shared === stores.voices)
        #expect(LocalTextModelStore.shared === stores.text)
        #expect(MeetingSpeakerModelStore.shared === stores.speakers)
        #expect(ClonedVoiceStore.shared === stores.clonedVoices)
        #expect(appState.speech === candidate.speech)
        #expect(MeetingSpeakerModelStore.shared.onInstalled != nil)
        #expect(coordinator.canStartMeeting)

        let voice = ModelProvisioners.tts(for: .supertonic3)
        try TestDataRoot.requireInside(voice.directory)
        let lease = try #require(try await appState.modelLifecycle.acquire(voice))
        await LocalTTSStore.shared.delete(.supertonic3)
        #expect(LocalTTSStore.shared.downloadErrors[.supertonic3] != nil)
        lease.release()
    }
}

@MainActor
private func makeCandidate(recognizer: AmplitudeSTT? = nil) throws -> VoiceAssembly {
    try VoiceAssembly.rust(
        modelStores: ModelStores(lifecycle: try ModelLifecycleCase.rust.open()),
        makeRuntime: { lifecycle in
            guard let recognizer else {
                return try ScriptedMicrophone().rustRuntime(lifecycle: lifecycle, makeSTT: nil)
            }
            return try ScriptedMicrophone().rustRuntime(
                lifecycle: lifecycle,
                makeSTT: { config in
                    LeasedSTTEngine(
                        engine: recognizer, route: ModelProvisioners.stt(for: config.model), lifecycle: lifecycle,
                        load: {})
                })
        },
        makeSpeech: { _ in
            SpeechCoordinator(makeAdapter: { _, _ in throw CancellationError() }, audioOutput: TestAudioOutput())
        },
        makeMeeting: { lifecycle in
            guard let recognizer else {
                return .rust(
                    makeSystem: { ScriptedMeetingSystem() }, makeMicrophone: { ScriptedMeetingMicrophone() },
                    lifecycle: lifecycle)
            }
            return .rust(
                makeSystem: { ScriptedMeetingSystem() }, makeMicrophone: { ScriptedMeetingMicrophone() },
                lifecycle: lifecycle, makeSTT: { _ in recognizer })
        })
}

private final class EvictionCount: Sendable {
    private let count = Mutex(0)

    var value: Int { count.withLock { $0 } }
    func add() { count.withLock { $0 += 1 } }
}

import Foundation
import Testing
import VikyEngineAppleSupport
import VikyEngineCore

@testable import VikyVoice

final class RemoveCounter: @unchecked Sendable {
    var count = 0
}

struct CountingRemoveProvisioner: ModelProvisioner {
    let family = ModuleID(rawValue: "fake")
    let removes: RemoveCounter

    func isInstalled(model: String) async -> Bool { true }
    func requiredBytes(model: String) async throws(EngineFailure) -> Int64 { 0 }
    func install(model: String) -> AsyncThrowingStream<ModelInstallProgress, Error> {
        AsyncThrowingStream { $0.finish() }
    }
    func remove(model: String) async throws(EngineFailure) {
        removes.count += 1
    }
}

@MainActor
@Suite(IsolatedSettings())
struct ModelDeletionGuardTests {
    private func makeDriver(removes: RemoveCounter, installed: Set<String>) -> ProvisioningDriver<String> {
        let driver = ProvisioningDriver<String>(
            route: { [removes] _ in
                ModelProvisioners.Route(
                    provisioner: CountingRemoveProvisioner(removes: removes),
                    root: FileManager.default.temporaryDirectory, modelID: "m")
            },
            displayName: { $0 },
            logCategory: .stt)
        driver.replaceDownloadedIDs(installed)
        return driver
    }

    private let parakeet = MeetingProviderKind.localParakeet.model
    private let unusedLocal = LocalModelStore.models[0].id

    @Test func blockedDeleteLeavesAnInstalledModelAndSaysWhy() async {
        let removes = RemoveCounter()
        let driver = makeDriver(removes: removes, installed: [parakeet])
        driver.deletionBlockedReason = { _ in "In use by the current meeting" }

        #expect(await driver.delete(parakeet) == .refusedInUse)
        #expect(removes.count == 0)
        #expect(driver.downloadedIDs.contains(parakeet))
        #expect(driver.errors[parakeet] == "In use by the current meeting")

        driver.deletionBlockedReason = { _ in nil }
        #expect(await driver.delete(parakeet) == .attempted)
        #expect(removes.count == 1)
        #expect(driver.downloadedIDs.contains(parakeet) == false)
        #expect(driver.errors[parakeet] == nil)
    }

    @Test func blockStillRemovesAModelThatIsNotInstalled() async {
        let removes = RemoveCounter()
        let driver = makeDriver(removes: removes, installed: [])
        driver.deletionBlockedReason = { _ in "In use by the current meeting" }

        #expect(await driver.delete("added-but-not-downloaded") == .attempted)
        #expect(removes.count == 1)
    }

    @Test func blockAppliesOnlyToTheModelItNames() async {
        let removes = RemoveCounter()
        let driver = makeDriver(removes: removes, installed: [parakeet, unusedLocal])
        let inUse = parakeet
        driver.deletionBlockedReason = { $0 == inUse ? "In use by the current dictation" : nil }

        #expect(await driver.delete(parakeet) == .refusedInUse)
        #expect(await driver.delete(unusedLocal) == .attempted)
        #expect(removes.count == 1)
        #expect(driver.downloadedIDs == [parakeet])
    }

    @Test func dictationProtectsExactlyTheLocalModelsItsConfigsName() {
        let local = { DictationConfig(provider: .local, model: $0) }
        let ids = { (configs: [DictationConfig], warming: String?, retranscribing: [String]) in
            AppState.dictationLocalModelIDs(
                awaitingConfig: false, configs: configs, hasJobWithoutConfig: false, warming: warming,
                retranscribing: retranscribing)
        }
        #expect(ids([local("model-a")], nil, []) == ["model-a"])
        #expect(ids([DictationConfig(provider: .openai, model: "gpt-4o-transcribe")], nil, []) == [])
        #expect(ids([local("model-a"), local("model-b")], nil, []) == ["model-a", "model-b"])
        #expect(ids([], "warming-model", []) == ["warming-model"])
        #expect(ids([], nil, ["retranscribe-model"]) == ["retranscribe-model"])
        #expect(ids([], nil, []) == [])
    }

    @Test func dictationWithoutAResolvedConfigProtectsEveryModel() {
        #expect(
            AppState.dictationLocalModelIDs(
                awaitingConfig: true, configs: [], hasJobWithoutConfig: false, warming: nil, retranscribing: []) == nil)
        #expect(
            AppState.dictationLocalModelIDs(
                awaitingConfig: false, configs: [], hasJobWithoutConfig: true, warming: nil, retranscribing: []) == nil)
    }

    @Test func meetingDemandFollowsEachMeetingsSnapshot() {
        let processing = { (labels: Bool) in
            MeetingProcessingSnapshot(
                speakerLabels: labels, cleanupEnabled: false, cleanupProvider: .openai, cleanupModel: "m")
        }
        let local = MeetingProviderSnapshot(provider: .localParakeet)
        let cloud = MeetingProviderSnapshot(provider: .openAIRealtime)

        let localLabelled = MeetingModelDemand(snapshots: [(local, processing(true))])
        #expect(localLabelled.localSTTModelIDs == [parakeet])
        #expect(localLabelled.usesSpeakerModels)

        let cloudPlain = MeetingModelDemand(snapshots: [(cloud, processing(false))])
        #expect(cloudPlain.localSTTModelIDs.isEmpty)
        #expect(cloudPlain.usesSpeakerModels == false)

        let cloudLabelled = MeetingModelDemand(snapshots: [(cloud, processing(true))])
        #expect(cloudLabelled.localSTTModelIDs.isEmpty)
        #expect(cloudLabelled.usesSpeakerModels)
    }

    @Test func dictationTakeBlocksAllUntilItsConfigResolvesThenOnlyItsModel() async throws {
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let session = ScriptedDictationSession()
        var received: DictationConfig?
        let appState = AppState(
            makeDictationSession: { config in
                received = config
                return session
            }, store: fixture.store)
        await appState.store.whenLoaded()
        let removes = RemoveCounter()
        let driver = makeDriver(removes: removes, installed: [unusedLocal])
        driver.deletionBlockedReason = { appState.localModelDeletionBlockedReason(for: $0) }
        #expect(appState.localModelDeletionBlockedReason(for: unusedLocal) == nil)

        let settings = SettingsScratch()
        settings.useStubTranscriptionProvider()
        appState.startRecording()
        settings.restore()
        #expect(appState.captureState == .recording)
        #expect(appState.localModelDeletionBlockedReason(for: unusedLocal) == AppState.dictationStarting)
        #expect(await driver.delete(unusedLocal) == .refusedInUse)

        for _ in 0..<200 where appState.microphoneState != .ready { await Task.yield() }
        let config = try #require(received)
        #expect(appState.microphoneState == .ready)
        if config.provider == .local {
            #expect(appState.localModelDeletionBlockedReason(for: config.model) == AppState.dictationModelInUse)
        }
        #expect(config.model != unusedLocal)
        #expect(appState.localModelDeletionBlockedReason(for: unusedLocal) == nil)
        #expect(await driver.delete(unusedLocal) == .attempted)
        #expect(removes.count == 1)

        await appState.cancelDictation()
        for _ in 0..<100 where appState.status != .idle { await Task.yield() }
        #expect(appState.dictationLocalModelIDsInUse == [])
    }

    @Test func localMeetingProtectsItsModelsUntilItsPassEndsAndLeavesOthersDeletable() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "model-delete-guard-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let appState = AppState()
        let runner = SuspendedEnhancementRunner()
        let coordinator = makeTestMeetingCoordinator(
            root: root,
            appState: appState,
            store: MeetingStore(rootURL: root),
            makeEnhancementRunner: { _ in runner },
            makeSession: { _, _, _ in
                CompletedArchiveMeetingSession()
            })
        appState.configureMeetingCoordinator(coordinator)
        let removes = RemoveCounter()
        let driver = makeDriver(removes: removes, installed: [parakeet, unusedLocal])
        driver.deletionBlockedReason = { appState.localModelDeletionBlockedReason(for: $0) }
        #expect(appState.localModelDeletionBlockedReason(for: parakeet) == nil)
        #expect(appState.speakerModelDeletionBlockedReason(for: .diarizer) == nil)

        await coordinator.startWithConsentForTesting(speakerLabels: true)
        #expect(await driver.delete(parakeet) == .refusedInUse)
        #expect(appState.speakerModelDeletionBlockedReason(for: .diarizer) == AppState.meetingModelInUse)
        #expect(appState.speakerModelDeletionBlockedReason(for: .embedder) == AppState.meetingModelInUse)

        await coordinator.stop()
        await runner.waitUntilRunning()
        #expect(await driver.delete(parakeet) == .refusedInUse)
        #expect(appState.speakerModelDeletionBlockedReason(for: .diarizer) == AppState.meetingModelInUse)
        #expect(await driver.delete(unusedLocal) == .attempted)
        #expect(removes.count == 1)
        #expect(driver.downloadedIDs.contains(parakeet))

        runner.release()
        await coordinator.waitForEnhancementsForTesting()
        #expect(appState.localModelDeletionBlockedReason(for: parakeet) == nil)
        #expect(appState.speakerModelDeletionBlockedReason(for: .diarizer) == nil)
        #expect(await driver.delete(parakeet) == .attempted)
        #expect(removes.count == 2)
    }

    @Test func newStartIgnoringTheRetiredOptOutProtectsSpeakerModels() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "model-delete-guard-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let appState = AppState()
        let coordinator = makeTestMeetingCoordinator(
            root: root, appState: appState, store: MeetingStore(rootURL: root)
        ) { _, _, _ in
            CompletedArchiveMeetingSession()
        }
        appState.configureMeetingCoordinator(coordinator)

        await coordinator.startWithConsentForTesting(speakerLabels: false)
        #expect(appState.localModelDeletionBlockedReason(for: parakeet) == AppState.meetingModelInUse)
        #expect(appState.speakerModelDeletionBlockedReason(for: .diarizer) == AppState.meetingModelInUse)
        #expect(appState.localModelDeletionBlockedReason(for: unusedLocal) == nil)

        await coordinator.stop()
        await coordinator.waitForEnhancementsForTesting()
    }
    @Test func historicalCapturedOptOutLeavesSpeakersDeletableDuringItsHeldCleanup() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "historical-delete-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let appState = AppState()
        let store = MeetingStore(rootURL: root)
        let runner = SuspendedEnhancementRunner()
        let coordinator = makeTestMeetingCoordinator(
            root: root, appState: appState, store: store,
            makeEnhancementRunner: { _ in runner },
            makeSession: { _, _, _ in CompletedArchiveMeetingSession() })
        appState.configureMeetingCoordinator(coordinator)
        var entry = try await store.begin(
            provider: MeetingProviderSnapshot(provider: .localParakeet),
            processing: MeetingProcessingSnapshot(
                speakerLabels: false, cleanupEnabled: true, cleanupProvider: .local, cleanupModel: "captured"))
        entry.state = .completed
        entry.primaryTranscriptionComplete = true
        entry.enhancement = .failed
        try await store.persist(entry)
        await coordinator.retryEnhancement(entry)
        await runner.waitUntilRunning()
        #expect(appState.localModelDeletionBlockedReason(for: parakeet) == AppState.meetingModelInUse)
        #expect(appState.speakerModelDeletionBlockedReason(for: .diarizer) == nil)
        #expect(store.entries.first?.processing?.speakerLabels == false)
        runner.release()
        await coordinator.waitForEnhancementsForTesting()
    }

}

import Foundation
import MCP
import Synchronization
import Testing
import VikyEngineAppleSupport

@testable import VikyVoice

final class ParkedTransfer: Sendable {
    private let state = Mutex<(calls: Int, release: CheckedContinuation<Void, Never>?, released: Bool)>(
        (0, nil, false))
    let started = AsyncStream<Void>.makeStream()

    var calls: Int { state.withLock { $0.calls } }

    var transfer: GGUFModelProvisioner.Transfer {
        { _, destination, received in
            try Data("partial".utf8).write(to: destination)
            received(7)
            self.state.withLock { $0.calls += 1 }
            self.started.continuation.yield()
            await withCheckedContinuation { continuation in
                let releasedAlready = self.state.withLock { state in
                    if state.released { return true }
                    state.release = continuation
                    return false
                }
                if releasedAlready { continuation.resume() }
            }
        }
    }

    func waitUntilStarted() async {
        var iterator = started.stream.makeAsyncIterator()
        await iterator.next()
    }

    func release() {
        let continuation = state.withLock { state -> CheckedContinuation<Void, Never>? in
            state.released = true
            defer { state.release = nil }
            return state.release
        }
        continuation?.resume()
    }
}

@MainActor
@Suite(.timeLimit(.minutes(1)), IsolatedSettings())
struct LocalTextModelStoreTests {
    private let model = LocalTextModelCatalog.qwen3Instruct

    private func makeRoot() throws -> URL {
        TestDataRoot.activate()
        let root = TestDataRoot.url.appending(path: "local-text-\(UUID().uuidString)")
        try TestDataRoot.requireInside(root)
        return root
    }

    private func waitFor(_ condition: () -> Bool) async {
        for _ in 0..<500 where !condition() { await Task.yield() }
    }

    @Test func removalReservedFirstRefusesGenerationAndDownloadUntilItEnds() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let parked = ParkedTransfer()
        let store = LocalTextModelStore(root: root, transfer: parked.transfer)
        await store.whenScanned()
        let download = Task { await store.download(model.id) }
        await parked.waitUntilStarted()

        let deletion = Task { await store.delete(model.id) }
        await waitFor { store.isRemoving(model.id) }
        #expect(store.isRemoving(model.id))

        await #expect(throws: LocalTextError.beingRemoved(model.displayName)) {
            try await store.generate(
                modelID: model.id, systemPrompt: "s", userMessage: "u", maximumOutputTokens: 8, timeout: .seconds(5))
        }
        await store.download(model.id)
        #expect(parked.calls == 1)

        parked.release()
        await download.value
        #expect(await deletion.value == .attempted)

        #expect(store.isRemoving(model.id) == false)
        #expect(store.isInstalled(model.id) == false)
        #expect(store.error(model.id) == nil)
        #expect(store.progress(model.id) == nil)
        #expect(TestDataRoot.fileCount(at: root.appending(path: model.id)) == 0)
        #expect(TestDataRoot.fileCount(at: root.appending(path: ".staging")) == 0)
    }

    @Test func cancellingADownloadLeavesNoErrorAndNothingInstalled() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let parked = ParkedTransfer()
        let store = LocalTextModelStore(root: root, transfer: parked.transfer)
        await store.whenScanned()
        let download = Task { await store.download(model.id) }
        await parked.waitUntilStarted()

        store.cancelDownload(model.id)
        parked.release()
        await download.value

        #expect(store.isInstalled(model.id) == false)
        #expect(store.progress(model.id) == nil)
        #expect(store.error(model.id) == nil)
    }

    @Test func aFailedVerificationNamesTheMismatchAndInstallsNothing() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let parked = ParkedTransfer()
        parked.release()
        let store = LocalTextModelStore(root: root, transfer: parked.transfer)

        await store.download(model.id)

        #expect(store.isInstalled(model.id) == false)
        #expect(store.error(model.id)?.contains("is 7 bytes; expected \(model.byteCount)") == true)
    }

    @Test func aRequestWaitingOnTheInitialScanWhenQuitBeginsIsRefused() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LocalTextModelStore(root: root, transfer: ParkedTransfer().transfer)
        let request = Task {
            try await store.generate(
                modelID: model.id, systemPrompt: "s", userMessage: "u", maximumOutputTokens: 8, timeout: .seconds(5))
        }
        let quit = Task { await store.shutdown() }

        await #expect(throws: LocalTextError.quitting) { try await request.value }
        await quit.value
        #expect(store.admissionClosed)
        #expect(store.runtime.nativeEntries == 0)
    }

    @Test func aRequestArrivingAfterTheQuitDrainIsRefusedAndTheGateStaysClosed() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LocalTextModelStore(root: root, transfer: ParkedTransfer().transfer)
        await store.whenScanned()
        await store.shutdown()

        for _ in 0..<2 {
            await #expect(throws: LocalTextError.quitting) {
                try await store.generate(
                    modelID: model.id, systemPrompt: "s", userMessage: "u", maximumOutputTokens: 8, timeout: .seconds(5)
                )
            }
        }
        #expect(store.admissionClosed)
        #expect(store.runtime.nativeEntries == 0)
    }

    @Test func aDeclinedQuitReopensAdmission() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LocalTextModelStore(root: root, transfer: ParkedTransfer().transfer)
        await store.whenScanned()
        await store.shutdown()
        store.reopenAdmission()

        await #expect(throws: LocalTextError.notInstalled(model.displayName)) {
            try await store.generate(
                modelID: model.id, systemPrompt: "s", userMessage: "u", maximumOutputTokens: 8, timeout: .seconds(5))
        }
        #expect(store.admissionClosed == false)
    }

    @Test func unknownAndUninstalledModelsFailBeforeAnyNativeWork() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LocalTextModelStore(root: root, transfer: ParkedTransfer().transfer)

        await #expect(throws: LocalTextError.unknownModel("custom")) {
            try await store.generate(
                modelID: "custom", systemPrompt: "s", userMessage: "u", maximumOutputTokens: 8, timeout: .seconds(5))
        }
        await #expect(throws: LocalTextError.notInstalled(model.displayName)) {
            try await store.generate(
                modelID: model.id, systemPrompt: "s", userMessage: "u", maximumOutputTokens: 8, timeout: .seconds(5))
        }
        #expect(store.runtime.nativeEntries == 0)
    }

    @Test func anUnsupportedPresetProviderIsKeptVerbatimAndNeverRuns() throws {
        let json = Data(
            #"""
            [{"id":"6D1F0C55-7A0E-4B4F-9A51-2E0E8C8A1B11","name":"future","provider":"futureCloud","model":"m",
              "systemPrompt":"p"},
             {"id":"6D1F0C55-7A0E-4B4F-9A51-2E0E8C8A1B12","name":"legacy","model":"m","systemPrompt":"p"},
             {"id":"6D1F0C55-7A0E-4B4F-9A51-2E0E8C8A1B13","name":"local","provider":"local",
              "model":"qwen3-4b-instruct-2507-q4-k-m","systemPrompt":"p"}]
            """#.utf8)
        let presets = try JSONDecoder().decode([TransformationPreset].self, from: json)

        #expect(presets[0].unsupportedProviderID == "futureCloud")
        #expect(throws: LLMError.self) { try presets[0].runnableProvider() }
        #expect(presets[0].providerLabel.contains("futureCloud"))
        #expect(try presets[1].runnableProvider() == .groq)
        #expect(try presets[2].runnableProvider() == .local)

        let reencoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(presets)) as? [[String: Any]]
        #expect(reencoded?.map { $0["provider"] as? String } == ["futureCloud", "groq", "local"])

        var chosen = presets[0]
        chosen.provider = .local
        #expect(chosen.unsupportedProviderID == nil)
        #expect(try chosen.runnableProvider() == .local)
    }

    @Test func anUnknownMeetingCleanupProviderTurnsCleanupOffInsteadOfUsingGroq() {
        let settings = SettingsScratch()
        defer { settings.restore() }
        settings.set(true, for: SettingsKeys.meetingCleanupEnabled)
        settings.set("futureCloud", for: SettingsKeys.meetingCleanupProvider)
        #expect(MeetingCleanupConfiguration.current() == nil)

        settings.set(TransformProviderKind.local.rawValue, for: SettingsKeys.meetingCleanupProvider)
        settings.set(model.id, for: SettingsKeys.meetingCleanupModel)
        #expect(MeetingCleanupConfiguration.current() == MeetingCleanupConfiguration(provider: .local, model: model.id))
    }

    @Test func localCleanupConsentSaysItIsProcessedOnThisMac() {
        let configuration = MeetingStartConfiguration(
            provider: MeetingProviderSnapshot(provider: .localParakeet),
            microphone: .systemDefault,
            processing: MeetingProcessingSnapshot(
                speakerLabels: false, cleanupEnabled: true, cleanupProvider: .local, cleanupModel: model.id))

        #expect(
            configuration.consentMessage.contains("Transcript cleanup is processed on this Mac with Qwen3 4B Instruct"))
        #expect(configuration.consentMessage.contains("is sent to") == false)
    }

    @Test func mcpAcceptsOnlyCatalogModelsForTheLocalProvider() async throws {
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let appState = AppState(store: fixture.store)
        await appState.store.whenLoaded()
        let create = MCPToolCatalog.createTransformationTool(appState: appState)

        let rejected = try await create.run([
            "name": .string("x"), "system_prompt": .string("p"), "provider": .string("local"),
            "model": .string("llama3:8b"),
        ])
        let accepted = try await create.run([
            "name": .string("y"), "system_prompt": .string("p"), "provider": .string("local"),
        ])

        #expect(rejected.isError == true)
        #expect(accepted.isError != true)
        #expect(appState.store.transformations.map(\.name) == ["y"])
        #expect(appState.store.transformations.first?.model == LocalTextModelCatalog.defaultModel.id)
    }
}

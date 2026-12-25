import CryptoKit
import Foundation
import Synchronization
import Testing
import VikyEngineAppleSTT
import VikyEngineAppleSupport
import VikyEngineAppleTTS
import VikyEngineCore
import VikyRust

@testable import VikyVoice

enum ModelLifecycleCase: CaseIterable {
    case engine, rust

    func open() throws -> ModelLifecycle {
        switch self {
        case .engine: .engine
        case .rust: .rust(try RustModelCoordinator())
        }
    }
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)), IsolatedSettings())
struct ModelLifecycleTests {
    @Test func twoClientsOfOneModelShareItsTransfer() async throws {
        let model = try TinyModel()
        defer { model.removeFiles() }
        let lifecycle = try ModelLifecycleCase.rust.open()
        let first = model.driver(lifecycle)
        let second = model.driver(lifecycle)

        let firstDownload = Task { await first.download(TinyModel.id) }
        try await waitUntil { first.progress[TinyModel.id] ?? 0 > 0 }
        let secondDownload = Task { await second.download(TinyModel.id) }
        try await waitUntil { second.progress[TinyModel.id] ?? 0 > 0 }
        model.transfer.release()
        await firstDownload.value
        await secondDownload.value

        #expect(model.transfer.calls == 1)
        for driver in [first, second] {
            #expect(driver.downloadedIDs == [TinyModel.id])
            #expect(driver.errors[TinyModel.id] == nil)
            #expect(driver.progress[TinyModel.id] == nil)
        }
    }

    @Test func deletingDuringADownloadLeavesNothingAndAllowsAFreshDownload() async throws {
        let model = try TinyModel()
        defer { model.removeFiles() }
        let driver = model.driver(try ModelLifecycleCase.rust.open())
        let download = Task { await driver.download(TinyModel.id) }
        try await waitUntil { driver.progress[TinyModel.id] ?? 0 > 0 }

        #expect(await driver.delete(TinyModel.id) == .attempted)
        await download.value

        #expect(driver.errors[TinyModel.id] == nil)
        #expect(driver.downloadedIDs.isEmpty)
        for folder in [TinyModel.id, ".staging", ".viky-receipts"] {
            #expect(TestDataRoot.fileCount(at: model.root.appending(path: folder)) == 0)
        }

        model.transfer.release()
        await driver.download(TinyModel.id)
        #expect(driver.downloadedIDs == [TinyModel.id])
        #expect(model.transfer.calls == 2)
    }

    @Test func aCoordinatorThatCannotStartReportsWhyAndLeavesFilesAlone() async throws {
        let model = try TinyModel()
        defer { model.removeFiles() }
        let failure = EngineFailure(
            module: .session, kind: .fatal, code: "fixture-unavailable", message: "Models are unavailable")
        let installed = model.root.appending(path: "\(TinyModel.id)/tiny.gguf")
        try write(TinyModel.bytes, to: installed)
        let driver = model.driver(.unavailable(failure))
        driver.refreshDownloadedIDs(foundOnDisk: [TinyModel.id])
        #expect(driver.downloadedIDs == [TinyModel.id])

        await driver.delete(TinyModel.id)
        #expect(driver.errors[TinyModel.id] == failure.message)
        #expect(driver.downloadedIDs == [TinyModel.id])
        #expect(FileManager.default.fileExists(atPath: installed.path))

        await driver.download("another-model")
        #expect(driver.errors["another-model"] == failure.message)
        #expect(model.transfer.calls == 0)
    }

    @Test func aHalfDownloadedModelIsNotShownAsDownloaded() async throws {
        let partial = ModelProvisioners.stt(for: LocalModelStore.defaultModelID).directory
        let completeID = "openai_whisper-base"
        let complete = ModelProvisioners.stt(for: completeID).directory
        for folder in [partial, complete] { try requireUnusedFixtureFolder(folder) }
        defer { for folder in [partial, complete] { try? FileManager.default.removeItem(at: folder) } }
        try createFolders(["Encoder.mlmodelc"], in: partial)
        try createFolders(["MelSpectrogram.mlmodelc", "AudioEncoder.mlmodelc", "TextDecoder.mlmodelc"], in: complete)
        try #require(LocalModelStore.isDownloaded(LocalModelStore.defaultModelID))

        let store = LocalModelStore(lifecycle: try ModelLifecycleCase.rust.open())
        await store.whenInventoryChecked()

        #expect(store.downloadedModelIDs.contains(LocalModelStore.defaultModelID) == false)
        #expect(store.downloadedModelIDs.contains(completeID))
    }

    @Test func aVoiceModelCannotBeDeletedWhileItClonesAVoice() async throws {
        let route = ModelProvisioners.tts(for: .pocketTts)
        try requireUnusedFixtureFolder(route.directory)
        defer { try? FileManager.default.removeItem(at: route.directory) }
        for file in PocketTTSModelCache.requiredFiles {
            try write(Data("x".utf8), to: route.directory.appending(path: file))
        }
        let started = AsyncStream<URL>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        let stores = ModelStores(lifecycle: try ModelLifecycleCase.rust.open()) { directory, _, destination in
            started.continuation.yield(directory)
            for await _ in release.stream { break }
            try Data("voice".utf8).write(to: destination)
        }
        let store = stores.voices
        await store.whenInventoryChecked()
        #expect(store.downloadedBackends == [.pocketTts])

        let name = "clone-\(UUID().uuidString)"
        let clone = Task { await stores.clonedVoices.addVoice(named: name, from: URL(fileURLWithPath: "/dev/null")) }
        var directories = started.stream.makeAsyncIterator()
        let clonedFrom = await directories.next()
        #expect(clonedFrom == LocalTTSBackend.pocketTts.downloadRoot)

        await store.delete(.pocketTts)
        #expect(store.downloadErrors[.pocketTts] != nil)
        #expect(store.downloadedBackends == [.pocketTts])
        #expect(LocalTTSBackend.pocketTts.isDownloaded())
        let selected = LocalTTSBackend.pocketTts.id
        #expect(store.selection(afterDeleting: .pocketTts, from: selected) == selected)

        release.continuation.yield()
        await clone.value
        #expect(stores.clonedVoices.cloneError == nil)
        let voice = try #require(stores.clonedVoices.voices.first { $0.name == name })
        defer { stores.clonedVoices.delete(voice) }
        #expect(try Data(contentsOf: voice.fileURL) == Data("voice".utf8))

        await store.delete(.pocketTts)
        #expect(store.downloadErrors[.pocketTts] == nil)
        #expect(store.downloadedBackends.isEmpty)
        #expect(
            store.selection(afterDeleting: .pocketTts, from: selected) == TTSCatalog.defaultModel(for: .local))
        #expect(FileManager.default.fileExists(atPath: route.directory.path) == false)
    }

    @Test func memoryPressureKeepsWhisperResidentWhileAnyVariantIsLeased() async throws {
        TestDataRoot.activate()
        let lifecycle = try ModelLifecycleCase.rust.open()
        let whisper = try #require(
            ModelProvisioners.residentModels.first { $0.route.provisioner is WhisperKitProvisioner })
        let evictions = EvictionCounter()
        let resident = ModelProvisioners.ResidentModel(route: whisper.route) { evictions.count.withLock { $0 += 1 } }
        let customVariant = ModelProvisioners.stt(for: "fixture-org/whisper-custom|custom-variant")
        let lease = try #require(try await lifecycle.acquire(customVariant))

        await lifecycle.unload(resident)
        #expect(evictions.count.withLock { $0 } == 0)

        lease.release()
        await lifecycle.unload(resident)
        #expect(evictions.count.withLock { $0 } == 1)
    }

    @Test func removingAModelDeletesTheFolderItsRouteNames() async throws {
        let speechIDs = [LocalModelStore.defaultModelID, LocalModelClassification.cohereModelID, "openai_whisper-base"]
        var routes = speechIDs.map { ModelProvisioners.stt(for: $0) }
        routes += LocalTTSBackend.allCases.map { ModelProvisioners.tts(for: $0) }
        routes += [ModelProvisioners.diarizer(), ModelProvisioners.nemotronDiarizer()]
        for route in routes {
            try requireUnusedFixtureFolder(route.directory)
            defer { try? FileManager.default.removeItem(at: route.directory) }
            try write(Data("x".utf8), to: route.directory.appending(path: "fixture.bin"))

            try await route.provisioner.remove(model: route.modelID)

            #expect(
                FileManager.default.fileExists(atPath: route.directory.path) == false,
                "\(route.provisioner.family.rawValue) removes another folder than its route names")
        }
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        while !condition() { try await Task.sleep(for: .milliseconds(1)) }
    }

    private func requireUnusedFixtureFolder(_ folder: URL) throws {
        TestDataRoot.activate()
        try TestDataRoot.requireInside(folder)
        try #require(FileManager.default.fileExists(atPath: folder.path) == false)
    }

    private func createFolders(_ names: [String], in parent: URL) throws {
        for name in names {
            try FileManager.default.createDirectory(
                at: parent.appending(path: name), withIntermediateDirectories: true)
        }
    }

    private func write(_ data: Data, to file: URL) throws {
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file)
    }
}

private final class EvictionCounter: Sendable {
    let count = Mutex(0)
}

private struct TinyModel {
    static let id = "tiny"
    static let bytes = Data("tiny model".utf8)

    let root: URL
    let transfer = HeldTransfer()
    private let provisioner: GGUFModelProvisioner

    init() throws {
        TestDataRoot.activate()
        root = TestDataRoot.url.appending(path: "model-lifecycle-\(UUID().uuidString)")
        try TestDataRoot.requireInside(root)
        let source = try #require(URL(string: "https://models.invalid/tiny.gguf"))
        let digest = SHA256.hash(data: Self.bytes).map { String(format: "%02x", $0) }.joined()
        provisioner = GGUFModelProvisioner(
            artifacts: [
                GGUFModelArtifact(
                    id: Self.id, sourceURL: source, fileName: "tiny.gguf", byteCount: Int64(Self.bytes.count),
                    sha256: digest)
            ],
            root: root, transfer: transfer.transfer)
    }

    @MainActor
    func driver(_ lifecycle: ModelLifecycle) -> ProvisioningDriver<String> {
        ProvisioningDriver(
            lifecycle: lifecycle,
            route: { [provisioner, root] in ModelProvisioners.text(for: $0, provisioner: provisioner, root: root) },
            displayName: { $0 },
            logCategory: .transform)
    }

    func removeFiles() {
        try? FileManager.default.removeItem(at: root)
    }
}

private final class HeldTransfer: Sendable {
    private struct State {
        var calls = 0
        var isReleased = false
    }

    private let state = Mutex(State())

    var calls: Int { state.withLock { $0.calls } }

    var transfer: GGUFModelProvisioner.Transfer {
        { [self] _, destination, received in
            state.withLock { $0.calls += 1 }
            while state.withLock({ $0.isReleased }) == false {
                received(Int64(TinyModel.bytes.count / 2))
                try await Task.sleep(for: .milliseconds(1))
            }
            try TinyModel.bytes.write(to: destination)
        }
    }

    func release() {
        state.withLock { $0.isReleased = true }
    }
}

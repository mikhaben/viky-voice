import Foundation
import Synchronization
import Testing
import VikyEngineAppleSTT
import VikyEngineAppleSupport
import VikyEngineCore

@testable import VikyVoice

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct NativeSTTDeletionTests {
    @Test(arguments: ModelLifecycleCase.allCases)
    func nativeRefusalKeepsInstalledBookkeepingAndCanBeRetriedAfterNativeCompletion(
        lifecycle: ModelLifecycleCase
    ) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "native-delete-\(UUID().uuidString)")
        let directory = ParakeetModelCache.resolvedModelDirectory(for: root.appending(path: "alias"))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let driver = ProvisioningDriver<String>(
            lifecycle: try lifecycle.open(),
            route: { _ in
                ModelProvisioners.Route(
                    provisioner: ParakeetProvisioner(modelsDirectory: directory), root: root, modelID: "v3")
            }, displayName: { $0 }, logCategory: .stt)
        driver.replaceDownloadedIDs(["selected"])
        let use = try STTModelAccess.beginOperation(in: directory)
        #expect(await driver.delete("selected") == .refusedInUse)
        #expect(driver.downloadedIDs.contains("selected"))
        #expect(driver.errors["selected"]?.contains("native work") == true)
        #expect(FileManager.default.fileExists(atPath: directory.path))
        use.finish()
        #expect(await driver.delete("selected") == .attempted)
        #expect(!driver.downloadedIDs.contains("selected"))
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    @Test func deleteWaitsForCancelledInstallAndCannotDispatchItsQueuedOnReady() async {
        let gate = NativeInstallGate()
        let state = NativeInstallState()
        let root = FileManager.default.temporaryDirectory
        let driver = ProvisioningDriver<String>(
            route: { _ in
                ModelProvisioners.Route(
                    provisioner: HeldInstalledProbe(gate: gate, state: state), root: root, modelID: "fixture")
            }, displayName: { $0 }, logCategory: .stt, onReady: { _ in state.ready.withLock { $0 += 1 } })
        let download = Task { await driver.download("fixture") }
        await gate.waitUntilStarted()
        let deletion = Task { await driver.delete("fixture") }
        while !state.cancelled.withLock({ $0 }) { await Task.yield() }
        #expect(state.removed.withLock { $0 } == 0)
        await gate.release()
        _ = await deletion.value
        await download.value
        #expect(state.ready.withLock { $0 } == 0)
        #expect(state.removed.withLock { $0 } == 1)
        #expect(!driver.downloadedIDs.contains("fixture"))
    }
}

private final class NativeInstallState: Sendable {
    let cancelled = Mutex(false)
    let ready = Mutex(0)
    let removed = Mutex(0)
}

private actor NativeInstallGate {
    private var started = false
    private var waiter: CheckedContinuation<Void, Never>?
    private var startWaiter: CheckedContinuation<Void, Never>?
    func hold() async {
        await withCheckedContinuation {
            waiter = $0
            started = true
            startWaiter?.resume()
            startWaiter = nil
        }
    }
    func waitUntilStarted() async { if !started { await withCheckedContinuation { startWaiter = $0 } } }
    func release() {
        waiter?.resume()
        waiter = nil
    }
}

private struct HeldInstalledProbe: ModelProvisioner {
    let gate: NativeInstallGate
    let state: NativeInstallState
    let family = ModuleID(rawValue: "held-installed-probe")
    func requiredBytes(model: String) async throws(EngineFailure) -> Int64 { 0 }
    func isInstalled(model: String) async -> Bool {
        await withTaskCancellationHandler {
            await gate.hold()
            return true
        } onCancel: {
            state.cancelled.withLock { $0 = true }
        }
    }
    func install(model: String) -> AsyncThrowingStream<ModelInstallProgress, Error> {
        AsyncThrowingStream { $0.finish() }
    }
    func remove(model: String) async throws(EngineFailure) { state.removed.withLock { $0 += 1 } }
}

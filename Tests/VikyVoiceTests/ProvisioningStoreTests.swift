import FluidAudio
import Foundation
import Synchronization
import Testing
import VikyEngineAppleSupport
import VikyEngineAppleTTS
import VikyEngineCore

@testable import VikyVoice

/// Counts `install` calls. Accessed only from the main actor in these tests, so the unchecked
/// Sendable marking is safe; it exists only so the fake provisioner can stay `Sendable`.
final class InstallCounter: @unchecked Sendable {
    var count = 0
}

/// Exercises the consolidated download/delete lifecycle (`ProvisioningDriver`) and the Supertonic-3
/// presence gate the driver and stores hand off to — the three provisioning-adoption findings.
@MainActor
@Suite(.serialized)
struct ProvisioningStoreTests {

    /// A `ModelProvisioner` whose `install` is countable and whose `requiredBytes` can be made to
    /// stall, so a test can land a second `download` call while the first is still inside the
    /// preflight.
    struct FakeProvisioner: ModelProvisioner {
        let family = ModuleID(rawValue: "fake")
        let installCount: InstallCounter
        var requiredBytesResult: Int64 = 0
        var requiredBytesDelay: Duration = .zero
        var installError: (any Error & Sendable)?
        var isInstalledResult = true

        func isInstalled(model: String) async -> Bool { isInstalledResult }
        func requiredBytes(model: String) async throws(EngineFailure) -> Int64 {
            if requiredBytesDelay > .zero {
                try? await Task.sleep(for: requiredBytesDelay)
            }
            return requiredBytesResult
        }
        func install(model: String) -> AsyncThrowingStream<ModelInstallProgress, Error> {
            installCount.count += 1
            return AsyncThrowingStream { continuation in
                if let error = installError {
                    continuation.finish(throwing: error)
                } else {
                    continuation.finish()
                }
            }
        }
        func remove(model: String) async throws(EngineFailure) {}
    }

    // MARK: - 2.1 Duplicate-download guard

    @Test("a second download while the first is inside requiredBytes starts no second install")
    func secondDownloadIsGuarded() async {
        let counter = InstallCounter()
        let driver = ProvisioningDriver<String>(
            route: { [counter] _ in
                ModelProvisioners.Route(
                    provisioner: FakeProvisioner(
                        installCount: counter, requiredBytesDelay: .milliseconds(300)),
                    root: URL(fileURLWithPath: "/tmp"), modelID: "m")
            },
            displayName: { $0 },
            logCategory: .stt)

        // Both launched; the first claims its slot (synchronously) before awaiting, so the second
        // sees a non-nil task and returns immediately — without kicking off a second install stream.
        async let first = driver.download("a")
        async let second = driver.download("a")
        await first
        await second

        #expect(counter.count == 1, "exactly one install stream should run")
        #expect(driver.downloadedIDs.contains("a"), "the single download should still complete")
        #expect(driver.errors["a"] == nil)
    }

    // MARK: - 2.2 Cancellation is not a failure

    @Test("model-download-cancelled leaves no error row; a real failure surfaces")
    func cancellationIsNotFailure() async {
        let cancelled = ProvisioningDriver<String>(
            route: { _ in
                ModelProvisioners.Route(
                    provisioner: FakeProvisioner(
                        installCount: InstallCounter(),
                        installError: EngineFailure(
                            module: .stt, kind: .recoverable, code: "model-download-cancelled",
                            message: "cancelled")),
                    root: URL(fileURLWithPath: "/tmp"), modelID: "m")
            },
            displayName: { $0 },
            logCategory: .stt)
        await cancelled.download("a")
        #expect(cancelled.errors["a"] == nil, "a cancel must not leave a red row")
        #expect(cancelled.downloadedIDs.contains("a") == false)

        let failed = ProvisioningDriver<String>(
            route: { _ in
                ModelProvisioners.Route(
                    provisioner: FakeProvisioner(
                        installCount: InstallCounter(),
                        installError: EngineFailure(
                            module: .stt, kind: .recoverable, code: "model-download-failed",
                            message: "boom")),
                    root: URL(fileURLWithPath: "/tmp"), modelID: "m")
            },
            displayName: { $0 },
            logCategory: .stt)
        await failed.download("a")
        #expect(failed.errors["a"] == "boom", "a real failure must surface its message")
    }

    // MARK: - 2.3 Supertonic-3 presence parity

    @Test("Supertonic-3 presence checks the int4 VectorEstimator files, not the root FP16 set")
    func supertonic3PresenceUsesInt4Variant() {
        let base = FileManager.default.temporaryDirectory
            .appending(path: "vv-supertonic3-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: base)
            LocalTTSBackend.fixtureModelsBase = nil
        }
        LocalTTSBackend.fixtureModelsBase = base

        // Only the int4 VectorEstimator files are present — the root FP16 set is absent. The old
        // `veVariant: nil` check would have read this as not-downloaded (the bug); the engine's own
        // `isInstalled` reads it as present.
        let dir = Supertonic3ModelCache.resolvedModelDirectory(for: base)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for file in Supertonic3ModelCache.requiredFiles {
            let fileURL = dir.appending(path: file)
            try? FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            try! "x".write(to: fileURL, atomically: true, encoding: .utf8)
        }
        #expect(LocalTTSBackend.supertonic3.isDownloaded() == true)

        // The reverse: root FP16 present alone (no int4) must read as not-downloaded, so the gate
        // agrees with what the provisioner actually installs.
        let base2 = FileManager.default.temporaryDirectory
            .appending(path: "vv-supertonic3-fp16-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base2) }
        let dir2 = Supertonic3ModelCache.resolvedModelDirectory(for: base2)
        try? FileManager.default.createDirectory(at: dir2, withIntermediateDirectories: true)
        for file in ModelNames.Supertonic3.requiredFiles(veVariant: nil) {
            let fileURL = dir2.appending(path: file)
            try? FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            try! "x".write(to: fileURL, atomically: true, encoding: .utf8)
        }
        LocalTTSBackend.fixtureModelsBase = base2
        #expect(LocalTTSBackend.supertonic3.isDownloaded() == false)
    }
}

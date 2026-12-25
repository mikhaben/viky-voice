import Foundation
import Observation

/// Download/presence/delete state for the on-device TTS engines (`LocalTTSBackend`). Synthesis is
/// supplied by viky-engine; this type owns the app's download state and bytes on disk.
@MainActor
@Observable
final class LocalTTSStore {
    static var shared: LocalTTSStore { ModelStores.app.voices }

    /// 0…1 per backend while downloading; absent once finished, failed, or not started. Reads
    /// straight through the shared `ProvisioningDriver` so the two stores and the lifecycle code
    /// stay in one place.
    var downloadProgress: [LocalTTSBackend: Double] { driver.progress }
    var downloadErrors: [LocalTTSBackend: String] { driver.errors }
    var downloadedBackends: Set<LocalTTSBackend> { driver.downloadedIDs }
    var hasCheckedInventory: Bool { driver.hasCheckedInventory }
    private let driver: ProvisioningDriver<LocalTTSBackend>
    @ObservationIgnored private var scanTask: Task<Void, Never>?

    init(lifecycle: ModelLifecycle) {
        driver = ProvisioningDriver(
            lifecycle: lifecycle,
            route: { ModelProvisioners.tts(for: $0) },
            displayName: { $0.displayName },
            logCategory: .tts,
            onReady: { backend in
                await Notifier.notify(
                    title: "Voice ready",
                    body: "\(backend.displayName) is downloaded — replies can be spoken.")
            })
        refresh()
    }

    /// Cheap (a handful of `fileExists` calls) — safe to call whenever the Voice pane appears.
    func refresh() {
        scanTask?.cancel()
        scanTask = Task {
            let found = await Task.detached(priority: .utility) {
                Set(LocalTTSBackend.allCases.filter { $0.isDownloaded() })
            }.value
            guard !Task.isCancelled else { return }
            driver.refreshDownloadedIDs(foundOnDisk: found)
        }
    }

    func whenInventoryChecked() async {
        await scanTask?.value
        await driver.whenInventoryChecked()
    }

    func download(_ backend: LocalTTSBackend) async {
        await driver.download(backend)
    }

    /// Cancels an in-flight voice-model download. Both FluidAudio downloaders wire
    /// `withTaskCancellationHandler` through to the `URLSessionDownloadTask`, so this stops the
    /// transfer rather than just dropping the handle — the driver swallows the resulting
    /// cancellation so no red row lingers.
    func cancelDownload(_ backend: LocalTTSBackend) {
        driver.cancel(backend)
    }

    /// Delegates file removal to the engine provisioner (model directory + download receipt); the
    /// app-level bookkeeping follows the removal outcome so the pane always tracks in-memory state.
    /// Support files the engine's remove does not own — Kokoro's G2P assets, which live in
    /// FluidAudio's shared `~/.cache` tree rather than under the ANE model directory — are removed
    /// here, file by file so the shared lexicon this app never downloaded is left alone.
    func delete(_ backend: LocalTTSBackend) async {
        // Cancels any in-flight download first (the driver awaits it), so the remover's directory
        // scan never races the downloader's receipt write; a removal failure is surfaced by the
        // driver rather than swallowed.
        guard await driver.delete(backend) == .attempted else { return }
        for file in backend.supportFiles {
            try? FileManager.default.removeItem(at: file)
        }
    }

    func selection(afterDeleting backend: LocalTTSBackend, from selected: String) -> String {
        guard selected == backend.id, !downloadedBackends.contains(backend) else { return selected }
        return downloadedBackends.first?.id ?? TTSCatalog.defaultModel(for: .local)
    }
}

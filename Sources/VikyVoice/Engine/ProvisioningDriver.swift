import Foundation
import Observation
import VikyEngineAppleSupport
import VikyEngineCore

/// One provisioning lifecycle shared by `LocalModelStore` and `LocalTTSStore` — the in-flight
/// download guard, disk-space preflight, install-stream loop, post-install `isInstalled`
/// confirmation, cancel-swallowing failure recording, and the delete-then-cancel flow. The two
/// stores differ only in their `ID` type and in how they resolve a route for one, so the
/// copy-pasted bodies (the dead-code lane measured them as line-for-line duplicates) live here
/// once, parameterized by `route`, `displayName`, `logCategory`, and `onReady`.
///
/// `download` claims its slot **synchronously** before any `await`, so a second call that lands
/// while the first is still inside `requiredBytes` returns immediately instead of starting a second
/// install stream. `delete` cancels and awaits any in-flight download before removing, then lets
/// the removal's outcome — not a bare `try?` — drive the bookkeeping.
///
/// Observable: both settings panes read progress/errors/downloaded state straight through their
/// store's pass-through computed properties, so without the macro these mutations are invisible to
/// SwiftUI — downloads run silently and rows never flip to their downloaded state.
@MainActor
@Observable
final class ProvisioningDriver<ID: Hashable & Sendable> {

    /// 0…1 per key while a download is in flight; cleared (absent) when it finishes, fails, or was
    /// never started.
    private(set) var progress: [ID: Double] = [:]
    /// Per-key error messages, surfaced as red rows in the settings sheets.
    private(set) var errors: [ID: String] = [:]
    /// Keys the driver has confirmed as installed on disk after a successful download.
    private(set) var downloadedIDs: Set<ID> = [] {
        didSet { inventoryRevision += 1 }
    }
    private(set) var hasCheckedInventory = false
    var untrackedProgress: [ID: Double] { _progress }
    var untrackedErrors: [ID: String] { _errors }
    var untrackedDownloadedIDs: Set<ID> { _downloadedIDs }
    var untrackedHasCheckedInventory: Bool { _hasCheckedInventory }
    @ObservationIgnored private var inventoryRevision = 0
    @ObservationIgnored private var inventoryCheck: Task<Void, Never>?
    /// Replaces the downloaded set — used by a store's `refresh()` after an on-disk scan, which can
    /// surface models the driver didn't install this session (orphans, manual adds). Distinct from
    /// the insert/remove the driver performs around a download.
    func replaceDownloadedIDs(_ ids: Set<ID>) {
        downloadedIDs = ids
        if !hasCheckedInventory { hasCheckedInventory = true }
    }

    func refreshDownloadedIDs(foundOnDisk ids: Set<ID>) {
        inventoryCheck?.cancel()
        guard case .rust = lifecycle else { return replaceDownloadedIDs(ids) }
        inventoryCheck = Task { await confirmInstalled(ids) }
    }

    func whenInventoryChecked() async {
        await inventoryCheck?.value
    }

    func isInstalled(_ key: ID) async -> Bool {
        await lifecycle.isInstalled(route(key))
    }

    private func confirmInstalled(_ foundOnDisk: Set<ID>) async {
        while !Task.isCancelled {
            let checkedRevision = inventoryRevision
            var installed: Set<ID> = []
            for id in foundOnDisk.union(downloadedIDs) where await isInstalled(id) {
                installed.insert(id)
            }
            guard !Task.isCancelled, checkedRevision == inventoryRevision else { continue }
            return replaceDownloadedIDs(installed)
        }
    }

    /// In-flight downloads, so a second `download` can be refused and a `delete` can cancel.
    /// Not observed — only `cancel`/`delete` touch it.
    @ObservationIgnored private var tasks: [ID: Task<Void, Never>] = [:]
    @ObservationIgnored var deletionBlockedReason: @MainActor (ID) -> String? = { _ in nil }

    private let lifecycle: ModelLifecycle
    private let route: @MainActor (ID) -> ModelProvisioners.Route
    private let displayName: @MainActor (ID) -> String
    private let logCategory: LogCategory
    private let onReady: @MainActor (ID) async -> Void

    init(
        lifecycle: ModelLifecycle = .production,
        route: @escaping @MainActor (ID) -> ModelProvisioners.Route,
        displayName: @escaping @MainActor (ID) -> String,
        logCategory: LogCategory,
        onReady: @escaping @MainActor (ID) async -> Void = { _ in }
    ) {
        self.lifecycle = lifecycle
        self.route = route
        self.displayName = displayName
        self.logCategory = logCategory
        self.onReady = onReady
    }

    /// Begins (or refuses) a download. The slot is claimed before the first `await`, so a second
    /// call landing while the first is still inside `requiredBytes` returns here with no install
    /// stream started.
    func download(_ key: ID) async {
        guard tasks[key] == nil else { return }
        progress[key] = 0
        errors[key] = nil
        Log.event(
            logCategory, .info,
            "model.download.started key=\(key) name=\(displayName(key))")
        let task = Task { await runDownload(key) }
        tasks[key] = task
        await task.value
    }

    /// Cancels an in-flight download for `key`, if any. Both vendors wire the underlying transfer's
    /// cancellation through to `URLSessionDownloadTask`, so the stream tears down and `runDownload`
    /// sees the cancellation.
    func cancel(_ key: ID) {
        guard let task = tasks[key] else { return }
        Log.event(logCategory, .notice, "model.download.cancelled key=\(key)")
        task.cancel()
    }

    enum DeletionOutcome {
        case refusedInUse
        case attempted
    }

    /// Cancels any in-flight download for `key` and awaits it before removing the on-disk cache, so
    /// the remover's directory scan never races the downloader's receipt write. A thrown removal
    /// failure is surfaced rather than swallowed; bookkeeping follows only on success — the
    /// provisioner treats a missing path as success, so one check covers both.
    @discardableResult
    func delete(_ key: ID) async -> DeletionOutcome {
        if downloadedIDs.contains(key), let reason = deletionBlockedReason(key) {
            Log.event(logCategory, .notice, "model.delete outcome=refused reason=inUse key=\(key)")
            errors[key] = reason
            return .refusedInUse
        }
        if let task = tasks[key] {
            task.cancel()
            await task.value
        }
        let r = route(key)
        do {
            try await lifecycle.remove(r)
            downloadedIDs.remove(key)
            errors[key] = nil
        } catch {
            if error.code == "model-operation-in-use" || error.code == "model-removal-in-progress" {
                errors[key] = error.message
                return .refusedInUse
            }
            Log.event(
                logCategory, .error,
                "model.delete outcome=failed key=\(key) error=\(LogRedact.message(error.localizedDescription))")
            errors[key] = error.localizedDescription
        }
        return .attempted
    }

    private func runDownload(_ key: ID) async {
        let r = route(key)
        let name = displayName(key)
        let required = (try? await r.provisioner.requiredBytes(model: r.modelID)) ?? 0
        do {
            if required > 0 {
                try DiskSpace.check(required: required, at: r.root, modelName: name)
            }
        } catch {
            Log.event(
                logCategory, .notice,
                "model.download.refused reason=diskSpace model=\(name) needBytes=\(required)")
            errors[key] = error.localizedDescription
            progress[key] = nil
            tasks[key] = nil
            return
        }
        do {
            for try await frame in lifecycle.install(r) {
                if let fraction = ModelProvisioners.progressFraction(frame) {
                    let rounded = (fraction * 100).rounded() / 100
                    if progress[key] != rounded { progress[key] = rounded }
                }
            }
            try Task.checkCancellation()
            guard await lifecycle.isInstalled(r) else {
                Log.event(
                    logCategory, .error,
                    "model.download outcome=unverified key=\(key) name=\(name)")
                errors[key] = "Download finished, but the model was not verified as installed."
                progress[key] = nil
                tasks[key] = nil
                return
            }
            try Task.checkCancellation()
            downloadedIDs.insert(key)
            Log.event(
                logCategory, .info,
                "model.download outcome=completed key=\(key) name=\(name)")
            await onReady(key)
        } catch {
            recordFailure(error, for: key)
            downloadedIDs.remove(key)
        }
        progress[key] = nil
        tasks[key] = nil
    }

    /// Records a failed download. Cancellations are silent — the row returns to not-downloaded via
    /// `progress` clearing, and the remover owns any cleanup — so a cancel must not leave a red row.
    /// Everything else surfaces its own message.
    private func recordFailure(_ error: Error, for key: ID) {
        if error is CancellationError || (error as? URLError)?.code == .cancelled { return }
        if let failure = error as? EngineFailure, failure.code == "model-download-cancelled" { return }
        Log.event(
            logCategory, .error,
            "model.download outcome=failed key=\(key) name=\(displayName(key)) error=\(LogRedact.message(error.localizedDescription))"
        )
        errors[key] = error.localizedDescription
    }
}

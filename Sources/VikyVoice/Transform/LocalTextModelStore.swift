import Foundation
import Observation
import VikyEngineAppleSupport

@MainActor
@Observable
final class LocalTextModelStore {
    static var shared: LocalTextModelStore { ModelStores.app.text }
    static let inUseReason = "In use by a transformation — try again when it finishes."

    let driver: ProvisioningDriver<String>
    @ObservationIgnored let runtime: LocalTextRuntime
    @ObservationIgnored private let provisioner: GGUFModelProvisioner
    private var claims: [String: Int] = [:]
    @ObservationIgnored private var removals: Set<String> = []
    @ObservationIgnored private var interrupts: [ObjectIdentifier: LocalTextInterrupt] = [:]
    @ObservationIgnored private var initialScan: Task<Void, Never>?
    @ObservationIgnored private(set) var admissionClosed = false

    init(
        root: URL = AppDataLocations.textModelsDirectory,
        transfer: @escaping GGUFModelProvisioner.Transfer = GGUFModelProvisioner.urlSessionTransfer,
        lifecycle: ModelLifecycle = .production
    ) {
        let provisioner = GGUFModelProvisioner(
            artifacts: LocalTextModelCatalog.artifacts, root: root, transfer: transfer)
        self.provisioner = provisioner
        runtime = LocalTextRuntime()
        driver = ProvisioningDriver(
            lifecycle: lifecycle,
            route: { ModelProvisioners.text(for: $0, provisioner: provisioner, root: root) },
            displayName: { LocalTextModelCatalog.model(id: $0)?.displayName ?? $0 },
            logCategory: .transform)
        driver.deletionBlockedReason = { [unowned self] id in
            claims[id, default: 0] > 0 ? Self.inUseReason : nil
        }
        initialScan = Task { await self.rescan() }
    }

    func rescan() async {
        var installed: Set<String> = []
        for model in LocalTextModelCatalog.models where await driver.isInstalled(model.id) {
            installed.insert(model.id)
        }
        driver.replaceDownloadedIDs(installed)
    }

    func isInstalled(_ id: String) -> Bool { driver.downloadedIDs.contains(id) }
    func progress(_ id: String) -> Double? { driver.progress[id] }
    func error(_ id: String) -> String? { driver.errors[id] }
    func isClaimed(_ id: String) -> Bool { claims[id, default: 0] > 0 }
    func isRemoving(_ id: String) -> Bool { removals.contains(id) }

    func whenScanned() async {
        await initialScan?.value
    }

    func download(_ id: String) async {
        guard LocalTextModelCatalog.model(id: id) != nil, !removals.contains(id) else { return }
        await whenScanned()
        guard !removals.contains(id) else { return }
        await driver.download(id)
    }

    func cancelDownload(_ id: String) {
        driver.cancel(id)
    }

    @discardableResult
    func delete(_ id: String) async -> ProvisioningDriver<String>.DeletionOutcome {
        guard LocalTextModelCatalog.model(id: id) != nil else { return .attempted }
        if claims[id, default: 0] > 0 { return await driver.delete(id) }
        guard removals.insert(id).inserted else { return .attempted }
        defer { removals.remove(id) }
        await whenScanned()
        await runtime.unload(modelID: id)
        return await driver.delete(id)
    }

    func shutdown() async {
        admissionClosed = true
        for interrupt in interrupts.values { interrupt.cancel() }
        await runtime.unloadAll()
    }

    func reopenAdmission() {
        admissionClosed = false
    }

    func unloadIfUnclaimed() async {
        guard claims.values.allSatisfy({ $0 == 0 }) else { return }
        await runtime.unloadAll()
    }

    func generate(
        modelID: String, systemPrompt: String, userMessage: String, maximumOutputTokens: Int, timeout: Duration
    ) async throws -> String {
        try await generation(
            modelID: modelID, systemPrompt: systemPrompt, userMessage: userMessage,
            maximumOutputTokens: maximumOutputTokens, timeout: timeout
        ).text
    }

    func generation(
        modelID: String, systemPrompt: String, userMessage: String, maximumOutputTokens: Int, timeout: Duration
    ) async throws -> LocalTextGeneration {
        guard let model = LocalTextModelCatalog.model(id: modelID) else {
            throw LocalTextError.unknownModel(modelID)
        }
        guard !admissionClosed else { throw LocalTextError.quitting }
        let interrupt = LocalTextInterrupt(timeout: timeout)
        await whenScanned()
        guard !admissionClosed else { throw LocalTextError.quitting }
        guard !removals.contains(modelID) else { throw LocalTextError.beingRemoved(model.displayName) }
        guard isInstalled(modelID) else { throw LocalTextError.notInstalled(model.displayName) }
        let fileURL = try provisioner.fileURL(model: modelID)
        claims[modelID, default: 0] += 1
        interrupts[ObjectIdentifier(interrupt)] = interrupt
        defer {
            claims[modelID, default: 0] -= 1
            interrupts[ObjectIdentifier(interrupt)] = nil
        }
        return try await runtime.generate(
            model: model, fileURL: fileURL, systemPrompt: systemPrompt, userMessage: userMessage,
            maximumOutputTokens: maximumOutputTokens, interrupt: interrupt)
    }
}

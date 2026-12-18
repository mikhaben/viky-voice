import Foundation
import Observation

/// Shared speaker-model state for independent Settings rows and combined library/live downloads.
@MainActor
@Observable
final class MeetingSpeakerModelStore {
    static var shared: MeetingSpeakerModelStore { ModelStores.app.speakers }

    enum Model: String, CaseIterable, Hashable, Sendable {
        case diarizer
        case embedder

        var route: ModelProvisioners.Route {
            switch self {
            case .diarizer: ModelProvisioners.nemotronDiarizer()
            case .embedder: ModelProvisioners.diarizer()
            }
        }

        var displayName: String {
            switch self {
            case .diarizer: "Speaker diarization"
            case .embedder: "Speaker recognition"
            }
        }
    }

    /// Called after a download leaves every required model installed; the meeting coordinator
    /// runs the passes of meetings that were waiting for them.
    @ObservationIgnored var onInstalled: (@MainActor () async -> Void)?

    private let driver: ProvisioningDriver<Model>
    private var modelBytes: [Model: Int64] = [:]
    private var downloadingRequiredModels = false
    private let defaults: UserDefaults
    private let route: @MainActor (Model) -> ModelProvisioners.Route

    var isDownloading: Bool { downloadingRequiredModels || !driver.progress.isEmpty }

    /// The embedder only matters for recognising voices across meetings.
    var requiredModels: [Model] {
        Self.requiredModels(
            speakerMemory: defaults.setting(
                SettingsKeys.meetingSpeakerMemory, default: SettingsDefaults.meetingSpeakerMemory))
    }

    static func requiredModels(speakerMemory: Bool) -> [Model] {
        speakerMemory ? [.diarizer, .embedder] : [.diarizer]
    }

    var isInstalled: Bool { requiredModels.allSatisfy(driver.downloadedIDs.contains) }

    func isInstalled(_ model: Model) -> Bool { driver.downloadedIDs.contains(model) }
    func progress(_ model: Model) -> Double? { driver.progress[model] }
    func error(_ model: Model) -> String? { driver.errors[model] }
    func requiredBytes(_ model: Model) -> Int64? { modelBytes[model] }
    func deletionBlockedReason(for model: Model) -> String? { driver.deletionBlockedReason(model) }

    func download(_ model: Model) async {
        guard !isInstalled(model) else { return }
        await driver.download(model)
        if isInstalled { await onInstalled?() }
    }

    func remove(_ model: Model) async { _ = await driver.delete(model) }
    func cancelDownload(_ model: Model) { driver.cancel(model) }

    /// Whether the Meetings pane and the live window ask for the download. Labels need only the
    /// diarizer; a missing embedder with speaker memory on is offered by the settings row alone.
    func labelsNeedDownload(labelsEnabled: Bool) -> Bool {
        Self.labelsNeedDownload(labelsEnabled: labelsEnabled, installed: driver.downloadedIDs)
    }

    static func labelsNeedDownload(labelsEnabled: Bool, installed: Set<Model>) -> Bool {
        labelsEnabled && !installed.contains(.diarizer)
    }
    var hasInstalledModels: Bool { !driver.downloadedIDs.isEmpty }
    /// Combined download size of the required models; nil until `refresh()` has read them.
    var requiredBytes: Int64? {
        let sizes = requiredModels.map { modelBytes[$0] }
        guard sizes.allSatisfy({ $0 != nil }) else { return nil }
        return sizes.reduce(0) { $0 + ($1 ?? 0) }
    }

    /// 0…1 across the required models, weighted by size, while a download runs.
    var progress: Double? {
        guard isDownloading else { return nil }
        let models = requiredModels
        // Equal weights until `refresh()` has read the sizes.
        let weights = models.map { Double(modelBytes[$0] ?? 1) }
        let total = weights.reduce(0, +)
        guard total > 0 else { return nil }
        let done = zip(models, weights).reduce(0.0) { sum, pair in
            let (model, weight) = pair
            let fraction = driver.downloadedIDs.contains(model) ? 1 : (driver.progress[model] ?? 0)
            return sum + fraction * weight
        }
        return done / total
    }

    var error: String? {
        Model.allCases.lazy.compactMap { self.driver.errors[$0] }.first
    }

    init(
        lifecycle: ModelLifecycle,
        defaults: UserDefaults = .standard,
        route: @escaping @MainActor (Model) -> ModelProvisioners.Route = { $0.route }
    ) {
        self.defaults = defaults
        self.route = route
        driver = ProvisioningDriver(
            lifecycle: lifecycle,
            route: route,
            displayName: { $0.displayName },
            logCategory: .stt)
    }

    func refresh() async {
        var installed: Set<Model> = []
        for model in Model.allCases {
            if await driver.isInstalled(model) { installed.insert(model) }
            if modelBytes[model] == nil {
                let route = route(model)
                modelBytes[model] = try? await route.provisioner.requiredBytes(model: route.modelID)
            }
        }
        driver.replaceDownloadedIDs(installed)
    }

    /// Downloads every required model that is missing, one after another.
    func download() async {
        guard !isDownloading else { return }
        downloadingRequiredModels = true
        for model in requiredModels where !driver.downloadedIDs.contains(model) {
            await driver.download(model)
            guard driver.downloadedIDs.contains(model) else { break }
        }
        downloadingRequiredModels = false
        if isInstalled { await onInstalled?() }
    }

    var deletionBlockedReason: String? {
        Model.allCases.lazy.filter(driver.downloadedIDs.contains).compactMap(driver.deletionBlockedReason).first
    }

    func blockDeletion(when reason: @escaping @MainActor (Model) -> String?) {
        driver.deletionBlockedReason = reason
    }

    func remove() async {
        for model in Model.allCases where driver.downloadedIDs.contains(model) {
            guard await driver.delete(model) == .attempted else { return }
        }
    }
}

import FluidAudio
import Foundation
import Observation
import SwiftUI
import VikyEngineAppleSupport
import WhisperKit  // HubApiWrapper — the pinned download-base wrapper the model paths resolve through

/// Curated, downloadable on-device models across two engines — NVIDIA Parakeet (CoreML, via
/// FluidAudio) and Whisper (CoreML, via WhisperKit) — plus any custom Whisper models the user
/// added from a Hugging Face link. Each model's `engine` selects the download/presence/delete path;
/// "Downloaded" is checked against each engine's own on-disk cache layout, so no separate
/// bookkeeping can fall out of sync with what the engine can actually load.
@MainActor
@Observable
final class LocalModelStore {
    /// One shared instance: download progress must survive the Transcription pane being
    /// destroyed and rebuilt as the user navigates the sidebar — view-local state would
    /// show a finished-looking row mid-download and allow a second concurrent download.
    static var shared: LocalModelStore { ModelStores.app.speech }

    /// Which on-device runtime loads a model. Carried by the model rather than the provider:
    /// `STTProviderKind.local` means "on-device" to the whole pipeline, and every
    /// `sttProvider != .local` guard stays correct however many engines sit behind it.
    typealias LocalEngine = LocalModelEngine

    /// Roughly what a curated model costs to keep and to run — download size, and closely enough
    /// the memory it wants once loaded. Exists so the list can be scanned by cost instead of by
    /// name; more than one model can share a tier, which is the point (the two mid-size models
    /// trade language coverage against speed rather than one being strictly better).
    enum SizeTier: String, Codable, Hashable, Sendable, CaseIterable {
        case s = "S"
        case m = "M"
        case l = "L"
        case xl = "XL"

        var caption: String {
            switch self {
            case .s: "Smallest download, lowest accuracy"
            case .m: "The everyday balance — start here"
            case .l: "More accurate, still comfortable"
            case .xl: "Best accuracy, heaviest to run"
            }
        }
    }

    /// How many languages a model transcribes, plus the codes worth naming on hover. `sample` is
    /// the entire list where that stays readable (Parakeet's 25, Cohere's 14) and a leading slice
    /// for the ~99-language Whispers, where dumping all of them into a tooltip helps nobody.
    struct LanguageCoverage: Hashable, Sendable, Codable {
        let count: Int
        let sample: [String]

        var summary: String { "\(count) languages" }

        /// The hover tooltip: codes, then how many went unlisted.
        var tooltip: String {
            let listed = sample.joined(separator: ", ")
            return sample.count < count ? "\(listed), +\(count - sample.count) more" : listed
        }

        /// Whether `sample` names every language rather than a readable slice of them. Only an
        /// exhaustive list can answer "is this one covered" — the Whispers list 14 of 99 purely for
        /// the tooltip, and testing a hint against that slice would warn about languages they
        /// transcribe perfectly well.
        var isExhaustive: Bool { sample.count == count }

        /// `true` when this model is known not to handle `code`. Answers `false` whenever the list
        /// is a sample, so an unknown stays unwarned: a missing warning is a worse transcript, a
        /// wrong one is a user talked out of a model that would have worked.
        func excludes(_ code: String) -> Bool {
            isExhaustive && !sample.contains(code)
        }
    }

    struct LocalModel: Identifiable, Hashable, Sendable, Codable {
        let repoID: String
        /// WhisperKit's repo variant folder name — what `WhisperKit.download(variant:)` and
        /// `WhisperKitConfig(modelFolder:)` expect.
        let variant: String
        let displayName: String
        let sizeLabel: String
        /// Bytes actually fetched, for the free-space preflight. Measured against the live Hugging
        /// Face file listing filtered by what each engine's downloader really requests — not parsed
        /// from `sizeLabel`, and not the repo total (these repos ship several variants and, for some,
        /// uncompiled `.mlpackage` copies of the same weights that no engine loads). Zero for a
        /// user-added model, whose contents can't be known ahead of the download.
        var downloadBytes: Int64 = 0
        /// Defaulted so models persisted into `customModelsData` before this field existed still
        /// decode — a custom Hugging Face model added through the UI is always a WhisperKit variant.
        var engine: LocalEngine = .whisperKit
        /// The three descriptive fields are `nil` for user-added Hugging Face models and orphans:
        /// nothing on this side knows what an arbitrary HF repo contains, and inventing a blurb or
        /// a language count for one would be worse than showing none. All defaulted for the same
        /// `customModelsData` back-compat reason as `engine`.
        var tier: SizeTier?
        /// One short line on what this model is for — the tradeoff, not a spec sheet.
        var blurb: String?
        var speed: String?
        var languages: LanguageCoverage?

        private enum CodingKeys: String, CodingKey {
            case repoID, variant, displayName, sizeLabel, downloadBytes, engine, tier, blurb, speed, languages
        }

        init(
            repoID: String, variant: String, displayName: String, sizeLabel: String,
            downloadBytes: Int64 = 0, engine: LocalEngine = .whisperKit, tier: SizeTier? = nil,
            blurb: String? = nil, speed: String? = nil, languages: LanguageCoverage? = nil
        ) {
            self.repoID = repoID
            self.variant = variant
            self.displayName = displayName
            self.sizeLabel = sizeLabel
            self.downloadBytes = downloadBytes
            self.engine = engine
            self.tier = tier
            self.blurb = blurb
            self.speed = speed
            self.languages = languages
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            repoID = try container.decode(String.self, forKey: .repoID)
            variant = try container.decode(String.self, forKey: .variant)
            displayName = try container.decodeIfPresent(String.self, forKey: .displayName) ?? variant
            sizeLabel = try container.decodeIfPresent(String.self, forKey: .sizeLabel) ?? ""
            downloadBytes = try container.decodeIfPresent(Int64.self, forKey: .downloadBytes) ?? 0
            engine = try container.decodeIfPresent(LocalEngine.self, forKey: .engine) ?? .whisperKit
            tier = try container.decodeIfPresent(SizeTier.self, forKey: .tier)
            blurb = try container.decodeIfPresent(String.self, forKey: .blurb)
            speed = try container.decodeIfPresent(String.self, forKey: .speed)
            languages = try container.decodeIfPresent(LanguageCoverage.self, forKey: .languages)
        }

        /// The persisted `sttModel` value for `.local`. Omits `repoID|` for the curated repo so
        /// existing stored values and `LocalModelStore.defaultModelID` keep working unmigrated —
        /// only non-curated repos need the composite form to disambiguate (see
        /// `LocalModelPaths`).
        var id: String {
            repoID == LocalModelStore.curatedRepoID ? variant : "\(repoID)|\(variant)"
        }
    }

    // Sizes are live folder totals from the `argmaxinc/whisperkit-coreml` HF repo, not the
    // (sometimes stale) MB suffix baked into the vendor's own variant names.
    nonisolated static let curatedRepoID = LocalModelClassification.curatedRepoID

    nonisolated static let parakeetRepoID = LocalModelClassification.parakeetRepoID

    nonisolated static let cohereRepoID = LocalModelClassification.cohereRepoID

    /// The ~99 languages every multilingual Whisper covers. Only a readable slice is named in the
    /// hover tooltip — see `LanguageCoverage.sample`.
    private nonisolated static let whisperCoverage = LanguageCoverage(
        count: 99,
        sample: ["en", "es", "fr", "de", "it", "pt", "nl", "pl", "uk", "ru", "zh", "ja", "ko", "ar"])

    nonisolated static let models: [LocalModel] = [
        LocalModel(
            repoID: curatedRepoID, variant: "openai_whisper-small_216MB", displayName: "Whisper Small",
            sizeLabel: "~217 MB", downloadBytes: 217_350_763, tier: .s,
            blurb: "More accurate than Whisper Base, and still a small download.",
            speed: "Fast", languages: whisperCoverage),
        LocalModel(
            repoID: curatedRepoID, variant: "openai_whisper-base", displayName: "Whisper Base",
            sizeLabel: "~147 MB", downloadBytes: 146_719_453, tier: .s,
            blurb: "Least disk and memory of the lot, and it shows in the transcript.",
            speed: "Fast", languages: whisperCoverage),
        LocalModel(
            repoID: parakeetRepoID, variant: "parakeet-tdt-0.6b-v3", displayName: "Parakeet TDT v3",
            sizeLabel: "~483 MB", downloadBytes: 483_256_769, engine: .parakeet, tier: .m,
            blurb: "The default — far the fastest here, and accurate across the languages it covers.",
            speed: "Fastest",
            languages: LanguageCoverage(
                count: 25,
                sample: [
                    "bg", "hr", "cs", "da", "nl", "en", "et", "fi", "fr", "de", "el", "hu", "it",
                    "lv", "lt", "mt", "pl", "pt", "ro", "sk", "sl", "es", "sv", "ru", "uk",
                ])),
        LocalModel(
            repoID: curatedRepoID, variant: "openai_whisper-large-v3-v20240930_turbo_632MB",
            displayName: "Whisper Large v3 Turbo", sizeLabel: "~646 MB", downloadBytes: 645_668_913, tier: .m,
            blurb: "Nearly Parakeet's size, four times the languages, a good deal slower.",
            speed: "Fast", languages: whisperCoverage),
        LocalModel(
            repoID: curatedRepoID, variant: "openai_whisper-large-v3-v20240930_626MB",
            displayName: "Whisper Large v3 Turbo (M1)", sizeLabel: "~627 MB", downloadBytes: 626_718_238, tier: .m,
            blurb: "The same Turbo model in the build its publisher recommends for M1 Macs.",
            speed: "Fast", languages: whisperCoverage),
        LocalModel(
            repoID: curatedRepoID, variant: "openai_whisper-large-v3_947MB",
            displayName: "Whisper Large v3", sizeLabel: "~948 MB", downloadBytes: 948_108_786, tier: .l,
            blurb: "The undistilled model behind Turbo — better, especially away from English.",
            speed: "Moderate", languages: whisperCoverage),
        LocalModel(
            repoID: cohereRepoID, variant: "q8", displayName: "Cohere Transcribe 2B",
            sizeLabel: "~2.19 GB", downloadBytes: 2_189_426_884, engine: .cohere, tier: .xl,
            blurb: "The most accurate option here, over the fewest languages. No Ukrainian or Russian.",
            speed: "Moderate",
            languages: LanguageCoverage(
                count: 14,
                sample: [
                    "en", "fr", "de", "es", "it", "pt", "nl", "pl", "el", "ar", "ja", "zh", "vi", "ko",
                ])),
    ]

    nonisolated static let defaultModelID = "\(parakeetRepoID)|parakeet-tdt-0.6b-v3"

    /// The deterministic replacement for `downloadedModelIDs.first`: a `Set`'s iteration order is
    /// hash order, so the model picked after deleting the selected one differed between launches.
    /// Curated order first — the order the picker lists — then any user-added model id, sorted.
    nonisolated static func firstDownloadedInCatalogOrder(_ downloaded: Set<String>) -> String {
        if let curated = models.first(where: { downloaded.contains($0.id) }) { return curated.id }
        return downloaded.sorted().first ?? defaultModelID
    }

    /// The engine that loads `id`, resolved from the curated list. Unknown ids — every custom
    /// Hugging Face model — are WhisperKit variants by construction (`HFValidator` only accepts
    /// WhisperKit-format repos).
    nonisolated static func engine(for id: String) -> LocalEngine {
        LocalModelClassification.engine(for: id)
    }

    /// Same UserDefaults domain as the app settings, kept local because this value is only used
    /// by the custom-model store.
    private static let customModelsKey = "customLocalModels"

    /// JSON-encoded `[LocalModel]`. Kept in sync with `customModels` (below) rather than read
    /// directly — `@AppStorage` inside an `@Observable` class doesn't drive view updates on its
    /// own.
    @ObservationIgnored @AppStorage(LocalModelStore.customModelsKey) private var customModelsData = Data()

    private(set) var customModels: [LocalModel] = []
    /// 0…1 while a download is in flight; absent once it finishes, fails, or hasn't started. Reads
    /// straight through the shared `ProvisioningDriver` so the two stores and the lifecycle code
    /// stay in one place.
    var downloadProgress: [String: Double] { driver.progress }
    var downloadErrors: [String: String] { driver.errors }
    var downloadedModelIDs: Set<String> { driver.downloadedIDs }
    var hasCheckedInventory: Bool { driver.hasCheckedInventory }
    var untrackedDownloadProgress: [String: Double] { driver.untrackedProgress }
    var untrackedDownloadErrors: [String: String] { driver.untrackedErrors }
    var untrackedDownloadedModelIDs: Set<String> { driver.untrackedDownloadedIDs }
    var untrackedHasCheckedInventory: Bool { driver.untrackedHasCheckedInventory }
    var untrackedCustomModels: [LocalModel] { _customModels }
    var untrackedOrphanedModels: [LocalModel] { _orphanedModels }
    /// The one download/delete lifecycle, shared with `LocalTTSStore`.
    private let driver: ProvisioningDriver<String>
    /// Variants sitting on disk that the curated list no longer offers — the residue of a catalog
    /// trim. Surfaced as rows so their (often several hundred MB) can still be reclaimed: dropping
    /// an entry from `models` would otherwise leave the download with no row and no Delete button.
    /// Never auto-deleted; the user chose to download them.
    private(set) var orphanedModels: [LocalModel] = []

    init(lifecycle: ModelLifecycle) {
        driver = ProvisioningDriver(
            lifecycle: lifecycle,
            route: { ModelProvisioners.stt(for: $0) },
            displayName: { id in
                Self.models.first { $0.id == id }?.displayName
                    ?? ModelProvisioners.stt(for: id).modelID
            },
            logCategory: .stt,
            onReady: { id in
                let name =
                    Self.models.first { $0.id == id }?.displayName
                    ?? id.split(separator: "|").last.map(String.init) ?? id
                await Notifier.notify(
                    title: "Model ready",
                    body: "\(name) is downloaded — dictation is ready.")
            })
        customModels = Self.decodeCustomModels(customModelsData)
        refresh()
    }

    nonisolated static func decodeCustomModels(_ data: Data) -> [LocalModel] {
        guard
            let wrapped = try? JSONDecoder().decode(
                [Store.FailableDecodable<LocalModel>].self, from: data)
        else { return [] }
        return wrapped.compactMap(\.value)
    }

    /// Re-scans disk for which curated + custom models are present, and for downloads the catalog
    /// no longer offers. Cheap (a handful of `fileExists` calls plus one directory listing) — safe
    /// to call whenever the Transcription pane appears.
    func refresh() {
        let offered = (Self.models + customModels).map(\.id)
        var downloaded = Set(offered.filter(Self.isDownloaded))
        orphanedModels = Self.scanOrphans(offeredIDs: Set(offered))
        downloaded.formUnion(orphanedModels.map(\.id))
        driver.refreshDownloadedIDs(foundOnDisk: downloaded)
    }

    func whenInventoryChecked() async {
        await driver.whenInventoryChecked()
    }

    /// Variants present in the curated repo's cache directory that aren't in `offeredIDs`. Only
    /// the curated repo is scanned: a custom model's row disappears with its list entry when the
    /// user deletes it, so it can't be orphaned this way.
    private nonisolated static func scanOrphans(offeredIDs: Set<String>) -> [LocalModel] {
        let repoRoot = whisperHub.localRepoLocation(HubApiWrapper.Repo(id: curatedRepoID))
        let variants = (try? FileManager.default.contentsOfDirectory(atPath: repoRoot.path)) ?? []
        return
            variants
            .filter { !offeredIDs.contains($0) && isDownloaded($0) }
            .sorted()
            .map {
                LocalModel(repoID: curatedRepoID, variant: $0, displayName: $0, sizeLabel: "")
            }
    }

    /// Adds (or replaces, if re-validated) a Hugging Face model to the custom list. Does not
    /// download it — the model then shows up alongside the curated ones with its own Download
    /// affordance.
    func addCustomModel(_ model: LocalModel) {
        customModels.removeAll { $0.id == model.id }
        customModels.append(model)
        persistCustomModels()
        refresh()
    }

    /// Cancels an in-flight download. Both vendors wire `withTaskCancellationHandler` through to
    /// the underlying `URLSessionDownloadTask` (`FileDownloader.swift` for FluidAudio, `HubApi.swift`
    /// for WhisperKit), so cancelling the Swift task really does stop the transfer rather than
    /// abandoning a handle to it — the driver swallows the resulting cancellation so no red row
    /// lingers.
    func cancelDownload(_ id: String) {
        driver.cancel(id)
    }

    func download(_ id: String) async {
        await driver.download(id)
    }

    func deletionBlockedReason(for id: String) -> String? {
        if STTModelAccess.isInUse(Self.modelFolderURL(for: id)) {
            return "In use by native speech work — retry once it finishes."
        }
        return driver.deletionBlockedReason(id)
    }

    func blockDeletion(when reason: @escaping @MainActor (String) -> String?) {
        driver.deletionBlockedReason = reason
    }

    /// Removes the on-disk cache and, for custom models, the list entry too — otherwise a ghost
    /// row would remain (curated models have no list entry to drop; they're a fixed array).
    /// File removal is delegated to the engine provisioner, which deletes the model directory and
    /// its download receipt atomically; the app-level bookkeeping (the row, the custom-list entry)
    /// follows unconditionally so the pane always tracks the in-memory state.
    func delete(_ id: String) async {
        // Cancels any in-flight download first (the driver awaits it), so the remover's directory
        // scan never races the downloader's receipt write; a removal failure is surfaced by the
        // driver rather than swallowed.
        guard await driver.delete(id) == .attempted else { return }
        // An orphan has no `customModels` entry to prune, but its row must still go.
        orphanedModels.removeAll { $0.id == id }
        guard customModels.contains(where: { $0.id == id }) else { return }
        customModels.removeAll { $0.id == id }
        persistCustomModels()
    }

    private func persistCustomModels() {
        customModelsData = (try? JSONEncoder().encode(customModels)) ?? Data()
    }

    nonisolated static func isDownloaded(_ id: String) -> Bool {
        let folder = modelFolderURL(for: id)
        let exists = { (name: String) in
            FileManager.default.fileExists(atPath: folder.appending(path: name).path)
        }
        switch engine(for: id) {
        case .parakeet:
            // A light presence check, not a full MLModel validation (which would compile the
            // ~600 MB bundle on every pane appearance). A partial download reads as present here
            // but fails clearly at load time, same as any corrupt model.
            let entries = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            return entries.contains { $0.hasSuffix(".mlmodelc") }
        case .cohere:
            // The same three files `CoherePipeline.loadModels` opens — the two compiled bundles
            // plus the vocabulary it detokenizes through. A ~2.2 GB download is the one here most
            // likely to be interrupted, so all three are checked rather than a directory sniff.
            return exists(ModelNames.CohereTranscribe.encoderCompiledFile)
                && exists(ModelNames.CohereTranscribe.decoderCacheExternalV2CompiledFile)
                && exists(ModelNames.CohereTranscribe.vocab)
        case .whisperKit:
            // All three compiled models WhisperKit requires before it will load a folder (see
            // `WhisperKit.loadModels`). Checking all three guards against a download that was
            // interrupted partway through reading as installed.
            return exists("MelSpectrogram.mlmodelc") && exists("AudioEncoder.mlmodelc")
                && exists("TextDecoder.mlmodelc")
        }
    }

    /// Where FluidAudio's `ModelHub` lands the repos it fetches. `ModelHub.download` appends the
    /// repo's own `folderName`, so this is the base it's handed — never the final model directory.
    nonisolated static var fluidAudioModelsBase: URL { AppDataLocations.fluidAudioModelsDirectory }

    /// A Hub client pinned to the app's own download base. `HubApiWrapper.shared` carries the
    /// library default — `~/Documents/huggingface` — so every path that resolves a Whisper model
    /// has to go through this one instead, or downloads and lookups disagree about where the
    /// models are.
    private nonisolated static var whisperHub: HubApiWrapper {
        HubApiWrapper(downloadBase: AppDataLocations.whisperModelsDirectory)
    }

    nonisolated static func modelFolderURL(for id: String) -> URL {
        LocalModelPaths.folderURL(for: id, engine: LocalModelClassification.engine(for: id))
    }
}

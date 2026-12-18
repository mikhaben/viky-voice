import FluidAudio
import Foundation
import VikyEngineAppleSTT
import VikyEngineAppleSupport
import VikyEngineAppleTTS
import VikyEngineCore

/// Selects a `ModelProvisioner` + model id for a given STT or TTS target, delegating the actual
/// download/delete/is-installed work to viky-engine. One seam behind the two stores; the stores keep
/// their app-level observables (`downloadProgress`, `downloaded*`, `delete`, `cancelDownload`) and
/// hand the vendor work off here.
enum ModelProvisioners {
    /// A provisioner, the directory handed to its initializer, and the `model:` id it expects.
    struct Route: Sendable {
        let provisioner: any ModelProvisioner
        let root: URL
        let modelID: String
        let module: ModuleKind
        let directory: URL
        let receiptRoot: URL
        let receiptID: String?

        init(
            provisioner: any ModelProvisioner, root: URL, modelID: String, module: ModuleKind = .stt,
            directory: URL? = nil, receiptRoot: URL? = nil, receiptID: String? = nil
        ) {
            self.provisioner = provisioner
            self.root = root
            self.modelID = modelID
            self.module = module
            self.directory = directory ?? root
            self.receiptRoot = receiptRoot ?? root
            self.receiptID = receiptID
        }
    }

    struct ResidentModel: Sendable {
        let route: Route
        let evict: @Sendable () async -> Void
    }

    /// The route for `.local` STT model `id`, switching on which engine loads it. The id itself is
    /// the model id for WhisperKit (it parses `repo|variant`), `"v3"` for Parakeet, `"q8"` for
    /// Cohere — each what its engine's `requiredBytes`/`install`/`remove`/`isInstalled` accept.
    static func stt(for id: String) -> Route {
        switch LocalModelClassification.engine(for: id) {
        case .whisperKit:
            let root = AppDataLocations.whisperModelsDirectory
            let provisioner = whisperKit(root: root)
            let directory = provisioner.modelDirectory(for: id)
            return Route(
                provisioner: provisioner, root: root, modelID: id, directory: directory,
                receiptID: directory.standardizedFileURL.path)
        case .parakeet:
            return Route(
                provisioner: ParakeetProvisioner(modelsDirectory: AppDataLocations.parakeetModelDirectory),
                root: AppDataLocations.parakeetModelDirectory,
                modelID: "v3",
                directory: ParakeetModelCache.resolvedModelDirectory(for: AppDataLocations.parakeetModelDirectory))
        case .cohere:
            // Base, not `cohereModelDirectory` — the provisioner appends its repo folder itself.
            return Route(
                provisioner: CohereProvisioner(modelsDirectory: AppDataLocations.fluidAudioModelsDirectory),
                root: AppDataLocations.fluidAudioModelsDirectory,
                modelID: "q8",
                directory: AppDataLocations.cohereModelDirectory)
        }
    }

    static func everyWhisperKitVariant() -> Route {
        let root = AppDataLocations.whisperModelsDirectory
        return Route(
            provisioner: whisperKit(root: root), root: root, modelID: "every-variant",
            directory: root.appending(path: "models"))
    }

    static var residentModels: [ResidentModel] {
        [
            ResidentModel(route: everyWhisperKitVariant()) { await WhisperKitModelCache.shared.unload() },
            ResidentModel(route: stt(for: LocalModelClassification.parakeetModelID)) {
                await ParakeetModelCache.shared.unload()
            },
            ResidentModel(route: stt(for: LocalModelClassification.cohereModelID)) {
                await CohereModelCache.shared.unload()
            },
            ResidentModel(route: tts(for: .kokoro)) { await KokoroModelCache.shared.unload() },
            ResidentModel(route: tts(for: .supertonic3)) { await Supertonic3ModelCache.shared.unload() },
            ResidentModel(route: tts(for: .pocketTts)) { await PocketTTSModelCache.shared.unload() },
        ]
    }

    static func whisperKit(root: URL) -> WhisperKitProvisioner {
        WhisperKitProvisioner(
            downloadBase: root, tokenizerBase: root, defaultRepo: LocalModelClassification.curatedRepoID)
    }

    /// The route for FluidAudio's pyannote speaker diarizer.
    static func diarizer() -> Route {
        let root = AppDataLocations.diarizerModelDirectory
        return Route(
            provisioner: DiarizerProvisioner(modelsDirectory: root),
            root: root,
            modelID: "pyannote")
    }

    /// The route for NVIDIA Nemotron 3 speaker diarization.
    static func nemotronDiarizer() -> Route {
        let root = AppDataLocations.nemotronDiarizerRootDirectory
        return Route(
            provisioner: NemotronDiarizerProvisioner(rootDirectory: root),
            root: root,
            modelID: NemotronDiarizerProvisioner.preset,
            directory: root.appending(path: Repo.nemotron3Diarization.folderName))
    }

    /// The route for a TTS backend. All three take `backend.downloadRoot` (the directory each
    /// downloader already expected); the model id is the engine's fixed string for English.
    static func tts(for backend: LocalTTSBackend) -> Route {
        switch backend {
        case .pocketTts:
            return Route(
                provisioner: PocketTTSProvisioner(modelsDirectory: backend.downloadRoot),
                root: backend.downloadRoot,
                modelID: "english",
                module: .tts,
                directory: PocketTTSModelCache.resolvedModelDirectory(for: backend.downloadRoot))
        case .kokoro:
            return Route(
                provisioner: KokoroProvisioner(modelsDirectory: backend.downloadRoot),
                root: backend.downloadRoot,
                modelID: "english",
                module: .tts,
                directory: KokoroModelCache.resolvedModelDirectory(for: backend.downloadRoot))
        case .supertonic3:
            return Route(
                provisioner: Supertonic3Provisioner(modelsDirectory: backend.downloadRoot),
                root: backend.downloadRoot,
                modelID: Supertonic3ModelCache.downloadVariant,
                module: .tts,
                directory: Supertonic3ModelCache.resolvedModelDirectory(for: backend.downloadRoot))
        }
    }

    static func text(for id: String, provisioner: GGUFModelProvisioner, root: URL) -> Route {
        let directory = root.standardizedFileURL.appendingPathComponent(id)
        return Route(
            provisioner: provisioner, root: root, modelID: id, module: .session, directory: directory,
            receiptRoot: directory)
    }

    /// Maps a `ModelInstallProgress` frame to a 0…1 fraction — or `nil` to hold the last value.
    /// A fraction frame wins; otherwise bytes normalize to `received/total` when a total is
    /// known, and byte-only frames with no total leave the bar where it was.
    nonisolated static func progressFraction(_ progress: ModelInstallProgress) -> Double? {
        if let fraction = progress.fraction { return fraction }
        if let total = progress.totalBytes, total > 0 {
            return Double(progress.receivedBytes) / Double(total)
        }
        return nil
    }
}

import Foundation
import Testing
import VikyEngineAppleSTT
import VikyEngineAppleSupport
import VikyEngineAppleTTS

@testable import VikyVoice

/// Pins the `ModelProvisioners` routing table: which concrete provisioner handles a given STT id or
/// TTS backend, which directory it receives as its root, and which `model:` id it expects. These are
/// the contracts `LocalModelStore`/`LocalTTSStore` hand off to the engine — the values must agree
/// with the on-disk layout the old self-downloading code used (see phase 2 path reconciliation).
@Suite("Model provisioning routes")
struct ModelProvisionersTests {

    // MARK: - STT routing

    @Test("WhisperKit routes to its own provisioner, the app model directory as root, and the id as the model id")
    func whisperKitRoute() {
        let id = LocalModelStore.models.first { $0.engine == .whisperKit }!.id
        let route = ModelProvisioners.stt(for: id)

        #expect(route.provisioner is WhisperKitProvisioner)
        #expect(route.modelID == id)
        #expect(route.root == AppDataLocations.whisperModelsDirectory)
    }

    @Test(
        "previous WhisperKit folders stay visible to Voice and the provisioner",
        arguments: [
            ("openai_whisper-small_216MB", "argmaxinc/whisperkit-coreml", "openai_whisper-small_216MB"),
            ("fixture-org/whisper-custom|custom-variant", "fixture-org/whisper-custom", "custom-variant"),
        ])
    func whisperKitFindsPreviousLayout(id: String, repo: String, variant: String) async throws {
        TestDataRoot.activate()
        let legacy = AppDataLocations.whisperModelsDirectory.appending(path: "models/\(repo)/\(variant)")
        try TestDataRoot.requireInside(legacy)
        let files = FileManager.default
        try #require(!files.fileExists(atPath: legacy.path))
        defer { try? files.removeItem(at: legacy) }
        for bundle in ["MelSpectrogram", "AudioEncoder", "TextDecoder"] {
            try files.createDirectory(
                at: legacy.appending(path: "\(bundle).mlmodelc"), withIntermediateDirectories: true)
        }

        let route = ModelProvisioners.stt(for: id)
        #expect(route.modelID == id)
        #expect(LocalModelStore.modelFolderURL(for: id).path == legacy.path)
        #expect(LocalModelStore.isDownloaded(id))
        #expect(await route.provisioner.isInstalled(model: route.modelID))
    }

    @Test("Parakeet routes to its provisioner, its model folder as root, and v3 as the model id")
    func parakeetRoute() {
        let id = LocalModelStore.defaultModelID
        let route = ModelProvisioners.stt(for: id)

        #expect(route.provisioner is ParakeetProvisioner)
        #expect(route.modelID == "v3")
        #expect(route.root == LocalModelStore.modelFolderURL(for: id))
    }

    @Test("Cohere routes to its provisioner, the shared FluidAudio base as root, and q8 as the model id")
    func cohereRoute() {
        let id = LocalModelStore.models.first { $0.engine == .cohere }!.id
        let route = ModelProvisioners.stt(for: id)

        #expect(route.provisioner is CohereProvisioner)
        #expect(route.modelID == "q8")
        #expect(route.root == LocalModelStore.fluidAudioModelsBase)
    }

    // MARK: - TTS routing

    @Test("PocketTTS routes to its provisioner, english as the model id, its download root as root")
    func pocketTtsRoute() {
        let backend: LocalTTSBackend = .pocketTts
        let route = ModelProvisioners.tts(for: backend)

        #expect(route.provisioner is PocketTTSProvisioner)
        #expect(route.modelID == "english")
        #expect(route.root == backend.downloadRoot)
    }

    @Test("Kokoro routes to its provisioner, english as the model id, its download root as root")
    func kokoroRoute() {
        let backend: LocalTTSBackend = .kokoro
        let route = ModelProvisioners.tts(for: backend)

        #expect(route.provisioner is KokoroProvisioner)
        #expect(route.modelID == "english")
        #expect(route.root == backend.downloadRoot)
    }

    @Test("Supertonic-3 routes to its provisioner, the ANE download variant as the model id")
    func supertonic3Route() {
        let backend: LocalTTSBackend = .supertonic3
        let route = ModelProvisioners.tts(for: backend)

        #expect(route.provisioner is Supertonic3Provisioner)
        #expect(route.modelID == Supertonic3ModelCache.downloadVariant)
        #expect(route.root == backend.downloadRoot)
    }

    // MARK: - Progress fraction

    @Test("a fractional progress frame is passed through untouched")
    func progressFractionFromFraction() {
        let progress = ModelInstallProgress(receivedBytes: 0, totalBytes: nil, fraction: 0.5)
        #expect(ModelProvisioners.progressFraction(progress) == 0.5)
    }

    @Test("received/total byte counts are reduced to a 0…1 fraction")
    func progressFractionFromBytes() {
        let progress = ModelInstallProgress(receivedBytes: 500, totalBytes: 1000, fraction: nil)
        #expect(ModelProvisioners.progressFraction(progress) == 0.5)
    }

    @Test("a byte-only progress frame with no total yields nil so the bar holds its place")
    func progressFractionWithNoTotalIsNil() {
        let progress = ModelInstallProgress(receivedBytes: 100, totalBytes: nil, fraction: nil)
        #expect(ModelProvisioners.progressFraction(progress) == nil)
    }
}

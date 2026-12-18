import Foundation
import Testing
import VikyEngineAppleTTS

@testable import VikyVoice

@Suite("Local model downloads")
struct LocalDownloadTests {

    // MARK: - Catalog sizes

    @Test("every curated model declares a download size for the space preflight")
    func curatedModelsCarrySizes() {
        for model in LocalModelStore.models {
            #expect(model.downloadBytes > 0, "\(model.displayName) has no measured size")
        }
    }

    @Test("declared sizes agree with the labels shown in the picker")
    func sizeLabelsMatchMeasuredBytes() {
        // Guards against a label and its measured figure drifting apart — the label is what the
        // user reads before committing to a multi-hundred-megabyte download.
        for model in LocalModelStore.models {
            let label = model.sizeLabel
            let gb = Double(model.downloadBytes) / 1_000_000_000
            let mb = Double(model.downloadBytes) / 1_000_000
            let expected = gb >= 1 ? String(format: "~%.2f GB", gb) : String(format: "~%.0f MB", mb)
            #expect(label == expected, "\(model.displayName): label \(label) vs measured \(expected)")
        }
    }

    // MARK: - Disk space

    @Test("a zero requirement never blocks — a user-added model has no known size")
    func zeroRequirementPasses() throws {
        try DiskSpace.check(required: 0, at: FileManager.default.temporaryDirectory, modelName: "Anything")
    }

    @Test("a requirement no volume could satisfy is refused, naming both numbers")
    func impossibleRequirementIsRefused() {
        // 1 EB — larger than any real volume, so this asserts the refusal path without depending
        // on how much space the machine running the test happens to have.
        let required: Int64 = 1_000_000_000_000_000_000
        #expect(throws: InsufficientDiskSpaceError.self) {
            try DiskSpace.check(
                required: required, at: FileManager.default.temporaryDirectory, modelName: "Cohere Transcribe 2B")
        }
        do {
            try DiskSpace.check(
                required: required, at: FileManager.default.temporaryDirectory, modelName: "Cohere Transcribe 2B")
        } catch let error as InsufficientDiskSpaceError {
            let message = error.errorDescription ?? ""
            #expect(message.contains("Cohere Transcribe 2B"))
            #expect(message.contains("free"))
            #expect(error.availableBytes < required)
        } catch {
            Issue.record("expected InsufficientDiskSpaceError, got \(error)")
        }
    }

    @Test("a volume that exists reports a positive capacity")
    func availableBytesReadsTheVolume() throws {
        let bytes = try #require(DiskSpace.availableBytes(at: FileManager.default.temporaryDirectory))
        #expect(bytes > 0)
    }

    @Test("capacity is measured for a path that does not exist yet")
    func availableBytesWalksUpToAnExistingAncestor() throws {
        // The model directory is the normal case: it is created *by* the download, so the preflight
        // always runs against a path that isn't there yet.
        let missing = FileManager.default.temporaryDirectory
            .appending(path: "no-such-dir-\(UUID().uuidString)")
            .appending(path: "nor-this-one")
        let bytes = try #require(DiskSpace.availableBytes(at: missing))
        #expect(bytes > 0)
    }
}

/// Delete has to reclaim exactly what "downloaded" was asserted on. Kokoro's G2P bundle is the
/// one asset that lives outside this app's models directory — in FluidAudio's shared `~/.cache`
/// tree — and the app's delete path pointed at a directory under Application Support that has
/// never existed, so the badge said gone while the bytes stayed.
@Suite("On-device voice support files")
struct LocalTTSSupportFileTests {
    @Test("every file Kokoro's downloaded check reads is a file its delete removes")
    func kokoroDeleteCoversTheG2PCheck() throws {
        let directory = try #require(KokoroModelCache.g2pDirectory)
        let expected = Set(
            KokoroModelCache.requiredG2PFiles.map {
                directory.appending(path: $0).standardizedFileURL
            })
        let removed = Set(LocalTTSBackend.kokoro.supportFiles.map(\.standardizedFileURL))
        #expect(!expected.isEmpty)
        #expect(removed == expected)
    }

    @Test("the G2P files are not looked for under the app's own models directory")
    func kokoroSupportFilesLiveInTheSharedCache() throws {
        // The regression: a path derived from `modelsBase` compiles, reads plausibly, and deletes
        // nothing, because the loader never writes or reads there.
        let modelsBase = LocalTTSBackend.modelsBase.standardizedFileURL.path
        for file in LocalTTSBackend.kokoro.supportFiles {
            #expect(!file.standardizedFileURL.path.hasPrefix(modelsBase), "\(file.path)")
        }
    }

    @Test("the engines with no separate support bundle remove nothing extra")
    func otherBackendsHaveNoSupportFiles() {
        #expect(LocalTTSBackend.supertonic3.supportFiles.isEmpty)
        #expect(LocalTTSBackend.pocketTts.supportFiles.isEmpty)
    }
}

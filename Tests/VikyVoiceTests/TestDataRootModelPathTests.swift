import Foundation
import Testing

@testable import VikyVoice

@Suite("Model paths stay inside the test data root")
struct TestDataRootModelPathTests {
    @Test(
        "every catalog model folder and model root resolves under the test data root",
        arguments:
            LocalModelStore.models.map(\.id))
    func catalogModelFolderIsInsideTheTestRoot(id: String) throws {
        try TestDataRoot.requireInside(LocalModelStore.modelFolderURL(for: id))
    }

    @Test("the engine model roots resolve under the test data root")
    func modelRootsAreInsideTheTestRoot() throws {
        for root in [
            AppDataLocations.whisperModelsDirectory, AppDataLocations.fluidAudioModelsDirectory,
            AppDataLocations.parakeetModelDirectory, AppDataLocations.cohereModelDirectory,
        ] {
            try TestDataRoot.requireInside(root)
        }
    }

    @Test("a path that leaves the root through a symlink inside it is refused")
    func symlinkEscapeIsOutside() throws {
        let outside = FileManager.default.temporaryDirectory.appending(path: "viky-outside-\(UUID().uuidString)")
        let link = TestDataRoot.url.appending(path: "escape-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: TestDataRoot.url, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        defer {
            try? FileManager.default.removeItem(at: link)
            try? FileManager.default.removeItem(at: outside)
        }

        #expect(throws: TestDataRoot.OutsideTestRoot.self) {
            try TestDataRoot.requireInside(link.appending(path: "model"))
        }
        #expect(throws: TestDataRoot.OutsideTestRoot.self) {
            try TestDataRoot.requireInside(TestDataRoot.url.appending(path: "a/../../escape"))
        }
        try TestDataRoot.requireInside(TestDataRoot.url.appending(path: "not-yet-created/model"))
    }
}

import Foundation
import VikyEngineAppleSupport

struct LocalTextModel: Identifiable, Hashable, Sendable {
    let id: String
    let displayName: String
    let repository: String
    let revision: String
    let fileName: String
    let byteCount: Int64
    let sha256: String

    var downloadURL: URL {
        URL(string: "https://huggingface.co/\(repository)/resolve/\(revision)/\(fileName)")!
    }
}

enum LocalTextModelCatalog {
    static let qwen3Instruct = LocalTextModel(
        id: "qwen3-4b-instruct-2507-q4-k-m",
        displayName: "Qwen3 4B Instruct",
        repository: "lmstudio-community/Qwen3-4B-Instruct-2507-GGUF",
        revision: "4edb920b6f14e3b9284d4502a6485103d72cde05",
        fileName: "Qwen3-4B-Instruct-2507-Q4_K_M.gguf",
        byteCount: 2_497_280_448,
        sha256: "8cdb57cbb880d313736a9bc4e3d3d2485f145b5e19cf33783746e753e82641fc")

    static let models = [qwen3Instruct]
    static let defaultModel = qwen3Instruct

    static let artifacts = models.map {
        GGUFModelArtifact(
            id: $0.id, sourceURL: $0.downloadURL, fileName: $0.fileName, byteCount: $0.byteCount, sha256: $0.sha256)
    }

    static func model(id: String) -> LocalTextModel? {
        models.first { $0.id == id }
    }
}

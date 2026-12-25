import Foundation

/// The on-device runtime selected by a persisted local model id. Kept outside the store and engine
/// factories so both sides classify the same id without importing each other.
enum LocalModelEngine: String, Codable, Hashable, Sendable {
    case whisperKit, parakeet, cohere
}

enum LocalModelClassification {
    static let curatedRepoID = "argmaxinc/whisperkit-coreml"
    static let parakeetRepoID = "FluidInference/parakeet-tdt-0.6b-v3-coreml"
    static let cohereRepoID = "FluidInference/cohere-transcribe-03-2026-coreml"

    static let parakeetModelID = "\(parakeetRepoID)|parakeet-tdt-0.6b-v3"
    static let cohereModelID = "\(cohereRepoID)|q8"

    static func engine(for id: String) -> LocalModelEngine {
        switch id {
        case parakeetModelID: .parakeet
        case cohereModelID: .cohere
        default: .whisperKit
        }
    }
}

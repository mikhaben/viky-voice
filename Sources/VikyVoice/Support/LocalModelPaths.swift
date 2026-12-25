import Foundation

/// On-disk locations shared by the local-model store, provisioners, and the snapshot-driven STT
/// factory. The model kind comes from the persisted id, not live store state.
enum LocalModelPaths {
    static func folderURL(for id: String, engine: LocalModelEngine) -> URL {
        switch engine {
        case .parakeet:
            return AppDataLocations.parakeetModelDirectory
        case .cohere:
            return AppDataLocations.cohereModelDirectory
        case .whisperKit:
            return ModelProvisioners.whisperKit(root: AppDataLocations.whisperModelsDirectory).modelDirectory(for: id)
        }
    }
}

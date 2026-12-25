import VikyEngineAppleSTT
import VikyEngineCore

protocol LocalModelLoading: Sendable {
    func loadModel() async throws(EngineFailure)
}

extension WhisperKitSTTEngine: LocalModelLoading {}
extension ParakeetSTTEngine: LocalModelLoading {}
extension CohereSTTEngine: LocalModelLoading {}

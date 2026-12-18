import VikyEngineAppleSTT
import VikyEngineCore
import VikyRust

struct LeasedSTTEngine: STTEngine, LocalModelLoading {
    let engine: any STTEngine
    let route: ModelProvisioners.Route
    let lifecycle: ModelLifecycle
    let load: @Sendable () async throws(EngineFailure) -> Void

    var id: ModuleID { engine.id }
    var capabilities: STTCapabilities { engine.capabilities }

    func isAvailable() async -> Bool { await engine.isAvailable() }

    func prepare() async throws(EngineFailure) {
        try await lifecycle.prepare(route) { () async throws(EngineFailure) in try await engine.prepare() }
    }

    func loadModel() async throws(EngineFailure) {
        try await lifecycle.prepare(route, load)
    }

    func transcribe(_ audio: STTAudioSource) -> AsyncThrowingStream<STTResult, Error> {
        AsyncThrowingStream { output in
            let work = Task { await lifecycle.relay({ engine.transcribe(audio) }, using: route, into: output) }
            output.onTermination = { _ in work.cancel() }
        }
    }
}

extension STTEngineFactory {
    static func leasedRust(
        _ model: NativeRecognition.Model, modelID: String, hints: STTHintStore, streaming: Bool = false,
        speechDetector: RecognitionSpeechDetector? = nil, lifecycle: ModelLifecycle
    ) -> LeasedSTTEngine {
        LeasedSTTEngine(
            engine: RustLocalSTTEngine(
                model: model, hints: hints, streaming: streaming, speechDetector: speechDetector),
            route: ModelProvisioners.stt(for: modelID), lifecycle: lifecycle,
            load: { () async throws(EngineFailure) in
                try await NativeRecognition(model: model).prepare(warmup: false)
            })
    }
}

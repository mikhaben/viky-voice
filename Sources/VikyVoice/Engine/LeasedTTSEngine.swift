import Synchronization
import VikyEngineCore

struct LeasedTTSEngine: TTSEngine {
    private final class Requests: Sendable {
        let running = Mutex<[TTSRequestID: Task<Void, Never>]>([:])
    }

    let engine: any TTSEngine
    let route: ModelProvisioners.Route
    let lifecycle: ModelLifecycle
    private let requests = Requests()

    init(engine: any TTSEngine, route: ModelProvisioners.Route, lifecycle: ModelLifecycle) {
        self.engine = engine
        self.route = route
        self.lifecycle = lifecycle
    }

    var id: ModuleID { engine.id }
    var capabilities: TTSCapabilities { engine.capabilities }

    func isAvailable() async -> Bool { await engine.isAvailable() }

    func prepare() async throws(EngineFailure) {
        try await lifecycle.prepare(route) { () async throws(EngineFailure) in try await engine.prepare() }
    }

    func synthesize(_ request: TTSRequest) -> AsyncThrowingStream<TTSChunk, Error> {
        AsyncThrowingStream { output in
            let work = requests.running.withLock { running in
                let work = Task {
                    await lifecycle.relay({ engine.synthesize(request) }, using: route, into: output)
                    requests.running.withLock { $0[request.id] = nil }
                }
                running[request.id] = work
                return work
            }
            output.onTermination = { _ in work.cancel() }
        }
    }

    func cancel(_ id: TTSRequestID) async {
        requests.running.withLock { $0.removeValue(forKey: id) }?.cancel()
        await engine.cancel(id)
    }
}

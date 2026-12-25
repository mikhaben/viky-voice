import VikyEngineCore
import VikyRust

enum ModelUse {
    @TaskLocal static var leases: [ModelLease] = []
}

extension ModelLifecycle {
    func holding<Value>(
        _ routes: [Route], _ use: @Sendable () async throws -> Value
    ) async throws -> Value {
        var leases = ModelUse.leases
        for route in routes {
            if let lease = try await acquire(route) { leases.append(lease) }
        }
        return try await ModelUse.$leases.withValue(leases) { try await use() }
    }

    func prepare(
        _ route: Route, _ load: @Sendable () async throws(EngineFailure) -> Void
    ) async throws(EngineFailure) {
        var leases = ModelUse.leases
        if let lease = try await acquire(route) { leases.append(lease) }
        let outcome = await ModelUse.$leases.withValue(leases) { () async -> Result<Void, EngineFailure> in
            do throws(EngineFailure) {
                return .success(try await load())
            } catch {
                return .failure(error)
            }
        }
        try outcome.get()
    }

    func relay<Element: Sendable>(
        _ open: @escaping @Sendable () -> AsyncThrowingStream<Element, Error>, using route: Route,
        into output: AsyncThrowingStream<Element, Error>.Continuation
    ) async {
        do {
            try await holding([route]) {
                try Task.checkCancellation()
                for try await element in open() { output.yield(element) }
            }
            output.finish()
        } catch {
            output.finish(throwing: error)
        }
    }
}

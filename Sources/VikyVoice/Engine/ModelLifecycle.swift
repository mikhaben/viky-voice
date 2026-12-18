import VikyEngineAppleSupport
import VikyEngineCore
import VikyRust

enum ModelLifecycle: Sendable {
    typealias Route = ModelProvisioners.Route

    case engine
    case rust(RustModelCoordinator)
    case unavailable(EngineFailure)

    static let production = ModelLifecycle.engine

    static func startingRust() -> ModelLifecycle {
        do throws(EngineFailure) {
            return .rust(try RustModelCoordinator())
        } catch {
            return .unavailable(error)
        }
    }

    func install(_ route: Route) -> AsyncThrowingStream<ModelInstallProgress, Error> {
        switch self {
        case .engine: route.provisioner.install(model: route.modelID)
        case .rust(let coordinator): coordinator.install(route.managed)
        case .unavailable(let failure): AsyncThrowingStream { $0.finish(throwing: failure) }
        }
    }

    func isInstalled(_ route: Route) async -> Bool {
        switch self {
        case .engine, .unavailable: await route.provisioner.isInstalled(model: route.modelID)
        case .rust(let coordinator): await coordinator.isInstalled(route.managed)
        }
    }

    func acquire(_ route: Route) async throws(EngineFailure) -> ModelLease? {
        switch self {
        case .engine: nil
        case .rust(let coordinator): try await coordinator.acquire(route.managed)
        case .unavailable(let failure): throw failure
        }
    }

    func remove(_ route: Route) async throws(EngineFailure) {
        switch self {
        case .engine: try await route.provisioner.remove(model: route.modelID)
        case .rust(let coordinator): try await coordinator.remove(route.managed)
        case .unavailable(let failure): throw failure
        }
    }

    func unloadResidentModels() async {
        for resident in ModelProvisioners.residentModels { await unload(resident) }
    }

    func unload(_ resident: ModelProvisioners.ResidentModel) async {
        guard case .rust(let coordinator) = self else { return await resident.evict() }
        do throws(EngineFailure) {
            try await coordinator.unload(resident.route.managed, evict: resident.evict)
        } catch {
            Log.event(
                .app, .notice,
                "memory.pressure action=keptResident family=\(resident.route.provisioner.family.rawValue) "
                    + "reason=\(error.code)")
        }
    }
}

extension ModelProvisioners.Route {
    var managed: ManagedModel {
        ManagedModel(
            provisioner: provisioner, model: modelID, module: module, directory: directory,
            receiptRoot: receiptRoot, receiptID: receiptID)
    }
}

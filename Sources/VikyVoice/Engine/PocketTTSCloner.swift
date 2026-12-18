import FluidAudio
import Foundation
import VikyEngineAppleTTS

/// The app-owned clone operation that is not part of the engine's synthesis contract.
actor PocketTTSCloner {
    typealias SharedClone =
        @Sendable (_ directory: URL, _ source: URL, _ destination: URL) async throws -> Void

    static let cloneWithSharedModel: SharedClone = {
        try await PocketTTSModelCache.shared.clone(directory: $0, source: $1, destination: $2)
    }

    private let lifecycle: ModelLifecycle
    private let sharedClone: SharedClone
    private var pocket: PocketTtsManager?
    private var loadTask: Task<Void, Error>?

    init(lifecycle: ModelLifecycle, sharedClone: @escaping SharedClone) {
        self.lifecycle = lifecycle
        self.sharedClone = sharedClone
    }

    func cloneVoice(from sourceURL: URL, to destination: URL) async throws {
        guard LocalTTSBackend.pocketTts.isDownloaded() else {
            throw VoiceConfigurationError.localModelNotDownloaded(LocalTTSBackend.pocketTts.displayName)
        }
        let model = ModelProvisioners.tts(for: .pocketTts)
        guard let lease = try await lifecycle.acquire(model) else {
            return try await cloneWithOwnManager(from: sourceURL, to: destination)
        }
        defer { lease.release() }
        let start = Date()
        try await sharedClone(model.root, sourceURL, destination)
        Log.event(.tts, .info, "tts.local.clone outcome=ok elapsedMs=\(Log.elapsedMs(since: start))")
    }

    private func cloneWithOwnManager(from sourceURL: URL, to destination: URL) async throws {
        try await load()
        guard let pocket else {
            throw VoiceConfigurationError.localModelNotDownloaded(LocalTTSBackend.pocketTts.displayName)
        }
        let start = Date()
        _ = try await pocket.cloneVoiceToFile(from: sourceURL, to: destination)
        Log.event(.tts, .info, "tts.local.clone outcome=ok elapsedMs=\(Log.elapsedMs(since: start))")
    }

    private func load() async throws {
        if pocket != nil { return }
        if let loadTask { return try await loadTask.value }

        let task = Task { [self] in
            let manager = PocketTtsManager(directory: LocalTTSBackend.pocketTts.downloadRoot)
            try await manager.initialize()
            store(manager)
        }
        loadTask = task
        do {
            try await task.value
            loadTask = nil
        } catch {
            loadTask = nil
            throw error
        }
    }

    private func store(_ manager: PocketTtsManager) {
        pocket = manager
    }
}

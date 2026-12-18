import Foundation

@MainActor
final class VoiceSampleFiles {
    typealias Remove = @Sendable (URL) throws -> Void

    private let remove: Remove
    private var finished: Set<URL> = []
    private var writes: [URL: SettlementLatch] = [:]
    private var removals: [URL: Task<Void, Never>] = [:]
    private var isClosed = false

    init(remove: @escaping Remove = { try FileManager.default.removeItem(at: $0) }) {
        self.remove = remove
    }

    func write(
        _ samples: [Float], to url: URL, using encode: @Sendable ([Float], URL) async throws -> Void
    ) async throws {
        guard !isClosed else { throw CancellationError() }
        let ended = SettlementLatch()
        writes[url] = ended
        defer {
            writes[url] = nil
            ended.settle()
        }
        try await encode(samples, url)
        finished.insert(url)
        if isClosed { discard(url) }
    }

    func discard(_ url: URL) {
        guard removals[url] == nil else { return }
        removals[url] = Task { await delete(url) }
    }

    func discardAll() async {
        isClosed = true
        for url in finished { discard(url) }
        while let ended = writes.values.first { await ended.wait() }
        while let removal = removals.values.first { await removal.value }
    }

    private func delete(_ url: URL) async {
        defer { removals[url] = nil }
        do {
            try await Self.run(remove, on: url)
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
        } catch {
            Log.event(
                .storage, .error,
                "voiceSample.delete outcome=failed error=\(LogRedact.message(error.localizedDescription))")
            return
        }
        finished.remove(url)
    }

    @concurrent
    private nonisolated static func run(_ remove: Remove, on url: URL) async throws {
        try remove(url)
    }
}

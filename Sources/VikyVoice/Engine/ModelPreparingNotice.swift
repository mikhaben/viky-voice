import Foundation

/// The "Preparing model" notice: raised once the selected model's own load has outlasted `delay`,
/// dropped when that load ends or the selection moves away, and raised again at once if the
/// selection returns to a model whose load is still past the delay. Keyed by warm generation, so a
/// superseded warm can neither raise nor clear the current one's notice.
@MainActor
@Observable
final class ModelPreparingNotice {
    static let delay: Duration = .seconds(6)

    var isShowing: Bool { shownGeneration != nil }

    private var shownGeneration: Int?
    @ObservationIgnored private var eligibleGeneration: Int?
    @ObservationIgnored private var slowLoadGenerations: Set<Int> = []
    @ObservationIgnored private let sleep: @MainActor (Duration) async throws -> Void

    init(sleep: @escaping @MainActor (Duration) async throws -> Void) {
        self.sleep = sleep
    }

    func withdraw() {
        shownGeneration = nil
        eligibleGeneration = nil
    }

    func admit(_ generation: Int) {
        eligibleGeneration = generation
        if slowLoadGenerations.contains(generation) { shownGeneration = generation }
    }

    func watch(_ loader: any LocalModelLoading, generation: Int) {
        let timer = Task { [sleep] in
            do { try await sleep(Self.delay) } catch { return }
            guard !Task.isCancelled else { return }
            self.slowLoadGenerations.insert(generation)
            if self.eligibleGeneration == generation { self.shownGeneration = generation }
        }
        Task {
            try? await loader.loadModel()
            timer.cancel()
            self.slowLoadGenerations.remove(generation)
            if self.shownGeneration == generation { self.shownGeneration = nil }
        }
    }
}

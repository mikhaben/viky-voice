import Foundation

@MainActor
final class SlowStartTimer {
    private let sleep: @MainActor () async throws -> Void
    private var wait: Task<Void, Never>?
    private var isSlow = false

    init(
        sleep: @escaping @MainActor () async throws -> Void = {
            try await Task.sleep(for: VoiceActivityMonitor.firstSampleTimeout)
        }
    ) {
        self.sleep = sleep
    }

    func resolve(_ state: WidgetVisualState, onSlow: @escaping @MainActor () -> Void) -> WidgetVisualState {
        guard state == .starting else {
            wait?.cancel()
            wait = nil
            isSlow = false
            return state
        }
        if isSlow { return .startingSlowly }
        if wait == nil {
            wait = Task { [weak self, sleep] in
                guard (try? await sleep()) != nil, !Task.isCancelled else { return }
                self?.isSlow = true
                onSlow()
            }
        }
        return .starting
    }
}

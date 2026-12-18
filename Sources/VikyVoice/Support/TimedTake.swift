import Foundation

struct TimedTake: Equatable {
    let id: UUID
    var startedAt: Date
    var stopsAt: Date?
    var pausedAt: Date?
    var isMicMuted = false

    var isPaused: Bool { pausedAt != nil }

    mutating func resume(at now: Date, recorded: TimeInterval) {
        guard isPaused else { return }
        let duration = stopsAt?.timeIntervalSince(startedAt)
        startedAt = now - recorded
        stopsAt = duration.map { startedAt + $0 }
        self.pausedAt = nil
    }
}

import Observation

@MainActor @Observable
final class MeetingLevelTrace {
    static let capacity = 55

    private(set) var revision: UInt64 = 0
    @ObservationIgnored private(set) var levels: [Float] = []

    func append(_ level: Float) {
        if levels.count == Self.capacity { levels.removeFirst() }
        levels.append(level)
        revision &+= 1
    }

    func reset() {
        levels.removeAll(keepingCapacity: true)
        revision &+= 1
    }
}

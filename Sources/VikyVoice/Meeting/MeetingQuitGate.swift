import VikyEngineCore

@MainActor
final class MeetingQuitGate {
    private var result: MeetingResult?
    private var timedOut = false
    private var waiter: CheckedContinuation<MeetingResult?, Never>?
    func resolve(_ result: MeetingResult) {
        guard waiter != nil || self.result == nil else { return }
        self.result = result
        waiter?.resume(returning: result)
        waiter = nil
    }
    func timeout() {
        guard waiter != nil || result == nil else { return }
        timedOut = true
        waiter?.resume(returning: nil)
        waiter = nil
    }
    func wait() async -> MeetingResult? {
        if timedOut { return nil }
        if let result { return result }
        return await withCheckedContinuation { waiter = $0 }
    }
}

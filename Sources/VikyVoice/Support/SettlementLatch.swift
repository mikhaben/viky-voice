import Foundation

/// One-shot completion gate serializing each take's ordered tail (paste → sound → persist) behind
/// its predecessor's. `wait()` suspends until `settle()` fires; once settled, `wait()` returns
/// immediately and a second `settle()` is a no-op. `@MainActor` isolated, so the settled flag and
/// the waiter list need no locking — resume order is whatever the callers established.
@MainActor
final class SettlementLatch {
    private(set) var isSettled = false
    /// Continuations parked by `wait()` while unsettled. Resumed (once) by `settle()`. Not
    /// cancellation-aware on purpose: a cancelled take still has to release its successor in order,
    /// so the tail must wait out the predecessor's latch regardless of `Task` cancellation.
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isSettled { return }
        await withCheckedContinuation { continuation in
            // No suspension between the `isSettled` read above and this append (single actor, no
            // `await`), so a concurrent `settle()` can only run after the continuation is parked —
            // it can never slip in and leave this waiter stranded.
            waiters.append(continuation)
        }
    }

    func settle() {
        guard !isSettled else { return }
        isSettled = true
        let parked = waiters
        waiters.removeAll()
        for continuation in parked { continuation.resume() }
    }
}

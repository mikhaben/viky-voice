import Foundation

/// A single chained `Task` that serializes async operations: each waits for the previous one to
/// finish before it runs, so overlapping callers can't interleave their work across awaits. Extracted
/// from the chained-lifecycle idiom `MCPServerController` and `MCPServerEngine` both hand-rolled.
@MainActor
final class SerialTaskQueue {
    private var tail: Task<Void, Never>?

    /// Chains `operation` after any pending work without waiting for it — fire-and-forget.
    func enqueue(_ operation: @escaping @MainActor () async -> Void) {
        let previous = tail
        tail = Task { @MainActor in
            await previous?.value
            await operation()
        }
    }

    /// Chains `operation` after any pending work and awaits its completion. Pass an empty operation
    /// to simply drain the queue — wait for whatever is in flight to finish.
    func run(_ operation: @escaping @MainActor () async -> Void) async {
        let previous = tail
        let task = Task { @MainActor in
            await previous?.value
            await operation()
        }
        tail = task
        await task.value
    }
}

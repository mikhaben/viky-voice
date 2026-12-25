import Foundation
import os

/// The nonisolated entry point for the file sink. `Log.event` reaches this from ANY isolation (the
/// main actor, the `PersistenceWriter` actor, `@concurrent TakeFileIO`, HTTP tasks), so nothing here
/// is main-actor-isolated. The `@MainActor` lifecycle (toggle, menu/test-state visibility) lives in
/// `DebugModeController`, which drives this state from the main actor.
enum DebugSink {
    private static let enabledFlag = OSAllocatedUnfairLock(initialState: false)

    /// Whether debug mode is on. Read on the hot path in `Log.event` before any line is built.
    static var isEnabled: Bool { enabledFlag.withLock { $0 } }
    static func setEnabledFlag(_ on: Bool) { enabledFlag.withLock { $0 = on } }

    /// The sole file sink actor. Readable from nonisolated code; its own methods are actor-isolated.
    static let fileSink = DebugFileSink()

    /// The launch's session id — minted once, appears in every line's `session=` field and the
    /// filename's `-s…` segment.
    static let sessionShort = String(UUID().uuidString.prefix(8))

    /// Captures `Date()` at call time (Sendable) and hands the line to the actor. Never blocks: the
    /// actor's `enqueue` yields under a lock into a bounded stream.
    static func submit(category: LogCategory, level: LogLevel, message: String, take: TakeTrace?) {
        fileSink.enqueue(
            SinkLine(
                date: Date(), level: level, category: category, take: take, message: message))
    }
}

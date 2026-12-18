import Foundation

/// `@MainActor` owner of the debug-mode lifecycle: seeds the enabled flag at launch (from the stored
/// setting OR the `--test-states` / `VIKY_TEST_STATES=1` session forcers), and opens/closes the file
/// sink as the toggle flips. It never sits on the logging hot path — that is the nonisolated
/// `DebugSink`; this only drives state and (Phase 2) menu/test-state visibility from the main actor.
@MainActor
final class DebugModeController {
    static let shared = DebugModeController()

    /// Serializes sink open/close so a close always fully completes before the next open begins (and
    /// vice-versa) — a fast off→on or on→off can't leave logging half-dead or leak an open handle.
    private let lifecycle = SerialTaskQueue()

    private init() {
        let stored = UserDefaults.standard.setting(
            SettingsKeys.debugModeEnabled, default: SettingsDefaults.debugModeEnabled)
        let forced =
            ProcessInfo.processInfo.arguments.contains("--test-states")
            || ProcessInfo.processInfo.environment["VIKY_TEST_STATES"] == "1"
        apply(stored || forced, initial: true)
    }

    func setEnabled(_ on: Bool) { apply(on, initial: false) }

    private func apply(_ on: Bool, initial: Bool) {
        if !initial, on == DebugSink.isEnabled { return }  // skip a redundant re-enable/re-disable
        DebugSink.setEnabledFlag(on)
        if on {
            // Install the continuation synchronously NOW so lines logged before the queued `open` runs
            // (the launch window) buffer into the stream instead of dropping; `open` adopts it.
            let stream = DebugSink.fileSink.makeIngressStream()
            lifecycle.enqueue { await DebugSink.fileSink.open(session: DebugSink.sessionShort, stream: stream) }
        } else {
            // End the stream synchronously (deterministic ordering vs. a later enable's continuation),
            // then let the serialized close drain the tail and release the handle.
            DebugSink.fileSink.finishIngress()
            lifecycle.enqueue { await DebugSink.fileSink.flushAndClose() }
            if !initial { StatusWidgetController.shared.clearAllTestOverrides() }
        }
        // Menus + the test-states submenu rebuild per open and read `DebugSink.isEnabled`, so no
        // explicit refresh is needed here.
    }
}

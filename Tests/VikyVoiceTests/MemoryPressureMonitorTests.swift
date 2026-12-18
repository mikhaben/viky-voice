import Foundation
import Synchronization
import Testing

@testable import VikyVoice

/// Unloading a resident model cancels an in-flight load, so the busy gate is the whole safety of
/// this feature: an unload during a take would break the take that is using the model.
@MainActor
@Suite("Memory pressure")
struct MemoryPressureMonitorTests {
    @Test("critical pressure while idle releases the resident models")
    func criticalWhileIdleUnloads() async {
        let unloads = Mutex(0)
        let monitor = MemoryPressureMonitor(isIdle: { true }, unload: { unloads.withLock { $0 += 1 } })
        monitor.handle(event: .critical)
        for _ in 0..<50 where unloads.withLock({ $0 }) == 0 {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(unloads.withLock { $0 } == 1)
    }

    @Test("critical pressure while busy releases nothing")
    func criticalWhileBusyKeepsModels() async {
        let unloads = Mutex(0)
        let monitor = MemoryPressureMonitor(isIdle: { false }, unload: { unloads.withLock { $0 += 1 } })
        monitor.handle(event: .critical)
        try? await Task.sleep(for: .milliseconds(60))
        #expect(unloads.withLock { $0 } == 0)
    }

    @Test("the model is warmed again once pressure lifts, exactly once")
    func normalAfterUnloadReWarms() {
        var warms = 0
        let monitor = MemoryPressureMonitor(
            isIdle: { true }, unload: {}, rewarm: { warms += 1 })
        monitor.handle(event: .critical)
        monitor.handle(event: .normal)
        #expect(warms == 1)
        // The pressure is over and the model is back: a second `.normal` must not warm again.
        monitor.handle(event: .normal)
        #expect(warms == 1)
    }

    @Test("pressure lifting without a preceding unload warms nothing")
    func normalWithoutUnloadDoesNothing() {
        var warms = 0
        let monitor = MemoryPressureMonitor(
            isIdle: { true }, unload: {}, rewarm: { warms += 1 })
        monitor.handle(event: .normal)
        #expect(warms == 0)
    }

    @Test("a busy pipeline defers to the take: no warm behind a live take")
    func normalWhileBusyDoesNotWarm() {
        var warms = 0
        let idle = Mutex(true)
        let monitor = MemoryPressureMonitor(
            isIdle: { idle.withLock { $0 } }, unload: {}, rewarm: { warms += 1 })
        monitor.handle(event: .critical)
        idle.withLock { $0 = false }
        monitor.handle(event: .normal)
        #expect(warms == 0)
        // The take loads the model itself, so the deferred warm is dropped rather than queued.
        idle.withLock { $0 = true }
        monitor.handle(event: .normal)
        #expect(warms == 0)
    }
}

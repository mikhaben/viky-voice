import Testing

@testable import VikyVoice

@Suite("Settlement latch")
struct SettlementLatchTests {
    /// A `@MainActor` sink for the FIFO ordering test — a plain captured `var` would trip strict
    /// concurrency inside the `@Sendable` task closures, whereas a main-actor class is `Sendable`
    /// and all appends stay serialized on the actor.
    @MainActor
    final class Log {
        private(set) var values: [Int] = []
        func append(_ value: Int) { values.append(value) }
    }

    @MainActor
    @Test("waiting after settlement returns immediately")
    func waitAfterSettle() async {
        let latch = SettlementLatch()
        latch.settle()
        #expect(latch.isSettled)
        await latch.wait()  // must not suspend — the test would hang if it did
    }

    @MainActor
    @Test("settling twice is a no-op")
    func doubleSettle() async {
        let latch = SettlementLatch()
        latch.settle()
        latch.settle()  // second settle must not crash or double-resume a waiter
        #expect(latch.isSettled)
        await latch.wait()
    }

    @MainActor
    @Test("out-of-order settlement still releases the tails strictly 1 → 2 → 3")
    func fifoRelease() async {
        let latch1 = SettlementLatch()
        let latch2 = SettlementLatch()
        let latch3 = SettlementLatch()
        let log = Log()

        // Mirror the pipeline's tail pattern: each "job" awaits its predecessor's latch, then logs,
        // then settles its own. Start them out of capture order (3, then 1, then 2) — the predecessor
        // waits force the log to come out in capture order regardless of start order or which finishes
        // its pre-tail work first.
        let job3 = Task {
            await latch2.wait()
            log.append(3)
            latch3.settle()
        }
        let job1 = Task {
            log.append(1)
            latch1.settle()
        }
        let job2 = Task {
            await latch1.wait()
            log.append(2)
            latch2.settle()
        }
        _ = await (job3.value, job1.value, job2.value)

        #expect(log.values == [1, 2, 3])
    }
}

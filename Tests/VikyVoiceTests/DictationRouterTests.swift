import Foundation
import Testing

@testable import VikyVoice

@MainActor
@Suite("Dictation router")
struct DictationRouterTests {
    private func take(_ text: String) -> RoutedTake {
        RoutedTake(id: UUID(), date: Date(), text: text, originApp: nil)
    }

    /// Starts a `next` call and waits until it has actually parked, so the test drives the parked
    /// path rather than racing it.
    private func parkedNext(
        _ router: DictationRouter, timeoutSeconds: Int = 30
    ) async -> Task<DictationRouter.NextOutcome, Never> {
        let task = Task { await router.next(timeoutSeconds: timeoutSeconds) }
        for _ in 0..<200 {
            if router.isWaiting { break }
            await Task.yield()
        }
        #expect(router.isWaiting)
        return task
    }

    // Defect: an unclaimed take is swallowed by the router instead of being pasted.
    @Test("offer without a holder is refused and queues nothing")
    func offerWithoutHolderIsRefused() {
        let router = DictationRouter()

        #expect(router.offer(take("hello")) == false)
        #expect(router.queued.isEmpty)
        #expect(router.isRouting == false)
    }

    // Defect: a queued take is dropped or reordered, so the client misses or misreads dictation.
    @Test("queued takes come back oldest first, then the poll times out")
    func queuedTakesComeBackInOrder() async {
        let router = DictationRouter()
        router.claim(clientLabel: "client", leaseSeconds: DictationRouter.leaseDefaultSeconds)

        let first = take("first")
        let second = take("second")
        #expect(router.offer(first))
        #expect(router.offer(second))
        #expect(router.queued == [first, second])

        #expect(await router.next(timeoutSeconds: 1) == .take(first))
        #expect(await router.next(timeoutSeconds: 1) == .take(second))
        #expect(router.queued.isEmpty)

        let start = Date()
        let outcome = await router.next(timeoutSeconds: 1)
        #expect(outcome == .timedOut)
        #expect(Date().timeIntervalSince(start) >= 0.9)
    }

    // Defect: a take that settles while a client is waiting is queued instead of returned, so the
    // agent sits through its whole timeout with the user's words already in hand.
    @Test("a parked poll is resumed by the take that settles")
    func parkedPollIsResumedByOffer() async {
        let router = DictationRouter()
        router.claim(clientLabel: "client", leaseSeconds: DictationRouter.leaseDefaultSeconds)
        let waiting = await parkedNext(router)

        let offered = take("hello")
        #expect(router.offer(offered))

        #expect(await waiting.value == .take(offered))
        #expect(router.queued.isEmpty)
    }

    // Defect: releasing leaves the poll parked, so the client blocks on a route that no longer exists.
    @Test("a parked poll is resumed by release and the route ends")
    func parkedPollIsResumedByRelease() async {
        let router = DictationRouter()
        router.claim(clientLabel: "client", leaseSeconds: DictationRouter.leaseDefaultSeconds)
        let waiting = await parkedNext(router)

        router.release(reason: .released)

        #expect(await waiting.value == .released)
        #expect(router.holder == nil)
        #expect(router.isRouting == false)
    }

    // Defect: a second poll is fanned out alongside the first, so one take is delivered twice to a
    // client that retried after its own client-side timeout.
    @Test("a second poll while one is parked is refused and leaves the first alone")
    func secondPollIsRefused() async {
        let router = DictationRouter()
        router.claim(clientLabel: "client", leaseSeconds: DictationRouter.leaseDefaultSeconds)
        let waiting = await parkedNext(router)

        #expect(await router.next(timeoutSeconds: 30) == .busy)

        let offered = take("hello")
        #expect(router.offer(offered))
        #expect(await waiting.value == .take(offered))
    }

    // Defect: polling renews nothing, so a healthy conversation loses the route mid-way.
    @Test("a poll renews the lease from the moment it runs")
    func pollRenewsTheLease() async {
        let router = DictationRouter()
        let now = Date()
        router.claim(clientLabel: "client", leaseSeconds: 10, now: now)
        #expect(router.holder?.expiresAt == now.addingTimeInterval(10))

        _ = await router.next(timeoutSeconds: 1, now: now.addingTimeInterval(8))

        #expect(router.holder?.expiresAt == now.addingTimeInterval(18))
    }

    // Defect: expiry does not clear the route, so a dead client keeps swallowing dictation silently.
    @Test("expiry releases the route and clears the queue")
    func expiryReleasesTheRoute() {
        let router = DictationRouter()
        router.claim(clientLabel: "client", leaseSeconds: DictationRouter.leaseMinimumSeconds)
        #expect(router.offer(take("unclaimed")))

        router.expireNow()

        #expect(router.holder == nil)
        #expect(router.queued.isEmpty)
    }

    // Defect: the lease is stored but no timer is ever armed, so the route only ever ends when
    // somebody asks it to — a client that dies holding it swallows dictation until the user notices.
    // `expireNow` alone cannot catch this; the expiry has to fire on its own.
    @Test("the lease's own timer ends the route without anyone asking")
    func leaseTimerFiresOnItsOwn() async {
        let router = DictationRouter()
        // `claim` takes the lease as given — clamping is the tool layer's job — so a zero-second
        // lease makes the real timer the test's subject instead of a ten-second wait.
        router.claim(clientLabel: "client", leaseSeconds: 0)
        #expect(router.offer(take("unread")))

        for _ in 0..<200 {
            if router.holder == nil { break }
            // The zero-second expiry resumes through a dispatch deadline on another thread; a real,
            // tiny sleep per turn bounds the loop in time, not only in main-actor yields.
            try? await Task.sleep(for: .milliseconds(1))
        }

        #expect(router.holder == nil)
        #expect(router.queued.isEmpty)
    }

    // Defect: a clamp lets a lease above the maximum through, so a dead client holds the route
    // indefinitely — or lets a poll past the 120 s Claude Code backgrounds a tool call at.
    @Test("lease and poll requests are clamped, and nil takes the default")
    func requestsAreClamped() {
        #expect(DictationRouter.clampedLease(nil) == DictationRouter.leaseDefaultSeconds)
        #expect(DictationRouter.clampedLease(0) == DictationRouter.leaseMinimumSeconds)
        #expect(DictationRouter.clampedLease(100_000) == DictationRouter.leaseMaximumSeconds)
        #expect(DictationRouter.clampedLease(300) == 300)

        #expect(DictationRouter.clampedPoll(nil) == DictationRouter.pollDefaultSeconds)
        #expect(DictationRouter.clampedPoll(0) == DictationRouter.pollMinimumSeconds)
        #expect(DictationRouter.clampedPoll(600) == DictationRouter.pollMaximumSeconds)
        #expect(DictationRouter.clampedPoll(30) == 30)
    }

    // Defect: a takeover leaves the previous client's poll parked and its queue in place, so two
    // clients believe they hold the route.
    @Test("claiming over a holder ends the previous route and resumes its poll")
    func claimOverHolderEndsPreviousRoute() async {
        let router = DictationRouter()
        router.claim(clientLabel: "first", leaseSeconds: DictationRouter.leaseDefaultSeconds)
        let waiting = await parkedNext(router)

        let second = router.claim(clientLabel: "second", leaseSeconds: DictationRouter.leaseDefaultSeconds)

        #expect(await waiting.value == .released)
        #expect(router.holder == second)
        #expect(router.holder?.clientLabel == "second")
        #expect(router.queued.isEmpty)
    }

    // Defect: a poll against an unclaimed route parks anyway, so the client waits on nothing instead
    // of being told to claim first.
    @Test("a poll without a holder is refused at once")
    func pollWithoutHolderIsRefused() async {
        let router = DictationRouter()

        #expect(await router.next(timeoutSeconds: 30) == .notClaimed)
        #expect(router.isWaiting == false)
    }
}

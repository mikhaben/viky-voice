import Foundation
import Observation

/// One take handed to a client instead of being pasted. Encoded straight into `next_dictation`'s
/// result: camelCase keys and an ISO 8601 date, the same wire shape `RecordingDetail` and every
/// other tool result uses. `text` is what the paste path would have delivered — the transformed
/// text when a preset ran, else the snippet-expanded transcript — and it is the only text on the
/// wire. `id` is the `RecordingEntry` id, so a client that wants the raw transcript can call
/// `get_recording` for the same take.
struct RoutedTake: Encodable, Sendable, Equatable {
    let id: UUID
    let date: Date
    let text: String
    /// `DeliveryOrigin.name` when the take captured one, for the client's own routing.
    let originApp: String?

    enum CodingKeys: CodingKey {
        case id, date, text, originApp
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id.uuidString, forKey: .id)
        try container.encode(date.ISO8601Format(), forKey: .date)
        try container.encode(text, forKey: .text)
        try container.encodeIfPresent(originApp, forKey: .originApp)
    }
}

/// Who holds the dictation route and until when. `clientLabel` is the client's self-reported name
/// (sanitized at claim time) — it labels the route in the widget, the menu, and the log; it never
/// authorizes anything.
struct RouteHolder: Equatable, Sendable {
    let id: UUID
    let clientLabel: String
    let leaseSeconds: Int
    let claimedAt: Date
    var expiresAt: Date
}

/// The dictation route: which MCP client currently receives the user's finished takes instead of the
/// paste path, for how long, the takes that settled while nobody was polling, and the single parked
/// `next_dictation` call waiting for the next one.
///
/// The lease is what stops a crashed client from swallowing dictation: `claim` sets an expiry, every
/// `next` renews it, and the expiry releases the route on its own. Exactly one wait may be parked —
/// fanning a take out to two waiters would deliver it twice to a client that retried after its own
/// timeout — and the parked continuation follows `MCPServerController`'s approval gate shape: a
/// `resolved` flag makes it exactly-once, and the timeout task is cancelled by whoever resolves first.
@MainActor
@Observable
final class DictationRouter {
    static let shared = DictationRouter()

    /// Why the route ended — logged, and (for the queue-clearing notification) what the user sees.
    enum ReleaseReason: String { case released, leaseExpired, takenOver, serverStopped }

    /// How a `next_dictation` call resolved. Every case maps to a distinct tool result.
    enum NextOutcome: Equatable {
        case take(RoutedTake)
        case timedOut
        case notClaimed
        case released
        case busy

        /// The log spelling. Never interpolate the case itself: `.take` carries the transcript, and
        /// take text must not reach the log sink.
        var logLabel: String {
            switch self {
            case .take: "take"
            case .timedOut: "timedOut"
            case .notClaimed: "notClaimed"
            case .released: "released"
            case .busy: "busy"
            }
        }
    }

    // Lease bounds. Product policy, not measurement: 120 s is the app's established "how long may a
    // client keep the user waiting" figure (`MCPServerController.approvalTimeout`), and 600 s bounds
    // how long a dead client can hold the route after its last poll.
    static let leaseDefaultSeconds = 120
    static let leaseMinimumSeconds = 10
    static let leaseMaximumSeconds = 600

    // Poll bounds. Claude Code moves a tool call that blocks longer than 120 s to a background task
    // and hands the model a task id instead of the result, which would break the wait loop — so the
    // maximum stays under half of that, with room for network and a retry, and the default keeps a
    // retry loop responsive to a release or a server stop.
    static let pollDefaultSeconds = 25
    static let pollMinimumSeconds = 1
    static let pollMaximumSeconds = 50

    /// The current holder, or nil when dictation pastes normally. Observed by the widget and the menu.
    private(set) var holder: RouteHolder?
    var isRouting: Bool { holder != nil }
    /// Takes waiting for the next poll, oldest first. Unbounded: the lease bounds it in time and the
    /// human dictation rate bounds it in size, and every take is in history regardless.
    private(set) var queued: [RoutedTake] = []

    /// Whether a `next` call is parked right now. Drives the `.busy` answer to a second caller.
    var isWaiting: Bool { waitContinuation != nil }

    @ObservationIgnored private var waitContinuation: CheckedContinuation<NextOutcome, Never>?
    /// The exactly-once guard: the first resolver flips it and every later one no-ops, so the
    /// continuation can never double-resume (which would trap).
    @ObservationIgnored private var waitResolved = false
    @ObservationIgnored private var waitTimeoutTask: Task<Void, Never>?
    /// When the parked wait started — read in `resolveWait` to log its `waitMs`. Diagnostics only.
    @ObservationIgnored private var waitStartedAt: Date?
    @ObservationIgnored private var expiryTask: Task<Void, Never>?

    // MARK: - Clamps

    /// Pure clamps. A nil request takes the default.
    static func clampedLease(_ requested: Int?) -> Int {
        guard let requested else { return leaseDefaultSeconds }
        return min(max(requested, leaseMinimumSeconds), leaseMaximumSeconds)
    }

    static func clampedPoll(_ requested: Int?) -> Int {
        guard let requested else { return pollDefaultSeconds }
        return min(max(requested, pollMinimumSeconds), pollMaximumSeconds)
    }

    // MARK: - The route

    /// Takes the route. A previous holder is released with `.takenOver` first — the user approved the
    /// takeover, and two holders would need fan-out.
    @discardableResult
    func claim(clientLabel: String, leaseSeconds: Int, now: Date = .now) -> RouteHolder {
        release(reason: .takenOver)
        // The client controls its own name (it self-reports in `initialize`), and this label reaches
        // the log, a notification, the widget, and the menu — sanitize it exactly as the approval
        // gate sanitizes a summary before it travels.
        let label =
            clientLabel
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespaces)
            .truncated(to: 120)
        let claimed = RouteHolder(
            id: UUID(), clientLabel: label, leaseSeconds: leaseSeconds, claimedAt: now,
            expiresAt: now.addingTimeInterval(TimeInterval(leaseSeconds)))
        holder = claimed
        Log.event(
            .mcp, .notice,
            "mcp.route.claim client=\(LogRedact.message(label)) lease=\(leaseSeconds)")
        scheduleExpiry(in: TimeInterval(leaseSeconds))
        return claimed
    }

    /// Ends the route: resumes a parked wait with `.released`, clears the queue (notifying the user
    /// with the count when it was non-empty — those takes are in History, not lost), cancels the
    /// expiry. A no-op without a holder, so every caller may release unconditionally.
    func release(reason: ReleaseReason) {
        guard let current = holder else { return }
        holder = nil
        expiryTask?.cancel()
        expiryTask = nil
        let dropped = queued.count
        queued.removeAll()
        Log.event(.mcp, .notice, "mcp.route.release reason=\(reason.rawValue) queued=\(dropped)")
        resolveWait(.released)
        guard dropped > 0 else { return }
        let label = current.clientLabel
        let body =
            dropped == 1
            ? "1 dictation was not picked up by \(label) — it is in History"
            : "\(dropped) dictations were not picked up by \(label) — they are in History"
        Task { await Notifier.notify(title: "Viky Voice", body: body) }
    }

    /// Hands a settled take to the holder: resumes a parked wait with it, else queues it for the next
    /// poll. False when there is no holder — the caller then delivers the take normally. Never touches
    /// the lease: a take arriving is the user speaking, not the client staying alive.
    func offer(_ take: RoutedTake) -> Bool {
        guard holder != nil else { return false }
        let parked = isWaiting
        if parked {
            resolveWait(.take(take))
        } else {
            queued.append(take)
        }
        Log.event(.mcp, .info, "mcp.route.offer queued=\(queued.count) parked=\(parked)")
        return true
    }

    /// The long poll. Renews the lease, returns the oldest queued take at once, else parks until
    /// `offer`, `release`, `cancelWait`, or `timeoutSeconds` passes. Exactly one wait may be parked: a
    /// second call while one is in flight answers `.busy` without touching it.
    func next(timeoutSeconds: Int, now: Date = .now) async -> NextOutcome {
        let start = Date()
        guard holder != nil else {
            Log.event(.mcp, .notice, "mcp.route.next outcome=notClaimed waitMs=0")
            return .notClaimed
        }
        // Checked before the lease is renewed: a call that never parks must leave the route exactly
        // as it found it, like the approval gate's `.busy`.
        guard !isWaiting else {
            Log.event(.mcp, .notice, "mcp.route.next outcome=busy waitMs=0")
            return .busy
        }
        renewLease(now: now)

        if !queued.isEmpty {
            let take = queued.removeFirst()
            Log.event(.mcp, .info, "mcp.route.next outcome=take waitMs=\(Log.elapsedMs(since: start))")
            return .take(take)
        }

        waitResolved = false
        waitStartedAt = start
        waitTimeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(timeoutSeconds))
            guard !Task.isCancelled else { return }
            self?.resolveWait(.timedOut)
        }
        return await withCheckedContinuation { (continuation: CheckedContinuation<NextOutcome, Never>) in
            // Runs synchronously before this function suspends, so the timeout task (which can only
            // run once we suspend) always finds the continuation parked.
            self.waitContinuation = continuation
        }
    }

    /// Resumes a parked wait with `.timedOut` and leaves the route otherwise untouched — the engine
    /// calls it before a rebuild and the controller before teardown, because a parked poll would
    /// otherwise outlive the bounded request drain.
    func cancelWait() {
        resolveWait(.timedOut)
    }

    /// Ends the lease as the expiry task does. Called by that task; also the seam a test uses instead
    /// of sleeping out a real lease.
    func expireNow() {
        release(reason: .leaseExpired)
    }

    // MARK: - Lease

    private func renewLease(now: Date) {
        guard var current = holder else { return }
        current.expiresAt = now.addingTimeInterval(TimeInterval(current.leaseSeconds))
        holder = current
        scheduleExpiry(in: TimeInterval(current.leaseSeconds))
    }

    private func scheduleExpiry(in seconds: TimeInterval) {
        expiryTask?.cancel()
        expiryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(seconds, 0)))
            guard !Task.isCancelled else { return }
            self?.expireNow()
        }
    }

    // MARK: - The single parked wait

    private func resolveWait(_ outcome: NextOutcome) {
        guard waitContinuation != nil, !waitResolved else { return }
        waitResolved = true
        waitTimeoutTask?.cancel()
        waitTimeoutTask = nil
        let waitMs = waitStartedAt.map { Log.elapsedMs(since: $0) } ?? -1
        waitStartedAt = nil
        let continuation = waitContinuation
        waitContinuation = nil
        Log.event(.mcp, .info, "mcp.route.next outcome=\(outcome.logLabel) waitMs=\(waitMs)")
        continuation?.resume(returning: outcome)
    }
}

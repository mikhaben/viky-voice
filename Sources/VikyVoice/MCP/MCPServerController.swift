import Foundation
import MCP
import Observation
import Security

/// Owns the lifecycle of the local MCP server, mirroring `StatusWidgetController`: a `@MainActor`
/// `@Observable` singleton configured once from `AppDelegate`, driven afterward by the MCP settings
/// pane. Reads port / auth settings via the `object(forKey:) ?? SettingsDefaults` idiom (a bare
/// `bool(forKey:)` would read an absent `mcpRequireAuth` as `false`), and load-or-generates the
/// bearer token in Keychain account `KeychainAccounts.mcp`.
@MainActor
@Observable
final class MCPServerController {
    static let shared = MCPServerController()

    enum Status: Equatable {
        case stopped
        case running(port: Int)
        case error(String)
    }

    private(set) var status: Status = .stopped

    /// The destructive-tool approval awaiting an Accept/Reject decision, surfaced to the Part-4
    /// widget/menu UI. `nil` when nothing is pending — only one approval is ever outstanding.
    private(set) var pendingApproval: MCPApprovalRequest?

    @ObservationIgnored private weak var appState: AppState?
    @ObservationIgnored private var dictationRouter = DictationRouter.shared
    @ObservationIgnored private var listener: MCPHTTPListener?
    @ObservationIgnored private var engine: MCPServerEngine?
    /// Serializes enable/disable/restart so overlapping toggles can't double-bind the port or leak
    /// a half-started server: each transition waits for the previous one to finish.
    @ObservationIgnored private let lifecycleQueue = SerialTaskQueue()
    /// Request admission closes before listener/engine teardown. Existing handlers are drained before
    /// speech is stopped, so an MCP `speak` that already crossed the boundary is included in the
    /// coordinator's terminal ledger rather than racing behind its snapshot.
    @ObservationIgnored private var acceptingRequests = false
    @ObservationIgnored private var dictationAdmission = UUID()
    @ObservationIgnored private var activeRequestCount = 0
    @ObservationIgnored private var requestWaiters: [CheckedContinuation<Void, Never>] = []

    /// Parked while a destructive tool waits for the user; resumed exactly once by
    /// approve/deny/timeout/shutdown, whichever wins.
    @ObservationIgnored private var approvalContinuation: CheckedContinuation<MCPApprovalOutcome, Never>?
    /// The exactly-once guard: the first resolver flips it and every later one no-ops, so the
    /// continuation can never double-resume (which would trap).
    @ObservationIgnored private var approvalResolved = false
    @ObservationIgnored private var approvalTimeoutTask: Task<Void, Never>?
    /// When the current approval was parked — read in `resolveApproval` to log its `waitMs`. Cleared
    /// with the continuation. Diagnostics-only: never affects the gate's control flow.
    @ObservationIgnored private var approvalRequestedAt: Date?
    /// How long an unanswered approval waits before auto-denying. Injectable so tests can drive the
    /// timeout path in milliseconds instead of the 2-minute production default.
    @ObservationIgnored private let approvalTimeout: Duration

    /// The most recent client's advertised name, for approval labeling (Part 3).
    var lastClientName: String? { engine?.lastClientName }

    init(approvalTimeout: Duration = .seconds(120)) {
        self.approvalTimeout = approvalTimeout
    }

    /// One-time hookup from `AppDelegate`, alongside the other controllers. Auto-starts if the
    /// server was left enabled — read directly here because no settings view exists yet whose
    /// `@AppStorage` could have registered the default (mirrors `StatusWidgetController.configure`).
    func configure(appState: AppState) {
        guard self.appState == nil else { return }
        self.appState = appState
        dictationRouter = appState.dictationRouter
        if serverEnabled {
            setEnabled(true)
        }
    }

    /// Driven by the pane's enable toggle `.onChange`.
    func setEnabled(_ enabled: Bool) {
        lifecycleQueue.enqueue { [weak self] in
            guard let self else { return }
            if enabled {
                await self.start()
            } else {
                await self.stop()
            }
        }
    }

    /// First-class restart for a port change, token rotation, or a forced rebuild. `start()` tears
    /// down any running instance first, so this is simply a re-start.
    func restart() {
        lifecycleQueue.enqueue { [weak self] in
            await self?.start()
        }
    }

    /// Restart only when the server is meant to be up. Gating on the persisted enable flag (not
    /// `if case .running`) lets a control change recover a server stuck in `.error` (e.g. a port
    /// conflict) — the running-only guard could never restart out of the error state.
    func restartIfEnabled() {
        if serverEnabled { restart() }
    }

    func releaseDictationRoute() {
        dictationRouter.release(reason: .released)
    }

    /// Awaits any in-flight lifecycle transition, then tears the server down. Called from
    /// `AppDelegate.applicationShouldTerminate` before it replies, so the listener releases the port
    /// cleanly on quit.
    func shutdown() async {
        // Teardown runs on the lifecycle queue too, so a toggle enqueued before the shutdown call
        // finishes (including its listener rebuild) cannot interleave with the teardown itself.
        await lifecycleQueue.run { [weak self] in await self?.teardown() }
        status = .stopped
        Log.event(.mcp, .info, "mcp.stop reason=shutdown")
    }

    // MARK: - Destructive-tool approval gate

    /// Parks a destructive tool call until the user accepts or rejects it, returning the outcome the
    /// caller needs to distinguish denial from timeout from a busy gate. Only one approval is ever
    /// outstanding: a second concurrent request returns `.busy` immediately and leaves the parked one
    /// untouched. An unanswered request auto-denies after `approvalTimeout`.
    func requestApprovalOutcome(summary: String, isDestructive: Bool = false) async -> MCPApprovalOutcome {
        guard pendingApproval == nil else {
            Log.event(.mcp, .notice, "mcp.approval.request outcome=busy")
            return .busy
        }

        // The client controls `lastClientName` (it self-reports in `initialize`) and can seed
        // transcript-derived junk into a delete summary. Truncate and strip newlines before either
        // reaches the persistent log or a notification, and never present the name as verified.
        let safeSummary =
            summary
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespaces)
            .truncated(to: 120)
        let clientLabel =
            lastClientName.map { MCPApprovalRequest.claimPrefix + $0 }
            ?? "An MCP client"
        pendingApproval = MCPApprovalRequest(
            id: UUID(), clientLabel: clientLabel, summary: safeSummary, isDestructive: isDestructive)
        approvalResolved = false
        approvalRequestedAt = Date()
        Log.event(.mcp, .notice, "mcp.approval.request summary=\(LogRedact.message(safeSummary))")

        // Make an unattended request noticeable; the widget and menu bar both surface the pending
        // approval for an Accept/Reject decision.
        Task {
            await Notifier.notify(
                title: "Viky Voice",
                body: "\(clientLabel) wants to \(safeSummary) — approve from the widget or the menu bar icon")
        }

        approvalTimeoutTask = Task { [weak self] in
            try? await Task.sleep(for: self?.approvalTimeout ?? .seconds(120))
            guard !Task.isCancelled else { return }
            self?.resolveApproval(.timedOut)
        }

        return await withCheckedContinuation { (continuation: CheckedContinuation<MCPApprovalOutcome, Never>) in
            // Runs synchronously before this function suspends, so the timeout task (which can only
            // run once we suspend) always finds the continuation parked.
            self.approvalContinuation = continuation
        }
    }

    func approve(_ requestID: UUID) {
        guard pendingApproval?.id == requestID else { return }
        resolveApproval(.approved)
    }

    func deny(_ requestID: UUID) {
        guard pendingApproval?.id == requestID else { return }
        resolveApproval(.denied)
    }

    /// Reject the pending approval. No-op when nothing is pending.
    func denyPending() {
        resolveApproval(.denied)
    }

    private func resolveApproval(_ outcome: MCPApprovalOutcome) {
        guard pendingApproval != nil, !approvalResolved else { return }
        approvalResolved = true
        approvalTimeoutTask?.cancel()
        approvalTimeoutTask = nil
        let waitMs = approvalRequestedAt.map { Int(Date().timeIntervalSince($0) * 1000) } ?? -1
        approvalRequestedAt = nil
        let continuation = approvalContinuation
        approvalContinuation = nil
        pendingApproval = nil
        Log.event(.mcp, .notice, "mcp.approval.end outcome=\(outcome) waitMs=\(waitMs)")
        continuation?.resume(returning: outcome)
    }

    // MARK: - Lifecycle

    func makeRegistry(defaults: UserDefaults = .standard) -> MCPToolRegistry {
        MCPToolRegistry.live(
            appState: appState,
            requestApproval: { [weak self] summary in
                await self?.requestApprovalOutcome(summary: summary) ?? .denied
            },
            defaults: defaults,
            isApprovalPending: { [weak self] in
                self?.pendingApproval != nil
            },
            requestDestructiveApproval: { [weak self] summary in
                await self?.requestApprovalOutcome(summary: summary, isDestructive: true) ?? .denied
            },
            router: dictationRouter,
            isDictationAdmissionCurrent: { [weak self, dictationAdmission] in
                self?.dictationAdmission == dictationAdmission
            })
    }

    private func start() async {
        await teardown()

        let token: String
        do {
            token = try loadOrGenerateToken()
        } catch {
            status = .error(error.localizedDescription)
            Log.event(
                .mcp, .error,
                "mcp.start outcome=error reason=token error=\(LogRedact.message(error.localizedDescription))")
            return
        }

        let port = serverPort
        let authRequired = requireAuth
        let pipeline = StandardValidationPipeline(validators: [
            OriginValidator.localhost(),
            MCPBearerValidator(expectedToken: authRequired ? token : nil),
            AcceptHeaderValidator(mode: .jsonOnly),
            ContentTypeValidator(),
            ProtocolVersionValidator(),
        ])
        let engine = MCPServerEngine(
            registry: makeRegistry(),
            pipeline: pipeline,
            name: "Viky Voice",
            version: AppVersion.current,
            instructionsProvider: { Self.responseInstructions() }
        )
        engine.onRebuild = { [weak self, dictationRouter] in
            self?.denyPending()
            // The drain ahead of a rebuild is bounded; a parked `next_dictation` would outlast it and
            // wedge the reconnect. The holder and its lease survive — only the poll is sent home.
            dictationRouter.cancelWait()
        }
        engine.onBuildFailure = { [weak self] message in
            self?.status = .error(message)
        }
        await engine.start()
        guard engine.isReady else {
            // `onBuildFailure` has already set `status = .error`; don't bind a listener in front of a
            // dead engine.
            await engine.stop()
            if case .error = status {
            } else {
                status = .error("The MCP server engine failed to start.")
            }
            return
        }

        let listener = MCPHTTPListener()
        do {
            try await listener.start(port: port) { [weak self, weak engine] request in
                guard let self, let engine else {
                    return .error(statusCode: 503, .internalError("MCP server stopped"))
                }
                return await self.handleRequest(request, engine: engine)
            }
        } catch {
            await engine.stop()
            status = .error("Port \(port) is unavailable: \(error.localizedDescription)")
            Log.event(
                .mcp, .error,
                "mcp.start outcome=error reason=portUnavailable port=\(port) error=\(LogRedact.message(error.localizedDescription))"
            )
            return
        }

        self.engine = engine
        self.listener = listener
        acceptingRequests = true
        status = .running(port: port)
        Log.event(.mcp, .info, "mcp.start port=\(port) auth=\(authRequired)")
    }

    private func stop() async {
        await teardown()
        status = .stopped
        Log.event(.mcp, .info, "mcp.stop reason=disabled")
    }

    private func handleRequest(_ request: HTTPRequest, engine: MCPServerEngine) async -> HTTPResponse {
        guard acceptingRequests else {
            return .error(statusCode: 503, .internalError("MCP server is stopping"))
        }
        activeRequestCount += 1
        let response = await engine.handle(request)
        activeRequestCount -= 1
        if activeRequestCount == 0 {
            let waiters = requestWaiters
            requestWaiters.removeAll()
            for waiter in waiters { waiter.resume() }
        }
        return response
    }

    private func waitForRequests() async {
        guard activeRequestCount > 0 else { return }
        await withCheckedContinuation { requestWaiters.append($0) }
    }

    private func teardown() async {
        acceptingRequests = false
        dictationAdmission = UUID()
        // A stop/restart must never leave a destructive-tool call parked forever — deny it first.
        resolveApproval(.denied)
        // Same for a parked `next_dictation`: send the poll home, then end the route, so a server
        // that is going away cannot keep swallowing the user's dictation.
        dictationRouter.cancelWait()
        dictationRouter.release(reason: .serverStopped)
        // Close speech admission first, then stop accepting and drain every handler already inside
        // the MCP engine. Speech is stopped last so the snapshot includes a request that crossed the
        // boundary while a handler was suspended.
        let speech = appState?.speech
        speech?.beginQuiescing()
        if let listener {
            await listener.stop()
        }
        if let engine {
            await engine.stop()
        }
        await waitForRequests()
        // A fire-and-forget `retranscribe_recording` isn't an in-flight request — wait out its STT
        // round-trip (bounded) so a result landing after the quit-time Store flush isn't lost.
        if let retranscribing = appState?.retranscribingIDs, !retranscribing.isEmpty {
            let deadline = ContinuousClock.now.advanced(by: .seconds(30))
            while let appState, !appState.retranscribingIDs.isEmpty, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(100))
            }
            if let appState { await appState.store.flush() }
        }
        await speech?.stopAndWait()
        speech?.resumeAdmission()
        listener = nil
        engine = nil
    }

    // MARK: - Token

    private enum TokenError: LocalizedError {
        case generationFailed
        case writeUnverified

        var errorDescription: String? {
            switch self {
            case .generationFailed:
                return "Could not generate an authentication token."
            case .writeUnverified:
                return "The authentication token could not be saved to the Keychain."
            }
        }
    }

    /// The bearer token for display and copy in the MCP settings pane — the sanctioned read site for
    /// Keychain account `KeychainAccounts.mcp`, so the pane never touches `Keychain` directly. Loads the stored
    /// token, generating and persisting one on first read so the pane always has a value to show and
    /// copy. Returns `""` only if generation or the read-back-verified write fails.
    func currentToken() -> String {
        (try? loadOrGenerateToken()) ?? ""
    }

    /// Rotates the bearer token from the pane's Regenerate control: mints a fresh token, read-back-
    /// verifies the Keychain write, and only then restarts a running server so it serves the new one.
    /// If the write can't be verified the old token keeps serving (the running server captured it at
    /// `start()`) and this throws, so the pane surfaces the failure instead of a half-done rotation.
    func regenerateToken() throws {
        let token = try makeRandomToken()
        try persistTokenVerified(token)
        restartIfEnabled()
    }

    /// Returns the stored bearer token, generating and persisting a fresh 32-byte hex token on first
    /// use.
    private func loadOrGenerateToken() throws -> String {
        let existing = Keychain.get(account: KeychainAccounts.mcp)
        if !existing.isEmpty { return existing }
        let token = try makeRandomToken()
        try persistTokenVerified(token)
        return token
    }

    /// A fresh 32-byte token rendered as hex.
    private func makeRandomToken() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw TokenError.generationFailed
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// Persists `token`. `Keychain.set` verifies the write and restores the previous value when it
    /// cannot commit, so serving auth only needs its returned status.
    private func persistTokenVerified(_ token: String) throws {
        guard Keychain.set(token, account: KeychainAccounts.mcp) else {
            throw TokenError.writeUnverified
        }
    }

    // MARK: - Settings reads

    private var serverEnabled: Bool {
        SettingsPreferences.defaults.setting(SettingsKeys.mcpServerEnabled, default: SettingsDefaults.mcpServerEnabled)
    }

    private var serverPort: Int {
        SettingsPreferences.defaults.setting(SettingsKeys.mcpServerPort, default: SettingsDefaults.mcpServerPort)
    }

    private var requireAuth: Bool {
        SettingsPreferences.defaults.setting(SettingsKeys.mcpRequireAuth, default: SettingsDefaults.mcpRequireAuth)
    }

    /// Read as a `nonisolated` static so it can be captured into the engine's `@Sendable`
    /// instructions provider without capturing `self`; reading UserDefaults is thread-safe.
    private nonisolated static func responseInstructions() -> String {
        UserDefaults.standard.object(forKey: SettingsKeys.mcpResponseInstructions) as? String
            ?? SettingsDefaults.mcpResponseInstructions
    }

}

/// A pending destructive-tool approval, surfaced to the Part-4 widget/menu UI.
struct MCPApprovalRequest: Identifiable, Equatable, Sendable {
    static let claimPrefix = "A client identifying itself as "

    let id: UUID
    /// The requesting client's advertised name (from its last `initialize`), or a generic fallback.
    let clientLabel: String
    /// Human-readable description of what will happen on approval (e.g. "delete the recording from …").
    let summary: String
    var isDestructive = false
}

/// How a destructive-tool approval resolved. The registry maps each case to a distinct user-facing
/// result.
enum MCPApprovalOutcome: Sendable {
    case approved
    case denied
    case timedOut
    /// Another approval was already outstanding — this request never parked and never touched it.
    case busy
}

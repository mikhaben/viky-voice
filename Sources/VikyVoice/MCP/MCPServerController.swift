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
        case starting
        case running(port: Int)
        case stopping
        case error(String)
    }

    struct TokenSnapshot: Equatable, Sendable {
        let value: String
        let isLoaded: Bool
        let isRefreshing: Bool
        let canCopy: Bool
        let error: String?
    }

    private(set) var status: Status = .stopped
    private(set) var tokenSnapshot = TokenSnapshot(
        value: "", isLoaded: false, isRefreshing: false, canCopy: false, error: nil
    )
    private(set) var activeListenerToken: String?

    /// The destructive-tool approval awaiting an Accept/Reject decision, surfaced to the Part-4
    /// widget/menu UI. `nil` when nothing is pending — only one approval is ever outstanding.
    private(set) var pendingApproval: MCPApprovalRequest?

    @ObservationIgnored private weak var appState: AppState?
    @ObservationIgnored private let keychainBackend: (any KeychainBackend)?
    @ObservationIgnored private var tokenStoreID: ObjectIdentifier?
    @ObservationIgnored private var tokenRevision: UInt64 = 0
    @ObservationIgnored private var tokenOpSequence: UInt64 = 0
    @ObservationIgnored private var unverifiedOpSequence: UInt64 = 0
    @ObservationIgnored private var tokenUnverified = false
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

    init(approvalTimeout: Duration = .seconds(120), keychainBackend: (any KeychainBackend)? = nil) {
        self.approvalTimeout = approvalTimeout
        self.keychainBackend = keychainBackend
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
    func restart(keychainBackend overrideBackend: (any KeychainBackend)? = nil) {
        lifecycleQueue.enqueue { [weak self] in
            await self?.start(keychainBackend: overrideBackend)
        }
    }

    /// Restart only when the server is meant to be up. Gating on the persisted enable flag (not
    /// `if case .running`) lets a control change recover a server stuck in `.error` (e.g. a port
    /// conflict) — the running-only guard could never restart out of the error state.
    func restartIfEnabled(keychainBackend overrideBackend: (any KeychainBackend)? = nil) {
        guard serverEnabled else { return }
        lifecycleQueue.enqueue { [weak self] in
            guard let self, self.serverEnabled else { return }
            await self.start(keychainBackend: overrideBackend)
        }
    }

    private func restartToApplyToken(
        ifListenerDiffersFrom value: String? = nil, operation: UInt64,
        keychainBackend overrideBackend: (any KeychainBackend)?
    ) {
        lifecycleQueue.enqueue { [weak self] in
            guard let self else { return }
            let restartNeeded = value.map { self.listenerNeedsReconcile(for: $0) } ?? true
            if self.serverEnabled, restartNeeded {
                await self.start(keychainBackend: overrideBackend)
            } else if self.tokenOpSequence == operation, self.tokenSnapshot.isRefreshing {
                self.settleTokenRefresh()
            }
        }
    }

    private func settleTokenRefresh() {
        updateTokenSnapshot(
            TokenSnapshot(
                value: tokenSnapshot.value,
                isLoaded: true,
                isRefreshing: false,
                canCopy: isTokenMatchedWithListener(tokenSnapshot.value),
                error: nil
            )
        )
    }

    func releaseDictationRoute() {
        dictationRouter.release(reason: .released)
    }

    /// Awaits any in-flight lifecycle transition, then tears the server down. Called from
    /// `AppDelegate.applicationShouldTerminate` before it replies, so the listener releases the port
    /// cleanly on quit.
    func shutdown() async {
        if status != .stopped {
            status = .stopping
        }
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
            },
            hasAPIKey: { account in
                await Self.hasProviderKey(account: account)
            },
            onMeetingConsentRequired: {
                WindowManager.shared.show(pane: .meetings)
            },
            applyAppearance: { mode, styleChanged in
                if let mode { ThemeAppearance.apply(mode) }
                if styleChanged { StatusWidgetController.shared.refreshStyle() }
            })
    }

    static func hasProviderKey(account: String) async -> Bool {
        guard !account.isEmpty, account != KeychainAccounts.mcp else { return false }
        let secret = await KeyPresenceStore.currentStore().loadSecret(for: account)
        return !secret.isEmpty
    }

    private func start(keychainBackend overrideBackend: (any KeychainBackend)? = nil) async {
        status = .starting
        refreshTokenCopyState()
        await teardown()

        let store = tokenStore(for: overrideBackend)
        let storeID = ObjectIdentifier(store)
        let baselineRevision = tokenStoreID == storeID ? tokenRevision : 0
        tokenOpSequence &+= 1
        let opSeq = tokenOpSequence
        let tokenResult = await store.loadOrCreateToken(
            for: KeychainAccounts.mcp,
            generate: Self.makeRandomTokenOffMain
        )
        let token: String
        switch tokenResult {
        case .success(let resolved):
            if opSeq >= unverifiedOpSequence {
                tokenUnverified = false
            }
            token =
                tokenStoreID == storeID && tokenRevision > resolved.revision && !tokenSnapshot.value.isEmpty
                ? tokenSnapshot.value
                : resolved.value
            if tokenStoreID != storeID || resolved.revision >= tokenRevision {
                tokenStoreID = storeID
                tokenRevision = resolved.revision
            }
        case .failure(let error):
            if error == .writeUnverified {
                tokenUnverified = true
                unverifiedOpSequence = max(unverifiedOpSequence, opSeq)
            }
            let message = error.localizedDescription
            publishTokenFailure(message, expectedRevision: baselineRevision, storeID: storeID)
            status = .error(message)
            Log.event(
                .mcp, .error,
                "mcp.start outcome=error reason=token error=\(LogRedact.message(message))")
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
            if tokenSnapshot.isRefreshing {
                publishTokenFailure(
                    "MCP server could not restart with the updated token.",
                    expectedRevision: tokenRevision,
                    storeID: storeID
                )
            } else {
                refreshTokenCopyState()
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
            if tokenSnapshot.isRefreshing {
                publishTokenFailure(
                    "MCP server could not restart with the updated token.",
                    expectedRevision: tokenRevision,
                    storeID: storeID
                )
            } else {
                refreshTokenCopyState()
            }
            Log.event(
                .mcp, .error,
                "mcp.start outcome=error reason=portUnavailable port=\(port) error=\(LogRedact.message(error.localizedDescription))"
            )
            return
        }

        self.engine = engine
        self.listener = listener
        self.activeListenerToken = authRequired ? token : nil
        acceptingRequests = true
        status = .running(port: port)
        publishTokenSuccess(token, revision: tokenRevision, storeID: storeID)
        Log.event(.mcp, .info, "mcp.start port=\(port) auth=\(authRequired)")
    }

    private func stop() async {
        status = .stopping
        await teardown()
        status = .stopped
        refreshTokenCopyState()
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
        activeListenerToken = nil
    }

    // MARK: - Token

    private func tokenStore(for overrideBackend: (any KeychainBackend)?) -> KeyPresenceStore {
        if let resolved = overrideBackend ?? keychainBackend {
            return KeyPresenceStore.store(for: resolved)
        }
        return KeyPresenceStore.currentStore()
    }

    private func updateTokenSnapshot(_ updated: TokenSnapshot) {
        if tokenSnapshot != updated {
            tokenSnapshot = updated
        }
    }

    private func isTokenMatchedWithListener(_ value: String) -> Bool {
        guard !value.isEmpty, !tokenUnverified else { return false }
        guard requireAuth else { return true }
        switch status {
        case .running:
            return activeListenerToken == value
        case .starting, .stopping:
            return false
        case .stopped, .error:
            return true
        }
    }

    private func listenerNeedsReconcile(for value: String) -> Bool {
        guard requireAuth, !value.isEmpty else { return false }
        switch status {
        case .running, .starting:
            return activeListenerToken != value
        case .stopped, .stopping, .error:
            return false
        }
    }

    private func refreshTokenCopyState() {
        let canCopy =
            !tokenSnapshot.isRefreshing
            && tokenSnapshot.error == nil
            && isTokenMatchedWithListener(tokenSnapshot.value)
        updateTokenSnapshot(
            TokenSnapshot(
                value: tokenSnapshot.value,
                isLoaded: tokenSnapshot.isLoaded,
                isRefreshing: tokenSnapshot.isRefreshing,
                canCopy: canCopy,
                error: tokenSnapshot.error
            )
        )
    }

    private func publishTokenSuccess(_ value: String, revision: UInt64, storeID: ObjectIdentifier) {
        if tokenStoreID == storeID {
            guard revision >= tokenRevision else { return }
        } else {
            tokenStoreID = storeID
        }
        tokenRevision = revision
        let canCopy = isTokenMatchedWithListener(value)
        updateTokenSnapshot(
            TokenSnapshot(
                value: value,
                isLoaded: true,
                isRefreshing: false,
                canCopy: canCopy,
                error: nil
            )
        )
    }

    private func publishTokenFailure(_ message: String, expectedRevision: UInt64, storeID: ObjectIdentifier) {
        if tokenStoreID == storeID {
            guard tokenRevision <= expectedRevision else { return }
        } else {
            tokenStoreID = storeID
            tokenRevision = 0
        }
        let retainedValue = tokenStoreID == storeID ? tokenSnapshot.value : ""
        updateTokenSnapshot(
            TokenSnapshot(
                value: retainedValue,
                isLoaded: true,
                isRefreshing: false,
                canCopy: false,
                error: message
            )
        )
    }

    func clearTransientTokenError() {
        guard tokenSnapshot.error != nil, !tokenUnverified, !listenerNeedsReconcile(for: tokenSnapshot.value) else {
            return
        }
        updateTokenSnapshot(
            TokenSnapshot(
                value: tokenSnapshot.value,
                isLoaded: tokenSnapshot.isLoaded,
                isRefreshing: tokenSnapshot.isRefreshing,
                canCopy: isTokenMatchedWithListener(tokenSnapshot.value),
                error: nil
            )
        )
    }

    func loadCurrentToken(keychainBackend overrideBackend: (any KeychainBackend)? = nil) async -> String {
        let store = tokenStore(for: overrideBackend)
        let storeID = ObjectIdentifier(store)
        let sameStore = tokenStoreID == storeID
        let baselineRevision = sameStore ? tokenRevision : 0
        tokenOpSequence &+= 1
        let opSeq = tokenOpSequence
        if !sameStore {
            tokenStoreID = storeID
            tokenRevision = 0
            tokenUnverified = false
            unverifiedOpSequence = 0
            updateTokenSnapshot(
                TokenSnapshot(
                    value: "",
                    isLoaded: false,
                    isRefreshing: true,
                    canCopy: false,
                    error: nil
                )
            )
        }
        let result = await store.loadOrCreateToken(
            for: KeychainAccounts.mcp,
            generate: Self.makeRandomTokenOffMain
        )
        switch result {
        case .success(let resolved):
            if opSeq >= unverifiedOpSequence {
                tokenUnverified = false
            }
            let currentValue =
                tokenStoreID == storeID && tokenRevision > resolved.revision && !tokenSnapshot.value.isEmpty
                ? tokenSnapshot.value
                : resolved.value
            if serverEnabled, status == .starting {
                publishTokenSuccess(resolved.value, revision: resolved.revision, storeID: storeID)
                restartToApplyToken(
                    ifListenerDiffersFrom: currentValue, operation: opSeq, keychainBackend: overrideBackend)
                return currentValue
            }
            if serverEnabled, listenerNeedsReconcile(for: currentValue) {
                if tokenStoreID == storeID {
                    tokenRevision = max(tokenRevision, resolved.revision)
                } else {
                    tokenStoreID = storeID
                    tokenRevision = resolved.revision
                }
                updateTokenSnapshot(
                    TokenSnapshot(
                        value: currentValue,
                        isLoaded: true,
                        isRefreshing: true,
                        canCopy: false,
                        error: "Restarting MCP server to apply the updated token…"
                    )
                )
                restartToApplyToken(
                    ifListenerDiffersFrom: currentValue, operation: opSeq, keychainBackend: overrideBackend)
                return currentValue
            }
            publishTokenSuccess(resolved.value, revision: resolved.revision, storeID: storeID)
            return currentValue
        case .failure(let error):
            if error == .writeUnverified {
                tokenUnverified = true
                unverifiedOpSequence = max(unverifiedOpSequence, opSeq)
            }
            publishTokenFailure(error.localizedDescription, expectedRevision: baselineRevision, storeID: storeID)
            return ""
        }
    }

    func regenerateTokenAsync(keychainBackend overrideBackend: (any KeychainBackend)? = nil) async throws -> String {
        let store = tokenStore(for: overrideBackend)
        let storeID = ObjectIdentifier(store)
        let sameStore = tokenStoreID == storeID
        let baselineRevision = sameStore ? tokenRevision : 0
        tokenOpSequence &+= 1
        let opSeq = tokenOpSequence
        if !sameStore {
            tokenStoreID = storeID
            tokenRevision = 0
            tokenUnverified = false
            unverifiedOpSequence = 0
        }
        updateTokenSnapshot(
            TokenSnapshot(
                value: sameStore ? tokenSnapshot.value : "",
                isLoaded: sameStore ? tokenSnapshot.isLoaded : false,
                isRefreshing: true,
                canCopy: false,
                error: nil
            )
        )
        let result = await store.rotateToken(
            for: KeychainAccounts.mcp,
            generate: Self.makeRandomTokenOffMain
        )
        switch result {
        case .success(let resolved):
            if opSeq >= unverifiedOpSequence {
                tokenUnverified = false
            }
            if serverEnabled && requireAuth {
                tokenStoreID = storeID
                tokenRevision = max(tokenRevision, resolved.revision)
                updateTokenSnapshot(
                    TokenSnapshot(
                        value: resolved.value,
                        isLoaded: true,
                        isRefreshing: true,
                        canCopy: false,
                        error: "Restarting MCP server to apply the new token…"
                    )
                )
                restartToApplyToken(operation: opSeq, keychainBackend: overrideBackend)
            } else {
                publishTokenSuccess(resolved.value, revision: resolved.revision, storeID: storeID)
                restartIfEnabled(keychainBackend: overrideBackend)
            }
            return resolved.value
        case .failure(let error):
            if error == .writeUnverified {
                tokenUnverified = true
                unverifiedOpSequence = max(unverifiedOpSequence, opSeq)
                publishTokenFailure(
                    "The authentication token could not be verified in the Keychain. Copy is unavailable until it matches the server.",
                    expectedRevision: baselineRevision,
                    storeID: storeID
                )
            } else {
                publishTokenFailure(error.localizedDescription, expectedRevision: baselineRevision, storeID: storeID)
            }
            throw error
        }
    }

    private nonisolated static func makeRandomTokenOffMain() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw KeySecretTokenError.generationFailed
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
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

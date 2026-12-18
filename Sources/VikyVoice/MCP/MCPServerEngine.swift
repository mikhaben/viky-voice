import Foundation
import MCP

/// Owns the SDK `Server` + `StatelessHTTPServerTransport` pair and the re-initialization strategy.
///
/// The SDK `Server` keeps a single global `isInitialized` and rejects a second `initialize`
/// unconditionally — `Configuration.strict` only governs whether *non*-initialize requests are
/// allowed before init, not re-init, so the non-strict configuration does **not** tolerate a
/// reconnecting client. The chosen strategy is therefore: detect an `initialize` request in the
/// handler path and, if the server has already been initialized once, tear it down and build a
/// fresh `Server` + transport before forwarding — so a reconnecting or second client always works.
/// This drops any concurrent other client (single-client v1 semantics, documented in the pane).
///
/// Factored out of `MCPServerController` so the integration test can exercise the real listener +
/// server + re-init on an ephemeral port without touching the singleton, the token store, or UserDefaults.
@MainActor
final class MCPServerEngine {
    private let registry: MCPToolRegistry
    private let pipeline: any HTTPRequestValidationPipeline
    private let name: String
    private let version: String
    /// Live source of the user's response instructions. Read at build time for the server-level
    /// `instructions` (fixed until the next rebuild) and per request for the tool descriptions.
    private let instructionsProvider: @Sendable () -> String

    private var server: Server?
    private var transport: StatelessHTTPServerTransport?
    /// Whether an `initialize` has already been handled — the trigger for the rebuild path.
    private var hasInitialized = false
    /// Outstanding `transport.handleRequest` calls. A rebuild drains this (bounded) before stopping
    /// the existing server, so a second client's `initialize` can't tear the transport out from under
    /// a first client's in-flight request.
    private var inFlightRequests = 0
    /// Serializes server (re)builds so two concurrent `initialize` requests can't interleave their
    /// rebuilds across awaits and orphan a started server (the chained-lifecycle idiom
    /// `MCPServerController` uses for `setEnabled`).
    private let buildQueue = SerialTaskQueue()
    /// Upper bound on how long a rebuild waits for in-flight requests to drain — a hung request must
    /// not wedge rebuilds forever.
    private static let drainTimeout: Duration = .seconds(3)

    /// The `clientInfo.name` from the most recent `initialize`, for approval-dialog labeling
    /// (Part 3). Best-effort: stateless HTTP has no per-call client identity.
    private(set) var lastClientName: String?

    /// Set by the owning controller: called before a reconnect rebuild tears down the transport,
    /// so any destructive approval parked against that transport resolves as denied.
    var onRebuild: (@MainActor () -> Void)?
    /// Set by the owning controller: called on `MainActor` when a rebuild's `server.start` throws,
    /// so a failed rebuild surfaces as an `.error` status instead of silently 503ing every request
    /// while the pane still says "Running".
    var onBuildFailure: (@MainActor (String) -> Void)?

    /// Whether a server + transport are currently built and serving — the controller checks this
    /// after `start()` so an engine that failed to build doesn't get a listener bound in front of it.
    var isReady: Bool { transport != nil }

    init(
        registry: MCPToolRegistry,
        pipeline: any HTTPRequestValidationPipeline,
        name: String,
        version: String,
        instructionsProvider: @escaping @Sendable () -> String
    ) {
        self.registry = registry
        self.pipeline = pipeline
        self.name = name
        self.version = version
        self.instructionsProvider = instructionsProvider
    }

    /// Builds and starts the initial server + transport.
    func start() async {
        await rebuild()
    }

    /// Stops the server (which disconnects and terminates the transport) and clears state.
    func stop() async {
        // Let any in-flight rebuild finish first so it can't resurrect the server after we clear it.
        await buildQueue.run {}
        if let server {
            await server.stop()
        }
        server = nil
        transport = nil
        hasInitialized = false
    }

    /// The listener's per-request entry point. Rebuilds on a repeat `initialize`, then forwards to
    /// the current transport. The gate (`MCPRequestGate`) has already run in the listener.
    func handle(_ request: HTTPRequest) async -> HTTPResponse {
        // Run the SDK validation pipeline explicitly *before* the initialize sniff, client-name
        // recording, or any rebuild — otherwise an unauthenticated or evil-Origin `initialize`
        // would rebuild the server and overwrite `lastClientName` before the transport ever gets to
        // reject it. The transport re-runs the same pipeline internally, which is harmless.
        let metadata = requestMetadata(from: request.body)
        let isInit = metadata.method == "initialize"
        let method = metadata.method ?? "unknown"
        Log.event(
            .mcp, .info,
            "mcp.request method=\(method) bodyBytes=\(request.body?.count ?? 0) initialize=\(isInit)")
        let context = HTTPValidationContext(
            httpMethod: request.method.uppercased(),
            sessionID: nil,
            isInitializationRequest: isInit)
        if let rejection = pipeline.validate(request, context: context) {
            Log.event(
                .mcp, .notice,
                "mcp.request.rejected reason=validation method=\(method) status=\(rejection.statusCode)")
            return rejection
        }

        if isInit {
            lastClientName = metadata.clientName ?? lastClientName
            if hasInitialized {
                Log.event(.mcp, .notice, "mcp.engine.rebuild reason=reconnect")
                await rebuild()  // reconnecting/second client — fresh server accepts the initialize
            }
            hasInitialized = true
        }
        // Capture the transport into a local so a concurrent rebuild swapping `self.transport`
        // during the `await` below can't redirect this request mid-flight.
        guard let transport else {
            return .error(statusCode: 503, .internalError("MCP server is not running"))
        }
        inFlightRequests += 1
        defer { inFlightRequests -= 1 }
        return await transport.handleRequest(request)
    }

    // MARK: - Server lifecycle

    /// Serializes (re)builds through `buildQueue`: a second concurrent rebuild waits for the first to
    /// finish, so `buildServer`'s "stop the existing server, then build a fresh one" sequence can
    /// never interleave and leave a started server orphaned. `[weak self]` mirrors the previous
    /// chained task so a rebuild queued after the engine is gone drops instead of resurrecting it.
    private func rebuild() async {
        await buildQueue.run { [weak self] in
            await self?.buildServer()
        }
    }

    private func buildServer() async {
        if let existing = server {
            onRebuild?()
            // Give a first client's in-flight request a bounded chance to finish before this
            // (second-client) initialize stops the server out from under it.
            await drainInFlightRequests()
            // Close admission before `stop()`'s suspension: a request arriving mid-teardown must see a
            // nil transport and 503, not admit onto the transport being stopped. `handle` reads
            // `self.transport` on this same actor, so nil-ing it here is immediately visible.
            transport = nil
            server = nil
            await existing.stop()
        }
        server = nil
        transport = nil

        let transport = StatelessHTTPServerTransport(validationPipeline: pipeline)
        let server = Server(
            name: name,
            version: version,
            instructions: instructionsProvider(),
            capabilities: .init(tools: .init(listChanged: false))
        )

        await server.withMethodHandler(ListTools.self) { [weak self] _ in
            guard let self else { return ListTools.Result(tools: []) }
            return await self.toolListing()
        }
        await server.withMethodHandler(CallTool.self) { [weak self] params in
            guard let self else {
                return CallTool.Result(
                    content: [.text(text: "MCP server stopped", annotations: nil, _meta: nil)],
                    isError: true
                )
            }
            return await self.callTool(params)
        }

        do {
            try await server.start(transport: transport)
            self.server = server
            self.transport = transport
            Log.event(.mcp, .info, "mcp.engine.build outcome=ok")
        } catch {
            // A fresh transport shouldn't fail to start, but if it does, leaving both nil would make
            // `handle` silently 503 while the pane still says "Running" — surface it to the controller.
            self.server = nil
            self.transport = nil
            Log.event(
                .mcp, .error,
                "mcp.engine.build outcome=failed error=\(LogRedact.message(error.localizedDescription))")
            onBuildFailure?("MCP engine failed to restart: \(error.localizedDescription)")
        }
    }

    /// Bounded wait for outstanding `transport.handleRequest` calls to finish. Polls the main-actor
    /// counter — each `await` is a suspension point where an in-flight request can complete and
    /// decrement it — and gives up after `drainTimeout` so a hung request can't wedge the rebuild.
    private func drainInFlightRequests() async {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: Self.drainTimeout)
        while inFlightRequests > 0, clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
            // A cancelled teardown must not keep polling the full drain window.
            guard !Task.isCancelled else { return }
        }
    }

    // MARK: - Handler bodies (@MainActor)

    private func toolListing() -> ListTools.Result {
        ListTools.Result(tools: registry.listing(instructions: instructionsProvider()))
    }

    private func callTool(_ params: CallTool.Parameters) async -> CallTool.Result {
        do {
            return try await registry.call(name: params.name, args: params.arguments ?? [:])
        } catch {
            return CallTool.Result(
                content: [.text(text: error.localizedDescription, annotations: nil, _meta: nil)],
                isError: true
            )
        }
    }

    // MARK: - Request metadata

    private struct RequestMetadata {
        let method: String?
        let clientName: String?
    }

    private func requestMetadata(from body: Data?) -> RequestMetadata {
        guard let body,
            let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
        else { return RequestMetadata(method: nil, clientName: nil) }
        let params = json["params"] as? [String: Any]
        let clientInfo = params?["clientInfo"] as? [String: Any]
        return RequestMetadata(
            method: json["method"] as? String,
            clientName: clientInfo?["name"] as? String)
    }
}

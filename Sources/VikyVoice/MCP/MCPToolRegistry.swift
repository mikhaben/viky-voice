import Foundation
import MCP

/// Which pane toggle governs a tool. `voice` is always on while the server runs; the others are
/// gated by their `SettingsKeys.mcpTools*` UserDefaults flags (default off).
enum MCPToolGroup {
    case voice, settings, transformations, recordings, meetings, snippets, dictation
}

/// The blast radius of a tool, mirrored into the MCP `Tool.Annotations` hints and used by the
/// approval gate (Part 3): `destructive` tools route through app-side Accept/Reject.
enum MCPToolTier {
    case read, write, destructive
}

struct MCPPreparedAction {
    let summary: String
    let gather: @MainActor () async -> Void
    let run: @MainActor () async throws -> CallTool.Result

    init(
        summary: String,
        run: @escaping @MainActor () async throws -> CallTool.Result
    ) {
        self.summary = summary
        self.gather = {}
        self.run = run
    }

    private init(
        summary: String,
        gather: @escaping @MainActor () async -> Void,
        run: @escaping @MainActor () async throws -> CallTool.Result
    ) {
        self.summary = summary
        self.gather = gather
        self.run = run
    }

    @MainActor
    static func staged<Gathered>(
        summary: String,
        gather: @escaping @MainActor () async -> Gathered,
        commit: @escaping @MainActor (Gathered) async throws -> CallTool.Result
    ) -> MCPPreparedAction {
        var gathered: Gathered?
        return MCPPreparedAction(
            summary: summary,
            gather: { gathered = await gather() },
            run: {
                guard let value = gathered else {
                    return CallTool.Result(
                        content: [
                            .text(
                                text: "Internal error: action was not prepared.",
                                annotations: nil, _meta: nil)
                        ],
                        isError: true)
                }
                return try await commit(value)
            })
    }
}

/// One registrable tool. `describe` composes the live description (the user's response instructions
/// are threaded in), and `run` executes the call. Both stay on `@MainActor` with the registry — the
/// closures never cross an actor boundary, so they don't need to be `Sendable`.
struct MCPTool {
    let name: String
    let group: MCPToolGroup
    let tier: MCPToolTier
    let annotations: Tool.Annotations
    let inputSchema: Value
    let describe: @MainActor (_ responseInstructions: String) -> String
    /// Human-readable phrase for the write-approval gate (e.g. "set transcription provider to
    /// OpenAI"). Async so a target-dependent summary (a recording's date, a preset's name) can read
    /// the store. `nil` for read tools and for `speak`, the sole write the gate exempts.
    let approvalSummary: (@MainActor (_ args: [String: Value]) async -> String)?
    /// Whether this write goes through the approval gate. True for every write but the handful that
    /// only ever give control back to the user — `release_dictation` ends the dictation route, and
    /// having to approve hanging up would be a prompt for doing less.
    let gated: Bool
    let prepare: (@MainActor (_ args: [String: Value]) async -> MCPPreparedAction)?
    let run: @MainActor (_ args: [String: Value]) async throws -> CallTool.Result

    init(
        name: String, group: MCPToolGroup, tier: MCPToolTier, annotations: Tool.Annotations,
        inputSchema: Value, describe: @escaping @MainActor (_ responseInstructions: String) -> String,
        approvalSummary: (@MainActor (_ args: [String: Value]) async -> String)? = nil,
        gated: Bool = true,
        run: @escaping @MainActor (_ args: [String: Value]) async throws -> CallTool.Result
    ) {
        self.name = name
        self.group = group
        self.tier = tier
        self.annotations = annotations
        self.inputSchema = inputSchema
        self.describe = describe
        self.approvalSummary = approvalSummary
        self.gated = gated
        self.prepare = nil
        self.run = run
    }

    init(
        name: String, group: MCPToolGroup, tier: MCPToolTier, annotations: Tool.Annotations,
        inputSchema: Value, describe: @escaping @MainActor (_ responseInstructions: String) -> String,
        prepare: @escaping @MainActor (_ args: [String: Value]) async -> MCPPreparedAction
    ) {
        self.name = name
        self.group = group
        self.tier = tier
        self.annotations = annotations
        self.inputSchema = inputSchema
        self.describe = describe
        self.approvalSummary = nil
        self.gated = true
        self.prepare = prepare
        self.run = { args in
            let prepared = await prepare(args)
            await prepared.gather()
            return try await prepared.run()
        }
    }
}

/// The seam between the MCP server core (Part 2) and the tool catalog (Part 3): a flat table of
/// `MCPTool`s that produces the `tools/list` payload and dispatches `tools/call`, gating both on the
/// per-group pane toggles. Part 3 replaces the placeholder table with the real one; the machinery
/// here stays generic.
@MainActor
final class MCPToolRegistry {
    private let tools: [MCPTool]
    /// The defaults the group gate reads. `.standard` in production; tests inject a private suite so
    /// toggling a group flag never races another parallel test through the shared standard defaults.
    private let defaults: UserDefaults
    /// The write-approval seam. Production wires `MCPServerController.requestApprovalOutcome`; the
    /// default denies, so a registry built without wiring approval can never silently apply a write.
    private let requestApproval: @MainActor (_ summary: String) async -> MCPApprovalOutcome
    /// Whether an approval is already parked. Checked BEFORE a gated tool's `approvalSummary` runs,
    /// so a concurrent destructive call is turned away without side effects — an approval summary
    /// may capture state for its `run` (e.g. `delete_recordings` freezes the resolved id set), and
    /// letting a doomed-to-`.busy` call compute one could clobber the parked call's capture.
    private let isApprovalPending: @MainActor () -> Bool
    private let requestDestructiveApproval: (@MainActor (_ summary: String) async -> MCPApprovalOutcome)?
    private let isDictationAdmissionCurrent: @MainActor () -> Bool

    init(
        tools: [MCPTool], defaults: UserDefaults = .standard,
        requestApproval: @escaping @MainActor (_ summary: String) async -> MCPApprovalOutcome = { _ in .denied },
        isApprovalPending: @escaping @MainActor () -> Bool = { false },
        requestDestructiveApproval: (@MainActor (_ summary: String) async -> MCPApprovalOutcome)? = nil,
        isDictationAdmissionCurrent: @escaping @MainActor () -> Bool = { true }
    ) {
        self.tools = tools
        self.defaults = defaults
        self.requestApproval = requestApproval
        self.isApprovalPending = isApprovalPending
        self.requestDestructiveApproval = requestDestructiveApproval
        self.isDictationAdmissionCurrent = isDictationAdmissionCurrent
    }

    /// The default registry for Part 2: a single `ping` health-check tool, kept for the integration
    /// test that drives the real listener without an `AppState`. Production wires `live(...)` instead.
    static func placeholder() -> MCPToolRegistry {
        MCPToolRegistry(tools: [Self.ping])
    }

    /// The production catalog: the full voice/settings/transformations/recordings/snippets tool table,
    /// bound to the app's state and the destructive-tool approval gate.
    static func live(
        appState: AppState?,
        requestApproval: @escaping @MainActor (_ summary: String) async -> MCPApprovalOutcome,
        defaults: UserDefaults = .standard,
        isApprovalPending: @escaping @MainActor () -> Bool = { false },
        requestDestructiveApproval: (@MainActor (_ summary: String) async -> MCPApprovalOutcome)? = nil,
        router: DictationRouter = .shared,
        isDictationAdmissionCurrent: @escaping @MainActor () -> Bool = { true },
        hasAPIKey: (@MainActor (_ account: String) async -> Bool)? = nil,
        onMeetingConsentRequired: (@MainActor () -> Void)? = nil,
        applyAppearance: (@MainActor (_ mode: AppearanceMode?, _ styleChanged: Bool) -> Void)? = nil
    ) -> MCPToolRegistry {
        MCPToolRegistry(
            tools: MCPToolCatalog.tools(
                appState: appState,
                defaults: defaults,
                router: router,
                hasAPIKey: hasAPIKey,
                onMeetingConsentRequired: onMeetingConsentRequired,
                applyAppearance: applyAppearance),
            defaults: defaults, requestApproval: requestApproval, isApprovalPending: isApprovalPending,
            requestDestructiveApproval: requestDestructiveApproval,
            isDictationAdmissionCurrent: isDictationAdmissionCurrent)
    }

    /// The `tools/list` payload, filtered to enabled groups with descriptions composed live so an
    /// edit to the response instructions or a group toggle shows up on the next listing — no restart.
    func listing(instructions: String) -> [Tool] {
        tools.filter { isEnabled($0.group) }.map { tool in
            Tool(
                name: tool.name,
                description: tool.describe(instructions),
                inputSchema: tool.inputSchema,
                annotations: tool.annotations
            )
        }
    }

    /// Dispatches a `tools/call`. Re-checks the group gate here because clients cache the tool list
    /// and may call a tool whose group was toggled off since — unknown or disabled tools are rejected.
    func call(name: String, args: [String: Value]) async throws -> CallTool.Result {
        guard let tool = tools.first(where: { $0.name == name }) else {
            Log.event(.mcp, .notice, "mcp.tool.start name=\(name) outcome=unknownTool")
            throw MCPError.methodNotFound("Unknown tool: \(name)")
        }
        guard isEnabled(tool.group) else {
            Log.event(.mcp, .notice, "mcp.tool.start name=\(name) group=\(tool.group) outcome=disabled")
            throw MCPError.invalidRequest("Tool '\(name)' is not enabled")
        }
        let start = Date()
        // Only the argument KEYS are logged (schema field names) — argument VALUES never reach the
        // sink, so a `speak` transcript or a token passed as an arg can't leak here.
        Log.event(
            .mcp, .info,
            "mcp.tool.start name=\(name) group=\(tool.group) tier=\(tool.tier) argKeys=[\(args.keys.sorted().joined(separator: ","))]"
        )
        // Every write/destructive tool routes through the user's approval gate before it can mutate.
        // The always-on voice group (only `speak`) is exempt: it is audible, queued, and the whole
        // point of the connection, so gating it would defeat the purpose. A tool declaring
        // `gated: false` is exempt one tool at a time, which is why widening the voice exemption is
        // not how `release_dictation` gets through. A gated tool re-validates its target inside `run`
        // after this await returns (reentrancy — the store isn't frozen).
        let execute: @MainActor () async throws -> CallTool.Result
        if tool.tier != .read, tool.group != .voice, tool.gated {
            // Turn a concurrent call away before its summary runs (see `isApprovalPending`).
            if isApprovalPending() {
                Log.event(.mcp, .notice, "mcp.tool.end name=\(name) outcome=approvalPending")
                return Self.errorResult("Another approval is pending. Try again once it is resolved.")
            }
            let summary: String
            let gatherAfterApproval: (@MainActor () async -> Void)?
            if let prepare = tool.prepare {
                let prepared = await prepare(args)
                summary = prepared.summary
                gatherAfterApproval = prepared.gather
                execute = prepared.run
            } else {
                summary = (await tool.approvalSummary?(args)) ?? "run \(tool.name)"
                gatherAfterApproval = nil
                execute = { try await tool.run(args) }
            }
            let request = tool.tier == .destructive ? requestDestructiveApproval ?? requestApproval : requestApproval
            switch await request(summary) {
            case .approved:
                if let failure = postApprovalGuard(for: tool) {
                    return failure
                }
                if let gatherAfterApproval {
                    await gatherAfterApproval()
                    if let failure = postApprovalGuard(for: tool) {
                        return failure
                    }
                }
            case .denied:
                Log.event(.mcp, .notice, "mcp.tool.end name=\(name) outcome=denied")
                return Self.errorResult("This action was denied by the user.")
            case .timedOut:
                Log.event(.mcp, .notice, "mcp.tool.end name=\(name) outcome=timedOut")
                return Self.errorResult("Approval timed out.")
            case .busy:
                Log.event(.mcp, .notice, "mcp.tool.end name=\(name) outcome=busy")
                return Self.errorResult("Another approval is pending. Try again once it is resolved.")
            }
        } else {
            execute = { try await tool.run(args) }
        }
        do {
            let result = try await execute()
            Log.event(
                .mcp, .info,
                "mcp.tool.end name=\(name) outcome=\(result.isError == true ? "error" : "ok") latencyMs=\(Log.elapsedMs(since: start))"
            )
            return result
        } catch {
            Log.event(
                .mcp, .error,
                "mcp.tool.end name=\(name) outcome=threw latencyMs=\(Log.elapsedMs(since: start)) error=\(LogRedact.message(error.localizedDescription))"
            )
            throw error
        }
    }

    private func postApprovalGuard(for tool: MCPTool) -> CallTool.Result? {
        if tool.group == .dictation {
            guard isDictationAdmissionCurrent() else {
                return Self.errorResult("The MCP server stopped or restarted while approval was pending.")
            }
            guard isEnabled(.dictation) else {
                return Self.errorResult("Dictation routing was disabled while approval was pending.")
            }
        } else if !isEnabled(tool.group) {
            return Self.errorResult("Tool '\(tool.name)' was disabled while approval was pending.")
        }
        return nil
    }

    private static func errorResult(_ message: String) -> CallTool.Result {
        CallTool.Result(content: [.text(text: message, annotations: nil, _meta: nil)], isError: true)
    }

    /// Group gate. `voice` is unconditionally on with the server; the rest read their pane toggle
    /// via the `object(forKey:) ?? SettingsDefaults` idiom (a bare `bool(forKey:)` would read an
    /// absent key as `false`, which happens to match here but is the wrong idiom to rely on).
    func isEnabled(_ group: MCPToolGroup) -> Bool {
        switch group {
        case .voice:
            return true
        case .settings:
            return defaults.setting(SettingsKeys.mcpToolsSettings, default: SettingsDefaults.mcpToolsSettings)
        case .transformations:
            return defaults.setting(
                SettingsKeys.mcpToolsTransformations, default: SettingsDefaults.mcpToolsTransformations)
        case .recordings:
            return defaults.setting(SettingsKeys.mcpToolsRecordings, default: SettingsDefaults.mcpToolsRecordings)
        case .meetings:
            return defaults.setting(SettingsKeys.mcpToolsMeetings, default: SettingsDefaults.mcpToolsMeetings)
        case .snippets:
            return defaults.setting(SettingsKeys.mcpToolsSnippets, default: SettingsDefaults.mcpToolsSnippets)
        case .dictation:
            return defaults.setting(SettingsKeys.mcpToolsDictation, default: SettingsDefaults.mcpToolsDictation)
        }
    }

    /// Placeholder health-check tool. Group `voice` so it is always listed; Part 3 replaces this
    /// table with the real catalog.
    private static let ping = MCPTool(
        name: "ping",
        group: .voice,
        tier: .read,
        annotations: Tool.Annotations(readOnlyHint: true),
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([:]),
        ]),
        describe: { _ in "Health check: returns \"pong\" to confirm the Viky Voice MCP server is reachable." },
        run: { _ in
            CallTool.Result(content: [.text(text: "pong", annotations: nil, _meta: nil)])
        }
    )
}

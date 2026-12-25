import Foundation
import MCP

// The `snippets` group: list/create/update/delete of trigger-phrase → expansion snippets. The
// trigger-parsing and conflict-message helpers stay private here — MCP-created snippets store
// their triggers through the same parse the UI editor applies.

extension MCPToolCatalog {
    static func listSnippetsTool(appState: AppState?) -> MCPTool {
        MCPTool(
            name: "list_snippets",
            group: .snippets,
            tier: .read,
            annotations: annotations(for: .read),
            inputSchema: ["type": "object", "properties": [:]],
            describe: { _ in "List the saved snippets — trigger phrases that expand to fixed text when dictated." },
            run: { [weak appState] _ in
                await appState?.store.whenLoaded()
                guard let store = appState?.store else { return json([SnippetInfo]()) }
                let infos = store.snippets.map { snippet in
                    SnippetInfo(
                        id: snippet.id.uuidString, triggers: snippet.triggers, expansion: snippet.expansion,
                        enabled: snippet.isEnabled)
                }
                return json(infos)
            }
        )
    }

    static func createSnippetTool(appState: AppState?) -> MCPTool {
        let prepare: @MainActor ([String: Value]) async -> MCPPreparedAction = { [weak appState] args in
            let triggers = parseTriggers(args)
            let summary = triggers.isEmpty ? "create a snippet" : "create the snippet \"\(triggers[0])\""
            let gather: @MainActor () async -> Void = { [weak appState] in await appState?.store.whenLoaded() }
            return MCPPreparedAction.staged(summary: summary, gather: gather) { [weak appState] _ in
                guard !triggers.isEmpty else {
                    return failure("'triggers' must be a non-empty array of non-empty strings.")
                }
                if let problem = triggerSeparatorProblem(triggers) { return failure(problem) }
                // Validate the expansion is non-empty after trimming, but store it verbatim — a snippet
                // with intentional edge whitespace pastes exactly as written.
                guard let expansion = stringArg(args, "expansion"),
                    !expansion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                else {
                    return failure("'expansion' must be a non-empty string.")
                }
                let enabled: Bool
                if let enabledArg = args["enabled"] {
                    guard let parsed = enabledArg.boolValue else {
                        return failure("'enabled' must be a boolean when provided.")
                    }
                    enabled = parsed
                } else {
                    enabled = true
                }

                guard let store = appState?.store else { return failure("App state is unavailable.") }
                let conflicts = Store.snippetTriggerConflicts(triggers, in: store.snippets)
                guard conflicts.isEmpty else { return failure(snippetConflictMessage(conflicts)) }
                let snippet = Snippet(triggers: triggers, expansion: expansion, isEnabled: enabled)
                store.addSnippet(snippet)
                return json(["id": snippet.id.uuidString])
            }
        }
        return MCPTool(
            name: "create_snippet",
            group: .snippets,
            tier: .write,
            annotations: annotations(for: .write),
            inputSchema: [
                "type": "object",
                "properties": [
                    "triggers": [
                        "type": "array", "items": ["type": "string"],
                        "description": "One or more trigger phrases; saying any of them inserts the expansion.",
                    ],
                    "expansion": [
                        "type": "string", "description": "The exact text inserted when a trigger is dictated.",
                    ],
                    "enabled": ["type": "boolean", "description": "Whether the snippet is active; defaults to true."],
                ],
                "required": ["triggers", "expansion"],
            ],
            describe: { _ in "Create a new snippet (trigger phrases → expansion) and return its id." },
            prepare: prepare
        )
    }

    static func updateSnippetTool(appState: AppState?) -> MCPTool {
        let prepare: @MainActor ([String: Value]) async -> MCPPreparedAction = { [weak appState] args in
            let raw = stringArg(args, "id")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            await appState?.store.whenLoaded()
            let frozenOriginal: Snippet? =
                if let uuid = UUID(uuidString: raw), let store = appState?.store {
                    store.snippets.first(where: { $0.id == uuid })
                } else {
                    nil
                }
            let display = frozenOriginal?.triggers.first ?? raw
            let summary = "edit the snippet \"\(display)\""
            let gather: @MainActor () async -> Void = { [weak appState] in await appState?.store.whenLoaded() }
            return MCPPreparedAction.staged(summary: summary, gather: gather) { [weak appState] _ in
                guard !raw.isEmpty else {
                    return failure("'id' must be a non-empty snippet id.")
                }
                // At least one mutable field is required, else the call is a no-op edit.
                let hasTriggers = args["triggers"] != nil
                let hasExpansion = args["expansion"] != nil
                let hasEnabled = args["enabled"] != nil
                guard hasTriggers || hasExpansion || hasEnabled else {
                    return failure("Provide at least one of 'triggers', 'expansion', or 'enabled' to update.")
                }
                guard let store = appState?.store else { return failure("App state is unavailable.") }
                // Re-read after the registry's approval await (reentrancy — the store isn't frozen).
                guard let uuid = UUID(uuidString: raw),
                    var snippet = store.snippets.first(where: { $0.id == uuid })
                else {
                    return failure("No snippet matches '\(raw)'.")
                }
                guard let frozenOriginal, snippetMatches(snippet, frozenOriginal) else {
                    return failure("The snippet changed while approval was pending. Retry the request.")
                }

                if hasTriggers {
                    let triggers = parseTriggers(args)
                    guard !triggers.isEmpty else {
                        return failure("'triggers' must be a non-empty array of non-empty strings when provided.")
                    }
                    if let problem = triggerSeparatorProblem(triggers) { return failure(problem) }
                    let conflicts = Store.snippetTriggerConflicts(
                        triggers, in: store.snippets, excluding: snippet.id)
                    guard conflicts.isEmpty else { return failure(snippetConflictMessage(conflicts)) }
                    snippet.triggers = triggers
                }
                if hasExpansion {
                    guard let expansion = stringArg(args, "expansion"),
                        !expansion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    else {
                        return failure("'expansion' must be a non-empty string when provided.")
                    }
                    snippet.expansion = expansion  // stored verbatim, validated non-empty after trimming
                }
                if hasEnabled {
                    guard let enabled = args["enabled"]?.boolValue else {
                        return failure("'enabled' must be a boolean when provided.")
                    }
                    snippet.isEnabled = enabled
                }

                store.updateSnippet(snippet)
                return json(
                    SnippetInfo(
                        id: snippet.id.uuidString, triggers: snippet.triggers, expansion: snippet.expansion,
                        enabled: snippet.isEnabled))
            }
        }
        return MCPTool(
            name: "update_snippet",
            group: .snippets,
            tier: .write,
            annotations: annotations(for: .write),
            inputSchema: [
                "type": "object",
                "properties": [
                    "id": ["type": "string", "description": "The snippet's id."],
                    "triggers": [
                        "type": "array", "items": ["type": "string"],
                        "description": "New trigger phrases; omit to leave unchanged.",
                    ],
                    "expansion": ["type": "string", "description": "New expansion text; omit to leave unchanged."],
                    "enabled": ["type": "boolean", "description": "New enabled state; omit to leave unchanged."],
                ],
                "required": ["id"],
            ],
            describe: { _ in
                "Edit an existing snippet's fields, located by id. Only the fields you pass change. Returns the updated snippet."
            },
            prepare: prepare
        )
    }

    static func deleteSnippetTool(appState: AppState?) -> MCPTool {
        let prepare: @MainActor ([String: Value]) async -> MCPPreparedAction = { [weak appState] args in
            let raw = stringArg(args, "id")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            await appState?.store.whenLoaded()
            let frozenOriginal: Snippet? =
                if let uuid = UUID(uuidString: raw), let store = appState?.store {
                    store.snippets.first(where: { $0.id == uuid })
                } else {
                    nil
                }
            let display = frozenOriginal?.triggers.first ?? raw
            let summary = "delete the snippet \"\(display)\""
            let gather: @MainActor () async -> Void = { [weak appState] in await appState?.store.whenLoaded() }
            return MCPPreparedAction.staged(summary: summary, gather: gather) { [weak appState] _ in
                guard !raw.isEmpty else {
                    return failure("'id' must be a non-empty snippet id.")
                }
                guard let store = appState?.store else { return failure("App state is unavailable.") }
                // Re-read after the registry's approval await (reentrancy).
                guard let uuid = UUID(uuidString: raw),
                    let snippet = store.snippets.first(where: { $0.id == uuid })
                else {
                    return failure("No snippet matches '\(raw)'.")
                }
                guard let frozenOriginal, snippetMatches(snippet, frozenOriginal) else {
                    return failure("The snippet changed while approval was pending. Retry the request.")
                }
                store.deleteSnippet(snippet)
                return json(["status": "deleted", "id": snippet.id.uuidString])
            }
        }
        return MCPTool(
            name: "delete_snippet",
            group: .snippets,
            tier: .destructive,
            annotations: annotations(for: .destructive),
            inputSchema: [
                "type": "object",
                "properties": [
                    "id": ["type": "string", "description": "The snippet's id."]
                ],
                "required": ["id"],
            ],
            describe: { _ in
                "Permanently delete a snippet, located by id. Requires the user to approve the deletion in the app."
            },
            prepare: prepare
        )
    }

    // MARK: - Snippet helpers

    /// Trimmed, non-empty trigger tokens from a tool's `triggers` array argument — the same parse the
    /// UI editor applies, so an MCP-created snippet stores triggers identically to a UI-created one.
    private static func parseTriggers(_ args: [String: Value]) -> [String] {
        (stringArrayArg(args, "triggers") ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func triggerSeparatorProblem(_ triggers: [String]) -> String? {
        let separators = CharacterSet(charactersIn: ",").union(.newlines)
        guard triggers.contains(where: { $0.rangeOfCharacter(from: separators) != nil }) else { return nil }
        return "Triggers cannot contain commas or line breaks — pass each variant as its own array item."
    }

    private static func snippetConflictMessage(_ conflicts: [String]) -> String {
        "Trigger\(conflicts.count == 1 ? "" : "s") already used by another snippet: \(conflicts.joined(separator: ", "))."
    }

    private static func snippetMatches(_ lhs: Snippet, _ rhs: Snippet) -> Bool {
        lhs.id == rhs.id
            && lhs.triggers == rhs.triggers
            && lhs.expansion == rhs.expansion
            && lhs.isEnabled == rhs.isEnabled
    }
}

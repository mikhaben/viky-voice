import Foundation
import MCP
import Testing

@testable import VikyVoice

/// Records the summaries an approval hook is asked to approve, and the outcome it should return, so a
/// destructive snippet tool's routing through the gate is observable without a real UI.
@MainActor
private final class ApprovalSpy {
    var summaries: [String] = []
    var outcome: MCPApprovalOutcome = .approved

    func approve(_ summary: String) async -> MCPApprovalOutcome {
        summaries.append(summary)
        return outcome
    }
}

@MainActor
@Suite("MCP snippet tools", IsolatedSettings())
struct MCPSnippetToolsTests {
    /// A fresh private defaults suite so group toggles never race another parallel test through the
    /// shared standard defaults.
    private func freshDefaults() -> UserDefaults {
        let suite = UserDefaults(suiteName: "mcp-snippet-tools-\(UUID().uuidString)")
        return suite ?? .standard
    }

    private func liveRegistry(defaults: UserDefaults) -> MCPToolRegistry {
        MCPToolRegistry.live(appState: nil, requestApproval: { _ in .denied }, defaults: defaults)
    }

    @Test("the snippets group is absent from the listing and rejected at call when off")
    func snippetsGroupOffHiddenAndRejected() async {
        let defaults = freshDefaults()  // no group flags set → snippets off (default)
        let registry = liveRegistry(defaults: defaults)

        let names = registry.listing(instructions: "").map(\.name)
        #expect(names.contains("list_snippets") == false)
        #expect(names.contains("create_snippet") == false)
        #expect(names.contains("update_snippet") == false)
        #expect(names.contains("delete_snippet") == false)

        await #expect(throws: MCPError.self) {
            _ = try await registry.call(name: "list_snippets", args: [:])
        }
    }

    @Test("enabling the snippets group lists all four tools")
    func snippetsGroupOnListsAllFour() {
        let defaults = freshDefaults()
        defaults.set(true, forKey: SettingsKeys.mcpToolsSnippets)
        let registry = liveRegistry(defaults: defaults)

        let names = registry.listing(instructions: "").map(\.name)
        #expect(names.contains("list_snippets"))
        #expect(names.contains("create_snippet"))
        #expect(names.contains("update_snippet"))
        #expect(names.contains("delete_snippet"))
        // A group left off stays hidden.
        #expect(names.contains("list_transformations") == false)
    }

    @Test("delete_snippet is annotated destructive while the group's other tools are not")
    func deleteSnippetIsDestructive() throws {
        let defaults = freshDefaults()
        defaults.set(true, forKey: SettingsKeys.mcpToolsSnippets)
        let registry = liveRegistry(defaults: defaults)

        let delete = try #require(registry.listing(instructions: "").first { $0.name == "delete_snippet" })
        #expect(delete.annotations.destructiveHint == true)
        #expect(delete.annotations.readOnlyHint == false)

        let create = try #require(registry.listing(instructions: "").first { $0.name == "create_snippet" })
        #expect(create.annotations.destructiveHint == false)
    }

    @Test("delete_snippet consults the approval gate before running, and a denial short-circuits it")
    func deleteSnippetRoutesThroughApproval() async throws {
        let spy = ApprovalSpy()
        let defaults = freshDefaults()
        defaults.set(true, forKey: SettingsKeys.mcpToolsSnippets)
        let registry = MCPToolRegistry.live(
            appState: nil, requestApproval: { await spy.approve($0) }, defaults: defaults)

        let id = UUID().uuidString
        // Approved (the default): the gate is consulted — its summary recorded — before `run` executes.
        _ = try await registry.call(name: "delete_snippet", args: ["id": .string(id)])
        #expect(spy.summaries.count == 1)
        #expect(spy.summaries.first?.contains("delete the snippet") == true)

        // Denied: the registry short-circuits with an error result instead of running the tool.
        spy.outcome = .denied
        let denied = try await registry.call(name: "delete_snippet", args: ["id": .string(id)])
        #expect(denied.isError == true)
    }

    @Test("a trigger containing a line break is rejected by create and update")
    func multilineTriggersAreRejected() async throws {
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let appState = AppState(store: fixture.store)
        await fixture.store.whenLoaded()
        let defaults = freshDefaults()
        defaults.set(true, forKey: SettingsKeys.mcpToolsSnippets)
        let registry = MCPToolRegistry.live(
            appState: appState, requestApproval: { _ in .approved }, defaults: defaults)

        let created = try await registry.call(
            name: "create_snippet", args: ["triggers": ["my\nsig"], "expansion": "Regards"])
        #expect(created.isError == true)
        #expect(fixture.store.snippets.isEmpty)

        let snippet = Snippet(triggers: ["my sig"], expansion: "Regards")
        fixture.store.addSnippet(snippet)
        let updated = try await registry.call(
            name: "update_snippet", args: ["id": .string(snippet.id.uuidString), "triggers": ["my\nsig"]])
        #expect(updated.isError == true)
        #expect(fixture.store.snippets.first?.triggers == ["my sig"])
    }
}

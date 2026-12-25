import Foundation
import MCP
import Testing

@testable import VikyVoice

@MainActor
@Suite("MCP approval binding")
struct MCPApprovalBindingTests {
    private func waitForRequest(
        _ controller: MCPServerController, after previous: UUID? = nil
    ) async -> MCPApprovalRequest? {
        for _ in 0..<10_000 {
            if let request = controller.pendingApproval, request.id != previous { return request }
            await Task.yield()
        }
        return nil
    }

    @Test("a button held over from request A cannot approve or reject the identical request B")
    func staleButtonsLeaveTheNextRequestWaiting() async throws {
        let controller = MCPServerController(approvalTimeout: .seconds(60))
        async let firstOutcome = controller.requestApprovalOutcome(summary: "delete the recording")
        let first = try #require(await waitForRequest(controller))
        controller.deny(first.id)
        #expect(await firstOutcome == .denied)

        async let secondOutcome = controller.requestApprovalOutcome(summary: "delete the recording")
        let second = try #require(await waitForRequest(controller, after: first.id))
        #expect(second.summary == first.summary)

        controller.approve(first.id)
        #expect(controller.pendingApproval?.id == second.id)
        controller.deny(first.id)
        #expect(controller.pendingApproval?.id == second.id)

        controller.approve(second.id)
        #expect(await secondOutcome == .approved)
    }

    @Test(
        "only a destructive tool asks through the destructive prompt",
        arguments: [(MCPToolTier.write, false), (.destructive, true)])
    func destructiveTierReachesThePrompt(tier: MCPToolTier, expected: Bool) async throws {
        let suite = "mcp-approval-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: SettingsKeys.mcpToolsRecordings)
        var prompts: [Bool] = []
        let tool = MCPTool(
            name: "fixture", group: .recordings, tier: tier, annotations: .init(),
            inputSchema: ["type": "object", "properties": [:]], describe: { _ in "fixture" },
            run: { _ in CallTool.Result(content: []) })
        let registry = MCPToolRegistry(
            tools: [tool], defaults: defaults,
            requestApproval: { _ in
                prompts.append(false)
                return .approved
            },
            requestDestructiveApproval: { _ in
                prompts.append(true)
                return .approved
            })
        _ = try await registry.call(name: "fixture", args: [:])
        #expect(prompts == [expected])
    }
}

import Foundation
import MCP
import Testing

@testable import VikyVoice

/// The destructive-tool approval gate on `MCPServerController`. Each test builds its own controller
/// (a short injected timeout where the timeout path is under test) so nothing shares the singleton or
/// races through parallel execution.
@MainActor
@Suite("MCP approval gate")
struct ApprovalGateTests {
    /// Yields until a request has parked — deterministic on the single-threaded main actor, and not a
    /// sleep: it advances only when the concurrently-started `requestApprovalOutcome` has set `pendingApproval`.
    private func waitUntilPending(_ controller: MCPServerController) async {
        while controller.pendingApproval == nil { await Task.yield() }
    }

    @Test("approve resolves the request as approved, exactly once")
    func approveResolvesApprovedExactlyOnce() async {
        let controller = MCPServerController(approvalTimeout: .seconds(60))
        async let outcome = controller.requestApprovalOutcome(summary: "delete recording")
        await waitUntilPending(controller)
        let request = controller.pendingApproval?.id ?? UUID()

        controller.approve(request)
        let resolved = await outcome
        #expect(resolved == .approved)

        // Later resolves are no-ops; a second continuation resume would trap.
        controller.approve(request)
        controller.denyPending()
        #expect(controller.pendingApproval == nil)
    }

    @Test("deny resolves the request as denied")
    func denyResolvesDenied() async {
        let controller = MCPServerController(approvalTimeout: .seconds(60))
        async let outcome = controller.requestApprovalOutcome(summary: "delete recording")
        await waitUntilPending(controller)

        controller.denyPending()
        let resolved = await outcome
        #expect(resolved == .denied)
        #expect(controller.pendingApproval == nil)
    }

    @Test("a second concurrent request is busy while the first still resolves correctly")
    func secondConcurrentRequestIsBusy() async {
        let controller = MCPServerController(approvalTimeout: .seconds(60))
        async let first = controller.requestApprovalOutcome(summary: "first")
        await waitUntilPending(controller)

        // The gate is occupied, so this returns immediately without disturbing the parked request.
        let second = await controller.requestApprovalOutcome(summary: "second")
        #expect(second == .busy)
        #expect(controller.pendingApproval?.summary == "first")

        controller.approve(controller.pendingApproval?.id ?? UUID())
        let firstResolved = await first
        #expect(firstResolved == .approved)
    }

    @Test("an unanswered request auto-denies after the timeout")
    func timeoutAutoDenies() async {
        let controller = MCPServerController(approvalTimeout: .milliseconds(50))
        let outcome = await controller.requestApprovalOutcome(summary: "delete recording")
        #expect(outcome == .timedOut)
        #expect(controller.pendingApproval == nil)
    }

    @Test("a reconnect rebuild denies a parked approval")
    func rebuildDeniesPending() async {
        let controller = MCPServerController(approvalTimeout: .seconds(60))
        async let outcome = controller.requestApprovalOutcome(summary: "delete recording")
        await waitUntilPending(controller)

        let engine = MCPServerEngine(
            registry: .placeholder(),
            pipeline: StandardValidationPipeline(validators: []),
            name: "test", version: "test", instructionsProvider: { "" })
        engine.onRebuild = { controller.denyPending() }
        await engine.start()
        let body = Data(
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"test","version":"1"}}}"#
                .utf8)
        let request = HTTPRequest(method: "POST", headers: [:], body: body, path: "/mcp")
        _ = await engine.handle(request)
        _ = await engine.handle(request)

        #expect(await outcome == .denied)
        #expect(controller.pendingApproval == nil)
        await engine.stop()
    }

    @Test("shutdown denies and clears a pending request")
    func shutdownDeniesPending() async {
        let controller = MCPServerController(approvalTimeout: .seconds(60))
        async let outcome = controller.requestApprovalOutcome(summary: "delete recording")
        await waitUntilPending(controller)

        await controller.shutdown()
        let resolved = await outcome
        #expect(resolved == .denied)
        #expect(controller.pendingApproval == nil)
    }
}

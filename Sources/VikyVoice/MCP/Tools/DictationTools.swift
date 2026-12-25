import Foundation
import MCP

// The `dictation` group: claim the user's dictation, long-poll for each finished take, hand the
// route back. The three tools are a thin skin over `DictationRouter` — holder, lease, queue, and
// the single parked wait all live there, so these only clamp their arguments and serialize results.

extension MCPToolCatalog {
    @MainActor
    static func claimDictationTool(router: DictationRouter) -> MCPTool {
        MCPTool(
            name: "claim_dictation",
            group: .dictation,
            tier: .write,
            annotations: annotations(for: .write),
            inputSchema: [
                "type": "object",
                "properties": [
                    "lease_seconds": [
                        "type": "integer",
                        "description":
                            "How long the route is held from each poll, in seconds — default \(DictationRouter.leaseDefaultSeconds), clamped to \(DictationRouter.leaseMinimumSeconds)–\(DictationRouter.leaseMaximumSeconds). The route ends on its own once a lease lapses without a next_dictation call.",
                    ]
                ],
            ],
            describe: { _ in
                "Claim the user's dictation: until released or the lease lapses, every dictation the user finishes is returned by next_dictation instead of being pasted. Asks the user for approval. Call next_dictation repeatedly to keep the lease alive."
            },
            prepare: { args in
                let lease = DictationRouter.clampedLease(intArg(args, "lease_seconds"))
                let phrase = leasePhrase(lease)
                let expectedHolderID = router.holder?.id
                let summary: String
                if let holder = router.holder {
                    summary = "take over the dictation route from \(holder.clientLabel) for \(phrase)"
                } else {
                    summary = "route your dictation to itself for \(phrase)"
                }
                return MCPPreparedAction(summary: summary) {
                    guard router.holder?.id == expectedHolderID else {
                        return failure(
                            "The dictation route holder changed while approval was pending. Retry the request.")
                    }
                    let holder = router.claim(
                        clientLabel: MCPServerController.shared.lastClientName ?? "an MCP client",
                        leaseSeconds: lease)
                    return json(
                        ClaimResult(
                            status: "claimed",
                            holderID: holder.id.uuidString,
                            leaseSeconds: lease,
                            expiresAt: holder.expiresAt.ISO8601Format(),
                            pollMaxSeconds: DictationRouter.pollMaximumSeconds))
                }
            }
        )
    }

    /// Tier `.read` although the poll renews the lease: the renewal is a keep-alive on the caller's
    /// own claim, not a change to the user's state, and `readOnlyHint` is what stops an MCP client
    /// prompting the user on every turn of the wait loop.
    @MainActor
    static func nextDictationTool(router: DictationRouter) -> MCPTool {
        MCPTool(
            name: "next_dictation",
            group: .dictation,
            tier: .read,
            annotations: annotations(for: .read),
            inputSchema: [
                "type": "object",
                "properties": [
                    "timeout_seconds": [
                        "type": "integer",
                        "description":
                            "How long to wait for a dictation before returning status timeout — default \(DictationRouter.pollDefaultSeconds), clamped to \(DictationRouter.pollMinimumSeconds)–\(DictationRouter.pollMaximumSeconds).",
                    ]
                ],
            ],
            describe: { _ in
                "Wait for the user's next dictation and return its final text (after the user's transformation preset and snippets). Returns status timeout when nothing arrived within timeout_seconds; call again. Requires claim_dictation. Reply to the user with speak."
            },
            run: { args in
                let timeout = DictationRouter.clampedPoll(intArg(args, "timeout_seconds"))
                switch await router.next(timeoutSeconds: timeout) {
                case .take(let take):
                    return json(NextResult(status: "take", take: take))
                case .timedOut:
                    return json(["status": "timeout"])
                case .notClaimed:
                    return failure("No dictation route is claimed — call claim_dictation first.")
                case .released:
                    return json(["status": "released"])
                case .busy:
                    return failure("Another next_dictation call is already waiting.")
                }
            }
        )
    }

    @MainActor
    static func releaseDictationTool(router: DictationRouter) -> MCPTool {
        MCPTool(
            name: "release_dictation",
            group: .dictation,
            tier: .write,
            annotations: annotations(for: .write),
            inputSchema: ["type": "object", "properties": [:]],
            describe: { _ in "End the dictation route so the user's dictation pastes normally again." },
            // Exempt from the approval gate: this write only hands the user's dictation back to the
            // user, and a client that cannot hang up without a prompt is a client that keeps holding.
            gated: false,
            run: { _ in
                router.release(reason: .released)
                return json(["status": "released"])
            }
        )
    }

    /// The lease as the approval prompt says it. Minutes read naturally at the default and above;
    /// under a minute the figure is spelled in seconds rather than rounded to a "0 minutes" that
    /// would misstate what the user is approving.
    static func leasePhrase(_ seconds: Int) -> String {
        guard seconds >= 60 else { return "\(seconds) seconds" }
        let minutes = Int((Double(seconds) / 60).rounded())
        return minutes == 1 ? "1 minute" : "\(minutes) minutes"
    }
}

/// `claim_dictation`'s result: what the client needs to run its own loop — the holder it can name in
/// a log, the lease it actually got (clamped, which may not be what it asked for), when that lease
/// lapses, and the longest poll `next_dictation` will honor. Keys are camelCase like every other
/// tool result; only the input arguments are snake_case, as they are across the catalog.
struct ClaimResult: Encodable {
    let status: String
    let holderID: String
    let leaseSeconds: Int
    let expiresAt: String
    let pollMaxSeconds: Int
}

/// `next_dictation`'s result when a take arrived. The other outcomes are bare `{"status": …}`
/// objects, so this is the only one that carries a payload.
struct NextResult: Encodable {
    let status: String
    let take: RoutedTake
}

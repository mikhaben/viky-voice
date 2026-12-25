import Foundation
import MCP

// The `recordings` group: list/get/retranscribe/delete over the dictation history. The bulk-delete
// path carries a race-hardened batch (`FrozenRecordingBatch`/`frozenDeletionIDs`) so a recording
// added while the destructive approval is parked is never swept into a delete the user approved
// against a smaller set — that cluster is load-bearing and stays intact.

extension MCPToolCatalog {
    static func listRecordingsTool(appState: AppState?) -> MCPTool {
        MCPTool(
            name: "list_recordings",
            group: .recordings,
            tier: .read,
            annotations: annotations(for: .read),
            inputSchema: [
                "type": "object",
                "properties": [
                    "limit": ["type": "integer", "description": "Maximum recordings to return (default 20)."],
                    "query": [
                        "type": "string",
                        "description": "Case-insensitive filter over transcript and transformed text.",
                    ],
                ],
            ],
            describe: { _ in
                "List recent recordings, newest first, with a short transcript excerpt. Optionally filter by a text query."
            },
            run: { [weak appState] args in
                await appState?.store.whenLoaded()
                guard let store = appState?.store else { return json([RecordingSummary]()) }
                var recordings = store.recordings  // already newest-first
                if let query = stringArg(args, "query")?.trimmingCharacters(in: .whitespacesAndNewlines),
                    !query.isEmpty
                {
                    let needle = query.lowercased()
                    recordings = recordings.filter { entry in
                        entry.transcript.lowercased().contains(needle)
                            || (entry.transformedText?.lowercased().contains(needle) ?? false)
                    }
                }
                let limit = max(0, intArg(args, "limit") ?? 20)
                let summaries = recordings.prefix(limit).map { entry in
                    RecordingSummary(
                        id: entry.id.uuidString, date: entry.date.ISO8601Format(), duration: entry.duration,
                        transcript: String(entry.transcript.prefix(200)), hasError: entry.errorMessage != nil)
                }
                return json(Array(summaries))
            }
        )
    }

    static func getRecordingTool(appState: AppState?) -> MCPTool {
        MCPTool(
            name: "get_recording",
            group: .recordings,
            tier: .read,
            annotations: annotations(for: .read),
            inputSchema: [
                "type": "object",
                "properties": ["id": ["type": "string", "description": "The recording's UUID."]],
                "required": ["id"],
            ],
            describe: { _ in "Return a recording's full transcript, transformed text, error, and metadata." },
            run: { [weak appState] args in
                guard let idRaw = stringArg(args, "id"), let uuid = UUID(uuidString: idRaw) else {
                    return failure("'id' must be a recording UUID.")
                }
                await appState?.store.whenLoaded()
                guard let entry = appState?.store.recordings.first(where: { $0.id == uuid }) else {
                    return failure("No recording with id \(idRaw).")
                }
                return json(
                    RecordingDetail(
                        id: entry.id.uuidString, date: entry.date.ISO8601Format(), duration: entry.duration,
                        provider: entry.provider, model: entry.model, transcript: entry.transcript,
                        transformedText: entry.transformedText, errorMessage: entry.errorMessage))
            }
        )
    }

    static func retranscribeRecordingTool(appState: AppState?) -> MCPTool {
        let prepare: @MainActor ([String: Value]) async -> MCPPreparedAction = { [weak appState] args in
            await appState?.store.whenLoaded()
            let defaults = SettingsPreferences.defaults
            let expectedRoute = STTEngineFactory.retranscriptionRoute(defaults: defaults)
            let summary: String
            if let when = await recordingDatePhrase(appState: appState, args: args) {
                summary = "re-transcribe the recording from \(when)"
            } else {
                summary = "re-transcribe a recording"
            }
            let gather: @MainActor () async -> Void = { [weak appState] in await appState?.store.whenLoaded() }
            return MCPPreparedAction.staged(summary: summary, gather: gather) { [weak appState] _ in
                guard let idRaw = stringArg(args, "id"), let uuid = UUID(uuidString: idRaw) else {
                    return failure("'id' must be a recording UUID.")
                }
                guard let appState else { return failure("App state is unavailable.") }
                let currentRoute = STTEngineFactory.retranscriptionRoute(defaults: defaults)
                guard currentRoute == expectedRoute else {
                    return failure(
                        "Transcription provider, model, or server address changed while approval was pending. Retry the request."
                    )
                }
                let config = appState.dictationConfig(snippets: appState.store.snippets)
                guard STTEngineFactory.retranscriptionRoute(for: config) == expectedRoute else {
                    return failure(
                        "Transcription provider, model, or server address changed while approval was pending. Retry the request."
                    )
                }
                guard appState.store.recordings.contains(where: { $0.id == uuid }) else {
                    return failure("No recording with id \(idRaw).")
                }
                guard !appState.retranscribingIDs.contains(uuid) else {
                    return failure("Recording \(idRaw) is already being retranscribed.")
                }
                // Fire-and-forget: the STT round-trip runs on its own; the tool reports it started.
                Task { await appState.retranscribe(uuid, using: config) }
                return json(["status": "started"])
            }
        }
        return MCPTool(
            name: "retranscribe_recording",
            group: .recordings,
            tier: .write,
            annotations: annotations(for: .write),
            inputSchema: [
                "type": "object",
                "properties": ["id": ["type": "string", "description": "The recording's UUID."]],
                "required": ["id"],
            ],
            describe: { _ in
                "Re-run transcription for a recording against the current provider settings. Returns immediately; transcription continues in the background."
            },
            prepare: prepare
        )
    }

    @MainActor
    static func deleteRecordingsTool(appState: AppState?) -> MCPTool {
        // Carries the ids the approval prompt was built from into `run`, frozen at approval-summary
        // time so a recording added during the park isn't swept in. See `FrozenRecordingBatch`.
        let frozen = FrozenRecordingBatch()
        let prepare: @MainActor ([String: Value]) async -> MCPPreparedAction = { [weak appState] args in
            await appState?.store.whenLoaded()
            let resolvedBatch: RecordingBatch?
            let summary: String
            if let store = appState?.store {
                if case .ok(let batch) = resolveRecordingBatch(args, in: store) {
                    // Freeze the ids the user is approving against — `run` deletes exactly these, so a
                    // recording added while the approval is parked is never swept into the delete.
                    frozen.freeze(args: args, ids: batch.ids)
                    resolvedBatch = batch
                    summary = "delete \(batch.phrase)"
                } else {
                    resolvedBatch = nil
                    summary = "delete recordings"
                }
            } else {
                resolvedBatch = nil
                summary = "delete recordings"
            }
            let gather: @MainActor () async -> Void = { [weak appState] in await appState?.store.whenLoaded() }
            return MCPPreparedAction.staged(summary: summary, gather: gather) { [weak appState] _ in
                // Take the batch frozen when THIS call's approval summary was built, before any
                // await: a recording that landed while the approval was parked (up to 120 s) must
                // not be swept into a delete the user approved against a smaller set. The take is
                // args-matched — a concurrent destructive call's summary overwriting the slot while
                // this one was parked yields nil, never another call's ids.
                let frozenIDs = resolvedBatch?.ids ?? frozen.take(matching: args)
                _ = frozen.take(matching: args)
                guard let store = appState?.store else { return failure("App state is unavailable.") }
                guard let frozenIDs else {
                    // Without a trustworthy frozen batch this tool never deletes: re-resolve only to
                    // surface the validation error the summary hit (bad UUID, no selector); anything
                    // that resolves now was not what the user approved.
                    if case .failure(let message) = resolveRecordingBatch(args, in: store) {
                        return failure(message)
                    }
                    return failure("The recording selection changed while approval was pending. Retry the request.")
                }
                let doomed = frozenDeletionIDs(frozen: frozenIDs, present: Set(store.recordings.map(\.id)))
                let deleted = store.deleteRecordings(ids: doomed)
                return json(DeleteBatchResult(status: "deleted", count: deleted))
            }
        }
        return MCPTool(
            name: "delete_recordings",
            group: .recordings,
            tier: .destructive,
            annotations: annotations(for: .destructive),
            inputSchema: [
                "type": "object",
                "properties": [
                    "ids": [
                        "type": "array", "items": ["type": "string"],
                        "description": "Explicit recording UUIDs to delete.",
                    ],
                    "filter": [
                        "type": "string",
                        "description":
                            "Bulk selector: \"all\" for every recording, or \"errors\" for only failed ones.",
                    ],
                    "query": [
                        "type": "string",
                        "description": "Delete recordings whose transcript or transformed text contains this text.",
                    ],
                ],
            ],
            describe: { _ in
                "Delete recordings — one or many. Pass a single id or a list in `ids`, all recordings (filter \"all\"), only failed ones (filter \"errors\"), or everything matching a text `query`. If more than one selector is given, filter wins, then ids, then query. Deleted recordings go to the Trash when the app's \"Move deleted to Trash\" setting is on (the default) and are removed permanently otherwise. Requires the user to approve the deletion in the app."
            },
            prepare: prepare
        )
    }

    // MARK: - Batch resolution

    /// The recordings a `delete_recordings` call resolves to, plus a human phrase ("all 42 recordings",
    /// "3 recordings that have errors") used both in the approval prompt and the result.
    private struct RecordingBatch {
        let ids: Set<UUID>
        let phrase: String
    }

    private enum RecordingBatchResolution {
        case ok(RecordingBatch)
        case failure(String)
    }

    /// Resolves the batch selector into a concrete id set. Precedence: `filter` (all/errors), then an
    /// explicit `ids` list, then a `query` text match — mirroring the tool description. Empty selectors
    /// error; an empty *result* is allowed (the phrase reports "0 …") so the user still sees what matched.
    @MainActor
    private static func resolveRecordingBatch(_ args: [String: Value], in store: Store) -> RecordingBatchResolution {
        let all = store.recordings
        if let filterRaw = stringArg(args, "filter")?.trimmingCharacters(in: .whitespaces), !filterRaw.isEmpty {
            switch filterRaw.lowercased() {
            case "all":
                let ids = Set(all.map(\.id))
                return .ok(RecordingBatch(ids: ids, phrase: "all \(pluralize(ids.count, "recording"))"))
            case "errors":
                let matched = all.filter { $0.errorMessage != nil }
                let ids = Set(matched.map(\.id))
                let verb = ids.count == 1 ? "has" : "have"
                return .ok(RecordingBatch(ids: ids, phrase: "\(pluralize(ids.count, "recording")) that \(verb) errors"))
            default:
                return .failure("Unknown filter '\(filterRaw)'. Use \"all\" or \"errors\".")
            }
        }
        if let rawIDs = stringArrayArg(args, "ids"), !rawIDs.isEmpty {
            let requested = Set(rawIDs.compactMap { UUID(uuidString: $0) })
            let matched = Set(all.map(\.id)).intersection(requested)
            return .ok(RecordingBatch(ids: matched, phrase: "\(pluralize(matched.count, "selected recording"))"))
        }
        if let query = stringArg(args, "query")?.trimmingCharacters(in: .whitespacesAndNewlines), !query.isEmpty {
            let needle = query.lowercased()
            let matched = all.filter {
                $0.transcript.lowercased().contains(needle)
                    || ($0.transformedText?.lowercased().contains(needle) ?? false)
            }
            let ids = Set(matched.map(\.id))
            return .ok(
                RecordingBatch(
                    ids: ids, phrase: "\(pluralize(ids.count, "recording")) matching \u{201C}\(query)\u{201D}"))
        }
        return .failure("Provide 'ids', a 'filter' (\"all\" or \"errors\"), or a 'query'.")
    }

    private static func pluralize(_ count: Int, _ noun: String) -> String {
        "\(count) \(noun)\(count == 1 ? "" : "s")"
    }

    /// The recording ids `delete_recordings` actually removes: the batch frozen when the approval
    /// summary was built, intersected with the ids still present. Freezing at summary time — before
    /// the up-to-120 s approval park — and intersecting here means a recording that landed during the
    /// park is never swept in (its id isn't in `frozen`, so it survives — growth-safe), while a frozen
    /// id deleted meanwhile is simply skipped (shrink-safe).
    static func frozenDeletionIDs(frozen: Set<UUID>, present: Set<UUID>) -> Set<UUID> {
        frozen.intersection(present)
    }

    /// Carries a `delete_recordings` batch from its approval summary (where the prompt phrase is
    /// built) to its `run` (which performs the delete), so the delete targets exactly the ids the
    /// user was shown rather than a set re-resolved after a dictation completing during the up-to-120 s
    /// approval park has grown the list. Single-slot — `MCPServerController` keeps only one approval
    /// outstanding — but a *second* call's summary still runs (to be told "busy") while the first is
    /// parked and would overwrite the slot, so the slot remembers the args it was frozen for and
    /// `take(matching:)` returns nil rather than another call's ids.
    private final class FrozenRecordingBatch {
        private var slot: (args: [String: Value], ids: Set<UUID>)?
        func freeze(args: [String: Value], ids: Set<UUID>) { slot = (args, ids) }
        /// The frozen ids, only if they were frozen for exactly `args`; always clears the slot.
        func take(matching args: [String: Value]) -> Set<UUID>? {
            defer { slot = nil }
            guard let slot, slot.args == args else { return nil }
            return slot.ids
        }
    }

    /// A short "when" phrase for a recording's approval summary (e.g. "delete the recording from
    /// Jul 17, 2026 at 2:32 PM"), or `nil` when the id is missing/unknown so the caller can use a
    /// generic phrasing.
    @MainActor
    private static func recordingDatePhrase(appState: AppState?, args: [String: Value]) async -> String? {
        guard let idRaw = stringArg(args, "id"), let uuid = UUID(uuidString: idRaw) else { return nil }
        await appState?.store.whenLoaded()
        guard let entry = appState?.store.recordings.first(where: { $0.id == uuid }) else { return nil }
        return entry.date.formatted(date: .abbreviated, time: .shortened)
    }
}

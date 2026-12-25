import Foundation
import MCP
import VikyEngineCore

extension MCPToolCatalog {
    @MainActor
    static func startMeetingTool(
        appState: AppState?,
        onConsentRequired: @escaping @MainActor () -> Void
    ) -> MCPTool {
        MCPTool(
            name: "start_meeting",
            group: .meetings,
            tier: .write,
            annotations: annotations(for: .write),
            inputSchema: ["type": "object", "properties": [:]],
            describe: { _ in
                "Start recording a meeting. Always asks the user for approval and goes through Viky Voice's own recording consent flow when consent has not been confirmed for the current setup."
            },
            prepare: { [weak appState] _ in
                let preparedConfig = appState?.meetingCoordinator.map {
                    MeetingStartConfiguration.current(speakerMemory: $0.speakerStore.memoryEnabled)
                }
                return MCPPreparedAction(summary: "start recording a meeting") { [weak appState] in
                    guard let appState, let coordinator = appState.meetingCoordinator else {
                        return failure("Meetings are unavailable.")
                    }
                    let currentConfig = MeetingStartConfiguration.current(
                        speakerMemory: coordinator.speakerStore.memoryEnabled)
                    if let preparedConfig, currentConfig != preparedConfig {
                        return failure(
                            "Meeting recording settings changed while approval was pending. Retry the request.")
                    }
                    if coordinator.pendingStart != nil {
                        onConsentRequired()
                        return json(
                            MeetingStartResult(
                                status: "consent_required",
                                id: nil,
                                message:
                                    "A meeting recording is waiting for the user to review and accept consent in Viky Voice."
                            ))
                    }
                    if coordinator.isActive {
                        return failure("A meeting is already recording.")
                    }
                    if coordinator.replayingPrimary {
                        return failure("A meeting audio retry is currently running.")
                    }
                    if appState.captureState != .idle || appState.isMeetingCaptureLeased {
                        return failure(
                            "Dictation is currently recording. Finish dictation before starting a meeting.")
                    }
                    guard coordinator.canRequestRecording else {
                        return failure(
                            "A meeting cannot start right now while a previous meeting is still finishing.")
                    }
                    if let error = coordinator.preflightStartError() {
                        return failure(error.localizedDescription)
                    }

                    let startTask = coordinator.start()
                    if coordinator.pendingStart != nil {
                        onConsentRequired()
                        return json(
                            MeetingStartResult(
                                status: "consent_required",
                                id: nil,
                                message:
                                    "Meeting recording did not start yet. Review and accept the recording consent in Viky Voice to start."
                            ))
                    }
                    guard let startTask else {
                        return failure("Meeting recording could not start right now.")
                    }
                    await startTask.value
                    if let entry = coordinator.activeEntry {
                        return json(MeetingStartResult(status: "started", id: entry.id.uuidString, message: nil))
                    }
                    return failure(
                        coordinator.startFailureMessage ?? coordinator.lastError
                            ?? "Meeting recording failed to start.")
                }
            }
        )
    }

    @MainActor
    static func stopMeetingTool(appState: AppState?) -> MCPTool {
        MCPTool(
            name: "stop_meeting",
            group: .meetings,
            tier: .write,
            annotations: annotations(for: .write),
            inputSchema: ["type": "object", "properties": [:]],
            describe: { _ in
                "Stop and save the currently recording meeting."
            },
            prepare: { [weak appState] _ in
                let targetMeetingID = appState?.meetingCoordinator?.activeEntry?.id
                return MCPPreparedAction(summary: "stop recording the current meeting") { [weak appState] in
                    guard let coordinator = appState?.meetingCoordinator else {
                        return failure("Meetings are unavailable.")
                    }
                    guard coordinator.canStop, let entry = coordinator.activeEntry else {
                        return failure("No meeting is currently recording.")
                    }
                    guard let targetMeetingID, entry.id == targetMeetingID else {
                        return failure(
                            "A different meeting is now recording than the one you approved stopping. Retry the request."
                        )
                    }
                    let meetingID = entry.id
                    await coordinator.stop()
                    let saved = coordinator.store.entries.first(where: { $0.id == meetingID })
                    return json(
                        MeetingStopResult(
                            status: "stopped",
                            id: meetingID.uuidString,
                            state: saved?.state.mcpName ?? coordinator.state.mcpName,
                            durationSeconds: saved?.durationSeconds ?? entry.durationSeconds))
                }
            }
        )
    }

    @MainActor
    static func pauseMeetingTool(appState: AppState?) -> MCPTool {
        MCPTool(
            name: "pause_meeting",
            group: .meetings,
            tier: .write,
            annotations: annotations(for: .write),
            inputSchema: [
                "type": "object",
                "properties": [
                    "paused": [
                        "type": "boolean",
                        "description": "Set true to pause, false to resume, or omit to toggle.",
                    ]
                ],
            ],
            describe: { _ in
                "Pause or resume the currently recording meeting. Pass paused: true to pause, false to resume, or omit to toggle."
            },
            prepare: { [weak appState] args in
                let targetMeetingID = appState?.meetingCoordinator?.activeEntry?.id
                let invalidPaused: Bool
                let intendedPaused: Bool
                if let rawPaused = args["paused"] {
                    if let value = rawPaused.boolValue {
                        invalidPaused = false
                        intendedPaused = value
                    } else {
                        invalidPaused = true
                        intendedPaused = true
                    }
                } else {
                    invalidPaused = false
                    intendedPaused = !(appState?.meetingCoordinator?.isRecordingPaused == true)
                }
                let summary = intendedPaused ? "pause the current meeting" : "resume the current meeting"
                return MCPPreparedAction(summary: summary) { [weak appState] in
                    if invalidPaused {
                        return failure("'paused' must be a boolean when provided.")
                    }
                    guard let coordinator = appState?.meetingCoordinator else {
                        return failure("Meetings are unavailable.")
                    }
                    guard coordinator.canControlRecording, let entry = coordinator.activeEntry else {
                        return failure("No active meeting recording can be paused or resumed right now.")
                    }
                    guard let targetMeetingID, entry.id == targetMeetingID else {
                        return failure(
                            "A different meeting is now recording than the one you approved controlling. Retry the request."
                        )
                    }
                    if coordinator.isRecordingPaused != intendedPaused {
                        coordinator.toggleRecordingPause()
                    }
                    return json(
                        MeetingPauseResult(
                            id: entry.id.uuidString,
                            status: coordinator.isRecordingPaused ? "paused" : "recording",
                            isPaused: coordinator.isRecordingPaused,
                            durationSeconds: coordinator.elapsedSeconds))
                }
            }
        )
    }

    @MainActor
    static func summarizeMeetingTool(appState: AppState?) -> MCPTool {
        MCPTool(
            name: "summarize_meeting",
            group: .meetings,
            tier: .write,
            annotations: annotations(for: .write),
            inputSchema: [
                "type": "object",
                "properties": [
                    "id": ["type": "string", "description": "The meeting's UUID."]
                ],
                "required": ["id"],
            ],
            describe: { _ in
                "Generate or regenerate the summary for a saved meeting using its configured summary route. Returns immediately while the summary runs."
            },
            prepare: { [weak appState] args in
                let preparedUUID = stringArg(args, "id").flatMap(UUID.init(uuidString:))
                let preparedEntry = preparedUUID.flatMap { uuid in
                    appState?.meetingCoordinator?.store.entries.first(where: { $0.id == uuid })
                }
                let frozenSummaryRoute = preparedEntry?.processing?.summaryRoute
                let frozenSegments = preparedEntry?.segments
                let summary =
                    preparedEntry.map {
                        "summarize the meeting from \($0.startedAt.formatted(date: .abbreviated, time: .shortened))"
                    } ?? "summarize a meeting"
                return MCPPreparedAction(summary: summary) { [weak appState] in
                    guard let idRaw = stringArg(args, "id"), let uuid = UUID(uuidString: idRaw) else {
                        return failure("'id' must be a meeting UUID.")
                    }
                    guard let appState, let coordinator = appState.meetingCoordinator else {
                        return failure("Meetings are unavailable.")
                    }
                    guard let entry = coordinator.store.entries.first(where: { $0.id == uuid }) else {
                        return failure("No meeting with id \(idRaw).")
                    }
                    guard preparedEntry != nil,
                        entry.processing?.summaryRoute == frozenSummaryRoute,
                        entry.segments == frozenSegments
                    else {
                        return failure("This meeting changed while approval was pending. Retry the request.")
                    }
                    guard entry.processing?.summaryModelID != nil else {
                        return failure(
                            "This meeting was recorded with summaries turned off. Enable Meeting Summary in Settings → Meetings for future meetings."
                        )
                    }
                    guard entry.processing?.summaryRoute != nil else {
                        return failure(
                            "This meeting's saved summary provider is not supported by this version of Viky Voice.")
                    }
                    guard !entry.segments.isEmpty else {
                        return failure("This meeting has no transcript text to summarize.")
                    }
                    guard MeetingSummaryScheduler.transcriptSettled(entry) else {
                        return failure("This meeting's transcript is still processing and cannot be summarized yet.")
                    }
                    guard !coordinator.summaries.isQueued(uuid), !coordinator.summaries.running.contains(uuid) else {
                        return failure("A summary is already running for meeting \(idRaw).")
                    }

                    coordinator.summaries.retry(uuid)
                    return json(["status": "started", "id": uuid.uuidString])
                }
            }
        )
    }

    @MainActor
    static func renameSpeakerTool(appState: AppState?) -> MCPTool {
        MCPTool(
            name: "rename_speaker",
            group: .meetings,
            tier: .write,
            annotations: annotations(for: .write),
            inputSchema: [
                "type": "object",
                "properties": [
                    "speaker_id": [
                        "type": "string",
                        "description": "The speaker id returned by get_meeting.",
                    ],
                    "name": [
                        "type": "string",
                        "description": "New display name for the speaker, or an empty string to clear the custom name.",
                    ],
                ],
                "required": ["speaker_id", "name"],
            ],
            describe: { _ in
                "Rename a meeting speaker using Viky Voice's speaker store, applying the same duplicate-name checks as the app."
            },
            prepare: { [weak appState] args in
                let preparedSpeakerID = stringArg(args, "speaker_id")?.trimmingCharacters(in: .whitespacesAndNewlines)
                let preparedName = stringArg(args, "name")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                var hadSpeaker = false
                var originalName: String?
                if let coordinator = appState?.meetingCoordinator, let preparedSpeakerID, !preparedSpeakerID.isEmpty {
                    try? await coordinator.speakerStore.load()
                    hadSpeaker = speakerExists(id: preparedSpeakerID, coordinator: coordinator)
                    originalName = coordinator.speakerStore.name(for: preparedSpeakerID)
                }
                let summary =
                    preparedName.isEmpty ? "clear a speaker's name" : "rename a speaker to \"\(preparedName)\""
                return MCPPreparedAction.staged(
                    summary: summary,
                    gather: { [weak appState] in
                        if let coordinator = appState?.meetingCoordinator {
                            try? await coordinator.speakerStore.load()
                        }
                    }
                ) { [weak appState] _ in
                    guard let speakerID = preparedSpeakerID, !speakerID.isEmpty else {
                        return failure("'speaker_id' must be a non-empty speaker id from get_meeting.")
                    }
                    guard speakerID != MeetingSpeakerProfile.selfID else {
                        return failure(
                            "Cannot rename 'You' (your own microphone speaker). Pass another speaker's id from get_meeting."
                        )
                    }
                    guard let name = stringArg(args, "name") else {
                        return failure("'name' must be a string (pass an empty string to clear the name).")
                    }
                    guard let coordinator = appState?.meetingCoordinator else {
                        return failure("Meetings are unavailable.")
                    }
                    guard speakerExists(id: speakerID, coordinator: coordinator) else {
                        return failure("Unknown speaker id '\(speakerID)'. Pass a speaker id returned by get_meeting.")
                    }
                    guard hadSpeaker, coordinator.speakerStore.name(for: speakerID) == originalName else {
                        return failure(
                            "Speaker '\(speakerID)' changed while approval was pending. Retry the request.")
                    }
                    do {
                        try await coordinator.speakerStore.rename(id: speakerID, to: name)
                    } catch {
                        return failure(error.localizedDescription)
                    }
                    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    return json(RenameSpeakerResult(speakerId: speakerID, name: trimmed.isEmpty ? nil : trimmed))
                }
            }
        )
    }

    @MainActor
    static func deleteMeetingsTool(appState: AppState?) -> MCPTool {
        MCPTool(
            name: "delete_meetings",
            group: .meetings,
            tier: .destructive,
            annotations: annotations(for: .destructive),
            inputSchema: [
                "type": "object",
                "properties": [
                    "ids": [
                        "type": "array",
                        "items": ["type": "string"],
                        "description": "Explicit meeting UUIDs to delete.",
                    ],
                    "filter": [
                        "type": "string",
                        "description":
                            "Bulk selector: \"all\" for every saved meeting, or \"errors\" for only failed or errored meetings.",
                    ],
                    "query": [
                        "type": "string",
                        "description":
                            "Delete saved meetings whose transcript, speaker names, or summary match this text.",
                    ],
                ],
            ],
            describe: { _ in
                "Delete saved meetings — one or many. Pass explicit ids, filter \"all\" or \"errors\", or a text query. Precedence: filter, then ids, then query. Moves deleted meetings to Trash and always asks the user to approve the exact selection first."
            },
            prepare: { [weak appState] args in
                var frozenIDs: Set<UUID>?
                var frozenFailure: String?
                var summary = "delete meetings"
                if let coordinator = appState?.meetingCoordinator {
                    try? await coordinator.speakerStore.load()
                    switch resolveMeetingBatch(args, coordinator: coordinator) {
                    case .ok(let batch):
                        frozenIDs = batch.ids
                        summary = "delete \(batch.phrase)"
                    case .failure(let message):
                        frozenFailure = message
                    }
                }
                return MCPPreparedAction(summary: summary) { [weak appState] in
                    guard let coordinator = appState?.meetingCoordinator else {
                        return failure("Meetings are unavailable.")
                    }
                    if let frozenFailure {
                        return failure(frozenFailure)
                    }
                    guard let frozenIDs else {
                        if case .failure(let message) = resolveMeetingBatch(args, coordinator: coordinator) {
                            return failure(message)
                        }
                        return failure("The meeting selection changed while approval was pending. Retry the request.")
                    }
                    let activeID = coordinator.isActive ? coordinator.activeEntry?.id : nil
                    let present = Set(coordinator.store.entries.map(\.id).filter { $0 != activeID })
                    let doomed = frozenMeetingDeletionIDs(frozen: frozenIDs, present: present)
                    let targets = coordinator.store.entries.filter { doomed.contains($0.id) }
                    var deleted = 0
                    for entry in targets {
                        do {
                            try await coordinator.deleteMeeting(entry)
                            if coordinator.openMeetingID == entry.id {
                                coordinator.openMeetingID = nil
                            }
                            deleted += 1
                        } catch {
                            return failure(
                                "Deleted \(deleted) of \(targets.count) meetings before an error: \(error.localizedDescription)"
                            )
                        }
                    }
                    return json(DeleteBatchResult(status: "deleted", count: deleted))
                }
            }
        )
    }

    static func frozenMeetingDeletionIDs(frozen: Set<UUID>, present: Set<UUID>) -> Set<UUID> {
        frozen.intersection(present)
    }

    private struct MeetingBatch {
        let ids: Set<UUID>
        let phrase: String
    }

    private enum MeetingBatchResolution {
        case ok(MeetingBatch)
        case failure(String)
    }

    @MainActor
    private static func resolveMeetingBatch(
        _ args: [String: Value], coordinator: MeetingCoordinator
    ) -> MeetingBatchResolution {
        let activeID = coordinator.isActive ? coordinator.activeEntry?.id : nil
        let all = coordinator.store.entries.filter { $0.id != activeID }

        if let rawFilter = args["filter"] {
            guard let filterString = rawFilter.stringValue else {
                return .failure("'filter' must be \"all\" or \"errors\".")
            }
            let trimmed = filterString.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                switch trimmed.lowercased() {
                case "all":
                    let ids = Set(all.map(\.id))
                    return .ok(MeetingBatch(ids: ids, phrase: "all \(meetingPluralize(ids.count, "meeting"))"))
                case "errors":
                    let matched = all.filter { $0.displayedErrorMessage != nil || $0.state == .failed }
                    let ids = Set(matched.map(\.id))
                    let verb = ids.count == 1 ? "has" : "have"
                    return .ok(
                        MeetingBatch(ids: ids, phrase: "\(meetingPluralize(ids.count, "meeting")) that \(verb) errors"))
                default:
                    return .failure("Unknown filter '\(trimmed)'. Use \"all\" or \"errors\".")
                }
            }
        }

        if let rawIDsValue = args["ids"] {
            guard let array = rawIDsValue.arrayValue else {
                return .failure("'ids' must be an array of meeting UUID strings.")
            }
            var parsed: Set<UUID> = []
            for element in array {
                guard let text = element.stringValue, let uuid = UUID(uuidString: text) else {
                    return .failure("Each item in 'ids' must be a valid meeting UUID.")
                }
                if uuid == activeID {
                    return .failure("Cannot delete the meeting that is currently recording. Stop it first.")
                }
                parsed.insert(uuid)
            }
            guard !parsed.isEmpty else {
                return .failure("'ids' must be a non-empty array of meeting UUIDs.")
            }
            let matched = Set(all.map(\.id)).intersection(parsed)
            return .ok(MeetingBatch(ids: matched, phrase: "\(meetingPluralize(matched.count, "selected meeting"))"))
        }

        if let rawQuery = args["query"] {
            guard let text = rawQuery.stringValue else {
                return .failure("'query' must be a string.")
            }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                let names = MeetingUIProjection.speakerNames(coordinator.speakerStore.speakers)
                let matched = all.filter {
                    meetingMatchesQuery(
                        $0, query: trimmed, names: names, summaryLoad: coordinator.store.summaries[$0.id])
                }
                let ids = Set(matched.map(\.id))
                return .ok(
                    MeetingBatch(
                        ids: ids,
                        phrase: "\(meetingPluralize(ids.count, "meeting")) matching \u{201C}\(trimmed)\u{201D}"))
            }
        }

        return .failure("Provide 'ids', a 'filter' (\"all\" or \"errors\"), or a 'query'.")
    }

    private static func meetingPluralize(_ count: Int, _ noun: String) -> String {
        "\(count) \(noun)\(count == 1 ? "" : "s")"
    }

    @MainActor
    private static func speakerExists(id: String, coordinator: MeetingCoordinator) -> Bool {
        if coordinator.speakerStore.speakers.contains(where: { $0.id == id }) { return true }
        if coordinator.liveTranscript.rows.contains(where: { $0.speakerID == id }) { return true }
        return coordinator.store.entries.contains { entry in
            entry.segments.contains { $0.speakerID == id }
        }
    }
}

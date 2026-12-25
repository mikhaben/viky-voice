import Foundation
import MCP
import VikyEngineCore

extension MeetingState {
    var mcpName: String {
        switch self {
        case .idle: "idle"
        case .preparing: "preparing"
        case .recording: "recording"
        case .stopping: "stopping"
        case .transcribing: "transcribing"
        case .completed: "completed"
        case .partial: "partial"
        case .failed: "failed"
        case .cancelled: "cancelled"
        }
    }
}

extension MeetingCoordinatorState {
    var mcpName: String {
        switch self {
        case .idle: "idle"
        case .preparing: "preparing"
        case .recording: "recording"
        case .stopping: "stopping"
        case .transcribing: "transcribing"
        case .completed: "completed"
        case .partial: "partial"
        case .failed: "failed"
        case .cancelled: "cancelled"
        }
    }
}

extension MCPToolCatalog {
    static let defaultMeetingTranscriptPageChars = 12_000
    static let maxMeetingTranscriptPageChars = 50_000

    @MainActor
    static func listMeetingsTool(appState: AppState?) -> MCPTool {
        MCPTool(
            name: "list_meetings",
            group: .meetings,
            tier: .read,
            annotations: annotations(for: .read),
            inputSchema: [
                "type": "object",
                "properties": [
                    "limit": [
                        "type": "integer",
                        "description": "Maximum meetings to return (default 20, non-negative).",
                    ],
                    "query": [
                        "type": "string",
                        "description": "Case-insensitive filter over transcript, speaker names, and summary.",
                    ],
                    "from": [
                        "type": "string",
                        "description":
                            "Inclusive start date or timestamp in ISO 8601 (e.g. 2026-07-17 or 2026-07-17T09:00:00Z).",
                    ],
                    "to": [
                        "type": "string",
                        "description":
                            "Inclusive end date or timestamp in ISO 8601 (e.g. 2026-07-17 or 2026-07-17T18:00:00Z).",
                    ],
                ],
            ],
            describe: { _ in
                "List saved meetings newest first with start time, duration, status, speakers, summary availability, and a short excerpt. Supports limit, text query, and ISO 8601 from/to date filters."
            },
            run: { [weak appState] args in
                let limit: Int
                if let rawLimit = args["limit"] {
                    guard let parsed = rawLimit.intValue, parsed >= 0 else {
                        return failure("'limit' must be a non-negative integer.")
                    }
                    limit = parsed
                } else {
                    limit = 20
                }

                let query: String?
                if let rawQuery = args["query"] {
                    guard let text = rawQuery.stringValue else {
                        return failure("'query' must be a string.")
                    }
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    query = trimmed.isEmpty ? nil : trimmed
                } else {
                    query = nil
                }

                let fromDate: Date?
                if let rawFrom = args["from"] {
                    guard let text = rawFrom.stringValue else {
                        return failure(
                            "'from' must be an ISO 8601 date or timestamp (e.g. 2026-07-17 or 2026-07-17T09:00:00Z).")
                    }
                    guard let parsed = parseMeetingDateBound(text, isEnd: false) else {
                        return failure(
                            "Invalid 'from' date '\(text)'. Use ISO 8601 such as 2026-07-17 or 2026-07-17T09:00:00Z.")
                    }
                    fromDate = parsed
                } else {
                    fromDate = nil
                }

                let toDate: Date?
                if let rawTo = args["to"] {
                    guard let text = rawTo.stringValue else {
                        return failure(
                            "'to' must be an ISO 8601 date or timestamp (e.g. 2026-07-17 or 2026-07-17T18:00:00Z).")
                    }
                    guard let parsed = parseMeetingDateBound(text, isEnd: true) else {
                        return failure(
                            "Invalid 'to' date '\(text)'. Use ISO 8601 such as 2026-07-17 or 2026-07-17T18:00:00Z.")
                    }
                    toDate = parsed
                } else {
                    toDate = nil
                }

                if let fromDate, let toDate, fromDate > toDate {
                    return failure("'from' must be earlier than or equal to 'to'.")
                }

                guard let coordinator = appState?.meetingCoordinator else {
                    return json([MeetingListItem]())
                }
                try? await coordinator.speakerStore.load()
                let names = MeetingUIProjection.speakerNames(coordinator.speakerStore.speakers)
                var entries = coordinator.store.entries.sorted {
                    if $0.startedAt != $1.startedAt { return $0.startedAt > $1.startedAt }
                    return $0.id.uuidString < $1.id.uuidString
                }

                if let fromDate {
                    entries = entries.filter { $0.startedAt >= fromDate }
                }
                if let toDate {
                    entries = entries.filter { $0.startedAt <= toDate }
                }
                if let query {
                    entries = entries.filter {
                        meetingMatchesQuery(
                            $0, query: query, names: names, summaryLoad: coordinator.store.summaries[$0.id])
                    }
                }

                let items = entries.prefix(limit).map { entry in
                    MeetingListItem(
                        id: entry.id.uuidString,
                        startedAt: entry.startedAt.ISO8601Format(),
                        durationSeconds: entry.durationSeconds,
                        status: entry.state.mcpName,
                        speakers: visibleSpeakerLabels(for: entry.segments, names: names),
                        hasSummary: hasReadySummary(coordinator.store.summaries[entry.id]),
                        excerpt: String(MeetingUIProjection.preview(entry, names: names).prefix(200)))
                }
                return json(Array(items))
            }
        )
    }

    @MainActor
    static func getMeetingTool(appState: AppState?) -> MCPTool {
        MCPTool(
            name: "get_meeting",
            group: .meetings,
            tier: .read,
            annotations: annotations(for: .read),
            inputSchema: [
                "type": "object",
                "properties": [
                    "id": ["type": "string", "description": "The meeting's UUID."],
                    "offset": [
                        "type": "integer",
                        "description": "Zero-based transcript segment offset to start reading from (default 0).",
                    ],
                    "limit": [
                        "type": "integer",
                        "description": "Optional maximum number of transcript segments to return in this page.",
                    ],
                    "max_chars": [
                        "type": "integer",
                        "description":
                            "Optional character budget for the transcript page (default \(defaultMeetingTranscriptPageChars), max \(maxMeetingTranscriptPageChars)).",
                    ],
                ],
                "required": ["id"],
            ],
            describe: { _ in
                "Return a meeting's details, summary, speaker list (with ids for rename_speaker), and formatted transcript with speaker names and timestamps. Long transcripts page via offset and nextOffset without silently cutting text."
            },
            run: { [weak appState] args in
                guard let idRaw = stringArg(args, "id"), let uuid = UUID(uuidString: idRaw) else {
                    return failure("'id' must be a meeting UUID.")
                }
                let offset: Int
                if let rawOffset = args["offset"] {
                    guard let parsed = rawOffset.intValue, parsed >= 0 else {
                        return failure("'offset' must be a non-negative integer.")
                    }
                    offset = parsed
                } else {
                    offset = 0
                }
                let segmentLimit: Int?
                if let rawLimit = args["limit"] {
                    guard let parsed = rawLimit.intValue, parsed >= 1 else {
                        return failure("'limit' must be a positive integer.")
                    }
                    segmentLimit = parsed
                } else {
                    segmentLimit = nil
                }
                let maxChars: Int
                if let rawMax = args["max_chars"] {
                    guard let parsed = rawMax.intValue, parsed >= 1, parsed <= maxMeetingTranscriptPageChars else {
                        return failure("'max_chars' must be an integer between 1 and \(maxMeetingTranscriptPageChars).")
                    }
                    maxChars = parsed
                } else {
                    maxChars = defaultMeetingTranscriptPageChars
                }

                guard let coordinator = appState?.meetingCoordinator else {
                    return failure("Meetings are unavailable.")
                }
                guard let entry = coordinator.store.entries.first(where: { $0.id == uuid }) else {
                    return failure("No meeting with id \(idRaw).")
                }
                try? await coordinator.speakerStore.load()
                let names = MeetingUIProjection.speakerNames(coordinator.speakerStore.speakers)
                let ordered = nonEmptyOrderedSegments(entry.segments)
                guard offset <= ordered.count else {
                    return failure(
                        "'offset' (\(offset)) is past the end of the transcript (\(ordered.count) segments).")
                }

                let ordinals = MeetingUIProjection.speakerOrdinalMap(in: ordered)
                let formattedLines = ordered.map { segment in
                    formatTranscriptLine(
                        startSeconds: segment.startSeconds,
                        speaker: MeetingUIProjection.speakerLabel(for: segment, names: names, ordinals: ordinals),
                        text: segment.text.trimmingCharacters(in: .whitespacesAndNewlines))
                }
                let page = sliceTranscriptLines(
                    formattedLines, offset: offset, limit: segmentLimit, maxChars: maxChars)
                let speakers = buildSpeakerInfos(in: ordered, names: names, ordinals: ordinals)
                let summary = buildSummaryInfo(for: entry, coordinator: coordinator)
                let providerName =
                    entry.provider.provider == .catalog
                    ? (entry.provider.speechProviderID ?? entry.provider.provider.rawValue)
                    : entry.provider.provider.rawValue

                return json(
                    MeetingDetailResult(
                        id: entry.id.uuidString,
                        startedAt: entry.startedAt.ISO8601Format(),
                        endedAt: entry.endedAt?.ISO8601Format(),
                        durationSeconds: entry.durationSeconds,
                        status: entry.state.mcpName,
                        provider: providerName,
                        model: entry.provider.model,
                        hasPlaybackAudio: !coordinator.store.playbackURLs(for: entry).isEmpty,
                        errorMessage: entry.displayedErrorMessage,
                        speakers: speakers,
                        summary: summary,
                        transcript: page.text,
                        transcriptOffset: offset,
                        transcriptCount: page.count,
                        transcriptTotal: formattedLines.count,
                        hasMoreTranscript: page.hasMore,
                        nextOffset: page.nextOffset))
            }
        )
    }

    @MainActor
    static func getCurrentMeetingTool(appState: AppState?) -> MCPTool {
        MCPTool(
            name: "get_current_meeting",
            group: .meetings,
            tier: .read,
            annotations: annotations(for: .read),
            inputSchema: [
                "type": "object",
                "properties": [
                    "after": [
                        "type": "integer",
                        "description":
                            "Zero-based line position to read after (pass previous nextPosition; default 0).",
                    ],
                    "max_chars": [
                        "type": "integer",
                        "description":
                            "Optional character budget for the returned transcript slice (default \(defaultMeetingTranscriptPageChars), max \(maxMeetingTranscriptPageChars)).",
                    ],
                ],
            ],
            describe: { _ in
                "Check whether a meeting is currently recording, its elapsed duration, paused and muted state, and the live transcript lines after a given position. If the meeting ended since your last call, reports isRecording false with the ended meetingId and any remaining lines."
            },
            run: { [weak appState] args in
                let after: Int
                if let rawAfter = args["after"] {
                    guard let parsed = rawAfter.intValue, parsed >= 0 else {
                        return failure("'after' must be a non-negative integer.")
                    }
                    after = parsed
                } else {
                    after = 0
                }
                let maxChars: Int
                if let rawMax = args["max_chars"] {
                    guard let parsed = rawMax.intValue, parsed >= 1, parsed <= maxMeetingTranscriptPageChars else {
                        return failure("'max_chars' must be an integer between 1 and \(maxMeetingTranscriptPageChars).")
                    }
                    maxChars = parsed
                } else {
                    maxChars = defaultMeetingTranscriptPageChars
                }

                guard let coordinator = appState?.meetingCoordinator else {
                    return json(
                        CurrentMeetingResult(
                            isRecording: false,
                            isActive: false,
                            state: MeetingCoordinatorState.idle.mcpName,
                            meetingId: nil,
                            durationSeconds: 0,
                            isPaused: false,
                            isMuted: false,
                            transcript: "",
                            preview: nil,
                            nextPosition: 0,
                            totalLines: 0,
                            hasMore: false,
                            transcriptReindexed: false))
                }
                try? await coordinator.speakerStore.load()
                let names = MeetingUIProjection.speakerNames(coordinator.speakerStore.speakers)
                let committedRows = coordinator.liveTranscript.committedRows.filter {
                    !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }
                let showsLabels = coordinator.activeEntry?.effectiveProcessing.speakerLabels ?? true
                let ordinals = MeetingUIProjection.speakerOrdinalMap(inRows: committedRows)
                let formattedLines = committedRows.map { row in
                    let label = MeetingUIProjection.rowLabel(
                        row, showsSpeakerLabels: showsLabels, names: names, ordinals: ordinals)
                    return formatTranscriptLine(
                        startSeconds: row.startSeconds,
                        speaker: label,
                        text: row.text.trimmingCharacters(in: .whitespacesAndNewlines))
                }

                let preview: String?
                if coordinator.isActive {
                    let previewLines = coordinator.liveTranscript.previewRows.compactMap { row -> String? in
                        let trimmed = row.text.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { return nil }
                        let label = MeetingUIProjection.rowLabel(
                            row, showsSpeakerLabels: showsLabels, names: names, ordinals: ordinals)
                        return formatTranscriptLine(startSeconds: row.startSeconds, speaker: label, text: trimmed)
                    }
                    preview = previewLines.isEmpty ? nil : previewLines.joined(separator: "\n")
                } else {
                    preview = nil
                }

                let meetingID = coordinator.activeEntry?.id ?? coordinator.liveMeetingID
                let duration: Double
                if coordinator.isActive {
                    duration = coordinator.elapsedSeconds
                } else if let meetingID,
                    let saved = coordinator.store.entries.first(where: { $0.id == meetingID })
                {
                    duration = saved.durationSeconds
                } else {
                    duration = 0
                }

                let transcriptReindexed = after > formattedLines.count
                let transcriptText: String
                let nextPosition: Int
                let hasMore: Bool
                if transcriptReindexed {
                    transcriptText = ""
                    nextPosition = formattedLines.count
                    hasMore = false
                } else {
                    let page = sliceTranscriptLines(formattedLines, offset: after, limit: nil, maxChars: maxChars)
                    transcriptText = page.text
                    nextPosition = after + page.count
                    hasMore = page.hasMore
                }

                return json(
                    CurrentMeetingResult(
                        isRecording: coordinator.state == .recording,
                        isActive: coordinator.isActive,
                        state: coordinator.state.mcpName,
                        meetingId: meetingID?.uuidString,
                        durationSeconds: duration,
                        isPaused: coordinator.isActive ? coordinator.isRecordingPaused : false,
                        isMuted: coordinator.isActive ? coordinator.isMicrophoneMuted : false,
                        transcript: transcriptText,
                        preview: preview,
                        nextPosition: nextPosition,
                        totalLines: formattedLines.count,
                        hasMore: hasMore,
                        transcriptReindexed: transcriptReindexed))
            }
        )
    }

    private static func parseMeetingDateBound(_ raw: String, isEnd: Bool) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: trimmed) { return date }

        let internet = ISO8601DateFormatter()
        internet.formatOptions = [.withInternetDateTime]
        if let date = internet.date(from: trimmed) { return date }

        let dateOnlyPattern = #"^\d{4}-\d{2}-\d{2}$"#
        if trimmed.range(of: dateOnlyPattern, options: .regularExpression) != nil {
            let dayFormatter = ISO8601DateFormatter()
            dayFormatter.formatOptions = [.withFullDate, .withDashSeparatorInDate]
            dayFormatter.timeZone = TimeZone(secondsFromGMT: 0)
            if let start = dayFormatter.date(from: trimmed) {
                return isEnd ? start.addingTimeInterval(86_399.999) : start
            }
        }
        return nil
    }

    private static func nonEmptyOrderedSegments(_ segments: [MeetingTranscriptSegment]) -> [MeetingTranscriptSegment] {
        segments
            .sorted(by: MeetingTranscriptSegment.isInTranscriptOrder)
            .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private static func formatTranscriptLine(startSeconds: Double, speaker: String, text: String) -> String {
        "[\(MeetingTranscriptFormatter.timestamp(startSeconds))] **\(speaker):** \(text)"
    }

    private struct TranscriptPage {
        let text: String
        let count: Int
        let hasMore: Bool
        let nextOffset: Int?
    }

    private static func sliceTranscriptLines(
        _ lines: [String], offset: Int, limit: Int?, maxChars: Int
    ) -> TranscriptPage {
        var taken: [String] = []
        var totalChars = 0
        var index = offset
        while index < lines.count {
            if let limit, taken.count >= limit { break }
            let line = lines[index]
            let additional = taken.isEmpty ? line.count : line.count + 1
            if !taken.isEmpty, totalChars + additional > maxChars { break }
            taken.append(line)
            totalChars += additional
            index += 1
        }
        let hasMore = index < lines.count
        return TranscriptPage(
            text: taken.joined(separator: "\n"),
            count: taken.count,
            hasMore: hasMore,
            nextOffset: hasMore ? index : nil)
    }

    private static func visibleSpeakerLabels(
        for segments: [MeetingTranscriptSegment], names: [String: String]
    ) -> [String] {
        let ordered = nonEmptyOrderedSegments(segments)
        let ordinals = MeetingUIProjection.speakerOrdinalMap(in: ordered)
        var seen: Set<String> = []
        var labels: [String] = []
        for segment in ordered {
            let label = MeetingUIProjection.speakerLabel(for: segment, names: names, ordinals: ordinals)
            if seen.insert(label).inserted {
                labels.append(label)
            }
        }
        return labels
    }

    private static func buildSpeakerInfos(
        in ordered: [MeetingTranscriptSegment],
        names: [String: String],
        ordinals: [String: Int]
    ) -> [MeetingSpeakerInfo] {
        var seenKeys: Set<String> = []
        var speakers: [MeetingSpeakerInfo] = []
        for segment in ordered {
            let isSelf = segment.source == .microphone || segment.speakerID == MeetingSpeakerProfile.selfID
            let key: String
            if isSelf {
                key = "self"
            } else if let speakerID = segment.speakerID {
                key = "id:\(speakerID)"
            } else {
                key = "unlabelled:system"
            }
            guard seenKeys.insert(key).inserted else { continue }
            let label = MeetingUIProjection.speakerLabel(for: segment, names: names, ordinals: ordinals)
            let canRename = !isSelf && segment.source == .system && segment.speakerID != nil
            let storedName = segment.speakerID.flatMap { names[$0] }
            speakers.append(
                MeetingSpeakerInfo(
                    id: isSelf ? MeetingSpeakerProfile.selfID : segment.speakerID,
                    label: label,
                    name: isSelf ? nil : storedName,
                    isSelf: isSelf,
                    canRename: canRename))
        }
        return speakers
    }

    @MainActor
    private static func buildSummaryInfo(
        for entry: MeetingEntry, coordinator: MeetingCoordinator
    ) -> MeetingSummaryInfo? {
        let load = coordinator.store.summaries[entry.id]
        let display = MeetingSummaryDisplay.resolve(
            entry: entry,
            load: load,
            currentSourceHash: coordinator.summaries.currentSourceHash(for: entry),
            isRunning: coordinator.summaries.running.contains(entry.id),
            saveFailure: coordinator.summaries.saveFailures[entry.id])
        guard let display else { return nil }
        let record: MeetingSummaryRecord? =
            if case .record(let rec) = load { rec } else { nil }
        let existingReady: (text: String, generatedAt: Date)? =
            if case .ready(let text, let generatedAt) = record?.phase { (text, generatedAt) } else { nil }
        switch display {
        case .waitingForTranscript:
            return MeetingSummaryInfo(
                status: "waiting_for_transcript", text: nil, model: entry.processing?.summaryModelID,
                generatedAt: nil, errorMessage: nil)
        case .running:
            return MeetingSummaryInfo(
                status: "running", text: existingReady?.text, model: entry.processing?.summaryModelID,
                generatedAt: existingReady?.generatedAt.ISO8601Format(), errorMessage: nil)
        case .pending:
            return MeetingSummaryInfo(
                status: "pending", text: existingReady?.text, model: entry.processing?.summaryModelID,
                generatedAt: existingReady?.generatedAt.ISO8601Format(), errorMessage: nil)
        case .awaitingModel(let modelID):
            return MeetingSummaryInfo(
                status: "awaiting_model", text: nil, model: modelID, generatedAt: nil, errorMessage: nil)
        case .failed(let message):
            return MeetingSummaryInfo(
                status: "failed", text: nil, model: record?.modelID ?? entry.processing?.summaryModelID,
                generatedAt: nil, errorMessage: message)
        case .ready(let text):
            return MeetingSummaryInfo(
                status: "ready", text: text, model: record?.modelID ?? entry.processing?.summaryModelID,
                generatedAt: existingReady?.generatedAt.ISO8601Format(), errorMessage: nil)
        case .stale:
            return MeetingSummaryInfo(
                status: "stale", text: existingReady?.text, model: record?.modelID ?? entry.processing?.summaryModelID,
                generatedAt: existingReady?.generatedAt.ISO8601Format(), errorMessage: nil)
        case .unreadable:
            return MeetingSummaryInfo(
                status: "unreadable", text: nil, model: entry.processing?.summaryModelID,
                generatedAt: nil, errorMessage: "The saved summary could not be read.")
        }
    }

    private static func hasReadySummary(_ load: MeetingSummaryLoad?) -> Bool {
        guard case .record(let record) = load, case .ready = record.phase else { return false }
        return true
    }

    static func meetingMatchesQuery(
        _ entry: MeetingEntry,
        query: String,
        names: [String: String],
        summaryLoad: MeetingSummaryLoad?
    ) -> Bool {
        let needle = query.lowercased()
        let ordinals = MeetingUIProjection.speakerOrdinalMap(in: entry.segments)
        if entry.segments.contains(where: { segment in
            segment.text.lowercased().contains(needle)
                || MeetingUIProjection.speakerLabel(for: segment, names: names, ordinals: ordinals)
                    .lowercased()
                    .contains(needle)
        }) {
            return true
        }
        if case .record(let record) = summaryLoad, case .ready(let text, _) = record.phase,
            text.lowercased().contains(needle)
        {
            return true
        }
        return false
    }
}

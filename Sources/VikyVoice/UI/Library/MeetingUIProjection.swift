import AppKit
import VikyEngineCore

enum MeetingUIProjection {
    enum Retry: Equatable { case replay, pass }

    static func filtered(
        _ entries: [MeetingEntry], query: String, names: [String: String] = [:]
    ) -> [MeetingEntry] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return entries }
        return entries.filter { entry in
            let ordinals = speakerOrdinalMap(in: entry.segments)
            if entry.segments.contains(where: { segment in
                segment.text.localizedStandardContains(query)
                    || speakerLabel(for: segment, names: names, ordinals: ordinals).localizedStandardContains(query)
            }) {
                return true
            }
            return [
                entry.displayedErrorMessage ?? "", entry.provider.provider.label, entry.provider.model,
                entry.provider.modelLabel, entry.startedAt.formatted(date: .complete, time: .complete),
            ].contains { $0.localizedStandardContains(query) }
        }
    }

    static func preview(_ entry: MeetingEntry, names: [String: String] = [:]) -> String {
        let opening = Array(entry.segments.prefix(3))
        let ordinals = speakerOrdinalMap(in: opening)
        return opening.map {
            "\(speakerLabel(for: $0, names: names, ordinals: ordinals)): \($0.text)"
        }.joined(separator: " ")
    }

    static func speakerLabel(
        for segment: MeetingTranscriptSegment,
        in segments: [MeetingTranscriptSegment],
        names: [String: String]
    ) -> String {
        speakerLabel(
            for: segment,
            names: names,
            ordinals: speakerOrdinalMap(in: segments))
    }

    static func speakerLabel(
        for segment: MeetingTranscriptSegment,
        names: [String: String],
        ordinals: [String: Int]
    ) -> String {
        speakerLabel(source: segment.source, speakerID: segment.speakerID, names: names, ordinals: ordinals)
    }

    static func speakerLabel(
        source: MeetingAudioSource,
        speakerID: String?,
        names: [String: String],
        ordinals: [String: Int]
    ) -> String {
        guard let id = speakerID else {
            return source == .microphone ? "You" : "Others"
        }
        if source == .microphone || id == MeetingSpeakerProfile.selfID { return "You" }
        if let name = names[id], !name.isEmpty { return name }
        return "Person \(ordinals[id] ?? ordinals.count + 1)"
    }

    static func speakerOrdinalMap(in segments: [MeetingTranscriptSegment]) -> [String: Int] {
        speakerOrdinalMap(ids: segments.lazy.map(\.speakerID))
    }

    static func speakerOrdinalMap(inRows rows: [MeetingLiveTranscript.Row]) -> [String: Int] {
        speakerOrdinalMap(ids: rows.lazy.filter { $0.kind == .labelled }.map(\.speakerID))
    }

    private static func speakerOrdinalMap(ids: some Sequence<String?>) -> [String: Int] {
        var ordinals: [String: Int] = [:]
        for candidateID in ids {
            guard let candidateID,
                candidateID != MeetingSpeakerProfile.selfID,
                ordinals[candidateID] == nil
            else { continue }
            ordinals[candidateID] = ordinals.count + 1
        }
        return ordinals
    }

    static func speakerNames(_ speakers: [StoredSpeaker]) -> [String: String] {
        speakers.reduce(into: [String: String]()) { names, speaker in
            if let name = speaker.name { names[speaker.id] = name }
        }
    }

    static func rowLabel(
        _ row: MeetingLiveTranscript.Row,
        showsSpeakerLabels: Bool,
        names: [String: String],
        ordinals: [String: Int]
    ) -> String {
        guard showsSpeakerLabels, row.kind == .labelled else { return row.source == .microphone ? "You" : "Others" }
        return speakerLabel(source: row.source, speakerID: row.speakerID, names: names, ordinals: ordinals)
    }

    static func runStartIDs(
        _ rows: [MeetingLiveTranscript.Row], label: (MeetingLiveTranscript.Row) -> String
    ) -> Set<UUID> {
        var starts: Set<UUID> = []
        var previous: String?
        for row in rows {
            let current = label(row)
            if current != previous { starts.insert(row.id) }
            previous = current
        }
        return starts
    }

    static func liveFooter(_ rows: [MeetingLiveTranscript.Row], wordCount: Int) -> String {
        let settled = rows.filter { $0.kind != .preview }
        let voices = Set(
            settled.compactMap { row -> String? in
                guard row.source == .system, let id = row.speakerID, id != MeetingSpeakerProfile.selfID else {
                    return nil
                }
                return id
            })
        let others = voices.isEmpty && settled.contains { $0.source == .system } ? 1 : voices.count
        let speakers = others + (settled.contains { $0.source == .microphone } ? 1 : 0)
        return "\(speakers) \(speakers == 1 ? "speaker" : "speakers") · "
            + "\(wordCount.formatted()) \(wordCount == 1 ? "word" : "words")"
    }

    static func segments(fromRows rows: [MeetingLiveTranscript.Row]) -> [MeetingTranscriptSegment] {
        rows.filter { $0.kind != .preview }.compactMap {
            MeetingTranscriptSegment(
                id: $0.id, source: $0.source, startSeconds: $0.startSeconds, endSeconds: $0.endSeconds,
                text: $0.text, speakerID: $0.speakerID)
        }
    }

    static func speakerTintIndex(for speakerID: String, paletteCount: Int) -> Int {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in speakerID.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return Int(hash % UInt64(max(1, paletteCount)))
    }

    static func rows(_ segments: [MeetingTranscriptSegment]) -> [MeetingLiveTranscript.Row] {
        segments.map {
            MeetingLiveTranscript.Row(
                id: $0.id, source: $0.source, speakerID: $0.speakerID,
                startSeconds: $0.startSeconds, endSeconds: $0.endSeconds, text: $0.text, kind: .labelled)
        }
    }

    @MainActor static func microphoneLabel(_ selection: AudioDeviceSelection) -> String {
        guard case .device(let id, let modelID) = selection else { return "System Default" }
        let devices =
            RecordingMicrophoneStore.shared.snapshot?.devices
            ?? RecordingMicrophoneCache.cachedSnapshot()?.devices
            ?? []
        if devices.isEmpty {
            RecordingMicrophoneCache.warm()
        }
        let device = devices.first { $0.id == id } ?? devices.first { $0.modelID == modelID }
        return device?.name ?? "System Default"
    }

    private static let metadataDateFormat: Date.FormatStyle = .dateTime.month().day().hour().minute()

    static func metadata(_ entry: MeetingEntry) -> String {
        "\(entry.startedAt.formatted(metadataDateFormat)) · \(entry.provider.modelLabel)"
    }

    static func isProcessing(_ state: MeetingCoordinatorState) -> Bool {
        state == .stopping || state == .transcribing
    }

    static func sourceStatus(_ state: MeetingSourceState?) -> String {
        switch state {
        case .preparing, nil: "Connecting"
        case .waitingForSignal: "Waiting"
        case .active: "Listening"
        case .stopped: "Stopped"
        case .failed(let failure): failure.module == .stt ? "Not transcribing" : "Disconnected"
        }
    }

    static func levelFraction(_ level: Float) -> CGFloat {
        CGFloat(max(0, min(1, (level + 60) / 60)))
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let hours = total / 3600
        let minutesAndSeconds = String(format: "%02d:%02d", total % 3600 / 60, total % 60)
        return hours > 0 ? "\(hours):\(minutesAndSeconds)" : minutesAndSeconds
    }

    static func date(_ entry: MeetingEntry) -> String {
        "\(entry.startedAt.formatted(date: .abbreviated, time: .omitted)) · \(time(entry.startedAt))"
    }

    static func time(_ date: Date) -> String { date.formatted(date: .omitted, time: .shortened) }

    static func rows(
        _ rows: [MeetingLiveTranscript.Row], matching query: String, label: (MeetingLiveTranscript.Row) -> String
    ) -> [MeetingLiveTranscript.Row] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return rows }
        return rows.filter {
            $0.text.localizedStandardContains(query) || label($0).localizedStandardContains(query)
        }
    }

    static func renameID(for row: MeetingLiveTranscript.Row, showsSpeakerLabels: Bool) -> String? {
        guard showsSpeakerLabels, row.kind == .labelled, row.source == .system,
            row.speakerID != MeetingSpeakerProfile.selfID
        else { return nil }
        return row.speakerID
    }

    @MainActor static func copy(_ segments: [MeetingTranscriptSegment], names: [String: String]) {
        guard !segments.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(
            MeetingTranscriptFormatter.markdown(segments, names: names), forType: .string)
    }
}

import Foundation
import Observation
import VikyEngineCore

/// The live meeting transcript both the Meetings pane and the live window render: each lane's raw
/// STT text per 30-second grid window until that window is labelled, then the labelled turns in
/// its place, plus one preview row per lane.
@MainActor @Observable
final class MeetingLiveTranscript {
    enum Kind: Equatable { case labelled, unlabelled, preview }

    struct Row: Identifiable, Equatable {
        let id: UUID
        let source: MeetingAudioSource
        let speakerID: String?
        let startSeconds: Double
        let endSeconds: Double
        let text: String
        let kind: Kind
    }

    private(set) var committedRows: [Row] = []
    private(set) var previewRows: [Row] = []
    private(set) var isEmpty = true
    var rows: [Row] { committedRows + previewRows }
    /// Words in the labelled and unlabelled rows; previews are still changing and are not counted.
    private(set) var wordCount = 0
    /// System-lane speaker ids in first-appearance order.
    private(set) var speakerIDs: [String] = []

    private let projection: MeetingTranscriptProjection
    @ObservationIgnored private var live: MeetingTranscriptProjection.Live?
    @ObservationIgnored private var showsSavedTranscript = false
    @ObservationIgnored private var previews: [MeetingAudioSource: String] = [:]
    @ObservationIgnored private let previewIDs: [MeetingAudioSource: UUID] =
        Dictionary(uniqueKeysWithValues: MeetingAudioSource.allCases.map { ($0, UUID()) })

    init(projection: MeetingTranscriptProjection = .swift) {
        self.projection = projection
    }

    func reset() {
        live = nil
        showsSavedTranscript = false
        previews = [:]
        show([])
    }

    /// Shows a saved transcript: segments with a speaker id as labelled rows, the rest unlabelled.
    func replace(with segments: [MeetingTranscriptSegment]) {
        reset()
        showsSavedTranscript = true
        show(segments.sorted(by: MeetingTranscriptSegment.isInTranscriptOrder))
    }

    func add(raw segment: MeetingTranscriptSegment) throws {
        try update { try $0.addRaw(segment) }
    }

    func add(window: MeetingLabelledWindow) throws {
        try update { try $0.addWindow(window) }
    }

    /// An empty `text` clears that lane's preview.
    func setPreview(_ text: String, for source: MeetingAudioSource) {
        guard !showsSavedTranscript else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard previews[source] != (trimmed.isEmpty ? nil : trimmed) else { return }
        previews[source] = trimmed.isEmpty ? nil : trimmed
        publishPreviews()
    }

    func remap(from: String, to: String) throws {
        try update { try $0.renameSpeaker(from, to) }
    }

    private func update(
        _ change: (MeetingTranscriptProjection.Live) throws -> [MeetingTranscriptSegment]
    ) throws {
        guard !showsSavedTranscript else { return }
        let live = try self.live ?? projection.openLive()
        self.live = live
        show(try change(live))
    }

    private func show(_ segments: [MeetingTranscriptSegment]) {
        let rows = segments.map { segment in
            Row(
                id: segment.id, source: segment.source, speakerID: segment.speakerID,
                startSeconds: segment.startSeconds, endSeconds: segment.endSeconds,
                text: segment.text, kind: segment.speakerID == nil ? .unlabelled : .labelled)
        }
        if rows != committedRows {
            committedRows = rows
            wordCount = rows.reduce(0) { $0 + $1.text.split(whereSeparator: \.isWhitespace).count }
            speakerIDs = rows.reduce(into: []) { ids, row in
                guard row.source == .system, let id = row.speakerID, !ids.contains(id) else { return }
                ids.append(id)
            }
        }
        publishPreviews()
    }

    private func publishPreviews() {
        let end = committedRows.last?.endSeconds ?? 0
        let updated = MeetingAudioSource.allCases.compactMap { source -> Row? in
            guard let text = previews[source], let id = previewIDs[source] else { return nil }
            return Row(
                id: id, source: source, speakerID: nil, startSeconds: end, endSeconds: end, text: text, kind: .preview)
        }
        if updated != previewRows { previewRows = updated }
        updateEmptiness()
    }

    private func updateEmptiness() {
        let empty = committedRows.isEmpty && previewRows.isEmpty
        if empty != isEmpty { isEmpty = empty }
    }
}

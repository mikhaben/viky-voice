import VikyEngineAppleMeeting
import VikyEngineCore

struct MeetingTranscriptProjection: Sendable {
    struct Live {
        let addRaw: (MeetingTranscriptSegment) throws -> [MeetingTranscriptSegment]
        let addWindow: (MeetingLabelledWindow) throws -> [MeetingTranscriptSegment]
        let renameSpeaker: (_ from: String, _ to: String) throws -> [MeetingTranscriptSegment]
    }

    let openLive: @Sendable () throws -> Live
    let mergeSaved: @Sendable (MeetingResult) throws -> MeetingResult

    static let swift = MeetingTranscriptProjection(
        openLive: {
            let transcript = SwiftMeetingTranscript(gridSeconds: MeetingSession.labelGridSeconds)
            return Live(
                addRaw: { transcript.add(raw: $0) }, addWindow: { transcript.add(window: $0) },
                renameSpeaker: { transcript.renameSpeaker(from: $0, to: $1) })
        },
        mergeSaved: { result in
            guard !result.labelledWindows.isEmpty else { return result }
            return MeetingResult(
                state: result.state,
                durationSeconds: result.durationSeconds,
                segments: SwiftMeetingTranscript.merge(
                    raw: result.segments, windows: result.labelledWindows,
                    gridSeconds: MeetingSession.labelGridSeconds),
                sourceFailures: result.sourceFailures,
                archiveContainsFrames: result.archiveContainsFrames,
                laneOutcomes: result.laneOutcomes,
                labelledWindows: result.labelledWindows,
                labellingComplete: result.labellingComplete,
                speakers: result.speakers)
        })
}

final class SwiftMeetingTranscript {
    private struct WindowKey: Hashable {
        let source: MeetingAudioSource
        let index: Int
    }

    private let gridSeconds: Double
    private var raw: [MeetingTranscriptSegment] = []
    private var windows: [MeetingLabelledWindow] = []
    private var renames: [String: String] = [:]

    init(gridSeconds: Double) {
        self.gridSeconds = gridSeconds
    }

    func add(raw segment: MeetingTranscriptSegment) -> [MeetingTranscriptSegment] {
        raw.append(segment)
        return merged()
    }

    func add(window: MeetingLabelledWindow) -> [MeetingTranscriptSegment] {
        windows.append(Self.replacingSegments(of: window, with: window.segments.map { $0.renamed(by: renames) }))
        return merged()
    }

    func renameSpeaker(from: String, to: String) -> [MeetingTranscriptSegment] {
        guard from != to else { return merged() }
        for (old, target) in renames where target == from { renames[old] = to }
        renames[from] = to
        raw = raw.map { $0.renamed(by: [from: to]) }
        windows = windows.map { window in
            Self.replacingSegments(of: window, with: window.segments.map { $0.renamed(by: [from: to]) })
        }
        return merged()
    }

    static func merge(
        raw: [MeetingTranscriptSegment], windows: [MeetingLabelledWindow], gridSeconds: Double
    ) -> [MeetingTranscriptSegment] {
        let labelled = Set(windows.map { WindowKey(source: $0.source, index: $0.index) })
        let unlabelled = raw.filter { segment in
            !labelled.contains(
                WindowKey(
                    source: segment.source, index: windowIndex(segment.startSeconds, gridSeconds: gridSeconds)))
        }
        return (unlabelled + windows.flatMap(\.segments)).sorted(by: MeetingTranscriptSegment.isInTranscriptOrder)
    }

    private func merged() -> [MeetingTranscriptSegment] {
        Self.merge(raw: raw, windows: windows, gridSeconds: gridSeconds)
    }

    private static func windowIndex(_ startSeconds: Double, gridSeconds: Double) -> Int {
        let floatingPointToleranceSeconds = 0.001
        return Int((startSeconds + floatingPointToleranceSeconds) / gridSeconds)
    }

    private static func replacingSegments(
        of window: MeetingLabelledWindow, with segments: [MeetingTranscriptSegment]
    ) -> MeetingLabelledWindow {
        MeetingLabelledWindow(
            source: window.source, index: window.index, startSeconds: window.startSeconds,
            endSeconds: window.endSeconds, segments: segments)
    }
}

extension MeetingTranscriptSegment {
    static func isInTranscriptOrder(_ left: Self, _ right: Self) -> Bool {
        if left.startSeconds != right.startSeconds { return left.startSeconds < right.startSeconds }
        if left.endSeconds != right.endSeconds { return left.endSeconds < right.endSeconds }
        if left.source.rawValue != right.source.rawValue { return left.source.rawValue < right.source.rawValue }
        return left.id.uuidString < right.id.uuidString
    }

    func renamed(by renames: [String: String]) -> Self {
        guard let speakerID, let renamed = renames[speakerID],
            let segment = Self(
                id: id, source: source, startSeconds: startSeconds, endSeconds: endSeconds, text: text,
                speakerID: renamed)
        else { return self }
        return segment
    }
}

import Foundation
import Testing
import VikyEngineCore

@testable import VikyVoice

@MainActor
@Suite("Meeting live transcript")
struct MeetingLiveTranscriptTests {
    @Test("a labelled window replaces that window's raw row in place", arguments: MeetingRuntime.allCases)
    func labelledWindowReplacesRaw(runtime: MeetingRuntime) throws {
        let transcript = MeetingLiveTranscript(projection: runtime.transcripts)
        try transcript.add(raw: raw(.system, 0, 29.5, "raw zero"))
        try transcript.add(raw: raw(.system, 30, 59, "raw one"))
        try transcript.add(
            window: window(
                .system, 0,
                [
                    (0, 12, "first turn", "a"), (12, 30, "second turn", "b"),
                ]))

        #expect(transcript.rows.map(\.text) == ["first turn", "second turn", "raw one"])
        #expect(transcript.rows.map(\.kind) == [.labelled, .labelled, .unlabelled])
        #expect(transcript.speakerIDs == ["a", "b"])
        #expect(transcript.wordCount == 6)
    }

    @Test("a raw segment arriving after its window was labelled stays hidden", arguments: MeetingRuntime.allCases)
    func lateRawStaysHidden(runtime: MeetingRuntime) throws {
        let transcript = MeetingLiveTranscript(projection: runtime.transcripts)
        try transcript.add(window: window(.microphone, 1, [(30, 40, "labelled", MeetingSpeakerProfile.selfID)]))
        try transcript.add(raw: raw(.microphone, 30, 59, "late raw"))

        #expect(transcript.rows.map(\.text) == ["labelled"])
    }

    @Test("an empty labelled window hides its raw row", arguments: MeetingRuntime.allCases)
    func emptyWindowHidesRaw(runtime: MeetingRuntime) throws {
        let transcript = MeetingLiveTranscript(projection: runtime.transcripts)
        try transcript.add(raw: raw(.system, 0, 20, "hallucinated"))
        try transcript.add(window: window(.system, 0, []))

        #expect(transcript.rows.isEmpty)
        #expect(transcript.wordCount == 0)
    }

    @Test(
        "a window is per lane: labelling one lane leaves the other lane's raw text", arguments: MeetingRuntime.allCases)
    func windowsArePerSource(runtime: MeetingRuntime) throws {
        let transcript = MeetingLiveTranscript(projection: runtime.transcripts)
        try transcript.add(raw: raw(.microphone, 0, 20, "mine"))
        try transcript.add(raw: raw(.system, 0, 20, "theirs"))
        try transcript.add(window: window(.system, 0, [(1, 20, "theirs labelled", "a")]))

        #expect(transcript.rows.map(\.text) == ["mine", "theirs labelled"])
    }

    @Test("previews come last and an empty preview clears the lane's row", arguments: MeetingRuntime.allCases)
    func previewsTrailTheBody(runtime: MeetingRuntime) throws {
        let transcript = MeetingLiveTranscript(projection: runtime.transcripts)
        transcript.setPreview("still speaking", for: .system)
        try transcript.add(raw: raw(.microphone, 0, 5, "said"))

        #expect(transcript.rows.map(\.kind) == [.unlabelled, .preview])
        #expect(transcript.wordCount == 1)
        transcript.setPreview("", for: .system)
        #expect(transcript.rows.map(\.kind) == [.unlabelled])
    }

    @Test("a remap rewrites the speaker on every row and on later windows", arguments: MeetingRuntime.allCases)
    func remapRewritesIDs(runtime: MeetingRuntime) throws {
        let transcript = MeetingLiveTranscript(projection: runtime.transcripts)
        try transcript.add(window: window(.system, 0, [(0, 10, "hello", "new-voice")]))
        try transcript.remap(from: "new-voice", to: "stored")
        try transcript.add(window: window(.system, 1, [(30, 40, "again", "new-voice")]))

        #expect(transcript.rows.map(\.speakerID) == ["stored", "stored"])
        #expect(transcript.speakerIDs == ["stored"])
    }

    @Test("reset clears every row", arguments: MeetingRuntime.allCases)
    func resetClears(runtime: MeetingRuntime) throws {
        let transcript = MeetingLiveTranscript(projection: runtime.transcripts)
        try transcript.add(raw: raw(.system, 0, 5, "old"))
        transcript.setPreview("old preview", for: .microphone)
        transcript.reset()

        #expect(transcript.rows.isEmpty)
        #expect(transcript.wordCount == 0)
        try transcript.add(raw: raw(.system, 0, 5, "new"))
        #expect(transcript.rows.map(\.text) == ["new"])
    }

    @Test("live rows and the saved transcript agree on window edges and tied times", arguments: MeetingRuntime.allCases)
    func liveAndSavedAgree(runtime: MeetingRuntime) throws {
        let rawSegments = [
            try raw(.system, 60, 70, "system tie", id: 4),
            try raw(.microphone, 60, 70, "microphone tie, second id", id: 3),
            try raw(.microphone, 60, 70, "microphone tie, first id", id: 2),
            try raw(.system, 60, 65, "shorter", id: 5),
            try raw(.system, 29.998, 29.999, "before the edge", id: 6),
            try raw(.system, 29.9995, 31, "rounding below the edge", id: 7),
            try raw(.system, 30, 31, "on the edge", id: 8),
            try raw(.microphone, 30, 31, "other source", id: 9),
            try raw(.system, 95, 96, "after an unlabelled gap", id: 10),
        ]
        let windows = [try window(.system, 1, [(32, 40, "labelled", "voice")])]
        let expected = [
            "before the edge", "other source", "labelled", "shorter", "microphone tie, first id",
            "microphone tie, second id", "system tie", "after an unlabelled gap",
        ]
        let transcript = MeetingLiveTranscript(projection: runtime.transcripts)
        for segment in rawSegments { try transcript.add(raw: segment) }
        for window in windows { try transcript.add(window: window) }

        let merged = try runtime.transcripts.mergeSaved(
            MeetingResult(
                state: .completed, durationSeconds: 96, segments: rawSegments, labelledWindows: windows,
                labellingComplete: [.system: true]))

        #expect(transcript.rows.map(\.text) == expected)
        #expect(merged.segments.map(\.text) == expected)
        #expect(merged.segments.map(\.id) == transcript.rows.map(\.id))
        #expect(Set(merged.segments.map(\.id)).isSubset(of: Set((rawSegments + windows[0].segments).map(\.id))))
        #expect(merged.labelledWindows == windows)
        #expect(merged.labellingComplete == [.system: true])
        transcript.replace(with: merged.segments)
        #expect(transcript.rows.map(\.text) == expected)
    }

    @Test("an empty labelled window removes saved text that a missing window keeps", arguments: MeetingRuntime.allCases)
    func emptyWindowDiffersFromMissing(runtime: MeetingRuntime) throws {
        let noise = try raw(.system, 0, 20, "hallucinated")
        func saved(_ windows: [MeetingLabelledWindow]) throws -> [MeetingTranscriptSegment] {
            try runtime.transcripts.mergeSaved(
                MeetingResult(state: .completed, durationSeconds: 20, segments: [noise], labelledWindows: windows)
            ).segments
        }

        #expect(try saved([window(.system, 0, [])]).isEmpty)
        #expect(try saved([]) == [noise])
    }

    @Test("a live update after the saved transcript is shown does not repeat its words")
    func savedTranscriptIgnoresLateEvents() throws {
        let transcript = MeetingLiveTranscript()
        let words = try raw(.system, 0, 5, "saved words")
        transcript.replace(with: [words])
        try transcript.add(raw: words)

        #expect(transcript.rows.map(\.text) == ["saved words"])
        transcript.setPreview("late preview", for: .system)
        #expect(transcript.previewRows.isEmpty)
    }

    private func raw(
        _ source: MeetingAudioSource, _ start: Double, _ end: Double, _ text: String, id: UInt8? = nil
    ) throws -> MeetingTranscriptSegment {
        let id = id.map { UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, $0)) } ?? UUID()
        return try #require(
            MeetingTranscriptSegment(id: id, source: source, startSeconds: start, endSeconds: end, text: text))
    }

    private func window(
        _ source: MeetingAudioSource, _ index: Int, _ turns: [(Double, Double, String, String)]
    ) throws -> MeetingLabelledWindow {
        let segments = try turns.map { start, end, text, speaker in
            try #require(
                MeetingTranscriptSegment(
                    source: source, startSeconds: start, endSeconds: end, text: text, speakerID: speaker))
        }
        return MeetingLabelledWindow(
            source: source, index: index, startSeconds: Double(index) * 30,
            endSeconds: Double(index + 1) * 30, segments: segments)
    }
}

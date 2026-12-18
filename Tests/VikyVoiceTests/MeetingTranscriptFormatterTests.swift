import Testing
import VikyEngineCore

@testable import VikyVoice

@Suite("Meeting transcript formatter")
struct MeetingTranscriptFormatterTests {
    @Test("sorts by capture range and source and omits empty text")
    func deterministicOrder() {
        let late = MeetingTranscriptSegment(source: .system, startSeconds: 2, endSeconds: 3, text: "remote")!
        let early = MeetingTranscriptSegment(source: .microphone, startSeconds: 1, endSeconds: 2, text: " local ")!
        let empty = MeetingTranscriptSegment(source: .system, startSeconds: 0, endSeconds: 1, text: " ")
        var input = [late, early]
        if let empty { input.append(empty) }
        #expect(MeetingTranscriptFormatter.markdown(input) == "[00:01] **You:** local\n[00:02] **Others:** remote")
    }

    @Test("long timestamps include hours")
    func longestTimestamp() { #expect(MeetingTranscriptFormatter.timestamp(3661) == "01:01:01") }
}

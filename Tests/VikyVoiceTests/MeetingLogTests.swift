import Testing
import VikyEngineCore

@testable import VikyVoice

@Suite("Meeting privacy log")
struct MeetingLogTests {
    @Test("scalar logger seam excludes transcript audio window app-list and provider payload canaries")
    func privacyCanaries() {
        let outputs = [
            MeetingLog.message(
                for: .started(provider: .localParakeet, model: "PROVIDER_PAYLOAD_CANARY", generation: 7)),
            MeetingLog.message(for: .segment(source: .microphone, durationMs: 250)),
            MeetingLog.message(for: .failure(source: .system, code: "capture-failed")),
            MeetingLog.message(for: .settled(state: .partial, durationMs: 900, segmentCount: 2)),
        ].joined(separator: "\n")
        let forbidden = [
            "TRANSCRIPT_CANARY", "RAW_AUDIO_CANARY", "WINDOW_TITLE_CANARY", "RUNNING_APP_LIST_CANARY",
            "PROVIDER_PAYLOAD_CANARY",
        ]
        for canary in forbidden { #expect(!outputs.contains(canary)) }
        #expect(outputs.contains("code=capture-failed"))
        #expect(outputs.contains("source=system"))
        #expect(outputs.contains("segmentCount=2"))
    }
}

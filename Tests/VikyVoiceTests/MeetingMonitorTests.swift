import Foundation
import Testing
import VikyEngineCore

@testable import VikyVoice

struct MeetingMonitorTests {
    @Test("only the capture phase of a deferred meeting omits the transcript")
    func transcriptAppearsForLiveCaptureAndDeferredProcessing() {
        #expect(snapshot(state: .preparing, deferred: true).transcriptTitle == nil)
        #expect(snapshot(state: .recording, deferred: true).transcriptTitle == nil)
        #expect(snapshot(state: .preparing, deferred: false).transcriptTitle != nil)
        #expect(snapshot(state: .recording, deferred: false).transcriptTitle != nil)
        #expect(snapshot(state: .stopping, deferred: true).transcriptTitle != nil)
        #expect(snapshot(state: .transcribing, deferred: true).transcriptTitle != nil)
    }

    @Test("a pickup warning clears when recording is paused, muted, or settling")
    func speakerPickupWarningRequiresAnOpenMicrophone() {
        var recording = snapshot(state: .recording, deferred: true)
        #expect(recording.showsSpeakerPickup == false)
        recording.possibleSpeakerPickup = true
        #expect(recording.showsSpeakerPickup)
        recording.isRecordingPaused = true
        #expect(recording.showsSpeakerPickup == false)
        recording.isRecordingPaused = false
        recording.isMicrophoneMuted = true
        #expect(recording.showsSpeakerPickup == false)

        var processing = snapshot(state: .transcribing, deferred: true)
        processing.possibleSpeakerPickup = true
        #expect(processing.showsSpeakerPickup == false)
    }

    @Test func mutedMicAndDisconnectedSystemNeverClaimRecording() {
        let failure = EngineFailure(
            module: .audioInput, kind: .recoverable, code: "system-audio-lost", message: "Disconnected")
        var view = MeetingLiveSnapshot(
            state: .recording, isReplaying: false, startsAfterStop: true, modelLabel: "Example", startedAt: .now,
            fixedElapsedSeconds: nil, microphoneLabel: "System Default", sourceStates: [.system: .failed(failure)])
        view.isMicrophoneMuted = true
        #expect(view.status == "No audio")
        #expect(view.disconnection?.contains("Unmute") == true)
    }

    private func snapshot(state: MeetingCoordinatorState, deferred: Bool) -> MeetingLiveSnapshot {
        MeetingLiveSnapshot(
            state: state, isReplaying: false, startsAfterStop: deferred,
            modelLabel: "Example model", startedAt: Date(timeIntervalSince1970: 0),
            fixedElapsedSeconds: 42, microphoneLabel: "System Default", sourceStates: [:]
        )
    }
}

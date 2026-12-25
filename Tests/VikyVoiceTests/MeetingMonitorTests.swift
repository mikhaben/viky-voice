import Foundation
import Testing
import VikyEngineCore

@testable import VikyVoice

@Suite(.serialized)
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

    @MainActor
    @Test(
        "meeting monitor stays stopped with auto-detect off, starts when enabled, and runs a final tick after recording",
        IsolatedSettings())
    func monitorLifecycleFollowsAutoDetectAndRecording() async {
        let scratch = SettingsScratch()
        defer { scratch.restore() }
        scratch.set(false, for: SettingsKeys.meetingAutoDetect)

        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let meetingRoot = TestDataRoot.url.appending(path: "monitor-lifecycle-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: meetingRoot) }
        let appState = AppState(store: fixture.store)
        let store = MeetingStore(rootURL: meetingRoot)
        let speakerStore = MeetingSpeakerStore(fileURL: meetingRoot.appending(path: "speakers.json"))
        let coordinator = MeetingCoordinator(appState: appState, store: store, speakerStore: speakerStore)
        defer { coordinator.stopMeetingMonitor() }

        coordinator.startMeetingMonitor()
        #expect(coordinator.isMeetingMonitorRunning == false)

        scratch.set(true, for: SettingsKeys.meetingAutoDetect)
        for _ in 0..<40 where !coordinator.isMeetingMonitorRunning {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(coordinator.isMeetingMonitorRunning)
        coordinator.detectedCallBundles = ["us.zoom.xos"]
        #expect(coordinator.detectedCallBundles == ["us.zoom.xos"])

        scratch.set(false, for: SettingsKeys.meetingAutoDetect)
        for _ in 0..<40 where coordinator.isMeetingMonitorRunning {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(coordinator.isMeetingMonitorRunning == false)
        #expect(coordinator.detectedCallBundles.isEmpty)

        #expect(coordinator.cutOffMicrophone.isDue(needsMicrophone: true) { true })
        coordinator.reconcileMeetingMonitor(wasRecording: true)
        #expect(coordinator.isMeetingMonitorRunning == false)
        #expect(coordinator.cutOffMicrophone.isDue(needsMicrophone: true) { true })
    }

    @MainActor
    @Test(
        "declined quit keeps the meeting monitor and its auto-detect observer alive",
        IsolatedSettings())
    func declinedQuitKeepsMeetingMonitorAndObserverAlive() async {
        let scratch = SettingsScratch()
        defer { scratch.restore() }
        scratch.set(true, for: SettingsKeys.meetingAutoDetect)

        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let meetingRoot = TestDataRoot.url.appending(path: "monitor-quit-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: meetingRoot) }
        let appState = AppState(store: fixture.store)
        let store = MeetingStore(rootURL: meetingRoot)
        let speakerStore = MeetingSpeakerStore(fileURL: meetingRoot.appending(path: "speakers.json"))
        let coordinator = MeetingCoordinator(appState: appState, store: store, speakerStore: speakerStore)
        defer { coordinator.stopMeetingMonitor() }

        coordinator.startMeetingMonitor()
        #expect(coordinator.isMeetingMonitorRunning)

        await coordinator.prepareForQuit()
        #expect(coordinator.isMeetingMonitorRunning)

        scratch.set(false, for: SettingsKeys.meetingAutoDetect)
        for _ in 0..<40 where coordinator.isMeetingMonitorRunning {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(coordinator.isMeetingMonitorRunning == false)

        scratch.set(true, for: SettingsKeys.meetingAutoDetect)
        for _ in 0..<40 where !coordinator.isMeetingMonitorRunning {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(coordinator.isMeetingMonitorRunning)
    }

    @MainActor
    @Test(
        "final meeting monitor tick runs after captureMicrophone clears and re-arms the lid warning",
        IsolatedSettings())
    func finalMonitorTickRunsLateEnoughToRearmLidWarning() async {
        let scratch = SettingsScratch()
        defer { scratch.restore() }
        scratch.set(false, for: SettingsKeys.meetingAutoDetect)

        let root = TestDataRoot.url.appending(path: "monitor-lid-rearm-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let scripted = ScriptedMeetingSession(holdsStop: true)
        let coordinator = makeTestMeetingCoordinator(
            root: root,
            appState: AppState(),
            store: MeetingStore(rootURL: root.appending(path: "store")),
            speakerStore: MeetingSpeakerStore(fileURL: root.appending(path: "speakers.json"))
        ) { _, _, _ in
            scripted
        }
        defer { coordinator.stopMeetingMonitor() }

        await coordinator.startWithConsentForTesting()
        #expect(coordinator.isMeetingMonitorRunning)

        let stopTask = Task { await coordinator.stop() }
        await scripted.waitUntilStopEntered()
        #expect(coordinator.captureMicrophone != nil)
        #expect(coordinator.isMeetingMonitorRunning)
        #expect(coordinator.cutOffMicrophone.isDue(needsMicrophone: true) { true })
        #expect(coordinator.cutOffMicrophone.isDue(needsMicrophone: true) { true } == false)

        scripted.releaseStop()
        await stopTask.value

        #expect(coordinator.captureMicrophone == nil)
        #expect(coordinator.isMeetingMonitorRunning == false)
        #expect(coordinator.cutOffMicrophone.isDue(needsMicrophone: true) { true })
    }

    private func snapshot(state: MeetingCoordinatorState, deferred: Bool) -> MeetingLiveSnapshot {
        MeetingLiveSnapshot(
            state: state, isReplaying: false, startsAfterStop: deferred,
            modelLabel: "Example model", startedAt: Date(timeIntervalSince1970: 0),
            fixedElapsedSeconds: 42, microphoneLabel: "System Default", sourceStates: [:]
        )
    }
}

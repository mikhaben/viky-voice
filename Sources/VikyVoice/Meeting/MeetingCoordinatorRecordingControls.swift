import Foundation
import VikyEngineAppleAudio
import VikyEngineCore

struct CutOffMicrophoneWarning {
    private var isGiven = false

    mutating func isDue(needsMicrophone: Bool, isCutOff: () -> Bool) -> Bool {
        guard isCutOff() else {
            isGiven = false
            return false
        }
        guard needsMicrophone else { return false }
        defer { isGiven = true }
        return !isGiven
    }
}

struct MeetingRecordingControls {
    let gate = MeetingCaptureGate()
    var isMicrophoneMuted = false
    private(set) var pausedAt: Date?
    private var pauseSeconds: TimeInterval = 0
    private var pauseSecondsAtStop: TimeInterval?

    mutating func togglePause(at date: Date) {
        if let pausedAt {
            gate.setPaused(false)
            pauseSeconds += max(0, date.timeIntervalSince(pausedAt))
            self.pausedAt = nil
        } else {
            gate.setPaused(true)
            pausedAt = date
        }
    }

    mutating func toggleMute() {
        gate.setMuted(!isMicrophoneMuted)
        isMicrophoneMuted.toggle()
    }

    mutating func captureStopped() {
        if pauseSecondsAtStop == nil {
            pauseSecondsAtStop = gate.pausedDuration(at: ProcessInfo.processInfo.systemUptime)
        }
    }

    func elapsed(from start: Date, until end: Date) -> TimeInterval {
        max(0, (pausedAt ?? end).timeIntervalSince(start) - pauseSeconds)
    }

    func settled(_ result: MeetingResult) -> MeetingResult {
        var failures = result.sourceFailures
        var state = result.state
        if gate.microphoneWasExcluded, let failure = failures[.microphone], MeetingDiagnostics.isSilence(failure) {
            failures[.microphone] = nil
            if state == .partial && failures.isEmpty { state = .completed }
        }
        var outcomes = result.laneOutcomes
        if gate.microphoneWasExcluded, failures[.microphone] == nil, outcomes[.microphone] == .empty {
            outcomes[.microphone] = .off
        }
        let paused = pauseSecondsAtStop ?? 0
        guard paused > 0 || failures != result.sourceFailures || outcomes != result.laneOutcomes else { return result }
        let duration = max(result.durationSeconds - paused, result.segments.map(\.endSeconds).max() ?? 0)
        return MeetingResult(
            state: state, durationSeconds: duration, segments: result.segments, sourceFailures: failures,
            archiveContainsFrames: result.archiveContainsFrames, laneOutcomes: outcomes,
            labelledWindows: result.labelledWindows, labellingComplete: result.labellingComplete,
            speakers: result.speakers)
    }
}

extension MeetingCoordinator {
    var isRecordingPaused: Bool { recordingControls?.pausedAt != nil }
    var isMicrophoneMuted: Bool { recordingControls?.isMicrophoneMuted == true }
    var canControlRecording: Bool { state == .recording && canStop && recordingControls != nil }
    var elapsedSeconds: TimeInterval { recordingElapsed(at: .now) }

    func recordingElapsed(at date: Date) -> TimeInterval {
        if replayingPrimary { return activeEntry?.durationSeconds ?? 0 }
        guard let startedAt else { return 0 }
        let end = captureStoppedAt ?? date
        return recordingControls?.elapsed(from: startedAt, until: end) ?? max(0, end.timeIntervalSince(startedAt))
    }

    var isMeetingMonitorRunning: Bool { meetingMonitorTask != nil }

    private var isMeetingAutoDetectEnabled: Bool {
        SettingsPreferences.defaults.setting(
            SettingsKeys.meetingAutoDetect,
            default: SettingsDefaults.meetingAutoDetect)
    }

    func startMeetingMonitor() {
        if meetingAutoDetectObserver == nil {
            meetingAutoDetectObserver = NotificationCenter.default.addObserver(
                forName: UserDefaults.didChangeNotification, object: nil, queue: nil
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.reconcileMeetingMonitor(wasRecording: false)
                }
            }
        }
        reconcileMeetingMonitor(wasRecording: false)
    }

    func stopMeetingMonitor() {
        meetingMonitorTask?.cancel()
        meetingMonitorTask = nil
        if let observer = meetingAutoDetectObserver {
            NotificationCenter.default.removeObserver(observer)
            meetingAutoDetectObserver = nil
        }
    }

    func reconcileMeetingMonitor(wasRecording: Bool) {
        let autoDetect = isMeetingAutoDetectEnabled
        if !autoDetect {
            detectedCallBundles.removeAll()
        }
        if autoDetect || state == .recording || activeEntry != nil {
            guard meetingMonitorTask == nil else { return }
            meetingMonitorTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: Self.meetingMonitorInterval)
                    guard !Task.isCancelled, let self else { return }
                    self.evaluateMeetingMonitor(at: Date())
                }
            }
        } else {
            if wasRecording {
                evaluateMeetingMonitor(at: Date())
            }
            meetingMonitorTask?.cancel()
            meetingMonitorTask = nil
        }
    }

    private func evaluateMeetingMonitor(at date: Date) {
        if isMeetingAutoDetectEnabled {
            evaluateMeetingDetection()
        } else {
            detectedCallBundles.removeAll()
        }
        evaluateQuietGate(at: date)
        warnAboutCutOffMicrophone()
    }

    private func warnAboutCutOffMicrophone() {
        let needsMicrophone =
            canControlRecording && !isRecordingPaused && !isMicrophoneMuted
            && sourceStates[.microphone]?.lostCapture != true
        let cutOff = captureMicrophone.map(Self.isCutOff) == true
        isMicrophoneCutOffByLid = needsMicrophone && cutOff
        let isDue = cutOffMicrophone.isDue(needsMicrophone: needsMicrophone) { cutOff }
        guard isDue else { return }
        Task {
            await Notifier.notify(
                title: "Viky can’t hear you",
                body: "The lid is closed, so the MacBook’s microphone is off. Mac audio is still recording.")
        }
    }

    private static func isCutOff(_ selection: AudioDeviceSelection) -> Bool {
        do throws(EngineFailure) {
            _ = try AppleAudioInput().resolveInputDevice(selection)
            return false
        } catch {
            return error.code == BuiltInMicrophone.lidClosedFailure.code
        }
    }

    private func evaluateMeetingDetection() {
        let apps = MeetingAppDetector.runningCallApps()
        let activeBundles = Set(apps.map(\.bundleID))
        detectedCallBundles.formIntersection(activeBundles)
        guard canStartMeeting else {
            detectedCallBundles.formUnion(activeBundles)
            return
        }
        let newApps = apps.filter { !detectedCallBundles.contains($0.bundleID) }
        guard let first = newApps.first else { return }
        detectedCallBundles.formUnion(newApps.map(\.bundleID))
        Task {
            await Notifier.notify(
                title: "Meeting app detected",
                body: "\(first.name) is playing audio. Start a meeting when you're ready.")
        }
    }

    private func evaluateQuietGate(at date: Date) {
        guard state == .recording, canStop, !isRecordingPaused else { return }
        refreshQuietClock(at: date)
        guard
            SettingsPreferences.defaults.setting(
                SettingsKeys.meetingAutoStopAsk,
                default: SettingsDefaults.meetingAutoStopAsk),
            !quietPrompted,
            quietSeconds >= Self.quietGateSeconds
        else { return }

        quietPrompted = true
        quietSince = date
        quietSeconds = 0
        Task {
            await Notifier.notify(
                title: "Meeting still recording?",
                body: "Both audio lanes have been quiet for 10 minutes. Stop the meeting if it has ended.")
        }
    }

    func refreshQuietClock(at date: Date) {
        guard !isRecordingPaused else { return }
        let microphoneAudible =
            (sourceLevels[.microphone] ?? -Float.greatestFiniteMagnitude)
            > Self.microphoneAudibleThresholdDBFS
        let systemAudible: Bool
        if let lastSystemAudibleAt {
            let age = date.timeIntervalSince(lastSystemAudibleAt)
            systemAudible = age >= 0 && age <= Self.systemAudibleRecencySeconds
        } else {
            systemAudible = false
        }
        if microphoneAudible || systemAudible {
            quietSince = date
            quietSeconds = 0
        } else if let quietSince {
            quietSeconds = max(0, date.timeIntervalSince(quietSince))
        } else {
            quietSince = date
            quietSeconds = 0
        }
    }

    func resetQuietGate(at date: Date?) {
        quietSince = date
        quietSeconds = 0
        lastSystemAudibleAt = nil
        quietPrompted = false
    }

    func clearQuietGate() { resetQuietGate(at: nil) }
}

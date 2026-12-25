import AVFoundation
import Foundation
import Synchronization
import Testing
import VikyEngineCore

@testable import VikyVoice

private final class DecoderLog: Sendable {
    private let state = Mutex<[ModuleID]>([])
    var ids: [ModuleID] { state.withLock { $0 } }
    func record(_ id: ModuleID) { state.withLock { $0.append(id) } }
}

@MainActor
private final class MeetingHost {
    let root: URL
    let store: MeetingStore
    let appState: AppState
    let coordinator: MeetingCoordinator
    let system = ScriptedMeetingSystem()
    let microphone = ScriptedMeetingMicrophone()
    let stt = AmplitudeSTT()
    private(set) var recordingsAnnounced = 0
    private let isolated = IsolatedStore()

    init(_ runtime: MeetingRuntime, speakerPasses: MeetingSpeakerPasses = .inertForTesting) {
        TestDataRoot.activate()
        root = TestDataRoot.url.appending(path: "meeting-runtime-\(UUID().uuidString)")
        store = MeetingStore(rootURL: root.appending(path: "Meetings"))
        appState = AppState(store: isolated.store)
        let recognizer = stt
        coordinator = MeetingCoordinator(
            appState: appState, store: store,
            speakerStore: MeetingSpeakerStore(fileURL: root.appending(path: "speakers.json"), memoryEnabled: false),
            speakerPasses: speakerPasses,
            assembly: runtime.assembly(system: system, microphone: microphone, makeSTT: { _ in recognizer }),
            resolveLabelling: { _ in nil })
        coordinator.onMeetingStarted = { [unowned self] in recordingsAnnounced += 1 }
    }

    var bothSourcesActive: Bool {
        MeetingAudioSource.allCases.allSatisfy { coordinator.sourceStates[$0] == .active }
    }

    func record() async {
        await coordinator.startWithConsentForTesting()
        #expect(await waitForObserved(within: .seconds(5)) { self.coordinator.state == .recording })
    }

    func spokenText(in entry: MeetingEntry) -> [MeetingAudioSource: String] {
        Dictionary(grouping: entry.segments, by: \.source).mapValues { $0.map(\.text).joined(separator: " ") }
    }

    func crashedMeeting() async throws -> MeetingEntry {
        try await store.addCrashedMeeting(rootURL: root.appending(path: "Meetings"))
    }

    func tearDown() {
        stt.release()
        isolated.removeFiles()
        try? FileManager.default.removeItem(at: root)
    }
}

@MainActor
@Suite("Meetings on either engine", .serialized, IsolatedSettings(), .timeLimit(.minutes(1)))
struct MeetingRuntimeTests {
    @Test(
        "a live meeting saves each source's words and opens the chosen microphone once",
        arguments: MeetingRuntime.allCases)
    func liveMeetingKeepsBothSources(runtime: MeetingRuntime) async throws {
        SettingsPreferences.defaults.set("desk-microphone", forKey: SettingsKeys.inputDeviceID)
        let host = MeetingHost(runtime)
        defer { host.tearDown() }
        await host.record()
        await host.system.push()
        await host.microphone.push()
        #expect(await waitForObserved(within: .seconds(5)) { host.bothSourcesActive })

        await host.coordinator.stop()
        await host.coordinator.waitForEnhancementsForTesting()

        let saved = try #require(host.store.entries.first)
        #expect(host.spokenText(in: saved) == [.system: "heard remotely", .microphone: "spoken here"])
        #expect(saved.primaryTranscriptionComplete == true)
        #expect(await host.microphone.requestedDevices == [.device(uid: "desk-microphone", modelID: nil)])
        #expect(await host.system.stops == 1)
        #expect(await host.microphone.stops == 1)
        #expect(!host.appState.isMeetingCaptureLeased)
    }

    @Test("paused PCM stays out of both saved tracks and transcripts after resume", arguments: MeetingRuntime.allCases)
    func pauseRejectsQueuedAudio(runtime: MeetingRuntime) async throws {
        let host = MeetingHost(runtime)
        defer { host.tearDown() }
        await host.record()
        let coordinator = host.coordinator
        #expect(coordinator.canControlRecording)
        coordinator.toggleRecordingPause()
        #expect(coordinator.isRecordingPaused)
        let pausedElapsed = coordinator.recordingElapsed(at: .now)
        let privateAudio = try await capturePacket(amplitude: 0.9)
        #expect(coordinator.recordingElapsed(at: .now) == pausedElapsed)
        coordinator.toggleRecordingPause()
        #expect(!coordinator.isRecordingPaused)

        await host.system.push(privateAudio)
        await host.microphone.push(privateAudio)
        try await host.system.push(capturePacket(amplitude: AmplitudeSTT.systemAmplitude))
        try await host.microphone.push(capturePacket(amplitude: AmplitudeSTT.microphoneAmplitude))
        try #require(await waitForObserved(within: .seconds(5)) { host.bothSourcesActive })
        coordinator.toggleRecordingPause()
        await coordinator.stop()

        let saved = try #require(host.store.entries.first)
        #expect(host.spokenText(in: saved) == [.system: "heard remotely", .microphone: "spoken here"])
        for source in MeetingAudioSource.allCases {
            #expect(try peak(of: host.store.playbackURL(for: saved.id, source: source)) < 0.75)
        }
        #expect(!coordinator.isRecordingPaused && !host.appState.isMeetingCaptureLeased)
    }

    @Test("start muted excludes mic PCM while Mac audio continues", arguments: MeetingRuntime.allCases)
    func startMutedKeepsMacAudio(runtime: MeetingRuntime) async throws {
        SettingsPreferences.defaults.set(true, forKey: "meetingStartMuted")
        let host = MeetingHost(runtime)
        defer { host.tearDown() }
        await host.record()
        let coordinator = host.coordinator
        #expect(coordinator.isMicrophoneMuted)
        let privateAudio = try await capturePacket(amplitude: 0.9)
        try await host.system.push(capturePacket(amplitude: AmplitudeSTT.systemAmplitude))
        try #require(await waitForObserved(within: .seconds(5)) { coordinator.sourceStates[.system] == .active })
        #expect(coordinator.sourceStates[.microphone] != .active)
        coordinator.toggleMicrophoneMute()
        #expect(!coordinator.isMicrophoneMuted)

        await host.microphone.push(privateAudio)
        try await host.microphone.push(capturePacket(amplitude: AmplitudeSTT.microphoneAmplitude))
        try #require(await waitForObserved(within: .seconds(5)) { host.bothSourcesActive })
        await coordinator.stop()

        let saved = try #require(host.store.entries.first)
        #expect(host.spokenText(in: saved) == [.system: "heard remotely", .microphone: "spoken here"])
        #expect(try peak(of: host.store.playbackURL(for: saved.id, source: .microphone)) < 0.75)
    }

    @Test("confirmed discard settles capture and removes only the current take", arguments: MeetingRuntime.allCases)
    func discardLeavesOtherMeetings(runtime: MeetingRuntime) async throws {
        let host = MeetingHost(runtime)
        defer { host.tearDown() }
        let other = try await host.crashedMeeting()
        await host.record()
        let discarded = try #require(host.coordinator.activeEntry)
        await host.system.push()
        await host.microphone.push()
        try #require(await waitForObserved(within: .seconds(5)) { host.bothSourcesActive })
        host.coordinator.toggleRecordingPause()
        await host.coordinator.discardRecording()

        #expect(host.store.entries.map(\.id) == [other.id])
        #expect(FileManager.default.fileExists(atPath: host.store.directory(for: other.id).path))
        #expect(!FileManager.default.fileExists(atPath: host.store.directory(for: discarded.id).path))
        #expect(host.coordinator.openMeetingID != discarded.id)
        #expect(host.coordinator.liveMeetingID != discarded.id)
        #expect(host.coordinator.canStartMeeting && !host.appState.isMeetingCaptureLeased)
        #expect(await host.system.stops == 1)
        #expect(await host.microphone.stops == 1)
    }

    private func capturePacket(amplitude: Float) async throws -> MeetingCapturePacket {
        let start = ProcessInfo.processInfo.systemUptime
        let frames = 3_200
        let length = Double(frames) / 16_000
        try await Task.sleep(for: .seconds(length))
        return MeetingCapturePacket(
            chunk: AudioChunk(samples: Array(repeating: amplitude, count: frames), startSample: 0),
            captureStartSeconds: start, captureEndSeconds: start + length)
    }

    private func peak(of url: URL) throws -> Float {
        let file = try AVAudioFile(forReading: url)
        let buffer = try #require(
            AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        let samples = try #require(buffer.floatChannelData?[0])
        return UnsafeBufferPointer(start: samples, count: Int(buffer.frameLength)).map(abs).max() ?? 0
    }

    @Test(
        "losing the microphone shows at once behind slow transcription and the Mac audio continues",
        arguments: MeetingRuntime.allCases)
    func survivingSourceContinues(runtime: MeetingRuntime) async throws {
        let host = MeetingHost(runtime)
        defer { host.tearDown() }
        host.stt.hold()
        await host.record()
        await host.system.push()
        await host.microphone.push()
        #expect(await waitForObserved(within: .seconds(5)) { host.bothSourcesActive })
        await host.microphone.end(
            throwing: EngineFailure(
                module: .audioInput, kind: .recoverable, code: "input-disconnected", message: "unplugged"))

        #expect(
            await waitForObserved(within: .seconds(5)) {
                host.coordinator.sourceStates[.microphone]?.lostCapture == true
            })
        #expect(host.coordinator.state == .recording)
        await host.system.push()
        host.stt.release()
        await host.coordinator.stop()

        let saved = try #require(host.store.entries.first)
        #expect(saved.primaryTranscriptionComplete == false)
        #expect(saved.laneOutcomes == [.system: .captured, .microphone: .truncated])
        #expect(host.spokenText(in: saved)[.system] == "heard remotely")
        #expect(MeetingDiagnostics.lostCapture(.microphone, in: saved.errorMessage))
        #expect(!MeetingDiagnostics.lostCapture(.system, in: saved.errorMessage))
    }

    @Test(
        "a meeting that loses both sources is saved and releases capture without Stop",
        arguments: MeetingRuntime.allCases)
    func losingEverySourceSettles(runtime: MeetingRuntime) async throws {
        let host = MeetingHost(runtime)
        defer { host.tearDown() }
        await host.record()
        await host.system.push()
        await host.microphone.push()
        #expect(await waitForObserved(within: .seconds(5)) { host.bothSourcesActive })
        await host.system.end()
        await host.microphone.end()

        #expect(await waitForObserved(within: .seconds(10)) { host.coordinator.canStartMeeting })
        let saved = try #require(host.store.entries.first)
        #expect(saved.state == .partial)
        #expect(host.spokenText(in: saved) == [.system: "heard remotely", .microphone: "spoken here"])
        #expect(!host.appState.isMeetingCaptureLeased)
    }

    @Test("Stop while the microphone opens never records and leaves no input open", arguments: MeetingRuntime.allCases)
    func stopDuringStartClosesALateMicrophone(runtime: MeetingRuntime) async {
        let host = MeetingHost(runtime)
        defer { host.tearDown() }
        await host.microphone.holdStart()
        let starting = Task { await host.coordinator.startWithConsentForTesting() }
        #expect(await pollUntilAsync { await !host.microphone.requestedDevices.isEmpty })
        let stopping = Task { await host.coordinator.stop() }
        #expect(await waitForObserved(within: .seconds(5)) { host.coordinator.state != .preparing })
        await host.microphone.releaseStart()
        await starting.value
        await stopping.value

        #expect(host.recordingsAnnounced == 0)
        #expect(await pollUntilAsync { await !host.microphone.isOpen })
        #expect(host.coordinator.canStartMeeting)
        #expect(!host.appState.isMeetingCaptureLeased)
    }

    @Test("Retry decodes each archive as its own source and opens no input", arguments: MeetingRuntime.allCases)
    func replayKeepsSourcesApart(runtime: MeetingRuntime) async throws {
        let host = MeetingHost(runtime)
        defer { host.tearDown() }
        let crashed = try await host.crashedMeeting()

        await host.coordinator.retry(crashed)
        await host.coordinator.waitForEnhancementsForTesting()

        let replayed = try #require(host.store.entries.first)
        #expect(host.spokenText(in: replayed) == [.system: "heard remotely", .microphone: "spoken here"])
        #expect(await host.system.starts == 0)
        #expect(await host.microphone.requestedDevices.isEmpty)
        #expect(host.coordinator.canStartMeeting)
    }

    @Test("the speaker pass after Retry decodes with the meeting's own assembly", arguments: MeetingRuntime.allCases)
    func speakerPassUsesTheAssemblyDecoder(runtime: MeetingRuntime) async throws {
        let decoders = DecoderLog()
        let host = MeetingHost(
            runtime,
            speakerPasses: MeetingSpeakerPasses(
                diarizerInstalled: { true },
                label: { _, makeDecoder, _ in
                    let decoder = try makeDecoder()
                    decoders.record(decoder.id)
                    return MeetingEnhancementResult(segments: [])
                },
                repairSeams: { segments, _, _, _ in segments }))
        defer { host.tearDown() }
        var crashed = try await host.crashedMeeting()
        crashed.processing = MeetingProcessingSnapshot(
            speakerLabels: true, cleanupEnabled: false, cleanupProvider: .groq, cleanupModel: "unused")
        try await host.store.persist(crashed)

        await host.coordinator.retry(crashed)
        await host.coordinator.waitForEnhancementsForTesting()

        #expect(decoders.ids == [AmplitudeSTT.moduleID])
    }

    @Test("each engine's own speaker pass joins a turn the live grid cut in two", arguments: MeetingRuntime.allCases)
    func speakerPassRepairsASeam(runtime: MeetingRuntime) async throws {
        TestDataRoot.activate()
        let archive = TestDataRoot.url.appending(path: "seam-\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: archive) }
        try writeMeetingPlaybackCAF(to: archive, frames: 40 * 16_000, amplitude: AmplitudeSTT.systemAmplitude)
        let before = try #require(
            MeetingTranscriptSegment(
                source: .system, startSeconds: 20, endSeconds: 30, text: "cut", speakerID: "speaker-1"))
        let after = try #require(
            MeetingTranscriptSegment(
                source: .system, startSeconds: 30, endSeconds: 40, text: "short", speakerID: "speaker-1"))

        let repaired = await runtime.defaultAssembly.speakerPasses.repairSeams(
            [before, after], [.system: archive], { AmplitudeSTT(streaming: false) }, [])

        let joined = try #require(
            MeetingTranscriptSegment(
                id: before.id, source: .system, startSeconds: 20, endSeconds: 40, text: "heard remotely",
                speakerID: "speaker-1"))
        #expect(repaired == [joined])
    }

    @Test("deleting a meeting during Retry leaves nothing on disk", arguments: MeetingRuntime.allCases)
    func deleteDuringReplayStaysDeleted(runtime: MeetingRuntime) async throws {
        let host = MeetingHost(runtime)
        defer { host.tearDown() }
        let crashed = try await host.crashedMeeting()
        host.stt.hold()
        let retrying = Task { await host.coordinator.retry(crashed) }
        #expect(await pollUntil { host.stt.waiting > 0 })

        try await host.store.delete(crashed, toTrash: false)
        host.stt.release()
        await retrying.value
        await host.coordinator.waitForEnhancementsForTesting()

        #expect(!FileManager.default.fileExists(atPath: host.store.directory(for: crashed.id).path))
        #expect(host.store.entries.isEmpty)
        #expect(host.coordinator.canStartMeeting)
    }

    @Test(
        "stopping Retry during transcription keeps the saved meeting and its audio",
        arguments: MeetingRuntime.allCases)
    func cancelledReplayChangesNothing(runtime: MeetingRuntime) async throws {
        let host = MeetingHost(runtime)
        defer { host.tearDown() }
        let crashed = try await host.crashedMeeting()
        host.stt.hold()
        let retrying = Task { await host.coordinator.retry(crashed) }
        #expect(await pollUntil { host.stt.waiting > 0 })

        await host.coordinator.stop()
        await retrying.value

        #expect(host.store.entries.first == crashed)
        for source in MeetingAudioSource.allCases {
            let archive = host.store.archiveURL(for: crashed.id, source: source)
            #expect(FileManager.default.fileExists(atPath: archive.path))
        }
        #expect(host.coordinator.canStartMeeting)
    }

    @Test("after-Stop transcription refuses to record without an archive", arguments: MeetingRuntime.allCases)
    func deferredNeedsAnArchive(runtime: MeetingRuntime) async throws {
        let system = ScriptedMeetingSystem()
        let microphone = ScriptedMeetingMicrophone()
        let session = try runtime.assembly(
            system: system, microphone: microphone, makeSTT: { _ in AmplitudeSTT(streaming: false) }
        ).makeSession(MeetingProviderSnapshot(provider: .localParakeet), .systemDefault, nil)
        let folder = TestDataRoot.url.appending(path: "meeting-no-archive-\(UUID().uuidString)")

        let failure = await #expect(throws: EngineFailure.self) {
            try await session.start(
                MeetingStartRequest(
                    systemAudioURL: folder.appending(path: "system.caf"),
                    microphoneAudioURL: folder.appending(path: "microphone.caf"), archivesAudio: false))
        }

        #expect(failure?.code == "meeting-deferred-requires-archive")
        #expect(await system.starts == 0)
        #expect(await microphone.requestedDevices.isEmpty)
    }

    @Test("a transcript merge that fails saves the raw words and leaves labels for the later pass")
    func failedMergeKeepsRawText() async throws {
        TestDataRoot.activate()
        let root = TestDataRoot.url.appending(path: "meeting-merge-failure-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let failure = EngineFailure(
            module: .session, kind: .recoverable, code: "session-poisoned", message: "merge unavailable")
        let raw = try #require(
            MeetingTranscriptSegment(source: .system, startSeconds: 0, endSeconds: 20, text: "raw words"))
        let labelled = try #require(
            MeetingTranscriptSegment(
                source: .system, startSeconds: 0, endSeconds: 20, text: "labelled words", speakerID: "voice"))
        let store = MeetingStore(rootURL: root)
        let session = ScriptedMeetingSession()
        let coordinator = makeTestMeetingCoordinator(
            root: root, store: store,
            transcripts: MeetingTranscriptProjection(
                openLive: { throw failure }, mergeSaved: { _ in throw failure })
        ) { _, _, _ in session }
        await coordinator.startWithConsentForTesting()
        #expect(await waitForObserved(within: .seconds(5)) { coordinator.state == .recording })

        session.emit(.transcriptSegment(raw))
        #expect(await waitForObserved(within: .seconds(5)) { coordinator.lastError != nil })
        #expect(coordinator.segments == [raw])
        session.endWithoutFinishing(
            MeetingResult(
                state: .completed, durationSeconds: 20, segments: [raw],
                labelledWindows: [
                    MeetingLabelledWindow(
                        source: .system, index: 0, startSeconds: 0, endSeconds: 30, segments: [labelled])
                ],
                labellingComplete: [.system: true]))
        await coordinator.stop()

        let saved = try #require(store.entries.first)
        #expect(saved.segments == [raw])
        #expect(saved.labellingComplete == false)
        #expect(saved.enhancement != .done)
    }

    private func pollUntilAsync(_ condition: () async -> Bool) async -> Bool {
        let limit = ContinuousClock.now.advanced(by: .seconds(5))
        while await !condition() {
            guard ContinuousClock.now < limit else { return false }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return true
    }
}

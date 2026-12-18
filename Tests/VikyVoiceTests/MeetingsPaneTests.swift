import Foundation
import Testing
import VikyEngineCore

@testable import VikyVoice

@MainActor
@Suite("Meetings pane")
struct MeetingsPaneTests {
    @Test("meeting search covers transcript, provider, model, and date")
    func searchProjection() {
        var entry = MeetingEntry(
            startedAt: Date(timeIntervalSince1970: 1_700_000_000),
            provider: MeetingProviderSnapshot(provider: .openAIRealtime))
        let segment = MeetingTranscriptSegment(
            source: .system, startSeconds: 0, endSeconds: 1, text: "browser planning")!
        entry.segments = [segment]
        #expect(MeetingUIProjection.filtered([entry], query: "browser") == [entry])
        #expect(MeetingUIProjection.filtered([entry], query: "gpt-live") == [entry])
        #expect(MeetingUIProjection.filtered([entry], query: "OpenAI") == [entry])
        #expect(MeetingUIProjection.filtered([entry], query: "2023") == [entry])
        entry.errorMessage = "Speech recognition failed."
        entry.playbackErrorMessage = "Playback audio could not be prepared for Mac audio."
        #expect(
            entry.displayedErrorMessage
                == "Speech recognition failed.; Playback audio could not be prepared for Mac audio.")
        #expect(MeetingUIProjection.filtered([entry], query: "Playback audio") == [entry])
        #expect(MeetingUIProjection.filtered([entry], query: "recognition failed") == [entry])
        #expect(MeetingUIProjection.filtered([entry], query: "not present").isEmpty)
    }

    @Test("search finds a meeting by the stored name of one of its speakers")
    func searchMatchesStoredSpeakerNames() throws {
        var entry = MeetingEntry(
            startedAt: Date(timeIntervalSince1970: 1_700_000_000),
            provider: MeetingProviderSnapshot(provider: .localParakeet))
        entry.segments = [
            try #require(
                MeetingTranscriptSegment(
                    source: .system, startSeconds: 0, endSeconds: 1, text: "hello", speakerID: "voice-a"))
        ]

        #expect(MeetingUIProjection.filtered([entry], query: "Grace", names: ["voice-a": "Grace"]) == [entry])
        #expect(MeetingUIProjection.filtered([entry], query: "Grace", names: [:]).isEmpty)
    }

    @Test("search finds a phrase that appears late in a long transcript")
    func searchReachesBeyondThePreview() throws {
        var entry = MeetingEntry(
            startedAt: Date(timeIntervalSince1970: 1_700_000_000),
            provider: MeetingProviderSnapshot(provider: .localParakeet))
        var segments: [MeetingTranscriptSegment] = []
        for index in 0..<40 {
            let text = index == 29 ? "the phrase appears late in the transcript" : "segment \(index)"
            segments.append(
                try #require(
                    MeetingTranscriptSegment(
                        source: .system,
                        startSeconds: Double(index),
                        endSeconds: Double(index + 1),
                        text: text)))
        }
        entry.segments = segments

        #expect(MeetingUIProjection.filtered([entry], query: "appears late") == [entry])
    }

    @Test("unnamed speakers are numbered by first appearance within the meeting")
    func speakerOrdinalsFollowFirstAppearance() {
        let first = MeetingTranscriptSegment(
            source: .system, startSeconds: 0, endSeconds: 1, text: "first", speakerID: "b")!
        let second = MeetingTranscriptSegment(
            source: .system, startSeconds: 1, endSeconds: 2, text: "second", speakerID: "a")!
        let third = MeetingTranscriptSegment(
            source: .system, startSeconds: 2, endSeconds: 3, text: "third", speakerID: "b")!
        let segments = [first, second, third]

        #expect(MeetingUIProjection.speakerLabel(for: first, in: segments, names: [:]) == "Person 1")
        #expect(MeetingUIProjection.speakerLabel(for: second, in: segments, names: [:]) == "Person 2")
        #expect(MeetingUIProjection.speakerLabel(for: third, in: segments, names: [:]) == "Person 1")
    }

    @Test("a named speaker shows the name everywhere that id appears")
    func storedNamesReplaceOrdinals() {
        let segment = MeetingTranscriptSegment(
            source: .system, startSeconds: 0, endSeconds: 1, text: "hello", speakerID: "a")!
        let names = ["a": "Ada"]

        #expect(MeetingUIProjection.speakerLabel(for: segment, in: [segment], names: names) == "Ada")
        #expect(MeetingTranscriptFormatter.markdown([segment], names: names) == "[00:00] **Ada:** hello")
    }

    @Test("history metadata contains only date/time and persisted model label")
    func historyMetadata() {
        let entry = MeetingEntry(
            startedAt: Date(timeIntervalSince1970: 0), provider: MeetingProviderSnapshot(provider: .localParakeet),
            state: .completed)
        let metadata = MeetingUIProjection.metadata(entry)
        #expect(metadata.contains(entry.provider.modelLabel))
        #expect(!metadata.contains("On this Mac"))
        #expect(!metadata.contains("Completed"))
    }

    @Test("duration and source statuses use the approved presentation vocabulary")
    func durationAndSourceStatuses() {
        #expect(MeetingUIProjection.duration(125) == "02:05")
        #expect(MeetingUIProjection.duration(0) == "00:00")
        #expect(MeetingUIProjection.duration(4_684) == "1:18:04")
        #expect(MeetingUIProjection.sourceStatus(nil) == "Connecting")
        #expect(MeetingUIProjection.sourceStatus(.preparing) == "Connecting")
        #expect(MeetingUIProjection.sourceStatus(.waitingForSignal) == "Waiting")
        #expect(MeetingUIProjection.sourceStatus(.active) == "Listening")
        #expect(MeetingUIProjection.sourceStatus(.stopped) == "Stopped")
        #expect(
            MeetingUIProjection.sourceStatus(
                .failed(EngineFailure(module: .audioInput, kind: .recoverable, code: "failed", message: "failed")))
                == "Disconnected")
    }

    @Test("stopping and transcription use the processing presentation")
    func processingPresentation() {
        #expect(MeetingUIProjection.isProcessing(.stopping))
        #expect(MeetingUIProjection.isProcessing(.transcribing))
        #expect(!MeetingUIProjection.isProcessing(.recording))
        #expect(!MeetingUIProjection.isProcessing(.completed))
    }

    @Test("delete confirmation remains explicit")
    func deletionConfirmation() {
        let entry = MeetingEntry(
            startedAt: Date(timeIntervalSince1970: 0), provider: MeetingProviderSnapshot(provider: .localParakeet))
        #expect(MeetingsPane.deletionConfirmationTitle == "Delete Meeting?")
        #expect(MeetingsPane.deletionConfirmationMessage(for: entry).contains("and its transcript?"))
    }

    @Test("meetings view mode has a persisted list default")
    func meetingsViewModeDefault() {
        #expect(SettingsKeys.meetingsViewMode == "meetingsViewMode")
        #expect(SettingsDefaults.meetingsViewMode == .list)
    }

    @Test("system audio permission copy is honest and routes to Screen Recording settings")
    func systemAudioPermissionCopy() {
        #expect(PermissionsMonitor.systemAudioPermissionCopy == "Checked when Start Meeting runs.")
        #expect(!PermissionsMonitor.systemAudioPermissionCopy.contains("Granted"))
        #expect(PermissionsMonitor.systemAudioSettingsURLString.contains("Privacy_ScreenCapture"))
    }

    @Test("a speaker label shows only on the first row of each same-speaker run")
    func labelsOpenSpeakerRuns() {
        let rows = [
            liveRow(.system, speakerID: "a"), liveRow(.system, speakerID: "a"),
            liveRow(.microphone, speakerID: MeetingSpeakerProfile.selfID),
            liveRow(.system, speakerID: "a"), liveRow(.system, kind: .unlabelled),
            liveRow(.system, kind: .preview),
        ]
        let ordinals = MeetingUIProjection.speakerOrdinalMap(inRows: rows)
        let starts = MeetingUIProjection.runStartIDs(rows) { row in
            MeetingUIProjection.rowLabel(row, showsSpeakerLabels: true, names: [:], ordinals: ordinals)
        }

        #expect(rows.map { starts.contains($0.id) } == [true, false, true, true, true, false])
    }

    @Test("the live footer counts voices and words with singular forms")
    func liveFooterCounts() {
        #expect(MeetingUIProjection.liveFooter([], wordCount: 0) == "0 speakers · 0 words")
        #expect(
            MeetingUIProjection.liveFooter(
                [liveRow(.system, kind: .preview)], wordCount: 0) == "0 speakers · 0 words")
        #expect(
            MeetingUIProjection.liveFooter(
                [liveRow(.microphone, kind: .unlabelled)], wordCount: 1) == "1 speaker · 1 word")
        #expect(
            MeetingUIProjection.liveFooter(
                [liveRow(.system, kind: .unlabelled), liveRow(.microphone, kind: .unlabelled)],
                wordCount: 12) == "2 speakers · 12 words")
        #expect(
            MeetingUIProjection.liveFooter(
                [
                    liveRow(.system, speakerID: "a"), liveRow(.system, speakerID: "b"),
                    liveRow(.system, speakerID: "a"), liveRow(.system, kind: .unlabelled),
                    liveRow(.microphone, speakerID: MeetingSpeakerProfile.selfID),
                ],
                wordCount: 204) == "3 speakers · 204 words")
    }

    @Test("a speaker keeps the same tint in every meeting and every launch")
    func speakerTintIsStable() {
        let count = MeetingLiveView.speakerPalette.count
        #expect(count == 6)
        #expect(MeetingUIProjection.speakerTintIndex(for: "voice-a", paletteCount: count) == 1)
        #expect(MeetingUIProjection.speakerTintIndex(for: "voice-b", paletteCount: count) == 2)
        #expect(MeetingUIProjection.speakerTintIndex(for: "1", paletteCount: count) == 4)
    }

    @Test("the detail's one Retry replays the audio when there is no transcript, else reruns a failed pass")
    func retryChoice() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "meeting-retry-choice-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let crashed = try await MeetingStore(rootURL: root).begin(
            provider: MeetingProviderSnapshot(provider: .localParakeet))
        let store = MeetingStore(rootURL: root)
        try writeMeetingPlaybackCAF(to: store.archiveURL(for: crashed.id, source: .system))
        await store.load()
        // A crash-recovered meeting after the launch settles it with speaker labels off.
        var recovered = try #require(store.entries.first)
        recovered.enhancement = .unsupported
        #expect(recovered.state == .partial)
        #expect(recovered.hasRecoveryAudio)
        #expect(MeetingUIProjection.retry(for: recovered) == .replay)

        var passFailed = recovered
        passFailed.primaryTranscriptionComplete = nil
        passFailed.enhancement = .failed
        #expect(MeetingUIProjection.retry(for: passFailed) == .replay)
        passFailed.segments = [
            try #require(
                MeetingTranscriptSegment(
                    source: .system, startSeconds: 0, endSeconds: 1, text: "live words"))
        ]
        #expect(MeetingUIProjection.retry(for: passFailed) == .pass)

        var unverified = passFailed
        unverified.primaryTranscriptionComplete = false
        #expect(MeetingUIProjection.retry(for: unverified) == .replay)
        var waiting = recovered
        waiting.primaryTranscriptionComplete = nil
        waiting.enhancement = .awaitingModels
        #expect(MeetingUIProjection.retry(for: waiting) == nil)
        waiting.enhancement = .pending
        #expect(MeetingUIProjection.retry(for: waiting) == nil)

        var cancelled = passFailed
        cancelled.state = .cancelled
        cancelled.enhancement = nil
        #expect(MeetingUIProjection.retry(for: cancelled) == .replay)

        var done = passFailed
        done.state = .completed
        done.enhancement = .done
        done.hasSystemAudio = false
        done.hasRecoveryAudio = false
        #expect(MeetingUIProjection.retry(for: done) == nil)
    }

    @Test("the speaker models prompt appears only while the diarizer that labels need is missing")
    func modelsPromptFollowsTheDiarizer() {
        #expect(MeetingSpeakerModelStore.labelsNeedDownload(labelsEnabled: true, installed: []))
        #expect(MeetingSpeakerModelStore.labelsNeedDownload(labelsEnabled: true, installed: [.embedder]))
        #expect(MeetingSpeakerModelStore.labelsNeedDownload(labelsEnabled: true, installed: [.diarizer]) == false)
        #expect(MeetingSpeakerModelStore.labelsNeedDownload(labelsEnabled: false, installed: []) == false)
    }

    private func liveRow(
        _ source: MeetingAudioSource, speakerID: String? = nil, kind: MeetingLiveTranscript.Kind = .labelled
    ) -> MeetingLiveTranscript.Row {
        MeetingLiveTranscript.Row(
            id: UUID(), source: source, speakerID: speakerID, startSeconds: 0, endSeconds: 1,
            text: "words", kind: kind)
    }
}

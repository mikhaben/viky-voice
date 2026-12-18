#if DEBUG
    import AppKit
    import SwiftUI
    import VikyEngineCore

    @MainActor enum MeetingsUIFixture: String {
        case list, grid, detail, live, deferred, liveFailure, processing, empty

        static var current: Self? {
            ProcessInfo.processInfo.environment["VIKY_UI_FIXTURE"].flatMap(Self.init(rawValue:))
        }

        static let entries: [MeetingEntry] = {
            var first = MeetingEntry(
                startedAt: Date(timeIntervalSince1970: 1_724_500_000),
                provider: MeetingProviderSnapshot(provider: .localParakeet), state: .completed)
            first.durationSeconds = 1_934
            first.segments = MeetingsUIFixture.longSegments
            var second = MeetingEntry(
                startedAt: Date(timeIntervalSince1970: 1_724_410_000),
                provider: MeetingProviderSnapshot(provider: .openAIRealtime), state: .partial)
            second.durationSeconds = 482
            second.segments = [
                MeetingTranscriptSegment(
                    source: .microphone, startSeconds: 0, endSeconds: 4,
                    text: "The microphone transcript is still available while Mac audio needs attention.")!
            ]
            second.errorMessage = MeetingDiagnostics.text(
                forFailure: EngineFailure(
                    module: .audioInput, kind: .recoverable, code: "meeting-system-capture-ended", message: ""),
                source: .system)
            return [first, second]
        }()

        static var detailEntry: MeetingEntry { entries[0] }

        static func playbackURLs(for entry: MeetingEntry) -> [URL] {
            guard entry.id == entries[0].id else { return [] }
            return [
                URL(fileURLWithPath: "/tmp/viky-meeting-fixture-system.m4a"),
                URL(fileURLWithPath: "/tmp/viky-meeting-fixture-microphone.m4a"),
            ]
        }

        static let longSegments: [MeetingTranscriptSegment] = [
            (
                0, .system,
                "The system audio path should capture the browser and call applications without mixing in Viky Voice’s own sounds."
            ),
            (18, .microphone, "Let’s make the live status tell us whether audio is actually arriving."),
            (41, .system, "The transcript should be the main content on a dedicated page with actions close to it."),
            (69, .microphone, "Separate speaker labels and timestamps make a long transcript easier to scan."),
            (87, .system, "The list remains familiar because it follows the existing Recordings library."),
            (112, .microphone, "Search should cover both the transcript and the provider model."),
            (138, .system, "The source card should say Listening only when audio is actually arriving."),
            (165, .microphone, "Waiting is a normal state and should not look like a permission failure."),
            (194, .system, "A disconnected Mac audio source needs an inline recovery path."),
            (223, .microphone, "The detail page keeps the transcript dominant and avoids nested passage cards."),
            (252, .system, "Copy, Show in Finder, and Delete remain visible actions."),
            (281, .microphone, "The duration chip carries the same small violet treatment as Recordings."),
            (310, .system, "The model label is persisted with the meeting and stays visible in history."),
            (339, .microphone, "This final passage keeps the long-content render useful for visual review."),
        ].compactMap { start, source, text in
            MeetingTranscriptSegment(source: source, startSeconds: start, endSeconds: start + 6, text: text)
        }

        @ViewBuilder var content: some View {
            switch self {
            case .list, .grid, .empty: library
            case .detail:
                MeetingReviewView(
                    entry: Self.detailEntry, coordinator: nil, attempt: nil, onBack: {}, onShowInFinder: {},
                    onDelete: {}, onRetry: { _ in })
            case .live, .deferred, .liveFailure, .processing: monitor
            }
        }

        private var library: some View {
            MeetingLibraryView(
                entries: self == .empty ? [] : Self.entries, coordinator: nil, speakerModels: nil,
                playback: LibraryPlaybackController(), playbackURLs: Self.playbackURLs, speakerNames: [:],
                viewMode: .constant(self == .grid ? .grid : .list), searchText: .constant(""),
                actions: MeetingLibraryActions(open: { _ in }, delete: { _ in }, openFolder: {}))
        }

        private var monitor: some View {
            let isProcessing = self == .processing
            let deferred = self == .deferred
            let transcript = MeetingLiveTranscript()
            if !deferred {
                transcript.replace(with: Array(Self.longSegments.prefix(isProcessing ? 4 : 8)))
                if !isProcessing {
                    transcript.setPreview("We can review the first proof on Thursday.", for: .microphone)
                }
            }
            let mic = MeetingLevelTrace()
            let mac = MeetingLevelTrace()
            for index in 0..<MeetingLevelTrace.capacity {
                let phase = Float(index)
                mic.append(-36 + 19 * sin(phase / 3))
                mac.append(-40 + 22 * cos(phase / 4))
            }
            return MeetingLiveStudio(
                snapshot: MeetingLiveSnapshot(
                    state: isProcessing ? .transcribing : .recording, isReplaying: false, startsAfterStop: deferred,
                    modelLabel: deferred ? "Whisper Large v3 Turbo" : "Parakeet TDT v3",
                    startedAt: Date(timeIntervalSince1970: 1_724_500_000),
                    fixedElapsedSeconds: isProcessing ? 768 : 59, microphoneLabel: "System Default",
                    sourceStates: [
                        .microphone: .active,
                        .system: self == .liveFailure
                            ? .failed(
                                EngineFailure(
                                    module: .audioInput, kind: .recoverable, code: "fixture",
                                    message: "Mac audio disconnected"))
                            : .active,
                    ],
                    providerLabel: deferred ? "Groq" : "On-Device",
                    recordingID: Self.detailEntry.id, canControlRecording: !isProcessing, canStop: !isProcessing),
                transcript: transcript, levels: [.microphone: mic, .system: mac],
                speakerStore: nil, speakerModels: nil, elapsed: { _ in 59 },
                onPause: {}, onMute: {}, onStop: {}, onDiscard: { _ in })
        }
    }
#endif

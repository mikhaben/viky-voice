import AppKit
import SwiftUI
import Testing
import VikyEngineCore

@testable import VikyVoice

@MainActor
@Suite("Library and Meetings snapshots", .serialized, .timeLimit(.minutes(3)), IsolatedSettings())
struct LibrarySnapshotTests {
    fileprivate struct Look {
        let slug: String
        let theme: Theme
        let scheme: ColorScheme
        let appearance: NSAppearance.Name
        let backdrop: Color
    }

    private static let looks: [Look] = [
        Look(
            slug: "folio",
            theme: .folio,
            scheme: .light,
            appearance: .aqua,
            backdrop: Color(red: 0.894, green: 0.875, blue: 0.886)
        ),
        Look(
            slug: "prism-light",
            theme: .prism,
            scheme: .light,
            appearance: .aqua,
            backdrop: Color(red: 0.62, green: 0.69, blue: 0.80)
        ),
        Look(
            slug: "prism-dark",
            theme: .prism,
            scheme: .dark,
            appearance: .darkAqua,
            backdrop: Color(red: 0.16, green: 0.19, blue: 0.30)
        ),
    ]

    @Test("renders every Library pane, editor, Meetings screen, and live window in all three looks")
    func renderLibrarySnapshotsIfRequested() async throws {
        guard let outputDir = ProcessInfo.processInfo.environment["VIKY_SNAPSHOTS"], !outputDir.isEmpty else {
            return
        }
        let dirURL = URL(fileURLWithPath: outputDir, isDirectory: true)
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)

        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        TestDataRoot.activate()

        let root = TestDataRoot.url.appending(path: "lib-snapshots-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let defaults = SettingsPreferences.defaults
        let store = makeSyntheticStore(in: root)
        await store.whenLoaded()
        let appState = AppState(store: store)
        let textModels = LocalTextModelStore(
            root: root.appending(path: "TextModels"),
            transfer: { _, _, _ in throw CancellationError() }
        )
        await textModels.whenScanned()

        let meetingStore = MeetingStore(rootURL: root.appending(path: "Meetings"))
        let speakerStore = MeetingSpeakerStore(fileURL: root.appending(path: "speakers.json"))
        let coordinator = makeTestMeetingCoordinator(
            root: root.appending(path: "Meetings"),
            appState: appState,
            store: meetingStore,
            speakerStore: speakerStore
        ) { _, _, _ in ScriptedMeetingSession() }
        appState.configureMeetingCoordinator(coordinator)

        let entries = try await seedMeetings(in: meetingStore, coordinator: coordinator)

        for look in Self.looks {
            defaults.set(look.theme.id.rawValue, forKey: SettingsKeys.appTheme)

            defaults.set(LibraryViewMode.list.rawValue, forKey: SettingsKeys.recordingsViewMode)
            try await render(
                pageFrame(look: look) {
                    RecordingsListView(store: store, appState: appState)
                        .defaultAppStorage(defaults)
                },
                size: NSSize(width: 780, height: 680),
                look: look,
                to: dirURL.appending(path: "\(look.slug)-recordings-list.png")
            )

            defaults.set(LibraryViewMode.grid.rawValue, forKey: SettingsKeys.recordingsViewMode)
            try await render(
                pageFrame(look: look) {
                    RecordingsListView(store: store, appState: appState)
                        .defaultAppStorage(defaults)
                },
                size: NSSize(width: 780, height: 640),
                look: look,
                to: dirURL.appending(path: "\(look.slug)-recordings-grid.png")
            )

            try await render(
                backdropHost(look: look) {
                    let shape = RoundedRectangle(cornerRadius: look.theme.metrics.menuRadius, style: .continuous)
                    RecordingsSettingsPopover(store: store)
                        .defaultAppStorage(defaults)
                        .background {
                            if look.theme.id == .prism {
                                Surface(kind: .menu)
                            } else {
                                shape.fill(.fill(.menu))
                            }
                        }
                        .clipShape(shape)
                        .overlay {
                            shape.strokeBorder(.fill(.rim), lineWidth: look.theme.metrics.borderWidth)
                        }
                },
                size: NSSize(width: 470, height: 420),
                look: look,
                to: dirURL.appending(path: "\(look.slug)-recordings-settings.png")
            )

            defaults.set(LibraryViewMode.list.rawValue, forKey: SettingsKeys.transformationsViewMode)
            try await render(
                pageFrame(look: look) {
                    TransformationsListView(store: store, keychainBackend: InMemoryKeychain())
                        .environment(\.localTextModelStore, textModels)
                        .defaultAppStorage(defaults)
                },
                size: NSSize(width: 780, height: 620),
                look: look,
                to: dirURL.appending(path: "\(look.slug)-transformations-list.png")
            )

            defaults.set(LibraryViewMode.grid.rawValue, forKey: SettingsKeys.transformationsViewMode)
            try await render(
                pageFrame(look: look) {
                    TransformationsListView(store: store, keychainBackend: seededKeychain())
                        .environment(\.localTextModelStore, textModels)
                        .defaultAppStorage(defaults)
                },
                size: NSSize(width: 780, height: 620),
                look: look,
                to: dirURL.appending(path: "\(look.slug)-transformations-grid.png")
            )

            let samplePreset = store.transformations[0]
            try await render(
                backdropHost(look: look) {
                    TransformationEditorView(
                        title: "Edit Preset",
                        keychainBackend: InMemoryKeychain(),
                        preset: samplePreset,
                        initialTestInput: "uh let's push the release to thursday morning",
                        initialTestFailure: TransformationTestFailure.map(
                            HTTPError.server(401, "invalid_api_key"),
                            provider: .groq,
                            model: samplePreset.model
                        ),
                        onSave: { _ in }
                    )
                    .environment(\.localTextModelStore, textModels)
                },
                size: NSSize(width: 540, height: 660),
                look: look,
                to: dirURL.appending(path: "\(look.slug)-transformation-editor-error.png")
            )

            try await render(
                backdropHost(look: look) {
                    TransformationAPIKeyRepairSheet(
                        account: "groq",
                        providerLabel: "Groq",
                        keychainBackend: seededKeychain(),
                        verifyAPIKey: { _, _ in .valid },
                        onSaved: {},
                        onDone: {}
                    )
                },
                size: NSSize(width: 520, height: 320),
                look: look,
                to: dirURL.appending(path: "\(look.slug)-transformation-key-repair.png")
            )

            try await render(
                backdropHost(look: look) {
                    TransformationEditorView(
                        title: "Edit Preset",
                        keychainBackend: seededKeychain(),
                        preset: samplePreset,
                        initialTestInput: "uh let's push the release to thursday morning",
                        initialTestOutput: "Let’s move the release to Thursday morning.",
                        onSave: { _ in }
                    )
                    .environment(\.localTextModelStore, textModels)
                },
                size: NSSize(width: 540, height: 660),
                look: look,
                to: dirURL.appending(path: "\(look.slug)-transformation-editor-output.png")
            )

            defaults.set(LibraryViewMode.list.rawValue, forKey: SettingsKeys.snippetsViewMode)
            try await render(
                pageFrame(look: look) {
                    SnippetsListView(store: store)
                        .defaultAppStorage(defaults)
                },
                size: NSSize(width: 780, height: 560),
                look: look,
                to: dirURL.appending(path: "\(look.slug)-snippets-list.png")
            )

            defaults.set(LibraryViewMode.grid.rawValue, forKey: SettingsKeys.snippetsViewMode)
            try await render(
                pageFrame(look: look) {
                    SnippetsListView(store: store)
                        .defaultAppStorage(defaults)
                },
                size: NSSize(width: 780, height: 560),
                look: look,
                to: dirURL.appending(path: "\(look.slug)-snippets-grid.png")
            )

            try await render(
                backdropHost(look: look) {
                    SnippetEditorView(
                        title: "Edit Snippet",
                        snippet: store.snippets[0],
                        conflictError: "Already used by another snippet: my email",
                        onSave: { _ in [] }
                    )
                },
                size: NSSize(width: 520, height: 630),
                look: look,
                to: dirURL.appending(path: "\(look.slug)-snippet-editor.png")
            )

            try await render(
                studioFrame(look: look) {
                    MeetingLibraryView(
                        entries: entries,
                        coordinator: coordinator,
                        speakerModels: nil,
                        playback: LibraryPlaybackController(makePlayer: SilentFileAudioPlayer.init),
                        playbackURLs: { _ in [] },
                        speakerNames: ["speaker-1": "Elena"],
                        viewMode: .constant(.list),
                        searchText: .constant(""),
                        actions: MeetingLibraryActions(open: { _ in }, delete: { _ in }, openFolder: {})
                    )
                },
                size: NSSize(width: 780, height: 640),
                look: look,
                to: dirURL.appending(path: "\(look.slug)-meetings-list.png")
            )

            try await render(
                studioFrame(look: look) {
                    MeetingLibraryView(
                        entries: entries,
                        coordinator: coordinator,
                        speakerModels: nil,
                        playback: LibraryPlaybackController(makePlayer: SilentFileAudioPlayer.init),
                        playbackURLs: { _ in [] },
                        speakerNames: ["speaker-1": "Elena"],
                        viewMode: .constant(.grid),
                        searchText: .constant(""),
                        actions: MeetingLibraryActions(open: { _ in }, delete: { _ in }, openFolder: {})
                    )
                },
                size: NSSize(width: 780, height: 640),
                look: look,
                to: dirURL.appending(path: "\(look.slug)-meetings-grid.png")
            )

            try await render(
                studioFrame(look: look) {
                    MeetingReviewView(
                        entry: entries[0],
                        coordinator: coordinator,
                        attempt: nil,
                        onBack: {},
                        onShowInFinder: {},
                        onDelete: {},
                        onRetry: { _ in }
                    )
                    .environment(\.localTextModelStore, textModels)
                },
                size: NSSize(width: 820, height: 660),
                look: look,
                to: dirURL.appending(path: "\(look.slug)-meetings-review.png")
            )

            try await render(
                studioFrame(look: look) {
                    MeetingReviewView(
                        entry: entries[1],
                        coordinator: coordinator,
                        attempt: MeetingRetryAttempt(error: MeetingStatusText.replayDidNotFinish.rawValue),
                        onBack: {},
                        onShowInFinder: {},
                        onDelete: {},
                        onRetry: { _ in }
                    )
                    .environment(\.localTextModelStore, textModels)
                },
                size: NSSize(width: 820, height: 640),
                look: look,
                to: dirURL.appending(path: "\(look.slug)-meetings-recovery.png")
            )

            let liveTranscript = MeetingLiveTranscript()
            liveTranscript.replace(with: entries[0].segments)
            liveTranscript.setPreview("Let’s also double check the Q3 milestones.", for: .microphone)
            let micTrace = MeetingLevelTrace()
            let macTrace = MeetingLevelTrace()
            for index in 0..<MeetingLevelTrace.capacity {
                micTrace.append(-36 + 18 * sin(Float(index) / 3))
                macTrace.append(-40 + 20 * cos(Float(index) / 4))
            }

            try await render(
                studioFrame(look: look) {
                    MeetingLiveStudio(
                        snapshot: MeetingLiveSnapshot(
                            state: .recording,
                            isReplaying: false,
                            startsAfterStop: false,
                            modelLabel: "Parakeet TDT v3",
                            startedAt: Date(timeIntervalSince1970: 1_724_500_000),
                            fixedElapsedSeconds: 412,
                            microphoneLabel: "MacBook Pro Microphone",
                            sourceStates: [.microphone: .active, .system: .active],
                            speechError: nil,
                            providerLabel: "On-Device",
                            recordingID: entries[0].id,
                            canControlRecording: true,
                            canStop: true,
                            possibleSpeakerPickup: true
                        ),
                        transcript: liveTranscript,
                        levels: [.microphone: micTrace, .system: macTrace],
                        speakerStore: speakerStore,
                        speakerModels: nil,
                        elapsed: { _ in 412 },
                        onPause: {},
                        onMute: {},
                        onStop: {},
                        onDiscard: { _ in }
                    )
                },
                size: NSSize(width: 820, height: 640),
                look: look,
                to: dirURL.appending(path: "\(look.slug)-meetings-live-monitor.png")
            )

            try await render(
                studioFrame(look: look) {
                    MeetingLiveStudio(
                        snapshot: MeetingLiveSnapshot(
                            state: .transcribing,
                            isReplaying: true,
                            startsAfterStop: true,
                            modelLabel: "Whisper Large v3 Turbo",
                            startedAt: Date(timeIntervalSince1970: 1_724_500_000),
                            fixedElapsedSeconds: 618,
                            microphoneLabel: "Saved audio",
                            sourceStates: [.microphone: .stopped, .system: .stopped],
                            providerLabel: "Groq",
                            recordingID: entries[1].id,
                            canCancelProcessing: true,
                            savedReplayError: MeetingStatusText.speechFailed.rawValue,
                            hasSavedText: true
                        ),
                        transcript: liveTranscript,
                        levels: [.microphone: micTrace, .system: macTrace],
                        speakerStore: speakerStore,
                        speakerModels: nil,
                        elapsed: { _ in 618 },
                        onPause: {},
                        onMute: {},
                        onStop: {},
                        onDiscard: { _ in },
                        onCancelProcessing: {}
                    )
                },
                size: NSSize(width: 820, height: 640),
                look: look,
                to: dirURL.appending(path: "\(look.slug)-meetings-processing-cancel.png")
            )

            coordinator.liveTranscript.replace(with: entries[0].segments)
            coordinator.liveTranscript.setPreview("Sounds good, sending the summary now.", for: .system)
            try await render(
                backdropHost(look: look) {
                    MeetingLiveView(
                        coordinator: coordinator,
                        speakers: speakerStore,
                        models: .shared,
                        onClose: {},
                        onWillEditText: {}
                    )
                    .frame(width: 432, height: 550)
                },
                size: NSSize(width: 480, height: 600),
                look: look,
                to: dirURL.appending(path: "\(look.slug)-meeting-live-window.png")
            )
        }
    }

    private func seededKeychain() -> InMemoryKeychain {
        let kc = InMemoryKeychain()
        if let account = TransformProviderKind.groq.keychainAccount {
            kc.seed("sk-test-valid", account: account)
        }
        return kc
    }

    private func makeSyntheticStore(in root: URL) -> Store {
        let now = Date(timeIntervalSince1970: 1_724_500_000)
        let recordings = [
            RecordingEntry(
                id: UUID(),
                date: now,
                duration: 42,
                transcript: "Let’s ship the Folio theme first and inspect every library screen in all three looks.",
                transformedText:
                    "Let’s ship the Folio theme first and review every library screen across all three themes.",
                provider: "Parakeet",
                model: "Parakeet TDT v3",
                errorMessage: nil,
                fileName: "take-1.m4a",
                parts: [
                    RecordingPart(
                        index: 0, start: 0, end: 20, text: "Let’s ship the Folio theme first.", failureReason: nil,
                        silent: false),
                    RecordingPart(
                        index: 1, start: 20, end: 42, text: "And inspect every library screen.", failureReason: nil,
                        silent: false),
                ]
            ),
            RecordingEntry(
                id: UUID(),
                date: now.addingTimeInterval(-3600),
                duration: 18,
                transcript: "",
                transformedText: nil,
                provider: "Groq",
                model: "whisper-large-v3-turbo",
                errorMessage: "Groq rejected the API key. Check the key in Settings → API Keys.",
                fileName: "take-2.m4a"
            ),
            RecordingEntry(
                id: UUID(),
                date: now.addingTimeInterval(-7200),
                duration: 11,
                transcript: "",
                transformedText: nil,
                provider: "Parakeet",
                model: "Parakeet TDT v3",
                errorMessage: nil,
                fileName: "take-3.m4a"
            ),
        ]
        let presets = [
            TransformationPreset(
                id: UUID(),
                name: "Email Polish",
                provider: .groq,
                model: TranscriptionCatalog.defaultTransformModel(for: .groq),
                systemPrompt: "Rewrite as a clear, concise email while keeping my tone."
            ),
            TransformationPreset(
                id: UUID(),
                name: "Local Cleanup",
                provider: .local,
                model: LocalTextModelCatalog.qwen3Instruct.id,
                systemPrompt: "Fix grammar and punctuation only."
            ),
        ]
        let snippets = [
            Snippet(triggers: ["my email", "work email"], expansion: "alex@viky.example", isEnabled: true),
            Snippet(triggers: ["meeting link"], expansion: "https://meet.example/alex-room", isEnabled: false),
        ]
        let store = Store(load: {
            Store.LoadedData(recordings: recordings, transformations: presets, snippets: snippets)
        })
        store.activeTransformationID = presets[0].id
        return store
    }

    private func seedMeetings(in store: MeetingStore, coordinator: MeetingCoordinator) async throws -> [MeetingEntry] {
        var first = try await store.begin(
            provider: MeetingProviderSnapshot(provider: .localParakeet),
            processing: MeetingProcessingSnapshot(
                speakerLabels: true,
                cleanupEnabled: false,
                cleanupProvider: .groq,
                cleanupModel: "llama",
                summaryModelID: LocalTextModelCatalog.qwen3Instruct.id
            )
        )
        first.state = .completed
        first.enhancement = .done
        first.primaryTranscriptionComplete = true
        first.durationSeconds = 1_420
        first.segments = [
            try #require(
                MeetingTranscriptSegment(
                    source: .microphone, startSeconds: 0, endSeconds: 8,
                    text: "Welcome everyone, let’s review the Folio and Prism library designs today.")),
            try #require(
                MeetingTranscriptSegment(
                    source: .system, startSeconds: 9, endSeconds: 20,
                    text:
                        "The cream cards on lilac paper look crisp, and keeping the list layout makes it feel immediately familiar.",
                    speakerID: "speaker-1")),
            try #require(
                MeetingTranscriptSegment(
                    source: .microphone, startSeconds: 21, endSeconds: 32,
                    text:
                        "Agreed. We also fixed the transformation test errors so an invalid key can be repaired right inside the editor."
                )),
        ]
        try await store.persist(first)
        let hash = coordinator.summaries.currentSource(for: first).hash
        try await store.writeSummary(
            MeetingSummaryRecord(
                modelID: LocalTextModelCatalog.qwen3Instruct.id,
                sourceHash: hash,
                phase: .ready(
                    text:
                        "Summary: Reviewed Folio and Prism library styling and inline error handling.\nDecisions: Keep list/grid layouts and surface transformation test fixes in place.\nAction items: Inspect renders in all three looks.",
                    generatedAt: Date()
                )
            ),
            for: first.id
        )

        var second = try await store.begin(provider: MeetingProviderSnapshot(provider: .openAIRealtime))
        second.state = .partial
        second.enhancement = .failed
        second.enhancementErrorMessage = MeetingStatusText.labelsIncomplete.rawValue
        second.primaryTranscriptionComplete = false
        second.hasRecoveryAudio = true
        second.hasMicrophoneAudio = true
        second.hasSystemAudio = true
        second.durationSeconds = 325
        second.laneOutcomes = [.microphone: .captured, .system: .truncated]
        second.errorMessage = "Viky couldn’t record all of the Mac audio."
        try await store.persist(second)

        return [first, second]
    }

    private func pageFrame<Content: View>(look: Look, @ViewBuilder content: () -> Content) -> some View {
        ZStack {
            look.backdrop
            ScrollView {
                content()
                    .padding(look.theme.metrics.panePadding)
                    .environment(\.panePadding, look.theme.metrics.panePadding)
            }
            .background { Surface(kind: .page) }
            .overlay {
                if look.theme.id == .folio { PaperGrainOverlay() }
            }
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .padding(20)
        }
        .themed(look.theme, colorScheme: look.scheme)
    }

    private func studioFrame<Content: View>(look: Look, @ViewBuilder content: () -> Content) -> some View {
        ZStack {
            look.backdrop
            ScrollView {
                content()
                    .padding(look.theme.metrics.panePadding)
                    .environment(\.panePadding, look.theme.metrics.panePadding)
            }
            .background { Surface(kind: .page) }
            .overlay {
                if look.theme.id == .folio { PaperGrainOverlay() }
            }
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .padding(20)
        }
        .themed(look.theme, colorScheme: look.scheme)
    }

    private func backdropHost<Content: View>(look: Look, @ViewBuilder content: () -> Content) -> some View {
        ZStack {
            look.backdrop
            content()
        }
        .themed(look.theme, colorScheme: look.scheme)
    }

    private func render<V: View>(
        _ view: V,
        size: NSSize,
        look: Look,
        to url: URL
    ) async throws {
        let hosting = NSHostingView(rootView: view)
        hosting.sizingOptions = []
        hosting.appearance = NSAppearance(named: look.appearance)
        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: 40, y: 40), size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: look.appearance)
        window.contentView = hosting
        window.orderFrontImperceptibly()
        defer { window.close() }

        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.layoutSubtreeIfNeeded()
        spinMainRunLoop(0.08)
        hosting.layoutSubtreeIfNeeded()

        let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        let data = try #require(rep.representation(using: .png, properties: [:]))
        try data.write(to: url)
    }

    private func spinMainRunLoop(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }
}

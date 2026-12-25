import AppKit
import VikyEngineCore

extension StatusWidgetController {
    private var testStateActive: Bool {
        testVisualState != nil || testCard != nil || testBadge != nil || testTranscriptTask != nil
    }

    private static let testTranscriptText = """
        The quick brown fox jumps over the lazy dog while the widget glass grows line by line \
        beneath it. Each new fragment locks onto the last, the card stretches to four lines, and \
        after that the oldest words dissolve into the top fade as the newest keep arriving at the \
        bottom edge until the take finally ends and the transcript lingers for a moment.
        """

    func startTestTranscriptStream() {
        guard isCaptureIdle else { return }
        testTranscriptTask?.cancel()
        let words = Self.testTranscriptText.split(separator: " ").map(String.init)
        testTranscriptTask = Task { @MainActor [weak self] in
            LiveTranscriptCenter.shared.beginTake()
            var index = 0
            while index < words.count {
                guard !Task.isCancelled else { return }
                guard self?.isCaptureIdle == true else {
                    self?.testTranscriptTask = nil
                    return
                }
                let next = min(index + 3, words.count)
                LiveTranscriptCenter.shared.ingest(
                    partialText: words[index..<next].joined(separator: " "), state: .locked)
                index = next
                try? await Task.sleep(for: .seconds(0.35))
            }
            guard !Task.isCancelled else { return }
            LiveTranscriptCenter.shared.endTake(after: 2)
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.testTranscriptTask = nil
        }
    }

    func armTestTranscriptForcerIfNeeded() {
        guard DebugSink.isEnabled,
            ProcessInfo.processInfo.environment["VIKY_TEST_TRANSCRIPT"] == "1"
        else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            self.startTestTranscriptStream()
        }
    }

    private static func inert(_ card: WidgetCard) -> WidgetCard {
        var card = card
        let clear: @MainActor () -> Void = { StatusWidgetController.shared.clearAllTestOverrides() }
        card.actions = card.actions.map { WidgetCard.Action(label: $0.label, role: $0.role, handler: clear) }
        if card.dismiss != nil { card.dismiss = clear }
        if card.setExpanded != nil {
            card.setExpanded = { expanded in
                StatusWidgetController.shared.testCard?.isExpanded = expanded
                StatusWidgetController.shared.render()
            }
        }
        return card
    }

    private static func approvalCard(summary: String, isDestructive: Bool) -> WidgetCard {
        inert(
            approvalCard(
                MCPApprovalRequest(
                    id: UUID(), clientLabel: MCPApprovalRequest.claimPrefix + "Claude Code", summary: summary,
                    isDestructive: isDestructive)))
    }

    private static func errorCard(
        _ error: any Error, phase: FailurePhase? = nil, account: String? = nil
    ) -> WidgetCard? {
        let center = WidgetCardCenter()
        center.postError(error, phase: phase, account: account)
        return center.errorCard.map { inert(errorCard($0)) }
    }

    private static func takeCard(elapsed: TimeInterval, remaining: TimeInterval?, transcript: Bool) -> WidgetCard? {
        resolveActiveCard(
            take: TimedTake(
                id: UUID(), startedAt: Date().addingTimeInterval(-elapsed),
                stopsAt: remaining.map { Date().addingTimeInterval($0) }),
            transcript: transcript
        ).map(inert)
    }

    private static func meetingCard(
        _ phase: MeetingWidgetPhase, elapsed: TimeInterval = 0, lost: [MeetingAudioSource] = []
    ) -> WidgetCard? {
        resolveActiveCard(
            meeting: MeetingWidgetSnapshot(
                phase: phase, startedAt: Date().addingTimeInterval(-elapsed), lostSources: lost, stop: {})
        ).map(inert)
    }

    private struct TestPreset {
        let title: String
        var state: WidgetVisualState?
        var card: WidgetCard?
        var badge: WidgetBadge?
    }

    private static var presetGroups: [[TestPreset]] {
        let countdown = TimeInterval(AppState.maximumTakeWarningLead.components.seconds)
        return [
            [
                TestPreset(title: "Idle", state: .idle), TestPreset(title: "Listening", state: .listening),
                TestPreset(title: "Warming up", state: .idle, card: resolveActiveCard(status: .warming)),
                TestPreset(title: "Recording", state: .recording), TestPreset(title: "Processing", state: .processing),
                TestPreset(title: "Speaking", state: .speaking),
            ],
            [
                TestPreset(
                    title: "Waiting for Microphone", state: .startingSlowly,
                    card: resolveActiveCard(status: .waitingForMicrophone)),
                TestPreset(
                    title: "Still Processing", state: .processingStalled,
                    card: resolveActiveCard(status: .stillProcessing)),
                TestPreset(title: "Paused", state: .paused, card: resolveActiveCard(status: .paused)),
                TestPreset(title: "Cancelled", state: .cancelled, card: resolveActiveCard(status: .cancelled)),
                TestPreset(title: "No Speech", state: .idle, card: resolveActiveCard(status: .noSpeech)),
                TestPreset(
                    title: "Microphone Unavailable", state: .idle,
                    card: resolveActiveCard(status: .microphoneUnavailable("Microphone disconnected")).map(inert)),
            ],
            [
                TestPreset(
                    title: "Approval",
                    card: approvalCard(summary: "set the transcription provider to Groq", isDestructive: false)),
                TestPreset(
                    title: "Destructive Approval",
                    card: approvalCard(summary: "delete the snippet “weekly update”", isDestructive: true)),
                TestPreset(title: "Missing Key Error", card: errorCard(TranscriptionError.missingAPIKey("Groq"))),
                TestPreset(
                    title: "Server Error",
                    card: errorCard(
                        HTTPError.server(
                            500, #"{"error": {"message": "The server had an error processing your request."}}"#),
                        phase: .transcription)),
            ],
            [
                TestPreset(
                    title: "Long Take", state: .recording,
                    card: takeCard(elapsed: 683, remaining: nil, transcript: false)),
                TestPreset(
                    title: "Long Take Countdown", state: .recording,
                    card: takeCard(elapsed: 0, remaining: countdown, transcript: false)),
                TestPreset(title: "Preparing Model", state: .idle, card: preparingModelCard),
                TestPreset(
                    title: "Downloading Model", state: .idle,
                    card: resolveActiveCard(download: (id: "test-download", label: "Downloading model"))),
                TestPreset(
                    title: "Download Failed", state: .idle,
                    card: resolveActiveCard(
                        downloadFailure: (
                            id: "test-download", message: "The connection failed before the download finished."
                        )
                    ).map(inert)),
            ],
            [
                TestPreset(title: "Meeting Preparing", state: .starting, card: meetingCard(.preparing)),
                TestPreset(title: "Meeting Recording", state: .recording, card: meetingCard(.recording)),
                TestPreset(
                    title: "Meeting Source Lost", state: .recording,
                    card: meetingCard(.recording, elapsed: 3_661, lost: [.system])),
                TestPreset(title: "Meeting Processing", state: .processing, card: meetingCard(.processing)),
            ],
            [
                TestPreset(title: "Queue Badge (2)", badge: WidgetBadge(count: 2, failed: false)),
                TestPreset(title: "Queue Badge (12)", badge: WidgetBadge(count: 12, failed: false)),
                TestPreset(title: "Failure Badge (1)", badge: WidgetBadge(count: 1, failed: true)),
            ],
        ]
    }

    func makeTestStatesItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Test States", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        for group in Self.presetGroups {
            for preset in group {
                let entry = testItem(preset.title, #selector(selectTestPreset(_:)))
                entry.representedObject = preset
                submenu.addItem(entry)
            }
            submenu.addItem(.separator())
        }
        submenu.addItem(testItem("Live Transcript (streaming)", #selector(selectTestTranscript)))
        submenu.addItem(.separator())
        let clear = testItem("Clear Test State", #selector(clearTestState))
        clear.isEnabled = testStateActive
        submenu.addItem(clear)
        item.submenu = submenu
        return item
    }

    private func testItem(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func selectTestPreset(_ sender: NSMenuItem) {
        guard let preset = sender.representedObject as? TestPreset else { return }
        testVisualState = preset.state
        testCard = preset.card
        testBadge = preset.badge
        render()
    }

    @objc private func selectTestTranscript() { startTestTranscriptStream() }
    @objc private func clearTestState() { clearAllTestOverrides() }
}

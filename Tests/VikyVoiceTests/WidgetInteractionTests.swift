import AppKit
import Testing
import VikyEngineCore

@testable import VikyVoice

@MainActor
@Suite("Widget interaction", .serialized, IsolatedSettings())
struct WidgetInteractionTests {
    private func controlCenters(_ widget: MountedWidget) -> [NSPoint] {
        widget.views(of: WidgetInteractiveRegionView.self)
            .map { $0.convert(NSPoint(x: $0.bounds.midX, y: $0.bounds.midY), to: widget.interaction) }
            .sorted { $0.x < $1.x }
    }

    private func click(_ point: NSPoint, in widget: MountedWidget) async throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(
                NSEvent.mouseEvent(
                    with: type, location: widget.interaction.convert(point, to: nil), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: widget.panel.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
            widget.panel.sendEvent(event)
        }
        await widget.settle()
    }

    @Test("buttons take their own clicks and the rest of the card belongs to the widget")
    func cardHitTesting() async throws {
        let widget = try MountedWidget()
        defer { widget.tearDown() }
        var pressed: [String] = []
        let card = WidgetCard(
            kind: .approval, message: "Client", detail: "Wants to delete the recording.",
            actions: [
                WidgetCard.Action(label: "Reject", role: .ghost) { pressed.append("Reject") },
                WidgetCard.Action(label: "Approve", role: .destructive) { pressed.append("Approve") },
            ])
        await widget.show(card)
        let controls = controlCenters(widget)
        #expect(controls.count == 2)
        #expect(controls.allSatisfy { widget.interaction.isControl(at: $0) })
        let corner = NSPoint(x: 30, y: widget.interaction.bounds.maxY - 8)
        #expect(widget.interaction.isControl(at: corner) == false)
        #expect(
            widget.interaction.hitTest(widget.interaction.convert(corner, to: widget.interaction.superview))
                === widget.interaction)

        try await click(corner, in: widget)
        #expect(pressed.isEmpty)
        try await click(controls[0], in: widget)
        #expect(pressed == ["Reject"])
        try await click(controls[1], in: widget)
        #expect(pressed == ["Reject", "Approve"])
    }

    @Test(
        "timed capture and its live transcript leave Stop in the context menu",
        arguments: [
            (WidgetStyle.matrix, false), (.matrix, true), (.ember, false), (.ember, true),
        ])
    func timerHasNoInlineStop(style: WidgetStyle, streams: Bool) async throws {
        let widget = try MountedWidget(style: style)
        defer { widget.tearDown() }
        let take = TimedTake(id: UUID(), startedAt: Date(), stopsAt: nil)
        if streams {
            LiveTranscriptCenter.shared.beginTake()
            LiveTranscriptCenter.shared.ingest(partialText: "some live words", state: .preview)
        }
        await widget.show(
            StatusWidgetController.resolveActiveCard(
                take: take, stopTake: nil, transcript: streams), state: .recording)
        #expect(controlCenters(widget).isEmpty)
    }

    @Test("clicking a compact error opens it, and its Dismiss clears that error")
    func compactErrorExpands() async throws {
        let widget = try MountedWidget()
        defer { widget.tearDown() }
        WidgetCardCenter.shared.postError(TranscriptionError.missingAPIKey("Groq"))
        await widget.settle()
        #expect(WidgetCardCenter.shared.errorCard?.isExpanded == false)
        let compact = widget.panel.frame
        try await click(NSPoint(x: widget.interaction.bounds.midX, y: widget.interaction.bounds.midY), in: widget)
        #expect(WidgetCardCenter.shared.errorCard?.isExpanded == true)
        #expect(widget.panel.frame.height > compact.height)

        let dismiss = try #require(
            controlCenters(widget).filter { $0.y > widget.interaction.bounds.midY }.max { $0.x < $1.x })
        try await click(dismiss, in: widget)
        #expect(WidgetCardCenter.shared.errorCard == nil)
    }

    @Test("each failed microphone binding offers Recording settings and can be dismissed once")
    func microphoneBindingErrorDismissesOnce() async throws {
        let widget = try MountedWidget()
        defer { widget.tearDown() }
        let failure = EngineFailure(
            module: .audioInput, kind: .recoverable, code: "input-device-changed",
            message: "capture was authorized for device expected, but the graph bound other")
        var previousCard: UUID?
        for _ in 0..<2 {
            widget.appState.startRecording(openSession: { config in
                let assembly = scriptedAssembly(input: RefusingAudioInput(failure: failure))
                return try await DictationSessionFactory.make(config, assembly: assembly)
            })
            try #require(
                await pollUntil {
                    widget.appState.presentationState == .microphoneUnavailable
                        && WidgetCardCenter.shared.errorCard != nil
                })
            await widget.settle()
            let error = try #require(WidgetCardCenter.shared.errorCard)
            let card = StatusWidgetController.errorCard(error)
            #expect(error.id != previousCard)
            previousCard = error.id
            #expect(error.fix == .settings(.recording, focus: nil))
            #expect(card.actions.map(\.label) == ["Fix in Settings"])
            #expect(card.copyText?.isEmpty == false)

            if !error.isExpanded {
                let bounds = widget.interaction.bounds
                try await click(NSPoint(x: bounds.midX, y: bounds.midY), in: widget)
            }
            #expect(WidgetCardCenter.shared.errorCard?.isExpanded == true)
            let dismiss = try #require(
                controlCenters(widget).filter { $0.y > widget.interaction.bounds.midY }.max { $0.x < $1.x })
            try await click(dismiss, in: widget)
            #expect(WidgetCardCenter.shared.errorCard == nil)
            #expect(widget.interaction.accessibilityLabel() == "Viky Voice")
            #expect(widget.appState.presentationState == .microphoneUnavailable)
        }
    }

    @Test("the widget starts, pauses and resumes the same recording without muting Viky")
    func recordingClicks() async throws {
        let widget = try MountedWidget()
        defer { widget.tearDown() }
        let menu = try #require(widget.interaction.contextMenu)
        func actions() -> [String] {
            widget.controller.menuNeedsUpdate(menu)
            return menu.items.prefix(while: { !$0.isSeparatorItem }).map(\.title)
        }
        func press() async throws {
            let bounds = widget.interaction.bounds
            try await click(NSPoint(x: bounds.midX, y: bounds.midY), in: widget)
        }
        #expect(actions().contains("Start recording"))
        try await press()
        #expect(widget.appState.captureState == .recording)
        let id = try #require(widget.appState.activeTake?.id)
        #expect(actions() == ["Pause recording", "Mute mic", "Stop recording", "Cancel recording"])
        try await press()
        #expect(!widget.appState.isPaused)
        #expect(widget.appState.captureState == .recording)
        #expect(actions() == ["Resume recording", "Mute mic", "Stop recording", "Cancel recording"])
        #expect(widget.interaction.toolTip?.contains("PAUSED") == true)
        try await press()
        #expect(actions().first == "Pause recording")
        #expect(widget.appState.activeTake?.id == id)
        #expect(widget.appState.activeTake?.isPaused == false)
        #expect(widget.appState.captureState == .recording)
        await widget.appState.cancelDictation()
        await widget.settle()
        #expect(widget.interaction.toolTip?.contains("Cancelled") == true)
        #expect(widget.appState.captureState == .idle)
        widget.appState.startRecording()
        await widget.settle()
        #expect(widget.interaction.toolTip?.contains("Cancelled") == false)
        widget.appState.toggleRecordingPause()
        #expect(widget.appState.activeTake?.isPaused == true)
        widget.appState.toggleRecordingPause()
        #expect(widget.appState.activeTake?.isPaused == false)
        await widget.appState.cancelDictation()
    }

    @Test("Detailed View follows the checkmark and only mounts capture controls during a take")
    func detailedView() async throws {
        let widget = try MountedWidget()
        defer { widget.tearDown() }
        let menu = try #require(widget.interaction.contextMenu)
        let host = try #require(widget.views(of: FirstMouseHostingView<StatusWidgetContent>.self).first)
        func selectDetailedView() throws {
            widget.controller.menuNeedsUpdate(menu)
            let index = try #require(menu.items.firstIndex { $0.title == "Detailed View" })
            menu.performActionForItem(at: index)
        }

        widget.controller.menuNeedsUpdate(menu)
        #expect(menu.items.first { $0.title == "Detailed View" }?.state == .off)
        try selectDetailedView()
        await widget.settle()
        #expect(host.rootView.recording?.elapsed == nil)
        #expect(controlCenters(widget).isEmpty)

        widget.appState.startRecording()
        await widget.settle()
        let id = try #require(widget.appState.activeTake?.id)
        widget.controller.menuNeedsUpdate(menu)
        #expect(menu.items.count(where: \.isSeparatorItem) == 2)
        #expect(menu.items.first { $0.title == "Detailed View" }?.state == .on)
        #expect(!menu.items.contains { $0.title == "Pause Viky" })
        let controls = controlCenters(widget)
        try #require(controls.count == 2)
        let elapsed = try #require(host.rootView.recording?.elapsed)
        let date = Date()
        #expect(elapsed(date + 2) > elapsed(date))
        try await click(controls[0], in: widget)
        #expect(widget.appState.activeTake?.id == id)
        #expect(widget.interaction.toolTip?.contains("MIC MUTED") == true)
        try await click(try #require(controlCenters(widget).last), in: widget)
        #expect(widget.appState.activeTake?.isPaused == true)
        let pausedElapsed = try #require(host.rootView.recording?.elapsed)
        #expect(pausedElapsed(date + 2) == pausedElapsed(date))
        try await click(try #require(controlCenters(widget).last), in: widget)
        #expect(widget.appState.activeTake?.isPaused == false)
        #expect(widget.interaction.toolTip?.contains("MIC MUTED") == true)

        try selectDetailedView()
        await widget.settle()
        #expect(controlCenters(widget).isEmpty)
        await widget.appState.cancelDictation()
    }

    @Test("idle and meeting menus put take commands, view options and app actions in order")
    func meetingMenuGroups() async throws {
        let widget = try MountedWidget()
        defer { widget.tearDown() }
        let root = TestDataRoot.url.appending(path: "widget-meeting-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let coordinator = makeTestMeetingCoordinator(
            root: root, appState: widget.appState, store: MeetingStore(rootURL: root)
        ) { _, _, _ in ScriptedMeetingSession() }
        widget.appState.configureMeetingCoordinator(coordinator)
        let menu = try #require(widget.interaction.contextMenu)
        func groups() -> [[String]] {
            widget.controller.menuNeedsUpdate(menu)
            return menu.items.split(whereSeparator: \.isSeparatorItem).map { $0.map(\.title) }
        }

        let view = ["Detailed View", "Recording Mode", "Widget Animation"]
        #expect(
            groups() == [
                ["Start recording", "Start meeting recording"], view, ["Pause Viky", "Settings…", "Quit"],
            ])
        await coordinator.startWithConsentForTesting()
        #expect(await waitForObserved(within: .seconds(2)) { coordinator.canControlRecording })
        await widget.settle()
        #expect(
            groups() == [
                ["Pause meeting", "Mute mic", "Stop meeting", "Cancel meeting…"], view, ["Settings…", "Quit"],
            ])
        let bounds = widget.interaction.bounds
        try await click(NSPoint(x: bounds.midX, y: bounds.midY), in: widget)
        #expect(coordinator.isRecordingPaused)
        #expect(groups().first?.first == "Resume meeting")
        #expect(controlCenters(widget).isEmpty)
        await coordinator.stop()
    }

    @Test("the injected route fits above compact feedback and its menu can stop routing")
    func compactRoute() async throws {
        let widget = try MountedWidget(style: .fluid)
        defer { widget.tearDown() }
        let label = "Team workspace and dictation tools"
        let router = widget.appState.dictationRouter
        router.claim(clientLabel: label, leaseSeconds: DictationRouter.leaseDefaultSeconds)
        defer { router.release(reason: .released) }
        for status in [WidgetStatus.paused, .cancelled] {
            await widget.show(StatusWidgetController.resolveActiveCard(status: status))
            #expect(widget.panel.frame.width >= WidgetRouteTag.width(for: label))
        }
        let menu = NSMenu()
        widget.controller.menuNeedsUpdate(menu)
        let stop = try #require(menu.items.firstIndex { $0.title == "Stop routing to \(label)" })
        menu.performActionForItem(at: stop)
        #expect(router.isRouting == false)
    }

    @Test("resuming globally paused Viky does not begin a recording")
    func resumeViky() async throws {
        let widget = try MountedWidget()
        defer { widget.tearDown() }
        widget.appState.togglePause()
        await widget.settle()
        let bounds = widget.interaction.bounds
        try await click(NSPoint(x: bounds.midX, y: bounds.midY), in: widget)
        #expect(!widget.appState.isPaused)
        #expect(widget.appState.captureState == .idle)
    }

    @Test(
        "the compact feedback labels leave the selected animation at its full height",
        arguments: WidgetStyle.allCases)
    func compactFeedback(style: WidgetStyle) async throws {
        let widget = try MountedWidget(style: style)
        defer { widget.tearDown() }
        for (status, state, extra) in [
            (WidgetStatus.warming, WidgetVisualState.idle, CGFloat(86)),
            (.paused, .paused, 75), (.cancelled, .cancelled, 78), (.noSpeech, .idle, 78),
        ] {
            await widget.show(StatusWidgetController.resolveActiveCard(status: status), state: state)
            let host = try #require(widget.views(of: WidgetAnimationHostView.self).first)
            let signal = try #require(host.mountedComponent)
            #expect(signal.frame.size == style.widgetSize)
            #expect(abs(widget.panel.frame.width - style.widgetSize.width - extra) <= 1)
            #expect(abs(widget.panel.frame.height - style.widgetSize.height) <= 1)
        }
    }

    @Test("a click begun during a take cannot restart capture if the take ends before release")
    func pressSurvivesChange() async throws {
        let widget = try MountedWidget()
        defer { widget.tearDown() }
        widget.appState.startRecording()
        await widget.settle()
        widget.interaction.onPressBegan?()
        widget.appState.togglePause()
        await widget.settle()
        widget.interaction.onLeftClick?()
        #expect(widget.appState.isPaused)
        #expect(widget.appState.captureState == .idle)
        #expect(widget.appState.activeTake == nil)
    }
}

import AppKit
import SwiftUI
import Testing
import VikyEngineCore

@testable import VikyVoice

@MainActor
@Suite("Meeting studio pane", .serialized, .timeLimit(.minutes(2)), IsolatedSettings())
struct MeetingStudioPaneTests {
    private static let nearEnd: CGFloat = 60

    @Test("approval, recording, Stop and the saved review work at the minimum and roomy widths", arguments: [530, 750])
    func meetingRunsFromApprovalToReview(width: CGFloat) async throws {
        let studio = try StudioFixture()
        defer { studio.removeFiles() }
        let mounted = Mounted(
            ScrollView { MeetingsPane(appState: studio.appState).padding(16) }, size: NSSize(width: width, height: 680))
        defer { mounted.close() }
        await mounted.pump(0.4)

        studio.coordinator.start()
        #expect(await mounted.wait { mounted.window.attachedSheet != nil })
        studio.coordinator.cancelStart()
        #expect(await mounted.wait { mounted.window.attachedSheet == nil })
        #expect(!studio.session.captureStarted)

        studio.coordinator.start()
        #expect(await mounted.wait { mounted.window.attachedSheet != nil })
        await studio.coordinator.confirmStart()?.value
        #expect(await mounted.wait { studio.coordinator.state == .recording && mounted.window.attachedSheet == nil })
        studio.coordinator.handleForTesting(
            .transcriptSegment(StudioFixture.segment(0, text: "We open on Friday.")))
        await mounted.pump(0.4)

        try await mounted.clickControl(identifier: "monitor-stop")
        #expect(await mounted.wait { !studio.coordinator.isActive })
        #expect(studio.coordinator.store.entries.count == 1)
    }

    @Test("a meeting recorded or opened earlier is still open after visiting another pane")
    func openMeetingSurvivesNavigation() async throws {
        let studio = try StudioFixture()
        defer { studio.removeFiles() }
        let coordinator = studio.coordinator
        await coordinator.startWithConsentForTesting()
        coordinator.handleForTesting(.transcriptSegment(StudioFixture.segment(0, text: "We open on Friday.")))
        await coordinator.stop()
        let recorded = try #require(coordinator.store.entries.first?.id)
        #expect(coordinator.openMeetingID == recorded)

        for _ in 0..<2 {
            let pane = Mounted(
                ScrollView { MeetingsPane(appState: studio.appState).padding(16) },
                size: NSSize(width: 750, height: 680))
            defer { pane.close() }
            await pane.pump(0.4)
            try await pane.clickControl(identifier: "meeting-review-back")
            #expect(await pane.wait { coordinator.openMeetingID == nil })
            await pane.pump(0.3)
            try await pane.clickControl(identifier: "meeting-library-first-row")
            #expect(await pane.wait { coordinator.openMeetingID == recorded })
        }
    }

    @Test("a late speech failure cannot hide a lost microphone behind an older error")
    func captureWarningSurvivesLateSpeechFailure() async throws {
        let studio = try StudioFixture()
        defer { studio.removeFiles() }
        let coordinator = studio.coordinator
        let errors = WidgetCardCenter()
        errors.postError(TranscriptionError.missingAPIKey("Groq"))
        let error = try #require(errors.errorCard)
        await coordinator.startWithConsentForTesting()
        let capture = EngineFailure(
            module: .audioInput, kind: .recoverable, code: "meeting-microphone-start-failed", message: "No input")
        let speech = EngineFailure(module: .stt, kind: .recoverable, code: "http-403", message: "Refused")
        coordinator.handleForTesting(.sourceState(.system, .active))
        coordinator.handleForTesting(.sourceState(.microphone, .failed(capture)))
        coordinator.handleForTesting(.sourceState(.microphone, .failed(speech)))
        #expect(coordinator.sourceStates[.system] == .active)
        #expect(coordinator.sourceStates[.microphone] == .failed(capture))
        let meeting = MeetingWidgetSnapshot(
            phase: .recording, startedAt: try #require(coordinator.startedAt),
            lostSources: MeetingWidgetSnapshot.lostSources(in: coordinator.sourceStates), stop: {})
        let card = try #require(StatusWidgetController.resolveActiveCard(error: error, meeting: meeting))
        #expect(card.warnings == ["Mic disconnected"])
        #expect(card.stop != nil)
        coordinator.handleForTesting(.sourceState(.microphone, .active))
        coordinator.handleForTesting(.sourceState(.microphone, .failed(speech)))
        #expect(coordinator.sourceStates[.microphone] == .failed(speech))
        #expect(MeetingWidgetSnapshot.lostSources(in: coordinator.sourceStates).isEmpty)
        await coordinator.stop()
    }

    @Test("level and preview updates leave the committed transcript unobserved and unchanged")
    func metersDoNotTouchTheTranscript() async throws {
        let studio = try StudioFixture()
        defer { studio.removeFiles() }
        await studio.coordinator.startWithConsentForTesting()
        let transcript = studio.coordinator.liveTranscript
        for index in 0..<200 { try transcript.add(raw: StudioFixture.segment(index, text: "turn \(index)")) }
        #expect(transcript.committedRows.count == 200)
        let changes = ChangeCount()
        withObservationTracking {
            _ = (transcript.committedRows, transcript.wordCount, transcript.isEmpty)
        } onChange: {
            changes.record()
        }
        for index in 0..<120 {
            studio.coordinator.handleForTesting(.sourceLevel(.microphone, dbFS: Float(-60 + index % 50)))
            studio.coordinator.handleForTesting(.transcriptPreview(.system, text: "partial \(index)"))
        }
        #expect(changes.value == 0)
        #expect(studio.coordinator.levelTraces[.microphone]?.levels.count == MeetingLevelTrace.capacity)
        #expect(transcript.previewRows.map(\.text) == ["partial 119"])
        studio.coordinator.handleForTesting(.transcriptSegment(StudioFixture.segment(200, text: "two words")))
        #expect(transcript.committedRows.count == 201)
        #expect(changes.value == 1)
        await studio.coordinator.stop()
    }

    @Test("turns added out of order match a transcript loaded whole, also after speaker changes")
    func incrementalTranscriptMatchesAFullLoad() throws {
        let segments = (0..<60).map { StudioFixture.segment($0, text: String(repeating: "word ", count: $0 % 5 + 1)) }
        let incremental = MeetingLiveTranscript()
        for segment in segments.enumerated().sorted(by: { ($0.offset * 37) % 60 < ($1.offset * 37) % 60 }) {
            try incremental.add(raw: segment.element)
        }
        let whole = MeetingLiveTranscript()
        whole.replace(with: segments)
        #expect(incremental.committedRows.map(\.id) == whole.committedRows.map(\.id))
        #expect(incremental.wordCount == whole.wordCount)
        let labelled = MeetingTranscriptSegment(
            source: .system, startSeconds: 4, endSeconds: 6, text: "relabelled turn", speakerID: "voice-a")!
        try incremental.add(
            window: MeetingLabelledWindow(
                source: .system, index: 0, startSeconds: 0, endSeconds: 30, segments: [labelled]))
        try incremental.remap(from: "voice-a", to: "voice-b")
        #expect(incremental.committedRows.filter { $0.kind == .labelled }.map(\.speakerID) == ["voice-b"])
        #expect(
            incremental.wordCount
                == incremental.committedRows.reduce(0) { $0 + $1.text.split(separator: " ").count })
    }

    @Test("the live transcript follows new turns, holds a reader who scrolled up, then follows again")
    func liveScrollFollowsAndHolds() async throws {
        let transcript = MeetingLiveTranscript()
        for index in 0..<60 { try transcript.add(raw: StudioFixture.segment(index, text: "turn \(index)")) }
        let mounted = Mounted(
            MeetingLiveTranscriptView(
                transcript: transcript, speakerStore: nil, showsSpeakerLabels: true, placeholder: "", width: .roomy),
            size: NSSize(width: 500, height: 400))
        defer { mounted.close() }
        await mounted.pump(0.5)
        let scroll = try #require(mounted.scrollView)
        #expect(distanceToEnd(scroll) < Self.nearEnd)
        try transcript.add(raw: StudioFixture.segment(60, text: "new turn"))
        #expect(await mounted.wait { distanceToEnd(scroll) < Self.nearEnd })

        for _ in 0..<12 {
            let wheel = try #require(
                CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 60, wheel2: 0, wheel3: 0))
            scroll.scrollWheel(with: try #require(NSEvent(cgEvent: wheel)))
            await mounted.pump(0.02)
        }
        await mounted.pump(0.5)
        let held = scroll.contentView.bounds.minY
        for index in 61..<66 { try transcript.add(raw: StudioFixture.segment(index, text: "later turn")) }
        await mounted.pump(0.3)
        #expect(abs(scroll.contentView.bounds.minY - held) < 2)
        #expect(distanceToEnd(scroll) > 600)

        try await mounted.clickControl(identifier: "meeting-resume-live")
        #expect(await mounted.wait { distanceToEnd(scroll) < Self.nearEnd })
        await mounted.pump(0.5)
        let resumed = scroll.contentView.bounds.minY
        for index in 66..<70 { try transcript.add(raw: StudioFixture.segment(index, text: "followed turn")) }
        #expect(
            await mounted.wait {
                distanceToEnd(scroll) < Self.nearEnd && scroll.contentView.bounds.minY > resumed + 150
            })
    }

    private func distanceToEnd(_ scroll: NSScrollView) -> CGFloat {
        (scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.maxY
    }
}

@MainActor
private final class StudioFixture {
    let root: URL
    let appState: AppState
    let session = ScriptedMeetingSession()
    let coordinator: MeetingCoordinator
    private let isolated = IsolatedStore()

    init() throws {
        TestDataRoot.activate()
        root = TestDataRoot.url.appending(path: "studio-\(UUID().uuidString)")
        appState = AppState(store: isolated.store)
        let session = session
        coordinator = makeTestMeetingCoordinator(
            root: root, appState: appState, store: MeetingStore(rootURL: root)
        ) { _, _, _ in session }
        appState.configureMeetingCoordinator(coordinator)
    }

    static func segment(_ index: Int, text: String) -> MeetingTranscriptSegment {
        MeetingTranscriptSegment(
            source: index % 2 == 0 ? .microphone : .system, startSeconds: Double(index) * 4,
            endSeconds: Double(index) * 4 + 3, text: text)!
    }

    func removeFiles() {
        isolated.removeFiles()
        try? FileManager.default.removeItem(at: root)
    }
}

@MainActor
private final class Mounted {
    let window: NSWindow
    private let host: NSView

    init(_ view: some View, size: NSSize) {
        let host = NSHostingView(rootView: view.defaultAppStorage(SettingsPreferences.defaults))
        host.sizingOptions = []
        self.host = host
        window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: 80, y: 80), size: size), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        NSApplication.shared.setActivationPolicy(.accessory)
        window.orderFrontImperceptibly()
    }

    var scrollView: NSScrollView? { Self.scrollView(in: host) }

    private static func scrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        for child in view.subviews { if let found = scrollView(in: child) { return found } }
        return nil
    }

    func close() { window.close() }

    func pump(_ seconds: TimeInterval) async {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { await turn() }
    }

    func wait(_ condition: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(5)
        while !condition() {
            guard Date() < end else { return false }
            await turn()
        }
        return true
    }

    func clickControl(identifier: String) async throws {
        host.layoutSubtreeIfNeeded()
        let frame = try #require(
            findControlWindowFrame(in: host, identifier: identifier),
            "Missing control with identifier \(identifier)"
        )
        let windowPoint = NSPoint(x: frame.midX, y: frame.midY)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            if let event = NSEvent.mouseEvent(
                with: type, location: windowPoint, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1)
            {
                window.sendEvent(event)
            }
            await pump(0.05)
        }
    }

    private func turn() async {
        Self.spin()
        try? await Task.sleep(for: .milliseconds(5))
    }

    private static func spin() { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
}

@MainActor
func findControlWindowFrame(in root: NSView, identifier: String) -> NSRect? {
    var stack: [NSView] = [root]
    while let view = stack.popLast() {
        if view.identifier?.rawValue == identifier {
            let rect = view.convert(view.bounds, to: nil)
            if rect.width > 0, rect.height > 0 { return rect }
        }
        stack.append(contentsOf: view.subviews)
    }
    return nil
}

@MainActor
func findLowestButtonWindowFrame(in root: NSView, inside anchorFrame: NSRect) -> NSRect? {
    var stack: [NSView] = [root]
    var candidates: [NSRect] = []
    while let view = stack.popLast() {
        let name = String(describing: type(of: view))
        if name.contains("KeyViewProxy") {
            let rect = view.convert(view.bounds, to: nil)
            if rect.width > 0, rect.height > 0, anchorFrame.insetBy(dx: -4, dy: -4).intersects(rect) {
                candidates.append(rect)
            }
        }
        stack.append(contentsOf: view.subviews)
    }
    return candidates.min { lhs, rhs in
        if abs(lhs.midY - rhs.midY) > 4 { return lhs.midY < rhs.midY }
        return lhs.maxX > rhs.maxX
    }
}

private final class ChangeCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func record() { lock.withLock { count += 1 } }
}

import AppKit
import Foundation
import Testing
import VikyEngineCore

@testable import VikyVoice

@MainActor
@Suite(IsolatedSettings())
struct MeetingLiveWindowControllerTests {
    @Test("the panel floats on every Space and never activates the app")
    func panelWindowBehavior() {
        let panel = MeetingLiveWindowController.makePanel()
        defer { panel.close() }

        #expect(panel.styleMask == [.borderless, .nonactivatingPanel, .resizable, .fullSizeContentView])
        #expect(panel.level == .floating)
        #expect(panel.collectionBehavior == [.canJoinAllSpaces, .fullScreenAuxiliary])
        #expect(panel.hidesOnDeactivate == false)
        #expect(panel.isMovableByWindowBackground)
        #expect(panel.canBecomeKey)
        #expect(panel.canBecomeMain == false)
        #expect(panel.contentMinSize == NSSize(width: 320, height: 280))
        #expect(panel.frameAutosaveName == MeetingLiveWindowController.frameAutosaveName)
        #expect(panel.isVisible == false)
    }

    @Test("a started meeting opens the window only while the setting is on", arguments: [false, true])
    func startedMeetingOpensTheWindow(enabled: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "meeting-live-window-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let suiteName = "meeting-live-window-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(enabled, forKey: SettingsKeys.meetingLiveWindow)
        let speakers = MeetingSpeakerStore(fileURL: root.appending(path: "speakers.json"))
        let coordinator = MeetingCoordinator(
            appState: AppState(),
            store: MeetingStore(rootURL: root),
            speakerStore: speakers,
            speakerPasses: .inertForTesting,
            makeSession: { _, _, _ in ScriptedMeetingSession() },
            resolveLabelling: { _ in nil })
        let shown = ShownPanels()
        let controller = MeetingLiveWindowController(
            coordinator: coordinator, speakers: speakers, defaults: defaults,
            orderFront: { _ in shown.count += 1 })

        await coordinator.startWithConsentForTesting()
        #expect(await waitForObserved(within: .seconds(5)) { coordinator.state == .recording })

        #expect(shown.count == (enabled ? 1 : 0))
        #expect(controller.isVisible == false)
        await coordinator.stop()
        controller.close()
    }
}

extension MeetingLiveWindowControllerTests {
    @Test("opening the rename field makes the shown panel key")
    func renameMakesThePanelKey() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "meeting-live-key-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let speakers = MeetingSpeakerStore(fileURL: root.appending(path: "speakers.json"))
        let coordinator = makeTestMeetingCoordinator(
            root: root, store: MeetingStore(rootURL: root), speakerStore: speakers
        ) { _, _, _ in
            SilentMeetingSession()
        }
        let keyed = ShownPanels()
        let controller = MeetingLiveWindowController(
            coordinator: coordinator, speakers: speakers,
            orderFront: { _ in }, makeKey: { _ in keyed.count += 1 })
        defer { controller.close() }

        controller.prepareForTyping()
        #expect(keyed.count == 0)
        controller.show()
        controller.prepareForTyping()
        #expect(keyed.count == 1)
    }
}

@MainActor
private final class ShownPanels {
    var count = 0
}

private actor SilentMeetingSession: MeetingSessionProtocol {
    func events() async -> AsyncStream<MeetingEvent> { AsyncStream { $0.finish() } }
    func start(_ request: MeetingStartRequest) async throws {}
    func stop() async -> MeetingResult { .init(state: .completed, durationSeconds: 1, segments: []) }
    func cancel() async -> MeetingResult { .init(state: .cancelled, durationSeconds: 0, segments: []) }
    func replay(_ request: MeetingReplayRequest) async throws -> MeetingResult {
        .init(state: .partial, durationSeconds: 0, segments: [])
    }
}

import AppKit
import Foundation
import Observation
import SwiftUI
import VikyEngineCore

@testable import VikyVoice

@MainActor
@Observable
final class PinSelection {
    var pane: Pane = .recordings
}

private struct PinWindowRoot: View {
    let store: Store
    let appState: AppState
    let windowManager: WindowManager
    let keychainBackend: any KeychainBackend
    let defaults: UserDefaults
    let hooks: MainWindowPageHooks
    let toasts: ToastCenter
    @Bindable var selection: PinSelection

    var body: some View {
        MainWindowShell(
            store: store,
            appState: appState,
            selection: $selection.pane,
            permissions: .shared,
            updates: .shared,
            toasts: toasts,
            windowManager: windowManager,
            keychainBackend: keychainBackend,
            defaults: defaults,
            hooks: hooks
        )
        .themed()
        .defaultAppStorage(defaults)
    }
}

@MainActor
final class NavigationPinFixture {
    let root: URL
    let defaults: UserDefaults
    let store: Store
    let appState: AppState
    let coordinator: MeetingCoordinator
    let windowManager: WindowManager
    let keychain: InMemoryKeychain
    let hooks: MainWindowPageHooks
    private(set) var copiedTexts: [String] = []
    let toasts = ToastCenter()
    let selection = PinSelection()
    let window: GlassWindow
    let host: NSView
    let meetingID: UUID
    let audioURL: URL
    let recordingID: UUID

    init(
        origin: NSPoint = .zero,
        size: NSSize = NSSize(width: 940, height: 610),
        keychain: InMemoryKeychain = InMemoryKeychain(),
        hooks: MainWindowPageHooks? = nil
    ) async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        TestDataRoot.activate()
        self.keychain = keychain
        let resolvedHooks = hooks ?? MainWindowPageHooks()
        self.hooks = resolvedHooks
        defaults = SettingsPreferences.defaults
        defaults.set(AppTheme.folio.rawValue, forKey: SettingsKeys.appTheme)
        defaults.set(AppearanceMode.light.rawValue, forKey: SettingsKeys.appearanceMode)
        defaults.set(ThemeColors.lilac.rawValue, forKey: SettingsKeys.folioColors)
        defaults.set(false, forKey: SettingsKeys.mcpServerEnabled)
        root = TestDataRoot.url.appending(path: "nav-pin-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        audioURL = root.appending(path: "sample.caf")
        try writeMeetingPlaybackCAF(to: audioURL, frames: 32_000, amplitude: 0)

        var recordings: [RecordingEntry] = []
        let firstRecID = UUID()
        recordingID = firstRecID
        let multipart = RecordingEntry(
            id: firstRecID,
            date: Date(timeIntervalSince1970: 1_724_500_000),
            duration: 12,
            transcript: "First recording alpha multipart transcript",
            provider: "Parakeet",
            model: "Parakeet TDT v3",
            fileName: "sample.caf",
            parts: [
                RecordingPart(
                    index: 0, start: 0, end: 6, text: "First part words", failureReason: nil, silent: false
                ),
                RecordingPart(
                    index: 1, start: 6, end: 12, text: "Second part words", failureReason: nil, silent: false
                ),
            ]
        )
        recordings.append(multipart)
        for index in 1..<25 {
            recordings.append(
                RecordingEntry(
                    id: UUID(),
                    date: Date(timeIntervalSince1970: 1_724_500_000 - Double(index) * 300),
                    duration: 8,
                    transcript: "Recording item \(index) words for scrolling and filtering",
                    provider: "Parakeet",
                    model: "Parakeet TDT v3",
                    fileName: "take-\(index).m4a"
                )
            )
        }
        let presets = (0..<12).map { index in
            TransformationPreset(
                id: UUID(),
                name: "Preset \(index)",
                provider: .groq,
                model: TranscriptionCatalog.defaultTransformModel(for: .groq),
                systemPrompt: "Rewrite transcript item \(index) clearly."
            )
        }
        let snippets = (0..<18).map { index in
            Snippet(triggers: ["trigger \(index)"], expansion: "Expanded snippet text \(index)")
        }

        let seededRecordings = recordings
        store = Store(load: {
            Store.LoadedData(recordings: seededRecordings, transformations: presets, snippets: snippets)
        })
        store.recordingsFileOverride = root.appending(path: "recordings.json")
        store.transformationsFileOverride = root.appending(path: "transformations.json")
        store.snippetsFileOverride = root.appending(path: "snippets.json")
        await store.whenLoaded()

        appState = AppState(store: store)
        let meetingsRoot = root.appending(path: "Meetings")
        let meetingStore = MeetingStore(rootURL: meetingsRoot)
        let speakerStore = MeetingSpeakerStore(fileURL: meetingsRoot.appending(path: "speakers.json"))
        speakerStore.setMemoryEnabled(true)
        try await speakerStore.reinforce(
            [MeetingSpeakerProfile(id: "speaker-1", name: "Ada Lovelace", embedding: [0.25, 0.5, 0.75])],
            observation: speakerStore.beginObservation()
        )
        coordinator = makeTestMeetingCoordinator(
            root: meetingsRoot,
            appState: appState,
            store: meetingStore,
            speakerStore: speakerStore
        ) { _, _, _ in ScriptedMeetingSession() }
        appState.configureMeetingCoordinator(coordinator)

        var seededMeetingID = UUID()
        for index in 0..<12 {
            var entry = try await meetingStore.begin(
                provider: MeetingProviderSnapshot(provider: .localParakeet),
                startedAt: Date(timeIntervalSince1970: 1_724_500_000 + Double(index) * 3600),
                processing: MeetingProcessingSnapshot(
                    speakerLabels: true,
                    cleanupEnabled: false,
                    cleanupProvider: .groq,
                    cleanupModel: "llama",
                    summaryModelID: nil
                )
            )
            entry.state = .completed
            entry.enhancement = .done
            entry.primaryTranscriptionComplete = true
            entry.segments = (0..<60).compactMap { seg in
                MeetingTranscriptSegment(
                    source: seg.isMultiple(of: 2) ? .microphone : .system,
                    startSeconds: Double(seg) * 4,
                    endSeconds: Double(seg) * 4 + 3.5,
                    text: "Meeting \(index) segment \(seg) spoken notes",
                    speakerID: seg.isMultiple(of: 2) ? nil : "speaker-1"
                )
            }
            entry.durationSeconds = Double(entry.segments.count) * 4
            try await meetingStore.persist(entry)
            if index == 0 {
                seededMeetingID = entry.id
                let micFile = meetingStore.directory(for: entry.id).appending(path: "mic.caf")
                try writeMeetingPlaybackCAF(to: micFile, frames: 32_000, amplitude: 0)
            }
        }
        meetingID = seededMeetingID

        windowManager = WindowManager(
            defaults: defaults,
            keychainBackend: keychain,
            presentWindow: { w in
                w.ignoresMouseEvents = true
                w.orderFrontImperceptibly()
            },
            onCloseWindow: {}
        )
        windowManager.configure(appState: appState)

        let rootView = PinWindowRoot(
            store: store,
            appState: appState,
            windowManager: windowManager,
            keychainBackend: keychain,
            defaults: defaults,
            hooks: resolvedHooks,
            toasts: toasts,
            selection: selection
        )

        let hosting = WindowManager.makeHostingView(rootView: rootView)
        host = hosting
        window = WindowManager.makeWindow(frame: NSRect(origin: origin, size: size), owner: windowManager)
        window.ignoresMouseEvents = true
        window.contentView = host
        window.orderFrontImperceptibly()
        if resolvedHooks.copyToClipboard == nil {
            resolvedHooks.copyToClipboard = { [weak self] text in
                self?.copiedTexts.append(text)
            }
        }
        pump(milliseconds: 80)
    }

    func tearDown() {
        windowManager.highlight(nil)
        _ = windowManager.consumeRequestedPane()
        windowManager.close()
        window.contentView = nil
        window.close()
        try? FileManager.default.removeItem(at: root)
    }

    func pump(milliseconds: Int = 50) {
        let deadline = Date().addingTimeInterval(Double(milliseconds) / 1000)
        while Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
    }

    func waitUntil(seconds: Double = 2, _ condition: @MainActor () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            guard Date() < deadline else { return false }
            pump(milliseconds: 15)
            try? await Task.sleep(for: .milliseconds(10))
        }
        return true
    }

    func select(_ pane: Pane) async {
        selection.pane = pane
        host.layoutSubtreeIfNeeded()
        pump(milliseconds: 60)
        host.layoutSubtreeIfNeeded()
    }

    func scrollViews() -> [NSScrollView] {
        var found: [NSScrollView] = []
        var stack: [NSView] = [host]
        while let view = stack.popLast() {
            if let scroll = view as? NSScrollView, !view.isHiddenOrHasHiddenAncestor {
                found.append(scroll)
            }
            stack.append(contentsOf: view.subviews)
        }
        return found
    }

    func contentScrollViews() -> [NSScrollView] {
        scrollViews().filter { $0.frame.width > 300 }
    }

    func scrollableContentScroll() -> NSScrollView? {
        contentScrollViews()
            .filter { travel($0) > 10 }
            .max { travel($0) < travel($1) }
    }

    func travel(_ scroll: NSScrollView) -> CGFloat {
        (scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.height
    }

    func scroll(_ scroll: NSScrollView, to offset: CGFloat) {
        scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX, y: offset))
        scroll.reflectScrolledClipView(scroll.contentView)
        pump(milliseconds: 40)
    }

    func editableTextFields() -> [NSTextField] {
        var found: [NSTextField] = []
        var stack: [NSView] = [host]
        while let view = stack.popLast() {
            guard !view.isHiddenOrHasHiddenAncestor else { continue }
            if let field = view as? NSTextField, field.isEditable {
                found.append(field)
            }
            stack.append(contentsOf: view.subviews.reversed())
        }
        return found
    }

    func clickControl(label: String, role: NSAccessibility.Role? = nil) -> Bool {
        guard
            let probe = AccessibilityTestSupport.find(in: host, label: label, role: role),
            !probe.isHiddenOrHasHiddenAncestor
        else { return false }
        let pressed = AccessibilityTestSupport.press(probe, in: window)
        pump(milliseconds: 50)
        return pressed
    }

    func probe(label: String, role: NSAccessibility.Role? = nil) -> ControlProbeView? {
        AccessibilityTestSupport.allProbes(in: host).first { probe in
            !probe.isHiddenOrHasHiddenAncestor && probe.probeLabel == label
                && (role == nil || probe.probeRole == role)
        }
    }

    func type(_ text: String, into field: NSTextField) {
        field.stringValue = text
        NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: field)
        pump(milliseconds: 40)
    }
}

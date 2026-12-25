import AppKit
import SwiftUI
import Testing
import VikyEngineCore

@testable import VikyVoice

@MainActor
private final class ParkedSummary {
    private(set) var calls = 0
    private var gate: CheckedContinuation<Void, Never>?

    func generate() async -> String {
        calls += 1
        await withCheckedContinuation { gate = $0 }
        return "Summary: Marco has not approved the €18,500 yet."
    }

    var isParked: Bool { gate != nil }
    func release() {
        gate?.resume()
        gate = nil
    }
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(2)), IsolatedSettings())
struct MeetingSummaryPaneTests {
    private let renderDirectory = ProcessInfo.processInfo.environment["VIKY_RENDER_DIR"]
    private static let model = LocalTextModelCatalog.qwen3Instruct.id

    private func pump(_ seconds: TimeInterval) async {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            spinMainRunLoop(0.01)
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private func spinMainRunLoop(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private func clickControl(
        identifier: String,
        in hosting: NSView,
        window: NSWindow
    ) async throws {
        hosting.layoutSubtreeIfNeeded()
        let frame = try #require(
            findControlWindowFrame(in: hosting, identifier: identifier),
            "Missing control \(identifier)"
        )
        let windowPoint = NSPoint(x: frame.midX, y: frame.midY)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(
                NSEvent.mouseEvent(
                    with: type, location: windowPoint, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            window.sendEvent(event)
            await pump(0.05)
        }
        await pump(0.3)
    }

    private func snapshot(_ hosting: NSView, _ name: String) throws {
        guard let renderDirectory else { return }
        hosting.layoutSubtreeIfNeeded()
        let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        let data = try #require(rep.representation(using: .png, properties: [:]))
        try data.write(to: URL(fileURLWithPath: renderDirectory).appending(path: "summary-\(name).png"))
    }

    @Test func detailShowsEachSummaryStateBesideTheTranscriptAndRetryRuns() async throws {
        TestDataRoot.activate()
        let root = TestDataRoot.url.appending(path: "summary-pane-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let meetingStore = MeetingStore(rootURL: root.appending(path: "Meetings"))
        let textModels = LocalTextModelStore(
            root: root.appending(path: "TextModels"), transfer: { _, _, _ in throw CancellationError() })
        await textModels.whenScanned()
        let parked = ParkedSummary()
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let appState = AppState(store: fixture.store)
        let coordinator = MeetingCoordinator(
            appState: appState, store: meetingStore,
            speakerStore: MeetingSpeakerStore(fileURL: root.appending(path: "speakers.json")),
            speakerPasses: .inertForTesting,
            makeSession: { _, _, _ in throw CancellationError() },
            resolveLabelling: { _ in nil },
            summaryRunner: MeetingSummaryRunner(
                isInstalled: { _ in true }, waitUntilInstalled: { _ in },
                generate: { _, _, _ in await parked.generate() },
                names: { [:] }))
        appState.configureMeetingCoordinator(coordinator)

        var entry = try await meetingStore.begin(provider: MeetingProviderSnapshot(provider: .localParakeet))
        entry.state = .completed
        entry.enhancement = .done
        entry.durationSeconds = 70
        entry.processing = MeetingProcessingSnapshot(
            speakerLabels: false, cleanupEnabled: false, cleanupProvider: .groq, cleanupModel: "unused",
            summaryModelID: Self.model)
        entry.segments = SyntheticMeeting.segments
        try await meetingStore.persist(entry)
        let hash = coordinator.summaries.currentSource(for: entry).hash
        try await meetingStore.writeSummary(
            MeetingSummaryRecord(modelID: Self.model, sourceHash: hash, phase: .awaitingModel), for: entry.id)

        let hosting = NSHostingView(
            rootView: AnyView(
                ScrollView { MeetingsPane(appState: appState).padding(16) }
                    .environment(\.localTextModelStore, textModels)
                    .environment(\.colorScheme, .dark)))
        hosting.appearance = NSAppearance(named: .darkAqua)
        let window = NSWindow(
            contentRect: NSRect(x: 120, y: 120, width: 760, height: 900), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = hosting
        NSApplication.shared.setActivationPolicy(.accessory)
        window.orderFrontImperceptibly()
        defer { window.close() }
        await pump(0.5)

        try snapshot(hosting, "list")
        try await clickControl(identifier: "meeting-library-first-row", in: hosting, window: window)
        func shown() -> MeetingSummaryDisplay? {
            guard let current = meetingStore.entries.first(where: { $0.id == entry.id }) else { return nil }
            return MeetingSummaryDisplay.resolve(
                entry: current, load: meetingStore.summaries[entry.id],
                currentSourceHash: coordinator.summaries.currentSource(for: current).hash,
                isRunning: coordinator.summaries.running.contains(entry.id), saveFailure: nil)
        }
        try snapshot(hosting, "awaiting-model")
        #expect(shown() == .awaitingModel(modelID: Self.model))

        let limit = LocalTextError.promptTooLong(promptTokens: 9_000, outputTokens: 2_000, contextLimit: 8_192)
        try await meetingStore.writeSummary(
            MeetingSummaryRecord(
                modelID: Self.model, sourceHash: hash, phase: .failed(message: limit.localizedDescription)),
            for: entry.id)
        await pump(0.3)
        try snapshot(hosting, "failed")
        #expect(shown() == .failed(message: limit.localizedDescription))

        try await clickControl(identifier: "meeting-summary-retry", in: hosting, window: window)
        await pump(0.3)
        #expect(parked.calls == 1)
        #expect(parked.isParked)
        try snapshot(hosting, "running")
        #expect(shown() == .running)

        parked.release()
        await coordinator.summaries.waitForIdleForTesting()
        await pump(0.3)
        try snapshot(hosting, "ready")
        #expect(shown() == .ready(text: "Summary: Marco has not approved the €18,500 yet."))
        #expect(meetingStore.entries.first?.segments == entry.segments)

        try await meetingStore.writeSummary(
            MeetingSummaryRecord(modelID: Self.model, sourceHash: hash, phase: .pending), for: entry.id)
        await pump(0.3)
        try snapshot(hosting, "pending")
        #expect(shown() == .pending)

        try await meetingStore.writeSummary(
            MeetingSummaryRecord(
                modelID: Self.model, sourceHash: "older", phase: .ready(text: "OLD TEXT", generatedAt: Date())),
            for: entry.id)
        await pump(0.3)
        try snapshot(hosting, "stale")
        #expect(shown() == .stale)
        coordinator.summaries.cancelAll()
    }

    @Test func settingsShowTheOptInOffByDefaultAndItsModelWhenOn() async throws {
        TestDataRoot.activate()
        let root = TestDataRoot.url.appending(path: "summary-settings-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = root.appending(path: "defaults").path
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(MeetingProviderKind.localParakeet.rawValue, forKey: SettingsKeys.meetingProvider)
        defaults.set(TransformProviderKind.local.rawValue, forKey: SettingsKeys.meetingCleanupProvider)
        #expect(TransformProviderKind.local.keychainAccount == nil)
        let textModels = LocalTextModelStore(
            root: root.appending(path: "TextModels"), transfer: { _, _, _ in throw CancellationError() })
        await textModels.whenScanned()
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let appState = AppState(store: fixture.store)

        let hosting = NSHostingView(
            rootView: AnyView(
                MeetingsSettingsView(appState: appState, keychainBackend: InMemoryKeychain())
                    .environment(\.localTextModelStore, textModels)
                    .defaultAppStorage(defaults)
                    .frame(width: 640, height: 1300)
                    .background(Color(red: 0.11, green: 0.12, blue: 0.14))
                    .environment(\.colorScheme, .dark)))
        hosting.appearance = NSAppearance(named: .darkAqua)
        let window = NSWindow(
            contentRect: NSRect(x: 120, y: 120, width: 640, height: 1300), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        NSApplication.shared.setActivationPolicy(.accessory)
        window.orderFrontImperceptibly()
        defer { window.close() }
        await pump(0.5)

        #expect(defaults.object(forKey: SettingsKeys.meetingSummaryEnabled) == nil)
        #expect(SettingsDefaults.meetingSummaryEnabled == false)
        try snapshot(hosting, "settings-off")

        defaults.set(true, forKey: SettingsKeys.meetingSummaryEnabled)
        await pump(0.5)
        try snapshot(hosting, "settings-on")
    }

    @Test(.enabled(if: LocalTextWeights.available))
    func optedInMeetingGetsARealLocalSummaryBesideItsUnchangedTranscript() async throws {
        TestDataRoot.activate()
        try await LocalTextWeights.install(
            LocalTextModelCatalog.qwen3Instruct, root: AppDataLocations.textModelsDirectory)
        await LocalTextModelStore.shared.rescan()
        let root = TestDataRoot.url.appending(path: "summary-live-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let settings = SettingsScratch()
        settings.set(true, for: SettingsKeys.meetingSummaryEnabled)
        settings.set(Self.model, for: SettingsKeys.meetingSummaryModel)
        let processing = MeetingProcessingSnapshot.current()
        settings.restore()
        #expect(processing.summaryModelID == Self.model)

        let meetingStore = MeetingStore(rootURL: root.appending(path: "Meetings"))
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let appState = AppState(store: fixture.store)
        let coordinator = MeetingCoordinator(
            appState: appState, store: meetingStore,
            speakerStore: MeetingSpeakerStore(fileURL: root.appending(path: "speakers.json")),
            speakerPasses: .inertForTesting,
            makeSession: { _, _, _ in throw CancellationError() },
            resolveLabelling: { _ in nil },
            summaryRunner: .live(names: { SyntheticMeeting.names }))
        appState.configureMeetingCoordinator(coordinator)

        var entry = try await meetingStore.begin(provider: MeetingProviderSnapshot(provider: .localParakeet))
        entry.state = .completed
        entry.enhancement = .done
        entry.durationSeconds = 70
        entry.processing = processing
        entry.segments = SyntheticMeeting.segments
        try await meetingStore.persist(entry)
        let meetingFile = meetingStore.directory(for: entry.id).appending(path: "meeting.json")
        let before = try Data(contentsOf: meetingFile)
        let source = coordinator.summaries.currentSource(for: entry)

        coordinator.summaries.enqueue(entry.id)
        await coordinator.summaries.waitForIdleForTesting()
        await LocalTextModelStore.shared.unloadIfUnclaimed()

        guard case .record(let record) = meetingStore.summaries[entry.id], case .ready(let text, _) = record.phase
        else {
            Issue.record("no ready summary: \(String(describing: meetingStore.summaries[entry.id]))")
            return
        }
        LocalTextReceipts.record("meeting-summary-live-opt-in", ["input": source.text, "summary": text])
        #expect(record.modelID == Self.model)
        #expect(record.sourceHash == source.hash)
        #expect(text.contains("<|") == false)
        #expect(try Data(contentsOf: meetingFile) == before)
        let reloaded = MeetingStore(rootURL: root.appending(path: "Meetings"))
        await reloaded.load()
        guard case .record(let saved) = reloaded.summaries[entry.id], case .ready(let savedText, _) = saved.phase else {
            Issue.record("reload lost the summary: \(String(describing: reloaded.summaries[entry.id]))")
            return
        }
        #expect(saved.modelID == record.modelID && saved.sourceHash == record.sourceHash && savedText == text)
        #expect(reloaded.entries.first?.segments == entry.segments)

        let hosting = NSHostingView(
            rootView: AnyView(
                ScrollView { MeetingsPane(appState: appState).padding(16) }
                    .environment(\.localTextModelStore, LocalTextModelStore.shared)
                    .environment(\.colorScheme, .dark)))
        hosting.appearance = NSAppearance(named: .darkAqua)
        let window = NSWindow(
            contentRect: NSRect(x: 120, y: 120, width: 760, height: 900), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = hosting
        NSApplication.shared.setActivationPolicy(.accessory)
        window.orderFrontImperceptibly()
        defer { window.close() }
        await pump(0.5)
        try await clickControl(identifier: "meeting-library-first-row", in: hosting, window: window)
        try snapshot(hosting, "real-ready")
        let current = try #require(meetingStore.entries.first { $0.id == entry.id })
        #expect(
            MeetingSummaryDisplay.resolve(
                entry: current, load: meetingStore.summaries[entry.id],
                currentSourceHash: coordinator.summaries.currentSource(for: current).hash,
                isRunning: false, saveFailure: nil) == .ready(text: text))
        #expect(current.segments == entry.segments)
    }
}

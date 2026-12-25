import AppKit
import Foundation
import SwiftUI
import Testing
import VikyEngineCore

@testable import VikyVoice

@MainActor
@Suite("Remembered speakers", .serialized, .timeLimit(.minutes(1)))
struct RememberedSpeakersTests {
    @Test("only voiceprints are listed as remembered voices, named ones first")
    func nameOnlyRecordsAreNotRememberedVoices() {
        let speakers = [
            StoredSpeaker(id: "a", name: nil, embedding: [1, 0], sampleCount: 1, updatedAt: .now),
            StoredSpeaker(id: "b", name: "Zoe", embedding: [0, 1], sampleCount: 2, updatedAt: .now),
            StoredSpeaker(id: "c", name: "Ada", embedding: [], sampleCount: 0, updatedAt: .now),
            StoredSpeaker(id: "d", name: "ada", embedding: [0.6, 0.8], sampleCount: 1, updatedAt: .now),
        ]
        #expect(RememberedSpeakers.voices(speakers).map(\.id) == ["d", "b", "a"])
    }

    @Test("a voice lists each saved meeting it spoke in once, and none it did not")
    func appearancesComeFromSavedSegments() throws {
        let newer = try entry(
            at: 2_000,
            segments: [
                (.system, "ada"), (.system, "ada"), (.system, "grace"), (.microphone, "linus"),
                (.system, MeetingSpeakerProfile.selfID), (.system, nil),
            ])
        let older = try entry(at: 1_000, segments: [(.system, "ada")])

        let appearances = RememberedSpeakers.appearances(in: [newer, older])

        #expect(appearances["ada"]?.map(\.id) == [newer.id, older.id])
        #expect(appearances["grace"]?.map(\.id) == [newer.id])
        #expect(appearances["linus"] == nil)
        #expect(appearances[MeetingSpeakerProfile.selfID] == nil)
        #expect(RememberedSpeakers.appearances(in: [older])["grace"] == nil)
    }

    @Test("the shared save path checks the app's saved meetings and reports a refused name")
    func sharedSaveChecksSavedMeetings() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "viky-remembered-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let speakers = MeetingSpeakerStore(fileURL: root.appending(path: "speakers.json"))
        let meetings = MeetingStore(rootURL: root.appending(path: "meetings"))
        try await meetings.persist(try entry(at: 2_000, segments: [(.system, "ada"), (.system, "grace")]))
        try await meetings.persist(try entry(at: 1_000, segments: [(.system, "mike-1")]))
        try await meetings.persist(try entry(at: 3_000, segments: [(.system, "mike-2")]))
        let coordinator = makeTestMeetingCoordinator(root: root, store: meetings, speakerStore: speakers) { _, _, _ in
            throw CancellationError()
        }
        try await speakers.rename(id: "grace", to: "Grace")
        try await speakers.rename(id: "mike-1", to: "Mike")

        let message = await MeetingSpeakerRename.save(" GRACE", id: "ada", in: coordinator.speakerStore)
        #expect(message == MeetingSpeakerStore.RenameError.duplicateInMeeting("Grace").errorDescription)
        #expect(await MeetingSpeakerRename.save("Grace ", id: "grace", in: speakers) == nil)
        #expect(await MeetingSpeakerRename.save("Mike", id: "mike-2", in: speakers) == nil)
        #expect(await MeetingSpeakerRename.save("Ada", id: "ada", in: speakers) == nil)

        let reloaded = MeetingSpeakerStore(fileURL: root.appending(path: "speakers.json"))
        try await reloaded.load()
        #expect(reloaded.speakers.map(\.name) == ["Ada", "Grace", "Mike", "Mike"])
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VIKY_REMEMBERED_SPEAKERS_UI"] == "1"))
    func settingsRendersRememberedSpeakers() async throws {
        TestDataRoot.activate()
        let root = TestDataRoot.url.appending(path: "remembered-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "remembered-speakers-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(STTProviderKind.groq.rawValue, forKey: SettingsKeys.meetingProvider)
        defaults.set(false, forKey: SettingsKeys.meetingCleanupEnabled)
        defaults.set(false, forKey: SettingsKeys.meetingSummaryEnabled)
        defaults.set(true, forKey: SettingsKeys.meetingSpeakerMemory)

        let speakersURL = root.appending(path: "speakers.json")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode([
            StoredSpeaker(id: "ada", name: "Ada Lovelace", embedding: [0.6, 0.8], sampleCount: 4, updatedAt: .now),
            StoredSpeaker(id: "mike-k", name: "Mike K.", embedding: [0.8, 0.6], sampleCount: 2, updatedAt: .now),
            StoredSpeaker(id: "unnamed", name: nil, embedding: [1, 0], sampleCount: 1, updatedAt: .now),
            StoredSpeaker(id: "name-only", name: "Grace", embedding: [], sampleCount: 0, updatedAt: .now),
        ]).write(to: speakersURL)
        let speakers = MeetingSpeakerStore(fileURL: speakersURL)
        try await speakers.load()
        let meetings = MeetingStore(rootURL: root.appending(path: "meetings"))
        for (offset, ids) in [["ada", "mike-k"], ["ada"], ["ada", "name-only"]].enumerated() {
            var meeting = try entry(at: 1_762_000_000 + Double(offset) * 86_400, segments: ids.map { (.system, $0) })
            meeting.durationSeconds = Double(1_200 + offset * 431)
            try await meetings.persist(meeting)
        }
        let appState = AppState(store: IsolatedStore().store)
        appState.configureMeetingCoordinator(
            makeTestMeetingCoordinator(
                root: root, appState: appState, store: meetings, speakerStore: speakers
            ) { _, _, _ in
                throw CancellationError()
            })
        let models = SpeakerProvisioningFixture(installed: ["diarizer", "embedder"]).store(defaults: defaults)

        let refusal = try #require(await MeetingSpeakerRename.save("mike k.", id: "unnamed", in: speakers))
        #expect(speakers.name(for: "unnamed") == nil)

        try render(
            MeetingsSettingsView(
                appState: appState, keychainBackend: InMemoryKeychain(), speakerModels: models,
                showsRememberedSpeakers: true),
            defaults: defaults, height: 1_000, name: "settings-memory-on")
        defaults.set(false, forKey: SettingsKeys.meetingSpeakerMemory)
        try render(
            MeetingsSettingsView(
                appState: appState, keychainBackend: InMemoryKeychain(), speakerModels: models,
                showsRememberedSpeakers: true),
            defaults: defaults, height: 1_000, name: "settings-memory-off")
        try render(
            MeetingsSettingsView(appState: appState, keychainBackend: InMemoryKeychain(), speakerModels: models),
            defaults: defaults, height: 1_000, name: "settings-collapsed")
        try render(
            MeetingSpeakerRenameForm(draftName: .constant("mike k."), errorMessage: refusal, onSave: {}),
            defaults: defaults, height: 150, width: 260, name: "rename-refused")
    }

    private func entry(
        at seconds: TimeInterval, segments: [(MeetingAudioSource, String?)]
    ) throws -> MeetingEntry {
        var entry = MeetingEntry(
            startedAt: Date(timeIntervalSince1970: seconds),
            provider: MeetingProviderSnapshot(provider: .localParakeet), state: .completed)
        entry.segments = try segments.enumerated().map { index, segment in
            try #require(
                MeetingTranscriptSegment(
                    source: segment.0, startSeconds: Double(index), endSeconds: Double(index + 1),
                    text: "line \(index)", speakerID: segment.1))
        }
        return entry
    }

    private func render(
        _ view: some View, defaults: UserDefaults, height: CGFloat, width: CGFloat = 680, name: String
    ) throws {
        let host = NSHostingView(
            rootView: view.defaultAppStorage(defaults).environment(\.colorScheme, .dark)
                .padding(18).frame(width: width, height: height, alignment: .top)
                .background(Color(red: 0.11, green: 0.12, blue: 0.14)))
        NSApplication.shared.setActivationPolicy(.accessory)
        let window = NSWindow(
            contentRect: NSRect(x: 60, y: 60, width: width, height: height), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontImperceptibly()
        defer { window.close() }
        for _ in 0..<25 { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        host.layoutSubtreeIfNeeded()
        guard let directory = ProcessInfo.processInfo.environment["VIKY_RENDER_DIR"] else { return }
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        try #require(rep.representation(using: .png, properties: [:]))
            .write(to: URL(fileURLWithPath: directory).appending(path: "remembered-\(name).png"))
    }
}

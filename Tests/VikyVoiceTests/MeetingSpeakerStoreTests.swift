import Foundation
import Testing
import VikyEngineCore

@testable import VikyVoice

@MainActor
@Suite("Meeting speaker store")
struct MeetingSpeakerStoreTests {
    @Test("reinforcing a voice moves its embedding by one sample's weight, not by half")
    func reinforcementIsARunningMean() async throws {
        let fileURL = temporaryFile()
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let seed = StoredSpeaker(
            id: "speaker-a",
            name: nil,
            embedding: [1, 1, 1],
            sampleCount: 3,
            updatedAt: .now)
        try write([seed], to: fileURL)

        let store = MeetingSpeakerStore(fileURL: fileURL)
        try await store.load()
        try await store.reinforce(
            [
                MeetingSpeakerProfile(id: "speaker-a", embedding: [5, 5, 5])
            ], observation: store.beginObservation())

        #expect(store.known().first?.embedding == [2, 2, 2])
        #expect(store.known().first?.embedding.allSatisfy { $0 == 2 } == true)
    }

    @Test("a name survives reinforcement and a reload")
    func namesPersistAcrossReinforcement() async throws {
        let fileURL = temporaryFile()
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let store = MeetingSpeakerStore(fileURL: fileURL)
        try await store.reinforce(
            [
                MeetingSpeakerProfile(id: "speaker-a", embedding: [1, 1])
            ], observation: store.beginObservation())
        try await store.rename(id: "speaker-a", to: "Ada")
        try await store.reinforce(
            [
                MeetingSpeakerProfile(id: "speaker-a", embedding: [3, 3])
            ], observation: store.beginObservation())

        let reloaded = MeetingSpeakerStore(fileURL: fileURL)
        try await reloaded.load()
        #expect(reloaded.name(for: "speaker-a") == "Ada")
    }

    @Test("renaming a voice the store has never seen keeps the name without making it matchable")
    func renameOfAnUnknownIDPersistsNameOnly() async throws {
        let fileURL = temporaryFile()
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let store = MeetingSpeakerStore(fileURL: fileURL)
        try await store.rename(id: "meeting-local-voice", to: "  Grace ")

        let reloaded = MeetingSpeakerStore(fileURL: fileURL)
        try await reloaded.load()
        #expect(reloaded.name(for: "meeting-local-voice") == "Grace")
        #expect(reloaded.known().isEmpty)
    }

    @Test("a voice later heard for a name-only profile keeps the name and gains the embedding")
    func reinforceFillsANameOnlyProfile() async throws {
        let fileURL = temporaryFile()
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let store = MeetingSpeakerStore(fileURL: fileURL)
        try await store.rename(id: "voice", to: "Grace")
        try await store.reinforce(
            [MeetingSpeakerProfile(id: "voice", embedding: [0.6, 0.8])], observation: store.beginObservation())

        let known = try #require(store.known().first)
        #expect(known.id == "voice")
        #expect(known.name == "Grace")
        #expect(known.embedding == [0.6, 0.8])
    }

    @Test("a rename or reinforce before the launch load keeps the voices already on disk")
    func writesBeforeLoadKeepStoredVoices() async throws {
        let fileURL = temporaryFile()
        defer { try? FileManager.default.removeItem(at: fileURL) }
        try write(
            [
                StoredSpeaker(id: "ada", name: "Ada", embedding: [0.6, 0.8], sampleCount: 2, updatedAt: .now),
                StoredSpeaker(id: "grace", name: nil, embedding: [0.8, 0.6], sampleCount: 1, updatedAt: .now),
            ], to: fileURL)

        let renaming = MeetingSpeakerStore(fileURL: fileURL)
        try await renaming.rename(id: "grace", to: "Grace")
        let reinforcing = MeetingSpeakerStore(fileURL: fileURL)
        try await reinforcing.reinforce(
            [MeetingSpeakerProfile(id: "linus", embedding: [1, 0])], observation: reinforcing.beginObservation())

        let reloaded = MeetingSpeakerStore(fileURL: fileURL)
        try await reloaded.load()
        #expect(reloaded.speakers.map(\.id) == ["ada", "grace", "linus"])
        #expect(reloaded.name(for: "ada") == "Ada")
        #expect(reloaded.name(for: "grace") == "Grace")
        #expect(reloaded.known().first { $0.id == "ada" }?.embedding == [0.6, 0.8])
    }

    @Test("a speakers file that does not decode is set aside, not overwritten")
    func corruptFileIsQuarantined() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "viky-speakers-corrupt-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appending(path: "speakers.json")
        let damaged = Data("{ not a speaker list".utf8)
        try damaged.write(to: fileURL)

        let store = MeetingSpeakerStore(fileURL: fileURL)
        try await store.load()
        try await store.rename(id: "voice", to: "Ada")

        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        let backup = try #require(names.first { $0.hasPrefix("speakers.json.corrupt-") })
        #expect(try Data(contentsOf: directory.appending(path: backup)) == damaged)
        let reloaded = MeetingSpeakerStore(fileURL: fileURL)
        try await reloaded.load()
        #expect(reloaded.speakers.map(\.id) == ["voice"])
    }

    @Test("a remembered voice cannot take another remembered voice's name, across case, padding and composition")
    func duplicateRememberedNamesAreRefused() async throws {
        let fileURL = temporaryFile()
        defer { try? FileManager.default.removeItem(at: fileURL) }
        try write(
            [
                StoredSpeaker(id: "jose", name: "Jos\u{E9}", embedding: [0.6, 0.8], sampleCount: 2, updatedAt: .now),
                StoredSpeaker(id: "strasse", name: "Stra\u{DF}e", embedding: [], sampleCount: 0, updatedAt: .now),
                StoredSpeaker(id: "other", name: nil, embedding: [0.8, 0.6], sampleCount: 1, updatedAt: .now),
            ], to: fileURL)
        let before = try Data(contentsOf: fileURL)
        let store = MeetingSpeakerStore(fileURL: fileURL)

        for attempt in ["  JOSE\u{301} ", "jos\u{E9}"] {
            await #expect(throws: MeetingSpeakerStore.RenameError.duplicateRememberedName("Jos\u{E9}")) {
                try await store.rename(id: "other", to: attempt)
            }
        }
        #expect(store.name(for: "other") == nil)
        #expect(try Data(contentsOf: fileURL) == before)

        try await store.rename(id: "other", to: "STRASSE")
        try await store.rename(id: "name-only-elsewhere", to: "Jos\u{E9}")
        try await store.rename(id: "jose", to: "JOS\u{C9}")
        try await store.rename(id: "other", to: "  ")
        try await store.rename(id: "jose", to: "")
        let reloaded = MeetingSpeakerStore(fileURL: fileURL)
        try await reloaded.load()
        #expect(reloaded.name(for: "jose") == nil)
        #expect(reloaded.name(for: "other") == nil)
        #expect(reloaded.name(for: "name-only-elsewhere") == "Jos\u{E9}")
        #expect(reloaded.known().map(\.id) == ["jose", "other"])
        #expect(reloaded.known().first { $0.id == "jose" }?.embedding == [0.6, 0.8])
    }

    @Test("a name is refused only where it would repeat a label inside one meeting")
    func meetingLocalDuplicatesAreRefused() async throws {
        let fileURL = temporaryFile()
        defer { try? FileManager.default.removeItem(at: fileURL) }
        try write(
            [
                StoredSpeaker(id: "ada", name: "Ada", embedding: [0.6, 0.8], sampleCount: 2, updatedAt: .now),
                StoredSpeaker(id: "mike-1", name: "Mike", embedding: [], sampleCount: 0, updatedAt: .now),
                StoredSpeaker(id: "grace", name: "Grace", embedding: [], sampleCount: 0, updatedAt: .now),
            ], to: fileURL)
        let before = try Data(contentsOf: fileURL)
        let store = MeetingSpeakerStore(fileURL: fileURL)
        store.meetingSpeakerLabels = {
            [
                ["mike-1": "Mike", "p2": "Person 2", "ada": "Ada"], ["mike-2": "Person 1"],
                ["ada": "Ada", "grace": "Grace"],
            ]
        }

        await #expect(throws: MeetingSpeakerStore.RenameError.duplicateInMeeting("Mike")) {
            try await store.rename(id: "p2", to: " mike")
        }
        await #expect(throws: MeetingSpeakerStore.RenameError.duplicateInMeeting("Person 2")) {
            try await store.rename(id: "mike-1", to: "PERSON 2")
        }
        await #expect(throws: MeetingSpeakerStore.RenameError.duplicateInMeeting("Grace")) {
            try await store.rename(id: "ada", to: "grace")
        }
        #expect(try Data(contentsOf: fileURL) == before)

        try await store.rename(id: "mike-2", to: "Mike")
        try await store.rename(id: "ada", to: "Ada Lovelace")
        let reloaded = MeetingSpeakerStore(fileURL: fileURL)
        try await reloaded.load()
        #expect(reloaded.name(for: "mike-1") == "Mike")
        #expect(reloaded.name(for: "mike-2") == "Mike")
        #expect(reloaded.name(for: "ada") == "Ada Lovelace")
        #expect(reloaded.known().map(\.id) == ["ada"])
    }

    @Test("duplicates saved before the check stay as they are and may keep their names")
    func legacyDuplicatesAreLeftAlone() async throws {
        let fileURL = temporaryFile()
        defer { try? FileManager.default.removeItem(at: fileURL) }
        try write(
            [
                StoredSpeaker(id: "mike-a", name: "Mike", embedding: [0.6, 0.8], sampleCount: 3, updatedAt: .now),
                StoredSpeaker(id: "mike-b", name: "mike", embedding: [0.8, 0.6], sampleCount: 1, updatedAt: .now),
                StoredSpeaker(id: "third", name: nil, embedding: [1, 0], sampleCount: 1, updatedAt: .now),
            ], to: fileURL)
        let store = MeetingSpeakerStore(fileURL: fileURL)

        try await store.rename(id: "mike-a", to: " Mike ")
        await #expect(throws: MeetingSpeakerStore.RenameError.duplicateRememberedName("Mike")) {
            try await store.rename(id: "third", to: "MIKE")
        }
        try await store.rename(id: "mike-b", to: "Mike K.")
        try await store.rename(id: "mike-a", to: "Mike S.")

        let reloaded = MeetingSpeakerStore(fileURL: fileURL)
        try await reloaded.load()
        #expect(reloaded.speakers.map(\.id) == ["mike-a", "mike-b", "third"])
        #expect(reloaded.speakers.map(\.name) == ["Mike S.", "Mike K.", nil])
        #expect(reloaded.speakers.map(\.embedding) == [[0.6, 0.8], [0.8, 0.6], [1, 0]])
    }

    private func temporaryFile() -> URL {
        FileManager.default.temporaryDirectory
            .appending(path: "viky-speakers-\(UUID().uuidString).json")
    }

    private func write(_ speakers: [StoredSpeaker], to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(speakers).write(to: url, options: .atomic)
    }
}

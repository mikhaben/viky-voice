import Foundation
import Observation
import VikyEngineCore

struct StoredSpeaker: Codable, Identifiable, Equatable, Sendable {
    let id: String
    /// Nil until the user types one. An unnamed voice is still worth storing because its embedding
    /// lets the next meeting recognise it, and the name can arrive later.
    var name: String?
    var embedding: [Float]
    var sampleCount: Int
    var updatedAt: Date
}

@MainActor
@Observable
final class MeetingSpeakerStore {
    private let fileURL: URL
    private let writer: any MeetingFileWriting
    private(set) var speakers: [StoredSpeaker] = []
    /// Every write loads first, so a rename or a settle that runs before the launch load cannot
    /// replace the stored voices with the few it knows about.
    private var isLoaded = false
    private var observationGeneration = UUID()
    private(set) var memoryEnabled: Bool
    private var persistenceTail: Task<Void, Error>?

    struct ObservationToken: Sendable {
        fileprivate let generation: UUID
    }

    func beginObservation() -> ObservationToken? {
        memoryEnabled ? ObservationToken(generation: observationGeneration) : nil
    }

    func accepts(_ observation: ObservationToken?) -> Bool {
        memoryEnabled && observation?.generation == observationGeneration
    }

    func setMemoryEnabled(_ enabled: Bool) {
        if !enabled { observationGeneration = UUID() }
        memoryEnabled = enabled
    }

    init(
        fileURL: URL = MeetingStore.meetingsDirectory.appending(path: "speakers.json"),
        writer: any MeetingFileWriting = AtomicMeetingFileWriter(),
        memoryEnabled: Bool = SettingsPreferences.defaults.setting(
            SettingsKeys.meetingSpeakerMemory, default: SettingsDefaults.meetingSpeakerMemory)
    ) {
        self.fileURL = fileURL
        self.writer = writer
        self.memoryEnabled = memoryEnabled
    }

    /// Reads `speakers.json` once. A file that does not decode is moved aside to
    /// `speakers.json.corrupt-<timestamp>` (the `Store` precedent) and the store starts empty; a
    /// file that cannot be read, or a move that fails, throws and leaves the store unloaded, so no
    /// write can replace the file.
    func load() async throws {
        guard !isLoaded else { return }
        speakers = try Self.read(fileURL)
        isLoaded = true
    }

    private static func read(_ url: URL) throws -> [StoredSpeaker] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let data: Data
        do { data = try Data(contentsOf: url) } catch {
            Log.event(.storage, .fault, "meeting.speakers.load outcome=unreadable")
            throw error
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode([StoredSpeaker].self, from: data).sorted { $0.id < $1.id }
        } catch {
            let backup = url.appendingPathExtension("corrupt-\(Int(Date().timeIntervalSince1970))")
            do {
                try FileManager.default.moveItem(at: url, to: backup)
            } catch {
                Log.event(.storage, .fault, "meeting.speakers.load outcome=corrupt backupCreated=false")
                throw error
            }
            Log.event(.storage, .fault, "meeting.speakers.load outcome=corrupt backupCreated=true")
            return []
        }
    }

    /// Voices the labeller may match. A name-only profile has no embedding and never matches.
    func known() -> [MeetingSpeakerProfile] {
        speakers.filter { !$0.embedding.isEmpty }.map {
            MeetingSpeakerProfile(id: $0.id, name: $0.name, embedding: $0.embedding)
        }
    }

    func name(for id: String) -> String? {
        speakers.first { $0.id == id }?.name
    }

    enum RenameError: LocalizedError, Equatable {
        case duplicateRememberedName(String)
        case duplicateInMeeting(String)

        var errorDescription: String? {
            switch self {
            case .duplicateRememberedName(let existing):
                "Another remembered speaker is named “\(existing)”. Add an initial or surname to tell them apart."
            case .duplicateInMeeting(let existing):
                "A meeting with this speaker already shows another speaker as “\(existing)”. Add an initial or surname to tell them apart."
            }
        }
    }

    @ObservationIgnored var meetingSpeakerLabels: @MainActor () -> [[String: String]] = { [] }

    private func renameConflict(_ trimmed: String, for id: String) -> RenameError? {
        guard !trimmed.isEmpty else { return nil }
        let key = Self.comparisonKey(trimmed)
        if let current = name(for: id), Self.comparisonKey(current) == key { return nil }
        if speakers.contains(where: { $0.id == id && !$0.embedding.isEmpty }),
            let existing = speakers.first(where: {
                $0.id != id && !$0.embedding.isEmpty && $0.name.map(Self.comparisonKey) == key
            })?.name
        {
            return .duplicateRememberedName(existing)
        }
        for labels in meetingSpeakerLabels() where labels[id] != nil {
            if let existing = labels.first(where: { $0.key != id && Self.comparisonKey($0.value) == key })?.value {
                return .duplicateInMeeting(existing)
            }
        }
        return nil
    }

    private static func comparisonKey(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
            .precomposedStringWithCanonicalMapping
            .folding(options: [.caseInsensitive], locale: nil)
    }

    /// An unknown id gets a name-only profile, so renaming works with speaker memory off.
    func rename(id: String, to name: String) async throws {
        try await load()
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let conflict = renameConflict(trimmed, for: id) { throw conflict }
        if let index = speakers.firstIndex(where: { $0.id == id }) {
            speakers[index].name = trimmed.isEmpty ? nil : trimmed
            speakers[index].updatedAt = .now
        } else {
            guard !trimmed.isEmpty else { return }
            speakers.append(StoredSpeaker(id: id, name: trimmed, embedding: [], sampleCount: 0, updatedAt: .now))
            speakers.sort { $0.id < $1.id }
        }
        try await persist()
    }

    func reinforce(_ observed: [MeetingSpeakerProfile], observation: ObservationToken?) async throws {
        try await load()
        guard accepts(observation) else { return }
        for profile in observed where profile.id != MeetingSpeakerProfile.selfID && !profile.embedding.isEmpty {
            guard let index = speakers.firstIndex(where: { $0.id == profile.id }) else {
                speakers.append(
                    StoredSpeaker(
                        id: profile.id,
                        name: profile.name,
                        embedding: profile.embedding,
                        sampleCount: 1,
                        updatedAt: .now))
                continue
            }

            if speakers[index].embedding.isEmpty {
                speakers[index].embedding = profile.embedding
                speakers[index].sampleCount = 1
                speakers[index].updatedAt = .now
                continue
            }
            guard speakers[index].embedding.count == profile.embedding.count,
                speakers[index].sampleCount >= 0
            else { continue }
            let oldCount = Float(speakers[index].sampleCount)
            let newCount = oldCount + 1
            speakers[index].embedding = speakers[index].embedding.enumerated().map { offset, value in
                (value * oldCount + profile.embedding[offset]) / newCount
            }
            speakers[index].sampleCount += 1
            speakers[index].updatedAt = .now
        }
        speakers.sort { $0.id < $1.id }
        try await persist()
    }

    func forgetAll() async throws {
        observationGeneration = UUID()
        try await load()
        speakers.removeAll()
        try await persist()
    }

    private func persist() async throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(speakers)
        let previous = persistenceTail
        let writer = self.writer
        let fileURL = self.fileURL
        let task = Task {
            _ = try? await previous?.value
            try await writer.write(data, to: fileURL)
        }
        persistenceTail = task
        try await task.value
    }
}

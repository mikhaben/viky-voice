import Foundation
import Testing

@testable import VikyVoice

@Suite("Store persistence", .serialized, IsolatedSettings())
struct StorePersistenceTests {

    @MainActor
    @Test
    func historyBackupFailureAllowsHealthySettingsEditsToPersist() async throws {
        let files = try StoreSidecars()
        defer { files.remove() }
        let encoder = JSONEncoder()
        var snippet = Snippet(triggers: ["old"], expansion: "old")
        var preset = TransformationPreset(id: UUID(), name: "Old", model: "test", systemPrompt: "Keep it.")
        let corrupt = Data("invalid history".utf8)
        try corrupt.write(to: files.history)
        try encoder.encode([snippet]).write(to: files.snippets)
        try encoder.encode([preset]).write(to: files.presets)
        try files.makeReadOnly(true)

        let store = Store(directory: files.directory)
        await store.whenLoaded()
        #expect(store.loadFailure == .backupFailed(file: "recordings.json"))
        try files.makeReadOnly(false)
        snippet.expansion = "new"
        preset.name = "New"
        #expect(store.updateSnippet(snippet))
        #expect(store.updateTransformation(preset))
        await store.flush()

        let persisted = try #require(files.decode(Snippet.self, from: files.snippets).first)
        #expect(persisted.id == snippet.id)
        #expect(persisted.expansion == "new")
        #expect(try files.decode(TransformationPreset.self, from: files.presets).map(\.name) == ["New"])
        #expect(try Data(contentsOf: files.history) == corrupt)
        await #expect(throws: StorePersistenceError.historyLoadFailed) { try await store.persist() }
    }

    @MainActor
    @Test
    func settingsBackupFailureAllowsHealthyHistoryToPersist() async throws {
        let files = try StoreSidecars()
        defer { files.remove() }
        let old = historyEntry("old")
        let new = historyEntry("new")
        let corrupt = Data("invalid snippets".utf8)
        try corrupt.write(to: files.snippets)
        try JSONEncoder().encode([old]).write(to: files.history)
        try files.makeReadOnly(true)

        let store = Store(directory: files.directory)
        await store.whenLoaded()
        #expect(store.loadFailure == nil)
        #expect(store.settingsLoadFailure == .backupFailed(file: "snippets.json"))
        #expect(store.startupPersistenceError == .settingsLoadFailed)
        try files.makeReadOnly(false)
        #expect(store.recordings == [old])
        store.addRecording(new)
        try await store.persist()
        await store.flush()

        #expect(try files.decode(RecordingEntry.self, from: files.history) == [new, old])
        #expect(try Data(contentsOf: files.snippets) == corrupt)
    }

    @MainActor
    @Test("partial malformed array keeps an untouched backup before flush can overwrite it")
    func partialMalformedArrayPreservesOriginalBeforeFlush() async throws {
        let files = try StoreSidecars()
        defer { files.remove() }
        let valid = historyEntry("survivor")
        let validJSON = try String(decoding: JSONEncoder().encode(valid), as: UTF8.self)
        let original = Data("[\(validJSON),{\"corrupt\":true}]".utf8)
        try original.write(to: files.history)

        let store = Store(directory: files.directory)
        await store.whenLoaded()

        #expect(store.recordings == [valid])
        let recovery = try #require(store.recordingsRecovery)
        #expect(recovery.file == "recordings.json")
        let backupURL = files.directory.appending(path: recovery.backupName)
        #expect(try Data(contentsOf: backupURL) == original)

        await store.flush()
        #expect(try files.decode(RecordingEntry.self, from: files.history) == [valid])
        #expect(try Data(contentsOf: backupURL) == original)
    }

    @MainActor
    @Test("partial malformed array blocks writes if the original file cannot be backed up")
    func partialMalformedArrayBlocksWritesWhenBackupFails() async throws {
        let files = try StoreSidecars()
        defer { files.remove() }
        let valid = historyEntry("survivor")
        let validJSON = try String(decoding: JSONEncoder().encode(valid), as: UTF8.self)
        let original = Data("[\(validJSON),{\"corrupt\":true}]".utf8)
        try original.write(to: files.history)
        try files.makeReadOnly(true)

        let store = Store(directory: files.directory)
        await store.whenLoaded()
        #expect(store.loadFailure == .backupFailed(file: "recordings.json"))

        try files.makeReadOnly(false)
        await store.flush()
        #expect(try Data(contentsOf: files.history) == original)
    }

    @MainActor
    @Test("healthy store files stay byte for byte identical with no recovery or backups")
    func healthyFilesStayUntouchedWithNoBackups() async throws {
        let files = try StoreSidecars()
        defer { files.remove() }
        let valid = historyEntry("clean")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let raw = try encoder.encode([valid])
        try raw.write(to: files.history)

        let store = Store(directory: files.directory)
        await store.whenLoaded()

        #expect(store.recordings == [valid])
        #expect(store.recordingsRecovery == nil)
        #expect(try Data(contentsOf: files.history) == raw)
        let names = try FileManager.default.contentsOfDirectory(atPath: files.directory.path)
        #expect(names == ["recordings.json"])
    }

    @MainActor
    @Test("removeAllInMemory clears recovery notices and ignores recoveries from loads that finish after it")
    func removeAllInMemoryClearsAndSuppressesRecoveryNotices() async throws {
        let files = try StoreSidecars()
        defer { files.remove() }
        try Data("{corrupt".utf8).write(to: files.history)
        try Data("{corrupt".utf8).write(to: files.presets)
        try Data("{corrupt".utf8).write(to: files.snippets)

        let loadedStore = Store(directory: files.directory)
        await loadedStore.whenLoaded()
        #expect(loadedStore.recordingsRecovery != nil)
        #expect(loadedStore.transformationsRecovery != nil)
        #expect(loadedStore.snippetsRecovery != nil)

        loadedStore.removeAllInMemory()
        #expect(loadedStore.recordingsRecovery == nil)
        #expect(loadedStore.transformationsRecovery == nil)
        #expect(loadedStore.snippetsRecovery == nil)

        let raceFiles = try StoreSidecars()
        defer { raceFiles.remove() }
        try Data("{corrupt".utf8).write(to: raceFiles.history)
        try Data("{corrupt".utf8).write(to: raceFiles.presets)
        try Data("{corrupt".utf8).write(to: raceFiles.snippets)

        let racingStore = Store(directory: raceFiles.directory)
        racingStore.removeAllInMemory()
        await racingStore.whenLoaded()
        #expect(racingStore.recordingsRecovery == nil)
        #expect(racingStore.transformationsRecovery == nil)
        #expect(racingStore.snippetsRecovery == nil)
    }

    @MainActor
    @Test
    func settingsEditsAutosaveWhileHistoryIsStillLoading() async throws {
        let files = try StoreSidecars()
        defer { files.remove() }
        let old = Snippet(triggers: ["old"], expansion: "old")
        let early = Snippet(triggers: ["early"], expansion: "early")
        let settingsGate = SettlementLatch()
        let historyGate = SettlementLatch()
        defer {
            settingsGate.settle()
            historyGate.settle()
        }
        let store = Store(
            loadSettings: {
                await settingsGate.wait()
                return ([], [old])
            },
            loadHistory: {
                await historyGate.wait()
                return []
            })
        store.snippetsFileOverride = files.snippets
        store.recordingsFileOverride = files.history
        store.transformationsFileOverride = files.presets
        store.addSnippet(early)
        #expect(FileManager.default.fileExists(atPath: files.snippets.path) == false)
        settingsGate.settle()
        await store.whenDictationSettingsLoaded()
        var updated = old
        updated.expansion = "updated"
        #expect(store.updateSnippet(updated))

        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        while (try? files.decode(Snippet.self, from: files.snippets).map(\.expansion)) != ["early", "updated"],
            ContinuousClock.now < deadline
        {
            try await Task.sleep(for: .milliseconds(5))
        }
        let persisted = try files.decode(Snippet.self, from: files.snippets)
        #expect(persisted.map(\.id) == [early.id, updated.id])
        #expect(persisted.map(\.expansion) == ["early", "updated"])
        historyGate.settle()
        await store.whenLoaded()
        await store.flush()
    }

    private func historyEntry(_ name: String) -> RecordingEntry {
        RecordingEntry(
            id: UUID(), date: .now, duration: 1, transcript: name, transformedText: nil,
            provider: "test", model: "test", errorMessage: nil, fileName: "\(name).m4a")
    }

    @MainActor
    @Test("persist throws when the history load failed")
    func persistAfterFailedLoadThrows() async {
        let store = Store(load: {
            throw StoreLoadFailure.backupFailed(file: "recordings.json")
        })
        await store.whenLoaded()

        #expect(store.loadFailure == .backupFailed(file: "recordings.json"))
        await #expect(throws: StorePersistenceError.historyLoadFailed) {
            try await store.persist()
        }
    }

    @MainActor
    @Test("remove-all clears memory and flushes empty arrays")
    func removeAllPersistsEmptyArrays() async throws {
        let store = Store(load: {
            Store.LoadedData(recordings: [], transformations: [], snippets: [])
        })
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "StoreRemoveAllTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        store.recordingsFileOverride = directory.appending(path: "recordings.json")
        store.transformationsFileOverride = directory.appending(path: "transformations.json")
        store.snippetsFileOverride = directory.appending(path: "snippets.json")
        await store.whenLoaded()

        let entry = RecordingEntry(
            id: UUID(), date: Date(), duration: 1, transcript: "old",
            transformedText: "OLD", provider: "test", model: "test", errorMessage: nil,
            fileName: "old.m4a")
        let transformation = TransformationPreset(
            id: UUID(), name: "old", provider: .groq, model: "test", systemPrompt: "test")
        store.addRecording(entry)
        store.addTransformation(transformation)
        store.addSnippet(Snippet(triggers: ["old"], expansion: "old"))
        store.activeTransformationID = transformation.id

        store.removeAllInMemory()
        #expect(store.recordings.isEmpty)
        #expect(store.transformations.isEmpty)
        #expect(store.snippets.isEmpty)
        #expect(store.activeTransformationID == nil)

        await store.flush()
        let decoder = JSONDecoder()
        #expect(
            try decoder.decode([RecordingEntry].self, from: Data(contentsOf: store.recordingsFileOverride!)).isEmpty)
        #expect(
            try decoder.decode([TransformationPreset].self, from: Data(contentsOf: store.transformationsFileOverride!))
                .isEmpty)
        #expect(try decoder.decode([Snippet].self, from: Data(contentsOf: store.snippetsFileOverride!)).isEmpty)
    }

    @MainActor
    @Test("after the data folder is removed, an empty store leaves it absent and a new snippet is saved")
    func removedDataFolderIsRecreatedOnlyForNewData() async throws {
        let files = try StoreSidecars()
        defer { files.remove() }
        let store = Store(directory: files.directory)
        await store.whenLoaded()
        try FileManager.default.removeItem(at: files.directory)
        store.removeAllInMemory()

        await store.flush()
        #expect(FileManager.default.fileExists(atPath: files.directory.path) == false)

        store.addSnippet(Snippet(triggers: ["sig"], expansion: "Regards"))
        await store.flush()
        #expect(try files.decode(Snippet.self, from: files.snippets).map(\.expansion) == ["Regards"])
    }

    /// When the history file can't be written (read-only directory), `persist` throws and the
    /// in-memory row still exists so the session shows the take — the ordered tail then surfaces
    /// "Delivered, but couldn't save to history" instead of silently dropping it.
    @MainActor
    @Test("a write failure propagates as a throw with the in-memory row retained")
    func persistFailureThrowsAndKeepsInMemoryRow() async throws {
        TestDataRoot.activate()
        let store = Store(load: {
            Store.LoadedData(recordings: [], transformations: [], snippets: [])
        })
        await store.whenLoaded()

        // Redirect `persist` to a read-only temp directory — a writable-directory seam that
        // isolates this test from the real Application Support folder.
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "StorePersistenceTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o555], ofItemAtPath: tempDir.path)
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: tempDir.path)
            try? FileManager.default.removeItem(at: tempDir)
        }
        store.recordingsFileOverride = tempDir.appending(path: "recordings.json")

        let entry = RecordingEntry(
            id: UUID(), date: Date(), duration: 1.0, transcript: "hello",
            transformedText: nil, provider: "Local", model: "test",
            errorMessage: nil, fileName: "\(UUID().uuidString).m4a")
        store.addRecording(entry)

        // Red if persistence stays silent — the throw is the contract.
        var threw = false
        do {
            try await store.persist()
        } catch {
            threw = true
        }
        #expect(threw, "persist() should have thrown on a read-only directory")
        #expect(store.recordings.contains { $0.id == entry.id })
        #expect(store.recordings.first?.transcript == "hello")
    }
}

private struct StoreSidecars {
    let directory: URL
    var history: URL { directory.appending(path: "recordings.json") }
    var snippets: URL { directory.appending(path: "snippets.json") }
    var presets: URL { directory.appending(path: "transformations.json") }

    init() throws {
        TestDataRoot.activate()
        directory = TestDataRoot.url.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    func makeReadOnly(_ readOnly: Bool) throws {
        try FileManager.default.setAttributes(
            [.posixPermissions: readOnly ? 0o555 : 0o755], ofItemAtPath: directory.path)
    }

    func decode<T: Decodable>(_ type: T.Type, from file: URL) throws -> [T] {
        try JSONDecoder().decode([T].self, from: Data(contentsOf: file))
    }

    func remove() {
        try? makeReadOnly(false)
        try? FileManager.default.removeItem(at: directory)
    }
}

import Foundation
import Observation
import Synchronization
import VikyEngineAppleSupport
import VikyEngineCore

struct RecordingEntry: Identifiable, Codable, Sendable, Equatable {
    let id: UUID
    let date: Date
    let duration: TimeInterval
    var transcript: String
    var transformedText: String?
    let provider: String
    let model: String
    var errorMessage: String?
    let fileName: String
    /// The parts a long take was transcribed in; nil for a take sent in one request. Optional, so
    /// history written before parts existed decodes unchanged.
    var parts: [RecordingPart]? = nil

    var fileURL: URL { Store.recordingsDirectory.appending(path: fileName) }

    mutating func appendNote(_ note: String) {
        guard let existing = errorMessage, let last = existing.last else {
            errorMessage = note
            return
        }
        errorMessage = existing + (".!?…)".contains(last) ? " " : ". ") + note
    }
}

/// One part of a take transcribed in several requests, as history keeps it. The joined `transcript`
/// stays the entry's text for delivery, search, and snippets; a part carries its own text only so the
/// recordings list can show what each part produced.
struct RecordingPart: Codable, Sendable, Equatable {
    let index: Int
    let start: TimeInterval
    let end: TimeInterval
    /// The part's text through `TranscriptionOutputFilter`; empty when it failed or was silent.
    let text: String
    /// Why the part has no text; nil when it was transcribed or silent.
    let failureReason: String?
    let silent: Bool

    /// History's parts for an engine result's segments, in take order; nil when the take went up in
    /// one request.
    static func parts(from segments: [STTSegment]?, removeFillerWords: Bool) -> [RecordingPart]? {
        segments?.sorted { $0.index < $1.index }.map { segment in
            RecordingPart(
                index: segment.index, start: segment.start, end: segment.end,
                text: TranscriptionOutputFilter.filter(segment.text, removeFillerWords: removeFillerWords),
                failureReason: segment.failure.map {
                    Redaction.message(ErrorPresenter.transcriptionMessage(for: $0))
                },
                silent: segment.skippedSilent)
        }
    }

    /// `"10:02–20:05"` — the same timestamps the engine's gap markers use (`m:ss` below one hour,
    /// `h:mm:ss` from one hour, whole seconds rounded down, en dash).
    var timeRange: String { "\(Self.timestamp(start))–\(Self.timestamp(end))" }

    private static func timestamp(_ seconds: TimeInterval) -> String {
        let total = seconds.isFinite ? max(0, Int(seconds.rounded(.down))) : 0
        let hours = total / 3600
        let minutes = total % 3600 / 60
        let secs = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, secs)
            : String(format: "%d:%02d", minutes, secs)
    }

    /// History's note for a take with parts that failed: names the first, counts the rest, and says
    /// how to recover. Nil when every part was transcribed or silent.
    static func failureMessage(for parts: [RecordingPart]?) -> String? {
        guard let parts, let first = parts.first(where: { $0.failureReason != nil }) else { return nil }
        let reason = (first.failureReason ?? "").trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        var message =
            "Part \(first.index + 1) of \(parts.count) (\(first.timeRange)) wasn't transcribed — \(reason). Retranscribe to try again."
        let more = parts.count { $0.failureReason != nil } - 1
        if more > 0 { message += " (+\(more) more)" }
        return message
    }
}

struct TransformationPreset: Identifiable, Codable, Sendable {
    var id: UUID
    var name: String
    var provider: TransformProviderKind {
        didSet { unsupportedProviderID = nil }
    }
    private(set) var unsupportedProviderID: String?
    var model: String
    var systemPrompt: String
    /// Nil for presets saved before creation dates existed — the card omits the date then, rather
    /// than showing a fabricated one.
    let dateAdded: Date?

    init(
        id: UUID, name: String, provider: TransformProviderKind = .groq, model: String,
        systemPrompt: String, dateAdded: Date? = .now
    ) {
        self.id = id
        self.name = name
        self.provider = provider
        self.model = model
        self.systemPrompt = systemPrompt
        self.dateAdded = dateAdded
    }

    private enum CodingKeys: String, CodingKey { case id, name, provider, model, systemPrompt, dateAdded }

    var providerLabel: String {
        unsupportedProviderID.map { "Unsupported provider “\($0)”" } ?? provider.label
    }

    func runnableProvider() throws -> TransformProviderKind {
        if let unsupportedProviderID { throw LLMError.unsupportedProvider(unsupportedProviderID) }
        return provider
    }

    // Presets saved before the multi-provider transformations upgrade have no `provider` key —
    // default to Groq (the only transformation provider that existed then) rather than fail this
    // preset's decode. An unrecognized (e.g. newer-build-only) provider value keeps the preset in
    // the list but never runs it: its raw id is kept and written back unchanged, and
    // `runnableProvider()` refuses it rather than sending the transcript somewhere else.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        let rawProvider = try container.decodeIfPresent(String.self, forKey: .provider)
        provider = rawProvider.flatMap(TransformProviderKind.init(rawValue:)) ?? .groq
        unsupportedProviderID = rawProvider.flatMap { TransformProviderKind(rawValue: $0) == nil ? $0 : nil }
        model = try container.decode(String.self, forKey: .model)
        systemPrompt = try container.decode(String.self, forKey: .systemPrompt)
        dateAdded = try container.decodeIfPresent(Date.self, forKey: .dateAdded)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(unsupportedProviderID ?? provider.rawValue, forKey: .provider)
        try container.encode(model, forKey: .model)
        try container.encode(systemPrompt, forKey: .systemPrompt)
        try container.encodeIfPresent(dateAdded, forKey: .dateAdded)
    }
}

struct Snippet: Identifiable, Codable, Sendable {
    let id: UUID
    var triggers: [String]
    var expansion: String
    var isEnabled: Bool
    let dateAdded: Date

    init(
        id: UUID = UUID(), triggers: [String], expansion: String, isEnabled: Bool = true, dateAdded: Date = .now
    ) {
        self.id = id
        self.triggers = triggers
        self.expansion = expansion
        self.isEnabled = isEnabled
        self.dateAdded = dateAdded
    }
}

enum StoreLoadFailure: Error, LocalizedError, Equatable, Sendable {
    case backupFailed(file: String)
    case unknown(String)

    var errorDescription: String? {
        switch self {
        case .backupFailed(let file):
            "File \(file) is damaged and couldn't be moved aside for backup"
        case .unknown(let message):
            message
        }
    }
}

enum StorePersistenceError: Error, LocalizedError, Equatable, Sendable {
    case historyLoadFailed
    case settingsLoadFailed

    var errorDescription: String? {
        switch self {
        case .historyLoadFailed: "Dictation history is damaged — recordings won't be saved."
        case .settingsLoadFailed: "Saved snippets and presets couldn't be loaded — changes won't be saved."
        }
    }
}

enum RecordingsPathError: Error, LocalizedError, Equatable, Sendable {
    case createFailed(path: String, reason: String)
    case notWritable(path: String)
    case moveFailed(file: String, reason: String)

    var errorDescription: String? {
        switch self {
        case .createFailed(let path, let reason):
            "Couldn't create the recordings folder at \(path): \(reason)"
        case .notWritable(let path):
            "The recordings folder isn't writable: \(path)"
        case .moveFailed(let file, let reason):
            "Couldn't move recording \(file): \(reason)"
        }
    }
}

/// Recordings, transformations, and snippets, persisted as JSON sidecars under Application Support.
/// Atomic rewrite on every mutation — a few hundred rows doesn't earn a database.
@MainActor
@Observable
class Store {
    // `nonisolated` so `RecordingEntry.fileURL` (a plain, non-isolated struct) and
    // File-history helpers can read these constant paths without hopping onto the main actor.

    /// The real per-user data root. Resolved (and created) once, on first read — a test process
    /// that sets `appSupportDirectoryOverride` before touching the store never evaluates it.
    private nonisolated static let userAppSupportDirectory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appending(path: "com.mikeben.vikyvoice")
    }()

    @TaskLocal nonisolated static var userDataRoot: @Sendable () -> URL = { userAppSupportDirectory }

    private nonisolated static let overriddenDirectory = Mutex<URL?>(testProcessDataRoot)
    /// Test-only seam: points every derived path (`Recordings/`, the three JSON sidecars, and
    /// everything `AppDataLocations`/`DebugFileSink`/`ClonedVoiceStore` hang off the data root) at
    /// a temp directory, so a test run cannot read or write the user's real history. Production
    /// code never sets it.
    ///
    /// Seeded, not merely settable: inside a test process the redirect is on from the very first
    /// read, so no suite depends on another having activated it. Tests run in parallel, and a
    /// route or path computed before a sibling flipped the override would disagree with one
    /// computed after — the `ModelProvisioners` root check flaked exactly that way.
    nonisolated static var appSupportDirectoryOverride: URL? {
        get { overriddenDirectory.withLock { $0 } }
        set { overriddenDirectory.withLock { $0 = newValue } }
    }

    /// The per-process temp data root when this code runs under the SwiftPM test host, `nil` in
    /// the app. The test host's process name is the only signal both `swift test` and Xcode's
    /// runner share; `TestDataRoot.url` in the test target resolves to the same directory.
    nonisolated static var testProcessDataRoot: URL? {
        let name = ProcessInfo.processInfo.processName
        guard name == "swiftpm-testing-helper" || name == "xctest" else { return nil }
        return FileManager.default.temporaryDirectory
            .appending(path: "viky-voice-tests-\(ProcessInfo.processInfo.processIdentifier)")
    }

    /// Created once per distinct URL — the accessors below are read on every `RecordingEntry`
    /// row, so re-issuing `createDirectory` on each read would be a syscall per row.
    private nonisolated static let ensuredDirectories = Mutex<Set<URL>>([])

    private nonisolated static func ensureDirectory(_ url: URL) -> URL {
        let isNew = ensuredDirectories.withLock { $0.insert(url).inserted }
        if isNew { try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        return url
    }

    nonisolated static var appSupportDirectory: URL {
        ensureDirectory(appSupportDirectoryOverride ?? userDataRoot())
    }

    nonisolated static var defaultRecordingsDirectory: URL {
        ensureDirectory(appSupportDirectory.appending(path: "Recordings"))
    }

    /// Resolves `SettingsKeys.recordingsPath` (empty = default) — a pure path computation with no
    /// I/O side effects. The directory is created (and its reachability surfaced as a real error)
    /// only at the sites that actually write into it — the engine take writer and
    /// `updateRecordingsPath` — so an unreachable custom folder fails loudly there instead of this
    /// getter silently re-creating it or falling back to a different directory on every read,
    /// which used to make already-saved entries resolve to wherever the setting *currently*
    /// points rather than wherever their file actually is.
    nonisolated static var recordingsDirectory: URL {
        let custom = SettingsPreferences.defaults.string(forKey: SettingsKeys.recordingsPath) ?? ""
        guard !custom.isEmpty else { return defaultRecordingsDirectory }
        return URL(fileURLWithPath: custom, isDirectory: true)
    }

    private nonisolated static var recordingsFile: URL { appSupportDirectory.appending(path: "recordings.json") }
    private nonisolated static var transformationsFile: URL {
        appSupportDirectory.appending(path: "transformations.json")
    }
    private nonisolated static var snippetsFile: URL { appSupportDirectory.appending(path: "snippets.json") }
    private static let activeTransformationIDKey = "activeTransformationID"
    private static let writer = PersistenceWriter()

    private(set) var recordings: [RecordingEntry] = []
    private(set) var transformations: [TransformationPreset] = []
    private(set) var snippets: [Snippet] = []

    private enum LoadState {
        case pending(needsSave: Bool = false)
        case loaded
        case failed(StoreLoadFailure)

        var failure: StoreLoadFailure? {
            if case .failed(let failure) = self { return failure }
            return nil
        }

        var needsSave: Bool {
            if case .pending(let needsSave) = self { return needsSave }
            return false
        }
    }

    private var historyLoadState: LoadState = .pending()
    private var settingsLoadState: LoadState = .pending()
    var loadFailure: StoreLoadFailure? { historyLoadState.failure }
    var settingsLoadFailure: StoreLoadFailure? { settingsLoadState.failure }
    var startupPersistenceError: StorePersistenceError? {
        if loadFailure != nil { return .historyLoadFailed }
        return settingsLoadFailure == nil ? nil : .settingsLoadFailed
    }
    private var didRemoveAllInMemory = false
    private var recordingsGeneration = 0
    private var transformationsGeneration = 0
    private var snippetsGeneration = 0
    /// The startup load below — `flush()` and `whenLoaded()` await it so nothing reads or
    /// persists the pre-merge (empty) arrays.
    private var loadTask: Task<Void, Never>?
    private var dictationSettingsLoad: Task<Void, Never>?
    /// Test seam: when non-nil, `persist`/`flush` redirect the recordings write to this URL
    /// instead of `Self.recordingsFile`, allowing tests to point at a read-only directory.
    @ObservationIgnored var recordingsFileOverride: URL?
    @ObservationIgnored var transformationsFileOverride: URL?
    @ObservationIgnored var snippetsFileOverride: URL?

    struct LoadedData: Sendable {
        let recordings: [RecordingEntry]
        let transformations: [TransformationPreset]
        let snippets: [Snippet]
    }

    typealias LoadOperation = @Sendable () async throws -> LoadedData
    typealias DictationSettings = (transformations: [TransformationPreset], snippets: [Snippet])
    typealias SettingsLoadOperation = @Sendable () async throws -> DictationSettings
    typealias HistoryLoadOperation = @Sendable () async throws -> [RecordingEntry]

    var activeTransformationID: UUID? {
        didSet {
            SettingsPreferences.defaults.set(activeTransformationID?.uuidString, forKey: Self.activeTransformationIDKey)
        }
    }

    var activeTransformation: TransformationPreset? {
        transformations.first { $0.id == activeTransformationID }
    }

    init() {
        startLoad(from: nil)
    }

    init(directory: URL) {
        recordingsFileOverride = directory.appending(path: "recordings.json")
        transformationsFileOverride = directory.appending(path: "transformations.json")
        snippetsFileOverride = directory.appending(path: "snippets.json")
        startLoad(from: directory)
    }

    private func startLoad(from directory: URL?) {
        startLoad(
            settings: {
                try await Self.writer.loadDictationSettings(
                    transformationsFrom: directory?.appending(path: "transformations.json") ?? Self.transformationsFile,
                    snippetsFrom: directory?.appending(path: "snippets.json") ?? Self.snippetsFile)
            },
            history: {
                try await Self.writer.loadHistory(
                    from: directory?.appending(path: "recordings.json") ?? Self.recordingsFile)
            })
    }

    init(load: @escaping LoadOperation) {
        startLoad(load)
    }

    init(loadSettings: @escaping SettingsLoadOperation, loadHistory: @escaping HistoryLoadOperation) {
        startLoad(settings: loadSettings, history: loadHistory)
    }

    private func startLoad(settings: @escaping SettingsLoadOperation, history: @escaping HistoryLoadOperation) {
        restoreActiveTransformation()
        let settingsTask = Task {
            do {
                mergeSettings(try await settings())
            } catch {
                settingsLoadState = failedLoad(error, group: "settings")
            }
        }
        dictationSettingsLoad = settingsTask
        loadTask = Task {
            await settingsTask.value
            do {
                mergeHistory(try await history())
            } catch {
                historyLoadState = failedLoad(error, group: "history")
            }
        }
    }

    private func startLoad(_ operation: @escaping LoadOperation) {
        restoreActiveTransformation()
        loadTask = Task {
            do {
                let loaded = try await operation()
                mergeSettings((loaded.transformations, loaded.snippets))
                mergeHistory(loaded.recordings)
            } catch {
                let failed = failedLoad(error, group: "store")
                historyLoadState = failed
                settingsLoadState = failed
            }
        }
    }

    private func restoreActiveTransformation() {
        if let raw = SettingsPreferences.defaults.string(forKey: Self.activeTransformationIDKey) {
            activeTransformationID = UUID(uuidString: raw)
        }
    }

    private func mergeSettings(_ loaded: DictationSettings) {
        if !didRemoveAllInMemory {
            transformations += loaded.transformations
            snippets += loaded.snippets
        }
        let needsSave = settingsLoadState.needsSave
        settingsLoadState = .loaded
        if needsSave {
            saveTransformations()
            saveSnippets()
        }
    }

    private func mergeHistory(_ loaded: [RecordingEntry]) {
        if !didRemoveAllInMemory {
            recordings += loaded
            enforceRetention()
        }
        let needsSave = historyLoadState.needsSave
        historyLoadState = .loaded
        if needsSave { saveRecordings() }
    }

    private func failedLoad(_ error: any Error, group: String) -> LoadState {
        let failure = (error as? StoreLoadFailure) ?? .unknown(error.localizedDescription)
        Log.event(
            .storage, .fault,
            "storage.load outcome=failed group=\(group) error=\(LogRedact.message(error.localizedDescription))")
        return .failed(failure)
    }

    func addRecording(_ entry: RecordingEntry) {
        recordings.insert(entry, at: 0)
        trimToRetentionLimit()
    }

    /// Synchronously persists the current recordings array, throwing on write failure. Consumed by
    /// `AppState.persistReconciled` so a disk-full/permission error on the history file surfaces
    /// distinctly from a relocation failure — the take's words were already delivered, so the card
    /// carries no phase label rather than headlining "Transcription failed".
    func persist() async throws {
        await loadTask?.value
        switch historyLoadState {
        case .loaded: break
        case .failed: throw StorePersistenceError.historyLoadFailed
        case .pending:
            historyLoadState = .pending(needsSave: true)
            return
        }
        recordingsGeneration += 1
        let generation = recordingsGeneration
        let url = recordingsFileOverride ?? Self.recordingsFile
        try await Self.writer.persist(recordings, to: url, generation: generation)
        Log.event(
            .storage, .info,
            "recording.persist generation=\(generation) count=\(recordings.count)")
    }

    func deleteRecording(_ entry: RecordingEntry) {
        recordings.removeAll { $0.id == entry.id }
        saveRecordings()
        // Route through the same off-main disposal as the bulk path: keeps UI latency off disk, honors
        // the Trash setting, and `flush()` already drains `pendingFileDeletions` on quit.
        deleteFilesOffMain([entry.fileURL])
    }

    /// Clears the live arrays after the data-removal action has moved the files to the Trash. The
    /// store stays loaded, so later persistence writes empty arrays instead of restoring the deleted
    /// history. If removal happens during startup, the load merge is skipped by the same flag.
    func removeAllInMemory() {
        didRemoveAllInMemory = true
        recordings.removeAll()
        transformations.removeAll()
        snippets.removeAll()
        if case .pending = historyLoadState { historyLoadState = .pending() }
        if case .pending = settingsLoadState { settingsLoadState = .pending() }
        activeTransformationID = nil
    }

    /// Off-main audio-file unlinks scheduled by the bulk-delete paths, remembered so `flush()` — and
    /// therefore the bounded wait on quit — can drain them. Without this a quit right after a prune or
    /// batch delete would leave orphaned `.m4a` files on disk (the JSON is already consistent).
    private var pendingFileDeletions: [Task<Void, Never>] = []
    /// Completed-task handle cap. Each handle is tiny, but an app running for weeks between quits
    /// otherwise accumulates one per delete forever. Past the cap, the oldest handles are dropped:
    /// their disposals run regardless — dropping only gives up the quit-time wait-for-this-one.
    private static let maxPendingDeletionHandles = 64

    /// Disposes `files` off the main actor and records the task for `flush()` to await. Resolves the
    /// `deleteToTrash` preference here on the main actor (the writer actor can't read UserDefaults) and
    /// passes it through — the toggle applies uniformly to Library deletes, retention eviction, and
    /// single deletes.
    private func deleteFilesOffMain(_ files: [URL]) {
        guard !files.isEmpty else { return }
        let toTrash = SettingsPreferences.defaults.setting(
            SettingsKeys.deleteToTrash, default: SettingsDefaults.deleteToTrash)
        let task = Task { await Self.writer.disposeFiles(files, toTrash: toTrash) }
        pendingFileDeletions.append(task)
        if pendingFileDeletions.count > Self.maxPendingDeletionHandles {
            pendingFileDeletions.removeFirst(pendingFileDeletions.count - Self.maxPendingDeletionHandles)
        }
    }

    /// Deletes every entry whose id is in `ids` in one pass — the audio files go too, and the list is
    /// persisted once (not once per entry). Returns the number actually removed. No-op save if none match.
    @discardableResult
    func deleteRecordings(ids: Set<UUID>) -> Int {
        let doomed = recordings.filter { ids.contains($0.id) }
        guard !doomed.isEmpty else { return 0 }
        let files = doomed.map(\.fileURL)
        recordings.removeAll { ids.contains($0.id) }
        saveRecordings()
        deleteFilesOffMain(files)
        return doomed.count
    }

    /// Updates an existing entry in place (e.g. after a retranscribe) without disturbing its
    /// position in the list. No-op if the id isn't found.
    func replaceRecording(_ entry: RecordingEntry) {
        guard let index = recordings.firstIndex(where: { $0.id == entry.id }) else { return }
        recordings[index] = entry
        saveRecordings()
    }

    /// Re-applies `SettingsKeys.maxRecordings` immediately — called from the retention popover's
    /// `onChange` so lowering the limit prunes existing recordings right away, not just on the
    /// next take.
    func enforceRetention() {
        guard trimToRetentionLimit() else { return }
        saveRecordings()
    }

    /// Oldest-first prune to `maxRecordings` (0 = unlimited): `recordings` is newest-first
    /// (`addRecording` inserts at index 0), so anything beyond the limit sits at the tail. Removes
    /// both the JSON entry and its audio file, same as `deleteRecording`. Returns whether it
    /// trimmed anything, so callers only pay for a rewrite when something actually changed.
    @discardableResult
    private func trimToRetentionLimit() -> Bool {
        let limit = SettingsPreferences.defaults.setting(
            SettingsKeys.maxRecordings, default: SettingsDefaults.maxRecordings)
        guard limit > 0, recordings.count > limit else { return false }
        let files = recordings.suffix(from: limit).map(\.fileURL)
        let trimmed = recordings.count - limit
        recordings.removeLast(recordings.count - limit)
        deleteFilesOffMain(files)
        Log.event(
            .storage, .notice,
            "storage.retention trimmed=\(trimmed) limit=\(limit) remaining=\(recordings.count)")
        return true
    }

    private struct MovedRecordingFile: Sendable {
        let from: URL
        let to: URL
    }

    private struct MoveFailure: Sendable {
        let fileName: String
        let reason: String
    }

    private struct MoveBatch: Sendable {
        let moved: [MovedRecordingFile]
        let failure: MoveFailure?
        let hasRemaining: Bool
    }

    private nonisolated static func moveRecordingFiles(
        _ entries: [RecordingEntry], from: URL, to: URL
    ) -> MoveBatch {
        let fileManager = FileManager.default
        let sourceNames = Set((try? fileManager.contentsOfDirectory(atPath: from.path)) ?? [])
        var moved: [MovedRecordingFile] = []
        for entry in entries where sourceNames.contains(entry.fileName) {
            let source = from.appending(path: entry.fileName)
            let destination = to.appending(path: entry.fileName)
            do {
                try fileManager.moveItem(at: source, to: destination)
                moved.append(MovedRecordingFile(from: source, to: destination))
            } catch {
                return MoveBatch(
                    moved: moved,
                    failure: MoveFailure(fileName: entry.fileName, reason: error.localizedDescription),
                    hasRemaining: true)
            }
        }
        let remainingNames = Set((try? fileManager.contentsOfDirectory(atPath: from.path)) ?? [])
        let hasRemaining = entries.contains { remainingNames.contains($0.fileName) }
        return MoveBatch(moved: moved, failure: nil, hasRemaining: hasRemaining)
    }

    private nonisolated static func rollbackRecordingFiles(_ files: [MovedRecordingFile]) {
        let fileManager = FileManager.default
        for file in files.reversed() {
            try? fileManager.moveItem(at: file.to, to: file.from)
        }
    }

    private nonisolated static func hasRecordingFiles(_ entries: [RecordingEntry], in directory: URL) -> Bool {
        let names = Set((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
        return entries.contains { names.contains($0.fileName) }
    }

    /// Moves existing recording audio files into `newPath` (empty = revert to the default
    /// Application Support folder) and persists `SettingsKeys.recordingsPath`. No-op if `newPath`
    /// already resolves (symlinks included) to the current folder; a pick that resolves to the
    /// default folder itself is stored as empty, same as an explicit reset. The move is
    /// all-or-nothing: if the target isn't writable or any file fails to move, already-moved files
    /// are moved back and the setting is left unchanged — an entry (which stores only `fileName`
    /// and re-resolves the folder at read time) must never end up pointing at a directory the file
    /// isn't actually in.
    /// Rehomes every recording to `newPath`. The per-entry `moveItem` loop (and its rollback) runs
    /// off the main actor — history is unbounded and the target can be a networked volume, so this
    /// must never block the UI. Callers await it.
    func updateRecordingsPath(to newPath: String) async throws {
        await whenLoaded()
        let oldDir = Self.recordingsDirectory
        let newDir =
            newPath.isEmpty ? Self.defaultRecordingsDirectory : URL(fileURLWithPath: newPath, isDirectory: true)
        guard newDir.resolvingSymlinksInPath().path != oldDir.resolvingSymlinksInPath().path else { return }

        do {
            try FileManager.default.createDirectory(at: newDir, withIntermediateDirectories: true)
        } catch {
            let failure = RecordingsPathError.createFailed(path: newDir.path, reason: error.localizedDescription)
            Log.event(
                .storage, .error,
                "storage.recordingsPath outcome=createFailed error=\(LogRedact.message(error.localizedDescription))")
            throw failure
        }
        guard FileManager.default.isWritableFile(atPath: newDir.path) else {
            Log.event(.storage, .error, "storage.recordingsPath outcome=notWritable")
            throw RecordingsPathError.notWritable(path: newDir.path)
        }

        let fromDir = oldDir
        let toDir = newDir
        var moved: [MovedRecordingFile] = []
        var candidates = recordings
        while true {
            let batchEntries = candidates
            let batch = await Task.detached(priority: .userInitiated) {
                Self.moveRecordingFiles(batchEntries, from: fromDir, to: toDir)
            }.value
            moved.append(contentsOf: batch.moved)
            if let failure = batch.failure {
                Self.rollbackRecordingFiles(moved)
                Log.event(
                    .storage, .error,
                    "storage.recordingsPath outcome=moveFailed file=\(failure.fileName) error=\(LogRedact.message(failure.reason))"
                )
                throw RecordingsPathError.moveFailed(file: failure.fileName, reason: failure.reason)
            }
            if batch.hasRemaining {
                candidates = recordings
                continue
            }
            let currentEntries = recordings
            let hasNewRecording = await Task.detached(priority: .utility) {
                Self.hasRecordingFiles(currentEntries, in: fromDir)
            }.value
            guard hasNewRecording else { break }
            candidates = currentEntries
        }

        let isDefault =
            newDir.resolvingSymlinksInPath().path == Self.defaultRecordingsDirectory.resolvingSymlinksInPath().path
        SettingsPreferences.defaults.set(isDefault ? "" : newPath, forKey: SettingsKeys.recordingsPath)
    }

    func addTransformation(_ preset: TransformationPreset) {
        transformations.append(preset)
        saveTransformations()
    }

    /// Overwrites the preset with the same id. Returns false when that id is gone — e.g. a
    /// concurrent MCP delete removed it — so the caller can surface the lost edit.
    @discardableResult
    func updateTransformation(_ preset: TransformationPreset) -> Bool {
        guard let index = transformations.firstIndex(where: { $0.id == preset.id }) else { return false }
        transformations[index] = preset
        saveTransformations()
        return true
    }

    func deleteTransformation(_ preset: TransformationPreset) {
        transformations.removeAll { $0.id == preset.id }
        if activeTransformationID == preset.id { activeTransformationID = nil }
        saveTransformations()
    }

    func addSnippet(_ snippet: Snippet) {
        snippets.append(snippet)
        saveSnippets()
    }

    /// Overwrites the snippet with the same id. Returns false when that id is gone — e.g. a
    /// concurrent MCP delete removed it — so the caller can surface the lost edit.
    @discardableResult
    func updateSnippet(_ snippet: Snippet) -> Bool {
        guard let index = snippets.firstIndex(where: { $0.id == snippet.id }) else { return false }
        snippets[index] = snippet
        saveSnippets()
        return true
    }

    func deleteSnippet(_ snippet: Snippet) {
        snippets.removeAll { $0.id == snippet.id }
        saveSnippets()
    }

    /// Returns the trimmed candidates that collide, case-insensitively (Unicode case folding, the
    /// same folding the matcher uses), with a trigger token of any snippet other than `excluding`.
    /// Pure — the UI and MCP call it to reject a save that would duplicate an existing trigger.
    static func snippetTriggerConflicts(
        _ triggers: [String], in snippets: [Snippet], excluding id: UUID? = nil
    ) -> [String] {
        let existing = Set(
            snippets
                .filter { $0.id != id }
                .flatMap(\.triggers)
                .map {
                    $0.trimmingCharacters(in: .whitespacesAndNewlines).folding(options: .caseInsensitive, locale: nil)
                }
                .filter { !$0.isEmpty }
        )
        return triggers.compactMap { candidate in
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            return existing.contains(trimmed.folding(options: .caseInsensitive, locale: nil)) ? trimmed : nil
        }
    }

    private func saveRecordings() {
        save(
            recordings, to: recordingsFileOverride ?? Self.recordingsFile,
            generation: \.recordingsGeneration, loadState: \.historyLoadState)
    }

    private func saveTransformations() {
        save(
            transformations, to: transformationsFileOverride ?? Self.transformationsFile,
            generation: \.transformationsGeneration, loadState: \.settingsLoadState)
    }

    private func saveSnippets() {
        save(
            snippets, to: snippetsFileOverride ?? Self.snippetsFile,
            generation: \.snippetsGeneration, loadState: \.settingsLoadState)
    }

    /// Snapshots the array by value and hands the encode+write off to `writer` without awaiting it
    /// — the caller (the dictation pipeline, via `addRecording`) returns immediately instead of
    /// blocking on disk I/O. Deferred until the relevant startup load has merged; the bumped
    /// per-file generation lets `writer` drop a slower older snapshot that lands after a newer one.
    private func save<T: Encodable & Sendable>(
        _ snapshot: [T], to url: URL, generation generationKeyPath: ReferenceWritableKeyPath<Store, Int>,
        loadState: ReferenceWritableKeyPath<Store, LoadState>
    ) {
        switch self[keyPath: loadState] {
        case .loaded: break
        case .failed: return
        case .pending:
            self[keyPath: loadState] = .pending(needsSave: true)
            return
        }
        self[keyPath: generationKeyPath] += 1
        let generation = self[keyPath: generationKeyPath]
        Task {
            do {
                try await Self.writer.persist(snapshot, to: url, generation: generation)
            } catch {
                // Fire-and-forget callers (delete/replace/snippet edits) can't act on a write failure;
                // it's already logged inside persist. Only `persist` (the ordered-tail path)
                // propagates it so `AppState.persistReconciled` can surface it distinctly.
            }
        }
    }

    /// Awaits a final write of the current in-memory state — called from
    /// `applicationShouldTerminate` so a just-completed dictation's save (scheduled as an
    /// unawaited `Task` above) can't be outraced by the process exiting.
    func flush() async {
        await loadTask?.value
        if case .loaded = historyLoadState {
            await flushSnapshot(
                recordings, to: recordingsFileOverride ?? Self.recordingsFile, generation: \.recordingsGeneration)
        }
        if case .loaded = settingsLoadState {
            await flushSnapshot(
                transformations, to: transformationsFileOverride ?? Self.transformationsFile,
                generation: \.transformationsGeneration)
            await flushSnapshot(
                snippets, to: snippetsFileOverride ?? Self.snippetsFile, generation: \.snippetsGeneration)
        }
        // Drain pending audio-file unlinks so quitting right after a prune/batch-delete can't orphan
        // files. Snapshot-and-clear before awaiting so deletions scheduled during the await land in
        // the next flush rather than being dropped here.
        let deletions = pendingFileDeletions
        pendingFileDeletions.removeAll()
        for deletion in deletions { await deletion.value }
    }

    private func flushSnapshot<T: Encodable & Sendable>(
        _ snapshot: [T], to url: URL, generation: ReferenceWritableKeyPath<Store, Int>
    ) async {
        self[keyPath: generation] += 1
        do {
            try await Self.writer.persist(snapshot, to: url, generation: self[keyPath: generation])
        } catch {
            Log.event(
                .storage, .fault,
                "storage.flush outcome=failed file=\(url.lastPathComponent) error=\(LogRedact.message(error.localizedDescription))"
            )
        }
    }

    func whenDictationSettingsLoaded() async {
        if let dictationSettingsLoad {
            await dictationSettingsLoad.value
        } else {
            await whenLoaded()
        }
    }

    /// Suspends until the startup load has merged disk state into memory.
    func whenLoaded() async {
        await loadTask?.value
    }

    /// Decodes one array element leniently — a single malformed entry yields `nil` instead of
    /// throwing, so one bad row can't fail the whole array decode.
    struct FailableDecodable<T: Decodable>: Decodable {
        let value: T?
        init(from decoder: Decoder) throws { value = try? T(from: decoder) }
    }

    /// Loads a JSON array leniently: individual undecodable entries are dropped (count logged) so
    /// one bad row can't quarantine the whole file. A file that isn't a decodable array at all is
    /// moved aside to `.corrupt-<timestamp>`; a file that exists but can't be read (permissions/IO)
    /// is moved aside to `.unreadable-<timestamp>` — otherwise the next save (or the quit flush)
    /// would atomically overwrite the surviving history with an empty array. A genuinely missing
    /// file is a first run and returns `[]` silently. If the backup *move* itself fails (disk full,
    /// permissions, etc.), throws `StoreLoadFailure.backupFailed` so the caller can refuse subsequent writes.
    fileprivate nonisolated static func loadArray<T: Decodable>(_ type: T.Type, from url: URL) throws -> [T] {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            // A present-but-unreadable file must not be mistaken for first run: returning [] here
            // lets a later save clobber the real bytes. Move them aside so they survive on disk.
            guard FileManager.default.fileExists(atPath: url.path) else { return [] }  // missing: first run
            let backup = url.appendingPathExtension("unreadable-\(Int(Date().timeIntervalSince1970))")
            do {
                try FileManager.default.moveItem(at: url, to: backup)
                Log.event(
                    .storage, .fault,
                    "storage.load file=\(url.lastPathComponent) outcome=unreadable backupCreated=true backup=\(backup.lastPathComponent) error=\(LogRedact.message(error.localizedDescription))"
                )
            } catch {
                Log.event(
                    .storage, .fault,
                    "storage.load file=\(url.lastPathComponent) outcome=unreadable backupCreated=false error=\(LogRedact.message(error.localizedDescription))"
                )
                throw StoreLoadFailure.backupFailed(file: url.lastPathComponent)
            }
            return []
        }
        do {
            let wrapped = try JSONDecoder().decode([FailableDecodable<T>].self, from: data)
            let decoded = wrapped.compactMap(\.value)
            let dropped = wrapped.count - decoded.count
            Log.event(
                .storage, dropped > 0 ? .notice : .info,
                "storage.load file=\(url.lastPathComponent) decoded=\(decoded.count) dropped=\(dropped)")
            return decoded
        } catch {
            let backup = url.appendingPathExtension("corrupt-\(Int(Date().timeIntervalSince1970))")
            do {
                try FileManager.default.moveItem(at: url, to: backup)
                Log.event(
                    .storage, .fault,
                    "storage.load file=\(url.lastPathComponent) outcome=corrupt backupCreated=true backup=\(backup.lastPathComponent) error=\(LogRedact.message(error.localizedDescription))"
                )
            } catch {
                Log.event(
                    .storage, .fault,
                    "storage.load file=\(url.lastPathComponent) outcome=corrupt backupCreated=false error=\(LogRedact.message(error.localizedDescription))"
                )
                throw StoreLoadFailure.backupFailed(file: url.lastPathComponent)
            }
            return []
        }
    }

    /// Off-main isolation domain for the JSON encode + atomic write that used to run synchronously
    /// on `@MainActor`, on the dictation critical path (`addRecording`), and for the startup load.
    private actor PersistenceWriter {
        private var latestGeneration: [URL: Int] = [:]

        /// Encodes and atomically writes `value` to `url`. Drops the write if a newer generation
        /// for this `url` already landed — actors don't guarantee FIFO execution of queued calls,
        /// so a slower older snapshot could otherwise finish after a newer one and clobber it.
        func persist<T: Encodable & Sendable>(_ value: [T], to url: URL, generation: Int) throws {
            guard generation >= (latestGeneration[url] ?? Int.min) else { return }
            latestGeneration[url] = generation
            let start = Date()
            let directory = url.deletingLastPathComponent()
            let directoryExists = FileManager.default.fileExists(atPath: directory.path)
            guard directoryExists || !value.isEmpty else { return }
            do {
                if !directoryExists {
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                }
                let data = try JSONEncoder().encode(value)
                try data.write(to: url, options: .atomic)
                Log.event(
                    .storage, .info,
                    "storage.write.end file=\(url.lastPathComponent) bytes=\(data.count) generation=\(generation) latencyMs=\(Log.elapsedMs(since: start))"
                )
            } catch {
                // Disk-full/permissions failures must not vanish: the entry looks saved in the UI
                // but exists only in memory.
                Log.event(
                    .storage, .fault,
                    "storage.write.end file=\(url.lastPathComponent) generation=\(generation) outcome=failed error=\(LogRedact.message(error.localizedDescription))"
                )
                throw error
            }
        }

        /// Fire-and-forget disposal of recording audio files whose entries are already gone from the
        /// in-memory list — runs off the main actor so lowering "Keep last N" over a large history
        /// doesn't unlink thousands of files on the UI's thread. Honors the caller-resolved `toTrash`
        /// (read off `deleteToTrash` on the main actor, which this actor can't reach): routes to Trash
        /// when set, else permanent; a `trashItem` failure falls back to a permanent unlink so the
        /// "entry gone ⇒ file gone" invariant holds. Not generation-guarded: these files are orphaned
        /// regardless of write ordering.
        func disposeFiles(_ urls: [URL], toTrash: Bool) {
            FileDisposal.dispose(urls, toTrash: toTrash)
        }

        func loadDictationSettings(
            transformationsFrom transformationsFile: URL, snippetsFrom snippetsFile: URL
        ) throws -> Store.DictationSettings {
            let transformations = try Store.loadArray(TransformationPreset.self, from: transformationsFile)
            let snippets = try Store.loadArray(Snippet.self, from: snippetsFile)
            return (transformations, snippets)
        }

        func loadHistory(from file: URL) throws -> [RecordingEntry] {
            try Store.loadArray(RecordingEntry.self, from: file)
        }
    }
}

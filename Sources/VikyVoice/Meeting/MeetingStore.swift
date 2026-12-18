import AVFoundation
import Foundation
import Observation
import VikyEngineCore

/// `awaitingModels`: labels were on but the speaker models were missing when the pass would run;
/// the recovery audio stays until they are installed.
enum MeetingEnhancementState: String, Codable, Sendable { case pending, done, unsupported, failed, awaitingModels }

struct MeetingEntry: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    var startedAt: Date
    var endedAt: Date?
    var durationSeconds: Double
    var state: MeetingState
    var provider: MeetingProviderSnapshot
    var processing: MeetingProcessingSnapshot?
    var segments: [MeetingTranscriptSegment]
    /// The pre-cleanup transcript, retained only when the LLM pass changed at least one chunk.
    /// Optional preserves compatibility with meetings written before cleanup existed.
    var rawSegments: [MeetingTranscriptSegment]?
    var hasSystemAudio: Bool
    var hasMicrophoneAudio: Bool
    var hasRecoveryAudio: Bool
    var laneOutcomes: [MeetingAudioSource: MeetingLaneOutcome]?
    var cleanupPending: Bool
    /// Sources whose archives are part of the pending cleanup transaction. Nil preserves
    /// compatibility with older meeting files and means all present archives.
    var cleanupSources: [MeetingAudioSource]?
    /// Sources whose compressed playback stems still need durable derivation. Optional preserves
    /// compatibility with meetings written before retained playback existed.
    var playbackPendingSources: [MeetingAudioSource]?
    /// Playback-only failure text. Capture and transcription failures stay in `errorMessage`.
    var playbackErrorMessage: String?
    /// Where the speaker pass stands for this meeting. Nil on meetings written before it existed.
    /// `.running` is never persisted, so a crash mid-pass reloads as `.pending` and runs again.
    var enhancement: MeetingEnhancementState?
    var enhancementErrorMessage: String?
    /// True when live labelling covered every captured lane, so the pass only repairs grid seams.
    /// Nil on meetings written before live labelling existed.
    var labellingComplete: Bool?
    var errorMessage: String?
    var primaryTranscriptionComplete: Bool? = nil
    var cleanupResolution: MeetingCleanupResolution? = nil

    var displayedErrorMessage: String? {
        let messages = MeetingDiagnostics.texts(
            in: errorMessage, playbackErrorMessage, enhancementErrorMessage, cleanupError)
        return messages.isEmpty ? nil : messages.joined(separator: "; ")
    }

    var directoryName: String { id.uuidString }
    init(
        id: UUID = UUID(), startedAt: Date = Date(), provider: MeetingProviderSnapshot,
        state: MeetingState = .preparing
    ) {
        self.id = id
        self.startedAt = startedAt
        endedAt = nil
        durationSeconds = 0
        self.state = state
        self.provider = provider
        processing = nil
        segments = []
        rawSegments = nil
        hasSystemAudio = false
        hasMicrophoneAudio = false
        hasRecoveryAudio = false
        laneOutcomes = nil
        cleanupPending = false
        cleanupSources = nil
        playbackPendingSources = nil
        playbackErrorMessage = nil
        enhancement = nil
        enhancementErrorMessage = nil
        labellingComplete = nil
        errorMessage = nil
    }
}

enum MeetingPersistenceState: String, Codable, Sendable {
    case active, interrupted, partial, completed, failed, cancelled
}

struct MeetingLoadIssue: Equatable, Sendable {
    let path: String
    let message: String
}

enum MeetingStoreError: LocalizedError, Equatable {
    /// The meeting was deleted; a late write must not bring its folder back.
    case deleted

    var errorDescription: String? {
        switch self {
        case .deleted: "This meeting was deleted."
        }
    }
}

protocol MeetingFileWriting: Sendable {
    func write(_ data: Data, to url: URL) async throws
}

protocol MeetingFileDisposing: Sendable {
    func dispose(_ url: URL, toTrash: Bool) async throws
}

struct AtomicMeetingFileWriter: MeetingFileWriting {
    func write(_ data: Data, to url: URL) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temporary = url.deletingLastPathComponent().appending(
            path: ".\(url.lastPathComponent).tmp-\(UUID().uuidString)")
        try data.write(to: temporary, options: .atomic)
        if fm.fileExists(atPath: url.path) {
            _ = try fm.replaceItemAt(url, withItemAt: temporary)
        } else {
            try fm.moveItem(at: temporary, to: url)
        }
    }
}

struct DefaultMeetingFileDisposer: MeetingFileDisposing {
    func dispose(_ url: URL, toTrash: Bool) async throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        if toTrash {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        } else {
            try FileManager.default.removeItem(at: url)
        }
        guard !FileManager.default.fileExists(atPath: url.path) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
    }
}

@MainActor @Observable
final class MeetingStore {
    static var meetingsDirectory: URL {
        Store.appSupportDirectory.appending(path: "Meetings")
    }

    private let rootURL: URL
    private let writer: any MeetingFileWriting
    private let disposer: any MeetingFileDisposing
    typealias PlaybackEncoder = @Sendable (URL, URL) async throws -> Void
    private let playbackEncoder: PlaybackEncoder
    private(set) var generations: [UUID: UInt64] = [:]
    private var persistenceTail: Task<Result<Void, Error>, Never>?
    private var excludedDirectories: Set<URL> = []
    /// Meetings deleted this launch. A pass that was running when its meeting was deleted must not
    /// write `meeting.json` back into a fresh folder.
    private var deletedIDs: Set<UUID> = []
    private var playbackURLCache: [UUID: [URL]] = [:]
    private var playbackCacheLoaded = false
    private(set) var entries: [MeetingEntry] = []
    private(set) var loadIssues: [MeetingLoadIssue] = []
    private(set) var summaries: [UUID: MeetingSummaryLoad] = [:]
    private var summaryGenerations: [UUID: UInt64] = [:]

    init(
        rootURL: URL = meetingsDirectory,
        writer: any MeetingFileWriting = AtomicMeetingFileWriter(),
        disposer: any MeetingFileDisposing = DefaultMeetingFileDisposer(),
        playbackEncoder: @escaping PlaybackEncoder = { source, destination in
            try await MeetingPlaybackAudio.encode(source: source, destination: destination)
        }
    ) {
        self.rootURL = rootURL
        self.writer = writer
        self.disposer = disposer
        self.playbackEncoder = playbackEncoder
    }

    func directory(for id: UUID) -> URL { rootURL.appending(path: id.uuidString) }
    func archiveURL(for id: UUID, source: MeetingAudioSource) -> URL {
        directory(for: id).appending(path: source == .system ? "system.caf" : "microphone.caf")
    }
    func playbackURL(for id: UUID, source: MeetingAudioSource) -> URL {
        directory(for: id).appending(path: source == .system ? "system.m4a" : "microphone.m4a")
    }
    /// Returns the loaded cache without opening audio files. The fallback scan is only for tests and
    /// callers that ask before the store's startup load has populated the cache.
    func playbackURLs(for entry: MeetingEntry) -> [URL] {
        if let cached = playbackURLCache[entry.id] { return cached }
        guard !playbackCacheLoaded else { return [] }
        let urls = scanPlaybackURLs(for: entry.id)
        playbackURLCache[entry.id] = urls
        return urls
    }
    func begin(
        provider: MeetingProviderSnapshot, id: UUID = UUID(), startedAt: Date = Date(),
        processing: MeetingProcessingSnapshot? = nil
    ) async throws -> MeetingEntry {
        var entry = MeetingEntry(id: id, startedAt: startedAt, provider: provider)
        entry.processing = processing
        let directory = directory(for: id)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let marker = directory.appending(path: ".recording")
        try Data().write(to: marker, options: .atomic)
        entries.removeAll { $0.id == id }
        entries.insert(entry, at: 0)
        if playbackCacheLoaded { playbackURLCache[id] = [] }
        try await persist(entry)
        return entry
    }

    func isDeleted(_ id: UUID) -> Bool { deletedIDs.contains(id) }

    func summaryURL(for id: UUID) -> URL { directory(for: id).appending(path: "summary.json") }

    func writeSummary(_ record: MeetingSummaryRecord, for id: UUID) async throws {
        guard !deletedIDs.contains(id), entries.contains(where: { $0.id == id }) else {
            throw MeetingStoreError.deleted
        }
        let directory = directory(for: id)
        guard !excludedDirectories.contains(directory) else { throw MeetingStoreError.deleted }
        let generation = (summaryGenerations[id] ?? 0) &+ 1
        summaryGenerations[id] = generation
        let data = try JSONEncoder.meetingEncoder.encode(record)
        let destination = summaryURL(for: id)
        let predecessor = persistenceTail
        let task = Task { @MainActor [weak self] () -> Result<Void, Error> in
            _ = await predecessor?.value
            guard let self, self.summaryGenerations[id] == generation else { return .success(()) }
            guard !self.deletedIDs.contains(id), FileManager.default.fileExists(atPath: directory.path)
            else { return .failure(MeetingStoreError.deleted) }
            do {
                try await self.writer.write(data, to: destination)
                guard self.summaryGenerations[id] == generation else { return .success(()) }
                self.summaries[id] = .record(record)
                return .success(())
            } catch { return .failure(error) }
        }
        persistenceTail = task
        switch await task.value {
        case .success: return
        case .failure(let error): throw error
        }
    }

    func persist(_ entry: MeetingEntry) async throws {
        guard !deletedIDs.contains(entry.id) else { throw MeetingStoreError.deleted }
        guard !excludedDirectories.contains(directory(for: entry.id)) else { return }
        let generation = (generations[entry.id] ?? 0) &+ 1
        generations[entry.id] = generation
        let data = try JSONEncoder.meetingEncoder.encode(entry)
        let destination = directory(for: entry.id).appending(path: "meeting.json")
        let predecessor = persistenceTail
        let task = Task { @MainActor [weak self] () -> Result<Void, Error> in
            _ = await predecessor?.value
            guard let self, self.generations[entry.id] == generation else { return .success(()) }
            guard !self.deletedIDs.contains(entry.id) else { return .failure(MeetingStoreError.deleted) }
            do {
                try await self.writer.write(data, to: destination)
                guard self.generations[entry.id] == generation else { return .success(()) }
                if let index = self.entries.firstIndex(where: { $0.id == entry.id }) {
                    self.entries[index] = entry
                } else {
                    self.entries.insert(entry, at: 0)
                }
                return .success(())
            } catch { return .failure(error) }
        }
        persistenceTail = task
        switch await task.value {
        case .success: return
        case .failure(let error): throw error
        }
    }

    /// With `derivesPlayback` false (quit) the playback stems stay pending on the saved entry and the
    /// next `load()` derives them from the kept archives.
    @discardableResult
    func finish(_ entry: MeetingEntry, result: MeetingResult, derivesPlayback: Bool = true) async throws -> MeetingEntry
    {
        var pending = entry
        pending.state = result.state
        pending.primaryTranscriptionComplete = result.state == .completed || Self.lostOnlySilentLanes(result)
        pending.durationSeconds = result.durationSeconds
        pending.laneOutcomes = result.laneOutcomes
        pending.labellingComplete = Self.liveLabellingCoveredEveryLane(result)
        // A failed/partial/cancelled settlement may carry no newly-finalized segments. Keep the
        // durable transcript already on the entry rather than erasing it while retaining recovery.
        if result.state == .completed || !result.segments.isEmpty { pending.segments = result.segments }
        if !result.sourceFailures.isEmpty {
            pending.errorMessage = Set(
                result.sourceFailures.map { MeetingDiagnostics.text(forFailure: $0.value, source: $0.key) }
            ).sorted().joined(separator: "; ")
        }
        let fileManager = FileManager.default
        let presentSources = MeetingAudioSource.allCases.filter { source in
            fileManager.fileExists(atPath: archiveURL(for: pending.id, source: source).path)
        }
        let verifiedSources = MeetingAudioSource.allCases.filter { source in
            presentSources.contains(source) && result.archiveContainsFrames[source] == true
        }
        // Persist the exact source set before any encoder can run. A crash here leaves the CAFs and
        // gives the next load enough information to resume without guessing which lane was durable.
        pending.hasSystemAudio = verifiedSources.contains(.system)
        pending.hasMicrophoneAudio = verifiedSources.contains(.microphone)
        pending.hasRecoveryAudio = pending.hasSystemAudio || pending.hasMicrophoneAudio
        pending.playbackPendingSources = verifiedSources.isEmpty ? nil : verifiedSources
        pending.playbackErrorMessage = nil
        pending.cleanupPending = false
        pending.cleanupSources = []
        try await persist(pending)
        try removeRecordingMarker(for: pending.id)
        guard derivesPlayback else { return pending }

        let unresolved = await derivePlayback(for: pending, sources: verifiedSources)
        refreshPlaybackCache(for: pending.id)
        guard unresolved.isEmpty else {
            var failed = pending
            // Keep every CAF and the full pending set. A valid stem produced before the failure
            // is still useful, but no archive is safe to discard until all requested stems exist.
            failed.playbackErrorMessage = MeetingDiagnostics.playbackUnavailable(for: unresolved)
            try await persist(failed)
            return failed
        }

        pending.playbackPendingSources = nil
        pending.playbackErrorMessage = nil
        try await persist(pending)
        return pending
    }

    private func removeRecordingMarker(for id: UUID) throws {
        let fileManager = FileManager.default
        let marker = directory(for: id).appending(path: ".recording")
        if fileManager.fileExists(atPath: marker.path) { try fileManager.removeItem(at: marker) }
        guard !fileManager.fileExists(atPath: marker.path) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: marker.path])
        }
    }

    /// A partial meeting keeps its archives for Retry unless `includingPartial`: a speaker pass that
    /// labelled it from those archives has already produced everything a replay could.
    @discardableResult
    func releaseRecoveryAudio(_ entry: MeetingEntry, includingPartial: Bool = false) async throws -> MeetingEntry {
        guard entry.state == .completed || (includingPartial && entry.state == .partial),
            entry.primaryTranscriptionComplete != false, entry.cleanupSatisfied,
            entry.processing?.speakerLabels != true || (entry.enhancement == .done && entry.labellingComplete == true),
            entry.playbackPendingSources?.isEmpty != false
        else { return entry }

        let fileManager = FileManager.default
        let presentSources = MeetingAudioSource.allCases.filter { source in
            fileManager.fileExists(atPath: archiveURL(for: entry.id, source: source).path)
        }
        guard !presentSources.isEmpty else { return entry }

        var pending = entry
        pending.cleanupPending = true
        pending.cleanupSources = presentSources
        try await persist(pending)
        let marker = directory(for: pending.id).appending(path: ".recording")
        if fileManager.fileExists(atPath: marker.path) { try fileManager.removeItem(at: marker) }
        guard !fileManager.fileExists(atPath: marker.path) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: marker.path])
        }
        for source in presentSources {
            let url = archiveURL(for: pending.id, source: source)
            try await disposer.dispose(url, toTrash: false)
        }
        pending.cleanupPending = false
        pending.cleanupSources = []
        pending.hasSystemAudio = false
        pending.hasMicrophoneAudio = false
        pending.hasRecoveryAudio = false
        try await persist(pending)
        return pending
    }

    func load() async {
        loadIssues.removeAll()
        excludedDirectories.removeAll()
        playbackURLCache.removeAll()
        entries.removeAll()
        summaries.removeAll()
        playbackCacheLoaded = false
        let fm = FileManager.default
        guard
            let dirs = try? fm.contentsOfDirectory(
                at: rootURL, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
        else {
            playbackCacheLoaded = true
            return
        }
        for directory in dirs {
            guard (try? directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            let file = directory.appending(path: "meeting.json")
            var entry: MeetingEntry
            do {
                entry = try JSONDecoder.meetingDecoder.decode(MeetingEntry.self, from: Data(contentsOf: file))
            } catch {
                excludedDirectories.insert(directory)
                loadIssues.append(MeetingLoadIssue(path: file.path, message: error.localizedDescription))
                continue
            }
            do {
                removePlaybackResidue(in: directory)
                let marker = directory.appending(path: ".recording")
                let markerExists = fm.fileExists(atPath: marker.path)
                if markerExists, !entry.cleanupPending {
                    entry.state = .partial
                    entry.primaryTranscriptionComplete = false
                    entry.hasSystemAudio = fm.fileExists(atPath: archiveURL(for: entry.id, source: .system).path)
                    entry.hasMicrophoneAudio = fm.fileExists(
                        atPath: archiveURL(for: entry.id, source: .microphone).path)
                    entry.hasRecoveryAudio = entry.hasSystemAudio || entry.hasMicrophoneAudio
                    entry.durationSeconds = recoveredDuration(of: entry)
                }
                if entry.enhancement == .pending {
                    let hasRecoveryAudio = MeetingAudioSource.allCases.contains { source in
                        fm.fileExists(atPath: archiveURL(for: entry.id, source: source).path)
                    }
                    if !hasRecoveryAudio, entry.labellingComplete != true,
                        !entry.effectiveProcessing.cleanupEnabled
                    {
                        entry.enhancement = .failed
                        entry.enhancementErrorMessage = MeetingStatusText.labelsLostAudio.rawValue
                        try await persist(entry)
                    }
                }
                entry = try await recoverPlayback(entry, markerExists: markerExists)
                if entry.cleanupPending, entry.playbackPendingSources?.isEmpty != false {
                    do {
                        entry = try await resumeCleanup(entry)
                    } catch {
                        entry.errorMessage = MeetingStatusText.recoveryAudioNotRemoved.rawValue
                        loadIssues.append(
                            MeetingLoadIssue(
                                path: directory.path,
                                message: "Cleanup failed at \(directory.path): \(error.localizedDescription)"))
                    }
                }
            } catch {
                loadIssues.append(MeetingLoadIssue(path: file.path, message: error.localizedDescription))
            }
            refreshPlaybackCache(for: entry.id)
            summaries[entry.id] = loadSummary(for: entry.id)
            entries.removeAll { $0.id == entry.id }
            entries.append(entry)
        }
        entries.sort { $0.startedAt > $1.startedAt }
        playbackCacheLoaded = true
    }

    private func loadSummary(for id: UUID) -> MeetingSummaryLoad? {
        let url = summaryURL(for: id)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard let data = try? Data(contentsOf: url),
            let record = try? JSONDecoder.meetingDecoder.decode(MeetingSummaryRecord.self, from: data)
        else { return .unreadable }
        return .record(record)
    }

    private static let playbackResidueSuffix = "-inprogress.m4a"

    private func removePlaybackResidue(in directory: URL) {
        let urls =
            (try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])) ?? []
        for url in urls where Self.isPlaybackResidue(url) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func recoveredDuration(of entry: MeetingEntry) -> Double {
        let archived = MeetingAudioSource.allCases.compactMap {
            MeetingArchiveReplacement.verifiedDuration(archiveURL(for: entry.id, source: $0))
        }
        return (archived + entry.segments.map(\.endSeconds)).reduce(entry.durationSeconds, max)
    }

    private static func lostOnlySilentLanes(_ result: MeetingResult) -> Bool {
        result.state == .partial && result.laneOutcomes.values.contains(.captured)
            && !result.sourceFailures.isEmpty
            && result.sourceFailures.values.allSatisfy { $0.code == "meeting-source-silent" }
    }

    private static func liveLabellingCoveredEveryLane(_ result: MeetingResult) -> Bool {
        !result.labellingComplete.isEmpty && result.labellingComplete.values.allSatisfy { $0 }
    }

    private static func isPlaybackResidue(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        guard name.hasSuffix(playbackResidueSuffix),
            (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        else { return false }
        let uuidText = String(name.dropLast(playbackResidueSuffix.count))
        let groups = uuidText.split(separator: "-", omittingEmptySubsequences: false)
        guard groups.map(\.count) == [8, 4, 4, 4, 12],
            groups.allSatisfy({ $0.allSatisfy(\.isHexDigit) }),
            UUID(uuidString: uuidText) != nil
        else { return false }
        return true
    }

    /// Completes a persisted playback derivation before cleanup can remove its source CAFs. Older
    /// partial/interrupted meetings and legacy cleanup records are migrated only while their CAFs
    /// remain available.
    private func recoverPlayback(_ original: MeetingEntry, markerExists: Bool) async throws -> MeetingEntry {
        var entry = original
        let explicitSources = entry.playbackPendingSources
        let shouldMigrate =
            explicitSources == nil && !entry.cleanupPending
            && (markerExists || entry.state == .partial || entry.state == .failed || entry.state == .cancelled)
        let requested: [MeetingAudioSource]
        if let explicitSources {
            var sources = Set(explicitSources)
            if entry.cleanupPending {
                sources.formUnion(inferredCleanupPlaybackSources(for: entry))
            }
            requested = MeetingAudioSource.allCases.filter { sources.contains($0) }
        } else if entry.cleanupPending {
            requested = inferredCleanupPlaybackSources(for: entry)
        } else if shouldMigrate {
            requested = MeetingAudioSource.allCases.filter { source in
                hasAudioFrames(at: archiveURL(for: entry.id, source: source))
                    && !hasAudioFrames(at: playbackURL(for: entry.id, source: source))
            }
        } else {
            return entry
        }
        guard !requested.isEmpty else { return entry }

        entry.playbackPendingSources = requested
        entry.playbackErrorMessage = nil
        try await persist(entry)

        let unresolved = await derivePlayback(for: entry, sources: requested)
        refreshPlaybackCache(for: entry.id)
        if unresolved.isEmpty {
            entry.playbackPendingSources = nil
            entry.playbackErrorMessage = nil
            entry.hasSystemAudio = FileManager.default.fileExists(
                atPath: archiveURL(for: entry.id, source: .system).path)
            entry.hasMicrophoneAudio = FileManager.default.fileExists(
                atPath: archiveURL(for: entry.id, source: .microphone).path)
            entry.hasRecoveryAudio = entry.hasSystemAudio || entry.hasMicrophoneAudio
            try await persist(entry)
            return entry
        }

        entry.playbackPendingSources = unresolved
        entry.playbackErrorMessage = MeetingDiagnostics.playbackUnavailable(for: unresolved)
        try await persist(entry)
        return entry
    }

    private func inferredCleanupPlaybackSources(for entry: MeetingEntry) -> [MeetingAudioSource] {
        let listedSources = Set(entry.cleanupSources ?? [])
        let existingSources = Set(
            MeetingAudioSource.allCases.filter { source in
                FileManager.default.fileExists(atPath: archiveURL(for: entry.id, source: source).path)
            })
        let candidates = listedSources.union(existingSources)
        return MeetingAudioSource.allCases.filter { source in
            candidates.contains(source)
                && FileManager.default.fileExists(atPath: archiveURL(for: entry.id, source: source).path)
                && !hasAudioFrames(at: playbackURL(for: entry.id, source: source))
        }
    }

    private func derivePlayback(for entry: MeetingEntry, sources: [MeetingAudioSource]) async -> [MeetingAudioSource] {
        let requested = MeetingAudioSource.allCases.filter { sources.contains($0) }
        for source in requested {
            let destination = playbackURL(for: entry.id, source: source)
            guard !hasAudioFrames(at: destination) else { continue }
            do {
                try await playbackEncoder(
                    archiveURL(for: entry.id, source: source), destination)
            } catch {
                // The unresolved source remains pending and keeps its CAF on disk.
            }
        }
        return requested.filter { !hasAudioFrames(at: playbackURL(for: entry.id, source: $0)) }
    }

    private func scanPlaybackURLs(for id: UUID) -> [URL] {
        let sources: [MeetingAudioSource] = [.system, .microphone]
        return sources.compactMap { source in
            let url = playbackURL(for: id, source: source)
            return hasAudioFrames(at: url) ? url : nil
        }
    }

    private func refreshPlaybackCache(for id: UUID) {
        playbackURLCache[id] = scanPlaybackURLs(for: id)
    }

    private func resumeCleanup(_ entry: MeetingEntry) async throws -> MeetingEntry {
        let marker = directory(for: entry.id).appending(path: ".recording")
        if FileManager.default.fileExists(atPath: marker.path) {
            try FileManager.default.removeItem(at: marker)
        }
        guard !FileManager.default.fileExists(atPath: marker.path) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: marker.path])
        }
        let sources = entry.cleanupSources ?? MeetingAudioSource.allCases
        for source in sources {
            let url = archiveURL(for: entry.id, source: source)
            if FileManager.default.fileExists(atPath: url.path) { try await disposer.dispose(url, toTrash: false) }
        }
        var clean = entry
        clean.cleanupPending = false
        clean.cleanupSources = []
        clean.playbackPendingSources = nil
        let remainingSystem = FileManager.default.fileExists(atPath: archiveURL(for: entry.id, source: .system).path)
        let remainingMicrophone = FileManager.default.fileExists(
            atPath: archiveURL(for: entry.id, source: .microphone).path)
        clean.hasSystemAudio = remainingSystem
        clean.hasMicrophoneAudio = remainingMicrophone
        clean.hasRecoveryAudio = remainingSystem || remainingMicrophone
        try await persist(clean)
        return clean
    }

    private func hasAudioFrames(at url: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path),
            let file = try? AVAudioFile(forReading: url)
        else { return false }
        return file.length > 0
    }

    /// Refuses every later write for the meeting and lets a write already in flight land before
    /// the folder goes, so nothing can recreate it.
    func delete(_ entry: MeetingEntry, toTrash: Bool = true) async throws {
        deletedIDs.insert(entry.id)
        _ = await persistenceTail?.value
        do {
            try await disposer.dispose(directory(for: entry.id), toTrash: toTrash)
        } catch {
            deletedIDs.remove(entry.id)
            throw error
        }
        entries.removeAll { $0.id == entry.id }
        generations[entry.id] = nil
        playbackURLCache[entry.id] = nil
        summaries[entry.id] = nil
        summaryGenerations[entry.id] = nil
    }

    /// Replaces only the requested source's transcript after every requested replay lane succeeds.
    /// Missing playback stems are derived here, before any replay CAF can be deleted.
    func replaceReplay(
        _ entry: MeetingEntry, result: MeetingResult, sources: Set<MeetingAudioSource>,
        retainingRecoveryAudio: Bool = false
    ) async throws {
        guard result.state == .completed, result.sourceFailures.isEmpty, !sources.isEmpty else { return }
        var replacement = entry
        let archives = Dictionary(
            uniqueKeysWithValues: sources.map {
                ($0, archiveURL(for: entry.id, source: $0))
            })
        let verified = MeetingArchiveReplacement.coversTranscribedSpeech(
            entry.segments, archives: archives, acceptExistingLabels: false)
        let changedProvider = entries.first(where: { $0.id == entry.id }).map { $0.provider != entry.provider } ?? false
        if changedProvider && !verified { throw MeetingArchiveReplacement.CoverageError.unverified }
        replacement.primaryTranscriptionComplete = false
        replacement.cleanupResolution = nil
        do {
            replacement.segments = try MeetingArchiveReplacement.replacing(
                entry.segments, with: result.segments,
                archives: archives)
            replacement.labellingComplete = Self.liveLabellingCoveredEveryLane(result)
        } catch {
            if changedProvider { throw error }
            replacement.state = .partial
            let message = MeetingDiagnostics.text(for: error)
            if replacement.errorMessage?.contains(message) != true {
                replacement.errorMessage = [replacement.errorMessage, message].compactMap { $0 }.joined(separator: "; ")
            }
            try await persist(replacement)
            throw error
        }

        replacement.primaryTranscriptionComplete = verified
        replacement.rawSegments = nil
        replacement.errorMessage =
            verified
            ? nil
            : MeetingStatusText.replayIncomplete.rawValue
        let fileManager = FileManager.default
        let requestedSources = MeetingAudioSource.allCases.filter { sources.contains($0) }
        let candidateSources = requestedSources.filter { source in
            fileManager.fileExists(atPath: archiveURL(for: entry.id, source: source).path)
                && !hasAudioFrames(at: playbackURL(for: entry.id, source: source))
        }
        replacement.hasSystemAudio = fileManager.fileExists(
            atPath: archiveURL(for: entry.id, source: .system).path)
        replacement.hasMicrophoneAudio = fileManager.fileExists(
            atPath: archiveURL(for: entry.id, source: .microphone).path)
        replacement.hasRecoveryAudio = replacement.hasSystemAudio || replacement.hasMicrophoneAudio
        replacement.playbackPendingSources = candidateSources.isEmpty ? nil : candidateSources
        replacement.playbackErrorMessage = nil
        replacement.cleanupPending = false
        replacement.cleanupSources = []
        replacement.state = replacement.hasRecoveryAudio ? .partial : .completed
        try await persist(replacement)

        let unresolved = await derivePlayback(for: replacement, sources: candidateSources)
        refreshPlaybackCache(for: replacement.id)
        let labelsPending = replacement.processing?.speakerLabels == true && replacement.labellingComplete != true
        if retainingRecoveryAudio || !verified || labelsPending || replacement.cleanupNeedsWork {
            replacement.playbackPendingSources = unresolved.isEmpty ? nil : unresolved
            replacement.playbackErrorMessage =
                unresolved.isEmpty ? nil : MeetingDiagnostics.playbackUnavailable(for: unresolved)
            replacement.state = verified ? .completed : .partial
            try await persist(replacement)
            return
        }
        let cleanupSources = requestedSources.filter { source in
            fileManager.fileExists(atPath: archiveURL(for: entry.id, source: source).path)
                && hasAudioFrames(at: playbackURL(for: entry.id, source: source))
        }
        let retainedSources = requestedSources.filter { source in
            fileManager.fileExists(atPath: archiveURL(for: entry.id, source: source).path)
                && !cleanupSources.contains(source)
        }
        replacement.hasSystemAudio =
            fileManager.fileExists(
                atPath: archiveURL(for: entry.id, source: .system).path)
            && !cleanupSources.contains(.system)
        replacement.hasMicrophoneAudio =
            fileManager.fileExists(
                atPath: archiveURL(for: entry.id, source: .microphone).path)
            && !cleanupSources.contains(.microphone)
        replacement.hasRecoveryAudio = replacement.hasSystemAudio || replacement.hasMicrophoneAudio
        replacement.playbackPendingSources = retainedSources.isEmpty ? nil : retainedSources
        replacement.playbackErrorMessage =
            retainedSources.isEmpty
            ? nil
            : MeetingDiagnostics.playbackUnavailable(for: unresolved.isEmpty ? retainedSources : unresolved)
        replacement.cleanupPending = !cleanupSources.isEmpty
        replacement.cleanupSources = cleanupSources
        replacement.state = replacement.hasRecoveryAudio ? .partial : .completed
        try await persist(replacement)
        for source in cleanupSources {
            let url = archiveURL(for: entry.id, source: source)
            try await disposer.dispose(url, toTrash: false)
        }
        replacement.cleanupPending = false
        replacement.cleanupSources = []
        refreshPlaybackCache(for: replacement.id)
        try await persist(replacement)
    }
}

extension JSONEncoder {
    fileprivate static var meetingEncoder: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }
}
extension JSONDecoder {
    fileprivate static var meetingDecoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}

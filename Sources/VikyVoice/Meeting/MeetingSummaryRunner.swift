import Foundation
import Observation
import VikyEngineCore

@MainActor
struct MeetingSummaryRunner {
    enum Outcome: Equatable {
        case published
        case stale
        case awaitingModel(String)
        case cancelled
        case skipped
        case saveFailed(String)
    }

    var isInstalled: @MainActor (String) async -> Bool
    var waitUntilInstalled: @MainActor (String) async -> Void
    var generate: @MainActor (_ route: MeetingSummaryRoute, _ system: String, _ user: String) async throws -> String
    var names: @MainActor () -> [String: String]

    static func live(names: @escaping @MainActor () -> [String: String]) -> Self {
        Self(
            isInstalled: { id in
                await LocalTextModelStore.shared.whenScanned()
                return LocalTextModelStore.shared.isInstalled(id)
            },
            waitUntilInstalled: { id in
                await LocalTextModelStore.shared.whenScanned()
                while !Task.isCancelled, !LocalTextModelStore.shared.isInstalled(id) {
                    await withCheckedContinuation { continuation in
                        withObservationTracking {
                            _ = LocalTextModelStore.shared.isInstalled(id)
                        } onChange: {
                            continuation.resume()
                        }
                    }
                }
            },
            generate: { route, system, user in
                try await LLMClient.runRaw(
                    provider: route.provider, model: route.model, systemPrompt: system, userMessage: user,
                    keychainAccount: route.keychainAccount,
                    localOutputTokens: LLMClient.localSummaryOutputTokens(transcriptCharacters: user.count))
            },
            names: names)
    }

    func source(for entry: MeetingEntry) -> MeetingSummarySource {
        MeetingSummarySource(segments: entry.segments, names: names())
    }

    func run(entry: MeetingEntry, store: MeetingStore) async -> Outcome {
        guard entry.primaryTranscriptionComplete != false,
            let modelID = entry.processing?.summaryModelID
        else { return .skipped }
        let source = source(for: entry)
        guard let route = entry.processing?.summaryRoute else {
            return await publish(
                .failed(message: MeetingStatusText.summaryProviderUnsupported.rawValue),
                modelID: modelID, source: source, entryID: entry.id, store: store)
        }
        guard !source.text.isEmpty else {
            return await publish(
                .failed(message: MeetingSummaryError.emptyTranscript.localizedDescription),
                modelID: modelID, source: source, entryID: entry.id, store: store)
        }
        if route.provider == .local, await isInstalled(modelID) == false {
            let outcome = await publish(
                .awaitingModel, modelID: modelID, source: source, entryID: entry.id, store: store)
            return outcome == .published ? .awaitingModel(modelID) : outcome
        }
        do {
            try await store.writeSummary(
                MeetingSummaryRecord(
                    modelID: modelID, sourceHash: source.hash, phase: .pending, summaryProvider: route.provider),
                for: entry.id)
        } catch { return Self.writeOutcome(error, entryID: entry.id, store: store) }
        let phase: MeetingSummaryRecord.Phase
        do {
            let reply = try await generate(
                route, MeetingSummaryPrompt.system, MeetingSummaryPrompt.userMessage(for: source))
            let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
            phase =
                text.isEmpty
                ? .failed(message: MeetingSummaryError.emptySummary.localizedDescription)
                : .ready(text: text, generatedAt: Date())
        } catch is CancellationError {
            return .cancelled
        } catch LocalTextError.quitting {
            return .cancelled
        } catch LocalTextError.notInstalled where route.provider == .local {
            let outcome = await publish(
                .awaitingModel, modelID: modelID, source: source, entryID: entry.id, store: store)
            return outcome == .published ? .awaitingModel(modelID) : outcome
        } catch {
            if Task.isCancelled { return .cancelled }
            phase = .failed(message: MeetingDiagnostics.text(for: error))
        }
        if Task.isCancelled { return .cancelled }
        return await publish(phase, modelID: modelID, source: source, entryID: entry.id, store: store)
    }

    private func publish(
        _ phase: MeetingSummaryRecord.Phase, modelID: String, source: MeetingSummarySource, entryID: UUID,
        store: MeetingStore
    ) async -> Outcome {
        guard !store.isDeleted(entryID), let current = store.entries.first(where: { $0.id == entryID }) else {
            return .skipped
        }
        guard current.primaryTranscriptionComplete != false, current.cleanupSatisfied else { return .skipped }
        guard self.source(for: current).hash == source.hash else { return .stale }
        do {
            try await store.writeSummary(
                MeetingSummaryRecord(
                    modelID: modelID, sourceHash: source.hash, phase: phase,
                    summaryProvider: current.processing?.summaryProvider), for: entryID)
            return .published
        } catch { return Self.writeOutcome(error, entryID: entryID, store: store) }
    }

    private static func writeOutcome(_ error: any Error, entryID: UUID, store: MeetingStore) -> Outcome {
        store.isDeleted(entryID) || error as? MeetingStoreError == .deleted
            ? .skipped
            : .saveFailed(error.localizedDescription)
    }
}

@MainActor @Observable
final class MeetingSummaryScheduler {
    private let store: MeetingStore
    private let runner: MeetingSummaryRunner
    private(set) var running: Set<UUID> = []
    private(set) var saveFailures: [UUID: String] = [:]
    @ObservationIgnored private var tasks: [UUID: (token: UUID, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private var tail: Task<Void, Never>?
    private enum HeldWork { case none, automatic, requested }
    @ObservationIgnored private var held: [UUID: HeldWork] = [:]
    @ObservationIgnored private var modelWatchers: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var sourceHashCache: [UUID: CachedSourceHash] = [:]
    @ObservationIgnored private(set) var hashComputationsForTesting = 0

    private struct CachedSourceHash {
        let segments: [MeetingTranscriptSegment]
        let names: [String: String]
        let summaryLoad: MeetingSummaryLoad?
        let hash: String

        func matches(
            segments: [MeetingTranscriptSegment],
            names: [String: String],
            summaryLoad: MeetingSummaryLoad?
        ) -> Bool {
            guard self.summaryLoad == summaryLoad, self.names == names else { return false }
            if Self.sameStorage(self.segments, segments) { return true }
            return self.segments == segments
        }

        private static func sameStorage(
            _ lhs: [MeetingTranscriptSegment],
            _ rhs: [MeetingTranscriptSegment]
        ) -> Bool {
            guard lhs.count == rhs.count else { return false }
            return lhs.withUnsafeBufferPointer { left in
                rhs.withUnsafeBufferPointer { right in
                    left.baseAddress == right.baseAddress
                }
            }
        }
    }

    init(store: MeetingStore, runner: MeetingSummaryRunner) {
        self.store = store
        self.runner = runner
    }

    nonisolated static func transcriptSettled(_ entry: MeetingEntry) -> Bool {
        entry.primaryTranscriptSettled && entry.cleanupSatisfied && !entry.segments.isEmpty
    }

    func isQueued(_ id: UUID) -> Bool { tasks[id] != nil }

    func currentSource(for entry: MeetingEntry) -> MeetingSummarySource { runner.source(for: entry) }

    func currentSourceHash(for entry: MeetingEntry) -> String {
        let currentNames = runner.names()
        let currentSummary = store.summaries[entry.id]
        if let cached = sourceHashCache[entry.id],
            cached.matches(segments: entry.segments, names: currentNames, summaryLoad: currentSummary)
        {
            return cached.hash
        }
        sourceHashCache.removeValue(forKey: entry.id)
        hashComputationsForTesting += 1
        let computed = MeetingSummarySource(segments: entry.segments, names: currentNames).hash
        if !store.isDeleted(entry.id) {
            sourceHashCache[entry.id] = CachedSourceHash(
                segments: entry.segments,
                names: currentNames,
                summaryLoad: currentSummary,
                hash: computed
            )
        }
        return computed
    }

    func suspend(_ id: UUID) {
        held[id] = isQueued(id) ? .requested : HeldWork.none
        cancel(id)
    }

    func resume(_ id: UUID) {
        switch held.removeValue(forKey: id) {
        case .requested: enqueue(id, explicit: true)
        case .automatic: enqueue(id)
        case HeldWork.none?, nil: break
        }
    }

    func enqueue(_ id: UUID, explicit: Bool = false) {
        if let work = held[id] {
            held[id] = explicit || work == .requested ? .requested : .automatic
            return
        }
        guard tasks[id] == nil, let entry = store.entries.first(where: { $0.id == id }),
            entry.processing?.summaryModelID != nil, Self.transcriptSettled(entry)
        else { return }
        if !explicit, let existing = store.summaries[id] {
            guard case .record(let record) = existing,
                record.sourceHash == runner.source(for: entry).hash,
                record.phase == .pending || record.phase == .awaitingModel
            else { return }
        }
        saveFailures[id] = nil
        let token = UUID()
        let previous = tail
        let store = self.store
        let runner = self.runner
        let task = Task { @MainActor [weak self] in
            await previous?.value
            var outcome = MeetingSummaryRunner.Outcome.skipped
            if !Task.isCancelled, !store.isDeleted(id), let current = store.entries.first(where: { $0.id == id }),
                Self.transcriptSettled(current)
            {
                self?.running.insert(id)
                outcome = await runner.run(entry: current, store: store)
                self?.running.remove(id)
            }
            guard let self, self.tasks[id]?.token == token else { return }
            self.tasks[id] = nil
            switch outcome {
            case .stale: break
            case .awaitingModel(let modelID): self.watch(modelID)
            case .saveFailed(let message): self.saveFailures[id] = message
            case .published, .cancelled, .skipped: break
            }
        }
        tasks[id] = (token, task)
        tail = task
    }

    func resumeAll() {
        for entry in store.entries where entry.processing?.summaryModelID != nil {
            switch store.summaries[entry.id] {
            case nil:
                enqueue(entry.id)
            case .record(let record) where record.phase == .pending || record.phase == .awaitingModel:
                enqueue(entry.id)
            case .record, .unreadable:
                break
            }
        }
    }

    func retry(_ id: UUID) { enqueue(id, explicit: true) }

    func cancel(_ id: UUID) {
        tasks.removeValue(forKey: id)?.task.cancel()
        running.remove(id)
        sourceHashCache.removeValue(forKey: id)
    }

    func cancelAll() {
        for (_, entry) in tasks { entry.task.cancel() }
        tasks.removeAll()
        held = held.mapValues { _ in HeldWork.none }
        running.removeAll()
        sourceHashCache.removeAll()
        tail = nil
        for watcher in modelWatchers.values { watcher.cancel() }
        modelWatchers.removeAll()
    }

    func waitForIdleForTesting() async {
        while let current = tail {
            await current.value
            if tail == current { return }
        }
    }

    private func watch(_ modelID: String) {
        guard modelWatchers[modelID] == nil else { return }
        let runner = self.runner
        modelWatchers[modelID] = Task { @MainActor [weak self] in
            await runner.waitUntilInstalled(modelID)
            guard let self, !Task.isCancelled else { return }
            self.modelWatchers[modelID] = nil
            for entry in self.store.entries where entry.processing?.summaryModelID == modelID {
                if case .record(let record) = self.store.summaries[entry.id], record.phase == .awaitingModel {
                    self.enqueue(entry.id)
                }
            }
        }
    }
}

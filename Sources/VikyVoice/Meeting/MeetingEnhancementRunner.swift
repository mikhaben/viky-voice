import Foundation
import VikyEngineAppleMeeting
import VikyEngineAppleSTT
import VikyEngineCore

@MainActor
protocol MeetingEnhancementRunning {
    func run(entry: MeetingEntry, store: MeetingStore, speakers: MeetingSpeakerStore) async -> MeetingEntry
}

typealias MeetingEnhancementProgressHandler = @MainActor @Sendable (MeetingEnhancementStage, Double) -> Void

struct MeetingCleanupConfiguration: Sendable, Equatable {
    let provider: TransformProviderKind
    let model: String

    static func current(defaults: UserDefaults = SettingsPreferences.defaults) -> Self? {
        guard
            defaults.setting(
                SettingsKeys.meetingCleanupEnabled,
                default: SettingsDefaults.meetingCleanupEnabled)
        else { return nil }
        guard
            let provider = TransformProviderKind(
                rawValue: defaults.string(forKey: SettingsKeys.meetingCleanupProvider)
                    ?? SettingsDefaults.meetingCleanupProvider.rawValue)
        else { return nil }
        if let account = provider.keychainAccount, Keychain.get(account: account).isEmpty { return nil }
        let model =
            defaults.string(forKey: SettingsKeys.meetingCleanupModel)
            ?? SettingsDefaults.meetingCleanupModel
        return Self(provider: provider, model: model)
    }
}

@MainActor
final class MeetingEnhancementProgressSink: @unchecked Sendable {
    private let handler: MeetingEnhancementProgressHandler

    init(handler: @escaping MeetingEnhancementProgressHandler) {
        self.handler = handler
    }

    func send(_ stage: MeetingEnhancementStage, _ fraction: Double) {
        handler(stage, fraction)
    }
}

/// The model-backed halves of the post-meeting pass, behind a seam so choosing between them is
/// testable without models.
struct MeetingSpeakerPasses: Sendable {
    typealias Progress = @Sendable (MeetingEnhancementStage, Double) -> Void
    /// Whether the Nemotron diarizer the offline pass needs is installed.
    let diarizerInstalled: @Sendable () async -> Bool
    /// Labels a meeting from its archives: the pass for meetings not labelled live.
    let label:
        @Sendable (
            MeetingEnhancementRequest, @escaping MeetingEnhancer.DecoderFactory, @escaping Progress
        ) async throws -> MeetingEnhancementResult
    /// Re-decodes same-speaker turns the live grid cut at its edges.
    let repairSeams:
        @Sendable (
            [MeetingTranscriptSegment], [MeetingAudioSource: URL], @escaping MeetingEnhancer.DecoderFactory, [String]
        ) async -> [MeetingTranscriptSegment]

    static let production = onDevice.leasing(from: .production)

    static let onDevice = MeetingSpeakerPasses(
        diarizerInstalled: {
            let route = ModelProvisioners.nemotronDiarizer()
            return await route.provisioner.isInstalled(model: route.modelID)
        },
        label: { request, makeDecoder, progress in
            try await MeetingEnhancer(
                makeDecoder: makeDecoder, maxTurnSeconds: ParakeetSTTEngine.previewBudgetSeconds
            ).run(request, progress: progress)
        },
        repairSeams: { segments, archives, makeDecoder, vocabulary in
            await MeetingEnhancer(
                makeDecoder: makeDecoder, maxTurnSeconds: ParakeetSTTEngine.previewBudgetSeconds
            ).repairSeams(
                segments, archives: archives, gridSeconds: MeetingSession.labelGridSeconds,
                vocabulary: vocabulary)
        })
}

@MainActor
final class MeetingEnhancementRunner: MeetingEnhancementRunning {
    typealias PolishOperation =
        @Sendable (
            [MeetingTranscriptSegment], TransformProviderKind, String, [String]
        ) async -> MeetingTranscriptPolisher.Outcome

    private let progressSink: MeetingEnhancementProgressSink
    private let passes: MeetingSpeakerPasses
    private let makeDecoder: MeetingAssembly.MakeDecoder
    private let lifecycle: ModelLifecycle
    private let cleanupConfiguration: MeetingCleanupConfiguration?
    private let polish: PolishOperation

    init(
        progressSink: MeetingEnhancementProgressSink,
        passes: MeetingSpeakerPasses = .production,
        makeDecoder: @escaping MeetingAssembly.MakeDecoder = MeetingAssembly.production.makeDecoder,
        lifecycle: ModelLifecycle = .production,
        cleanupConfiguration: MeetingCleanupConfiguration? = nil,
        polish: @escaping PolishOperation = { segments, provider, model, vocabulary in
            await MeetingTranscriptPolisher.run(
                segments: segments, provider: provider, model: model, vocabulary: vocabulary)
        }
    ) {
        self.progressSink = progressSink
        self.passes = passes
        self.makeDecoder = makeDecoder
        self.lifecycle = lifecycle
        self.cleanupConfiguration = cleanupConfiguration
        self.polish = polish
    }

    func run(entry: MeetingEntry, store: MeetingStore, speakers: MeetingSpeakerStore) async -> MeetingEntry {
        guard entry.primaryTranscriptionComplete != false,
            entry.enhancement == .pending || entry.cleanupNeedsWork
        else { return entry }
        let labels = entry.effectiveProcessing.speakerLabels
        let makeDecoder = labels ? self.makeDecoder(entry.provider) : nil
        let cleanup = cleanupConfiguration ?? entry.effectiveProcessing.cleanupConfiguration
        let archives = archives(for: entry, store: store)
        let vocabulary = entry.provider.vocabulary ?? []
        var updated = entry
        do {
            if entry.enhancement == .pending {
                do {
                    if let makeDecoder {
                        if entry.labellingComplete == true {
                            updated.segments = await passes.repairSeams(
                                entry.segments, archives, makeDecoder, vocabulary)
                            updated.enhancement = .done
                        } else if archives.isEmpty {
                            updated.enhancement = .unsupported
                            updated.enhancementErrorMessage =
                                MeetingStatusText.labelsIncompleteNoAudio.rawValue
                        } else if await passes.diarizerInstalled() {
                            let observation =
                                entry.effectiveProcessing.speakerMemory == true ? speakers.beginObservation() : nil
                            let embedder = ModelProvisioners.diarizer()
                            let installed = observation != nil ? await lifecycle.isInstalled(embedder) : false
                            let remembers = speakers.accepts(observation)
                            let request = MeetingEnhancementRequest(
                                archives: archives, diarizerRootDirectory: ModelProvisioners.nemotronDiarizer().root,
                                embedderModelsDirectory: remembers && installed ? embedder.root : nil,
                                knownSpeakers: remembers ? speakers.known() : [], vocabulary: vocabulary)
                            let sink = progressSink
                            let result = try await passes.label(request, makeDecoder) { stage, fraction in
                                Task { @MainActor in sink.send(stage, fraction) }
                            }
                            try Task.checkCancellation()
                            updated.segments = try MeetingArchiveReplacement.replacing(
                                entry.segments, with: result.segments, archives: archives)
                            let complete =
                                MeetingArchiveReplacement.coversTranscribedSpeech(entry.segments, archives: archives)
                                && updated.segments.allSatisfy { $0.speakerID != nil }
                            updated.labellingComplete = complete
                            updated.enhancement = complete ? .done : .unsupported
                            updated.enhancementErrorMessage =
                                complete
                                ? nil
                                : MeetingStatusText.labelsIncompleteAttribution.rawValue
                            try await speakers.reinforce(result.speakers, observation: observation)
                        } else if !MeetingArchiveReplacement.hasRetainedSpeech(entry.segments, archives: archives) {
                            updated.enhancement = .unsupported
                            updated.enhancementErrorMessage =
                                MeetingStatusText.labelsNotCovered.rawValue
                        } else {
                            updated.enhancement = .awaitingModels
                            updated.enhancementErrorMessage =
                                MeetingArchiveReplacement.coversTranscribedSpeech(entry.segments, archives: archives)
                                ? nil
                                : MeetingStatusText.labelsAwaitModels.rawValue
                        }
                    } else {
                        updated.enhancement = .unsupported
                        updated.enhancementErrorMessage =
                            labels ? MeetingStatusText.labelsUnsupported.rawValue : nil
                    }
                } catch is CancellationError { throw CancellationError() } catch {
                    updated.enhancement = .failed
                    updated.enhancementErrorMessage = MeetingDiagnostics.text(for: error)
                }
            }
            updated.segments = MeetingEchoDedup.apply(updated.segments).sorted(
                by: MeetingTranscriptSegment.isInTranscriptOrder)
            if let cleanup, updated.primaryTranscriptSettled,
                cleanupConfiguration != nil || !updated.cleanupSatisfied,
                cleanupConfiguration != nil || updated.cleanupNeedsWork || entry.cleanupNeedsWork
            {
                let before = updated.segments
                let hash = MeetingTextFingerprint.hash(before)
                let outcome = await polish(before, cleanup.provider, cleanup.model, vocabulary)
                try Task.checkCancellation()
                if droppedAfterDelete(entry, store: store) { return entry }
                guard let current = store.entries.first(where: { $0.id == entry.id }),
                    MeetingTextFingerprint.hash(current.segments) == MeetingTextFingerprint.hash(entry.segments),
                    current.primaryTranscriptionComplete != false
                else { return entry }
                if outcome.chunksTotal > 0, outcome.chunksApplied == outcome.chunksTotal,
                    !outcome.timedOut, outcome.errorMessage == nil
                {
                    let polished = Self.applying(outcome.replacements, to: before)
                    if !outcome.replacements.isEmpty { updated.rawSegments = before }
                    updated.segments = polished
                    updated.cleanupResolution = .succeeded(sourceHash: MeetingTextFingerprint.hash(polished))
                } else {
                    updated.segments = before
                    updated.cleanupResolution = .failed(
                        sourceHash: hash,
                        message: outcome.errorMessage
                            ?? MeetingStatusText.cleanupIncomplete.rawValue)
                }
            }
            try Task.checkCancellation()
            if droppedAfterDelete(entry, store: store) { return entry }
            guard let current = store.entries.first(where: { $0.id == entry.id }),
                MeetingTextFingerprint.hash(current.segments) == MeetingTextFingerprint.hash(entry.segments),
                current.primaryTranscriptionComplete != false
            else { return entry }
            try await store.persist(updated)
            return (try? await store.releaseRecoveryAudio(updated, includingPartial: updated.labellingComplete == true))
                ?? updated
        } catch is CancellationError { return entry } catch {
            return await markFailed(entry, store: store, error: error)
        }
    }

    private static func applying(
        _ replacements: [UUID: String],
        to segments: [MeetingTranscriptSegment]
    ) -> [MeetingTranscriptSegment] {
        segments.map { segment in
            guard let text = replacements[segment.id],
                let replacement = MeetingTranscriptSegment(
                    id: segment.id,
                    source: segment.source,
                    startSeconds: segment.startSeconds,
                    endSeconds: segment.endSeconds,
                    text: text,
                    speakerID: segment.speakerID)
            else { return segment }
            return replacement
        }
    }

    private func archives(for entry: MeetingEntry, store: MeetingStore) -> [MeetingAudioSource: URL] {
        var result: [MeetingAudioSource: URL] = [:]
        if entry.hasSystemAudio {
            let url = store.archiveURL(for: entry.id, source: .system)
            if FileManager.default.fileExists(atPath: url.path) { result[.system] = url }
        }
        if entry.hasMicrophoneAudio {
            let url = store.archiveURL(for: entry.id, source: .microphone)
            if FileManager.default.fileExists(atPath: url.path) { result[.microphone] = url }
        }
        return result
    }

    private func markUnsupported(
        _ entry: MeetingEntry,
        store: MeetingStore,
        message: String
    ) async -> MeetingEntry {
        var updated = entry
        updated.enhancement = .unsupported
        updated.enhancementErrorMessage = message
        do {
            try await store.persist(updated)
            return (try? await store.releaseRecoveryAudio(updated)) ?? updated
        } catch {
            if droppedAfterDelete(entry, store: store) { return entry }
            updated.enhancementErrorMessage = MeetingDiagnostics.text(for: error)
            try? await store.persist(updated)
            return updated
        }
    }

    /// Keeps the recovery audio: installing the models runs this meeting's offline pass.
    private func markAwaitingModels(_ entry: MeetingEntry, store: MeetingStore) async -> MeetingEntry {
        var updated = entry
        updated.segments = MeetingEchoDedup.apply(entry.segments).sorted(
            by: MeetingTranscriptSegment.isInTranscriptOrder)
        updated.enhancement = .awaitingModels
        updated.enhancementErrorMessage = nil
        do {
            try await store.persist(updated)
            return updated
        } catch {
            return await markFailed(entry, store: store, error: error)
        }
    }

    private func markFailed(
        _ entry: MeetingEntry,
        store: MeetingStore,
        error: any Error
    ) async -> MeetingEntry {
        if droppedAfterDelete(entry, store: store) { return entry }
        var updated = entry
        updated.enhancement = .failed
        updated.enhancementErrorMessage = MeetingDiagnostics.text(for: error)
        try? await store.persist(updated)
        return updated
    }

    /// A meeting deleted while its pass ran keeps no result: the store refuses the write.
    private func droppedAfterDelete(_ entry: MeetingEntry, store: MeetingStore) -> Bool {
        guard store.isDeleted(entry.id) else { return false }
        MeetingLog.record(.passDropped(reason: "deleted"))
        return true
    }
}

private enum MeetingEnhancementRunnerError: LocalizedError {
    case recoveryAudioMissing

    var errorDescription: String? {
        switch self {
        case .recoveryAudioMissing:
            "The recovery audio needed for speaker labels is no longer available."
        }
    }
}

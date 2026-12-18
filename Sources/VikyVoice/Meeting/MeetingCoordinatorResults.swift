import Foundation
import VikyEngineCore

enum MeetingCoordinatorState: Equatable {
    case idle
    case preparing
    case recording
    case stopping
    case transcribing
    case completed
    case partial
    case failed
    case cancelled
}

extension MeetingCoordinator {
    func requestRecording(onConsentRequired: () -> Void = {}) {
        guard canRequestRecording else { return }
        if let error = preflightStartError() {
            WidgetCardCenter.shared.postError(error)
            return
        }
        start()
        if pendingStart != nil { onConsentRequired() }
    }

    func stopRecording(_ id: UUID) async {
        guard activeEntry?.id == id, canStop else { return }
        await stop()
    }

    func postRecordingStartFailure(_ message: String) {
        WidgetCardCenter.shared.postError(
            RecordingFailure(errorDescription: message), headline: "Couldn’t start meeting recording")
    }

    func postRecordingDiscardFailure() {
        let message = "Viky couldn’t discard this meeting."
        WidgetCardCenter.shared.postError(RecordingFailure(errorDescription: message))
    }

    func reportUnexpectedRecordingFailure(_ result: MeetingResult) {
        guard result.state == .failed || result.state == .partial else { return }
        let isPartial = result.state == .partial
        let headline = isPartial ? "Meeting recording ended early" : "Meeting recording failed"
        let sourceMessages = Set(
            result.sourceFailures.map { MeetingDiagnostics.text(forFailure: $0.value, source: $0.key) })
        let fallback =
            isPartial
            ? "Check Meetings for any saved audio or transcript." : MeetingStatusText.unidentified.rawValue
        let message = sourceMessages.isEmpty ? lastError ?? fallback : sourceMessages.sorted().joined(separator: " ")
        WidgetCardCenter.shared.postError(RecordingFailure(errorDescription: message), headline: headline)
    }

    nonisolated static func preflightError(
        provider: MeetingProviderKind, localModelDownloaded: Bool, openAIKeyConfigured: Bool
    ) -> MeetingProviderError? {
        switch provider {
        case .localParakeet: return localModelDownloaded ? nil : .localModelNotDownloaded
        case .openAIRealtime: return openAIKeyConfigured ? nil : .missingOpenAIKey
        case .catalog: return .invalidRoute("use the captured speech selection")
        }
    }

    func preflightStartError() -> MeetingProviderError? {
        if let raw = MeetingEngineFactory.unsupportedPersistedProvider() { return .unsupportedProvider(raw) }
        let snapshot = MeetingEngineFactory.snapshot()
        do {
            try snapshot.validateSpeech()
            return nil
        } catch let error as MeetingProviderError { return error } catch {
            return .invalidRoute(error.localizedDescription)
        }
    }

    static func cancelledMessage(retainingAudio: Bool) -> String {
        (retainingAudio ? MeetingStatusText.cancelledKeepingAudio : .cancelled).rawValue
    }

    nonisolated static func remapping(
        _ segments: [MeetingTranscriptSegment], from: String, to: String
    ) -> [MeetingTranscriptSegment] {
        segments.map { segment in
            guard segment.speakerID == from,
                let remapped = MeetingTranscriptSegment(
                    id: segment.id, source: segment.source, startSeconds: segment.startSeconds,
                    endSeconds: segment.endSeconds, text: segment.text, speakerID: to)
            else { return segment }
            return remapped
        }
    }

    nonisolated static func discardingLabels(_ result: MeetingResult) -> MeetingResult {
        MeetingResult(
            state: result.state,
            durationSeconds: result.durationSeconds,
            segments: result.segments,
            sourceFailures: result.sourceFailures,
            archiveContainsFrames: result.archiveContainsFrames,
            laneOutcomes: result.laneOutcomes,
            labellingComplete: result.labellingComplete.mapValues { _ in false })
    }

    func unsupportedMessage(for entry: MeetingEntry) -> String? {
        let speakerLabelsEnabled = entry.effectiveProcessing.speakerLabels
        guard speakerLabelsEnabled else { return nil }
        if entry.primaryTranscriptionComplete == false {
            return MeetingStatusText.labelsWaitForTranscript.rawValue
        }
        if MeetingEngineFactory.batchDecoderSpec(for: entry.provider) == nil {
            return MeetingStatusText.labelsUnsupported.rawValue
        }
        return MeetingStatusText.labelsNoAudio.rawValue
    }

    static func state(for value: MeetingState) -> MeetingCoordinatorState {
        switch value {
        case .idle: .idle
        case .preparing: .preparing
        case .recording: .recording
        case .stopping: .stopping
        case .transcribing: .transcribing
        case .completed: .completed
        case .partial: .partial
        case .failed: .failed
        case .cancelled: .cancelled
        }
    }
}

private struct RecordingFailure: LocalizedError {
    let errorDescription: String?
}

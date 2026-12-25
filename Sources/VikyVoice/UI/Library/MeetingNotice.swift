import Foundation
import VikyEngineCore

struct MeetingNotice: Identifiable, Equatable {
    enum Subject: String { case transcript, capture, recovery, labels, cleanup, playback, progress }
    enum Action: Equatable { case retryAudio, retryLabels, retryCleanup }

    let subject: Subject
    let text: String
    var action: Action?
    var details: [String] = []
    var progressFraction: Double? = nil

    var id: String { subject.rawValue }
}

struct MeetingFailure: Equatable {
    static let title = "No transcript was saved"

    let message: String
    let canRetry: Bool
    let details: [String]
    let explainsCause: Bool
}

struct MeetingRetryAttempt: Equatable {
    let error: String?
}

extension MeetingUIProjection {
    static func retry(for entry: MeetingEntry) -> Retry? {
        if entry.primaryTranscriptionComplete == false, entry.hasRecoveryAudio { return .replay }
        if entry.enhancement == .failed, !entry.segments.isEmpty { return .pass }
        if entry.hasRecoveryAudio, !passQueued(entry), entry.segments.isEmpty || entry.state != .completed {
            return .replay
        }
        return entry.enhancement == .failed ? .pass : nil
    }

    static func failure(for entry: MeetingEntry, attempt: MeetingRetryAttempt? = nil) -> MeetingFailure? {
        guard entry.segments.isEmpty, !passQueued(entry) || retry(for: entry) == .replay,
            transcriptIncomplete(entry) || captureCause(for: entry) ?? sourceProblem(for: entry) != nil
                || [.partial, .failed, .cancelled].contains(entry.state)
        else { return nil }
        let canRetry = retry(for: entry) == .replay
        let cause = captureCause(for: entry)
        let reason =
            cause
            ?? (canRetry
                ? "The recording was saved, but transcription did not finish." : "Transcription did not finish.")
        let outcome =
            !canRetry
            ? "There’s no saved audio to retry."
            : attempt != nil
                ? "The retry didn’t produce a transcript. Only saved audio is available for another attempt."
                : "You can retry with the retained audio."
        return MeetingFailure(
            message: "\(reason) \(outcome)", canRetry: canRetry,
            details: MeetingDiagnostics.texts(in: attempt?.error, entry.errorMessage, entry.playbackErrorMessage),
            explainsCause: cause != nil)
    }

    static func notices(
        for entry: MeetingEntry,
        stage: MeetingEnhancementStage? = nil,
        attempt: MeetingRetryAttempt? = nil
    ) -> [MeetingNotice] {
        let passProgress: MeetingPassProgress? =
            switch stage {
            case .diarizing: .separatingSpeakers(0)
            case .transcribing: .labellingSpeakers(0)
            case nil: nil
            }
        return notices(for: entry, passProgress: passProgress, attempt: attempt)
    }

    static func notices(
        for entry: MeetingEntry,
        passProgress: MeetingPassProgress?,
        attempt: MeetingRetryAttempt? = nil
    ) -> [MeetingNotice] {
        var notices: [MeetingNotice] = []
        if !entry.segments.isEmpty, transcriptIncomplete(entry) {
            notices.append(incompleteNotice(for: entry, attempt: attempt))
            if retry(for: entry) == .pass, let notice = labelNotice(for: entry) { notices.append(notice) }
        } else if failure(for: entry) == nil {
            if var notice = captureNotice(for: entry) {
                if retry(for: entry) == .replay {
                    notice.action = .retryAudio
                    notice.details = MeetingDiagnostics.texts(in: attempt?.error, entry.errorMessage)
                }
                notices.append(notice)
            } else if retry(for: entry) == .replay {
                notices.append(
                    MeetingNotice(
                        subject: .recovery,
                        text: attempt == nil
                            ? "Saved audio from this meeting can be transcribed again."
                            : "The retry didn’t finish. Your saved transcript is still available.",
                        action: .retryAudio, details: MeetingDiagnostics.texts(in: attempt?.error)))
            }
            if let notice = labelNotice(for: entry), !(notice.action == nil && !notices.isEmpty) {
                notices.append(notice)
            }
            if let message = MeetingDiagnostics.texts(in: entry.playbackErrorMessage).first {
                notices.append(MeetingNotice(subject: .playback, text: message, details: [message]))
            }
        }
        if let error = entry.cleanupError {
            notices.append(
                MeetingNotice(
                    subject: .cleanup, text: "Transcript cleanup failed.", action: .retryCleanup,
                    details: MeetingDiagnostics.texts(in: error)))
        }
        if let progress = progressDetail(for: entry, passProgress: passProgress) {
            notices.append(
                MeetingNotice(
                    subject: .progress,
                    text: progress.text,
                    progressFraction: progress.fraction
                )
            )
        }
        return notices
    }

    static func issue(for entry: MeetingEntry) -> String? {
        if failure(for: entry) != nil { return "\(MeetingFailure.title)." }
        if !entry.segments.isEmpty, transcriptIncomplete(entry) { return "Part of this meeting was not transcribed." }
        return notices(for: entry).first { $0.subject != .progress && $0.subject != .recovery }?.text
    }

    static func progressDetail(
        for entry: MeetingEntry,
        passProgress: MeetingPassProgress?
    ) -> (text: String, fraction: Double?)? {
        if let passProgress {
            switch passProgress {
            case .queued:
                if entry.enhancement == .pending { return ("Waiting for speaker labels", nil) }
                if entry.cleanupNeedsWork { return ("Waiting to clean up transcript", nil) }
                return ("Queued for processing", nil)
            case .separatingSpeakers(let fraction):
                return ("Separating speakers", fraction > 0 ? fraction : nil)
            case .labellingSpeakers(let fraction):
                return ("Labelling speakers", fraction > 0 ? fraction : nil)
            case .repairingSeams:
                return ("Refining speaker turns", nil)
            case .cleaningUp:
                return ("Cleaning up transcript", nil)
            }
        }
        if entry.enhancement == .pending {
            return ("Preparing speaker labels", nil)
        }
        return nil
    }

    static func transcriptIncomplete(_ entry: MeetingEntry) -> Bool {
        if let complete = entry.primaryTranscriptionComplete { return !complete }
        return [.partial, .failed, .cancelled].contains(entry.state)
            && entry.enhancement != .done && !passQueued(entry)
    }

    private static func passQueued(_ entry: MeetingEntry) -> Bool {
        entry.enhancement == .pending || entry.enhancement == .awaitingModels
    }

    private static func incompleteNotice(for entry: MeetingEntry, attempt: MeetingRetryAttempt?) -> MeetingNotice {
        let canRetry = retry(for: entry) == .replay
        let cause = captureCause(for: entry) ?? sourceProblem(for: entry)
        let outcome =
            if canRetry, attempt != nil {
                "The retry did not complete it. Only retained audio is available for another attempt."
            } else if canRetry {
                "You can retry with the retained audio."
            } else if entry.hasRecoveryAudio {
                "The transcript is incomplete."
            } else {
                "The transcript is incomplete and no recovery audio remains."
            }
        return MeetingNotice(
            subject: .transcript, text: [cause, outcome].compactMap { $0 }.joined(separator: " "),
            action: canRetry ? .retryAudio : nil,
            details: MeetingDiagnostics.texts(
                in: attempt?.error, entry.errorMessage, entry.playbackErrorMessage,
                entry.enhancement == .failed ? entry.enhancementErrorMessage : nil))
    }

    private static func captureNotice(for entry: MeetingEntry) -> MeetingNotice? {
        let diagnostics = MeetingDiagnostics.texts(in: entry.errorMessage)
        if let cause = captureCause(for: entry) ?? sourceProblem(for: entry) {
            return MeetingNotice(subject: .capture, text: cause, details: diagnostics)
        }
        guard let message = diagnostics.first else { return nil }
        return MeetingNotice(subject: .capture, text: message, details: diagnostics)
    }

    private static func labelNotice(for entry: MeetingEntry) -> MeetingNotice? {
        guard entry.enhancement == .failed else {
            return MeetingDiagnostics.texts(in: entry.enhancementErrorMessage).first.map {
                MeetingNotice(subject: .labels, text: $0)
            }
        }
        return MeetingNotice(
            subject: .labels, text: "Speaker labels couldn’t be produced.",
            action: retry(for: entry) == .pass ? .retryLabels : nil,
            details: MeetingDiagnostics.texts(in: entry.enhancementErrorMessage))
    }

    private static func captureCause(for entry: MeetingEntry) -> String? {
        if entry.state == .cancelled { return "The meeting was cancelled." }
        let microphone = entry.laneOutcomes?[.microphone]
        let system = entry.laneOutcomes?[.system]
        switch (microphone, system) {
        case (.empty, .empty): return "Viky didn’t capture any microphone or Mac audio."
        case (_, .empty): return "Viky didn’t capture any Mac audio."
        case (.empty, _): return "Viky didn’t capture any microphone audio."
        default: break
        }
        let lost = truncatedSources(of: entry).filter { MeetingDiagnostics.lostCapture($0, in: entry.errorMessage) }
        switch (lost.contains(.microphone), lost.contains(.system)) {
        case (true, true): return "The recording ended early."
        case (false, true): return "Mac audio ended early."
        case (true, false): return "The microphone recording ended early."
        case (false, false): return nil
        }
    }

    private static func sourceProblem(for entry: MeetingEntry) -> String? {
        let sources = truncatedSources(of: entry).map { $0 == .system ? "Mac" : "microphone" }
        return sources.isEmpty ? nil : "Viky had a problem with \(sources.joined(separator: " and ")) audio."
    }

    private static func truncatedSources(of entry: MeetingEntry) -> [MeetingAudioSource] {
        [.microphone, .system].filter { entry.laneOutcomes?[$0] == .truncated }
    }
}

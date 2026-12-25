import Foundation
import Testing
import VikyEngineCore

@testable import VikyVoice

@MainActor
@Suite("Meeting notices")
struct MeetingNoticeTests {
    private func entry(_ change: (inout MeetingEntry) -> Void) -> MeetingEntry {
        var entry = MeetingEntry(provider: MeetingProviderSnapshot(provider: .localParakeet), state: .completed)
        entry.primaryTranscriptionComplete = true
        entry.enhancement = .done
        entry.durationSeconds = 60
        entry.segments = [
            MeetingTranscriptSegment(source: .system, startSeconds: 0, endSeconds: 1, text: "kept words")!
        ]
        change(&entry)
        return entry
    }

    @Test("a zero-duration failure with unknown capture gives clean details and no Retry")
    func earlyCaptureFailure() throws {
        let failed = entry {
            $0.state = .failed
            $0.segments = []
            $0.durationSeconds = 0
            $0.primaryTranscriptionComplete = false
            $0.enhancement = .unsupported
            $0.enhancementErrorMessage = "Speaker labels are incomplete while primary transcription is unfinished."
            $0.errorMessage =
                "; No sound arrived from Mac audio.; ; ; Speech recognition failed.; No sound arrived from Mac audio.; "
        }
        let failure = try #require(MeetingUIProjection.failure(for: failed))
        #expect(failure.message.contains("captured any audio") == false)
        #expect(failure.message.contains("no saved audio to retry"))
        #expect(!failure.canRetry)
        #expect(failure.details == ["No sound arrived from Mac audio.", "Speech recognition failed."])
        #expect(MeetingUIProjection.notices(for: failed).isEmpty)
        #expect(MeetingUIProjection.issue(for: failed) == "No transcript was saved.")
    }

    @Test("retained audio offers Retry and an unsuccessful attempt says so")
    func retainedAudioOffersRetry() throws {
        let failed = entry {
            $0.state = .partial
            $0.segments = []
            $0.primaryTranscriptionComplete = false
            $0.hasRecoveryAudio = true
            $0.laneOutcomes = [.microphone: .captured, .system: .empty]
            $0.enhancement = nil
        }
        let first = try #require(MeetingUIProjection.failure(for: failed))
        #expect(first.canRetry)
        #expect(first.message.hasPrefix("Viky didn’t capture any Mac audio."))
        let second = try #require(
            MeetingUIProjection.failure(for: failed, attempt: MeetingRetryAttempt(error: "Speech recognition failed.")))
        #expect(second.canRetry)
        #expect(second.message.contains("The retry didn’t produce a transcript."))
        #expect(second.details == ["Speech recognition failed."])
    }

    @Test("a failed retry remains visible on a saved result with a settled primary", arguments: [false, true])
    func replayAttemptOnSettledPrimary(hasCaptureWarning: Bool) throws {
        let saved = entry {
            $0.state = .partial
            $0.hasRecoveryAudio = true
            if hasCaptureWarning { $0.laneOutcomes = [.microphone: .empty, .system: .captured] }
        }
        let attempt = MeetingRetryAttempt(error: "Speech recognition failed.")
        let notice = try #require(
            MeetingUIProjection.notices(for: saved, attempt: attempt).first { $0.action == .retryAudio })
        #expect(notice.details.contains("Speech recognition failed."))
    }

    @Test("an incomplete transcript is one notice that absorbs lane and label warnings", arguments: [true, false])
    func incompleteTranscriptIsOneNotice(retained: Bool) throws {
        let partial = entry {
            $0.state = .partial
            $0.primaryTranscriptionComplete = false
            $0.hasRecoveryAudio = retained
            $0.laneOutcomes = [.microphone: .captured, .system: .truncated]
            $0.errorMessage = "Viky couldn’t record all of the Mac audio."
            $0.enhancement = .unsupported
            $0.enhancementErrorMessage = "Speaker labels are incomplete."
        }
        let notices = MeetingUIProjection.notices(for: partial)
        let notice = try #require(notices.first)
        #expect(notices.count == 1)
        #expect(notice.action == (retained ? .retryAudio : nil))
        #expect(notice.text.contains("no recovery audio remains") == !retained)
        #expect(notice.details == ["Viky couldn’t record all of the Mac audio."])
        #expect(MeetingUIProjection.failure(for: partial) == nil)
        #expect(MeetingUIProjection.issue(for: partial) == "Part of this meeting was not transcribed.")
    }

    @Test("independent failures on a complete transcript each keep their own Retry")
    func independentFailures() {
        let stacked = entry {
            $0.laneOutcomes = [.microphone: .empty, .system: .captured]
            $0.enhancement = .failed
            $0.enhancementErrorMessage = "Diarizer stopped"
            $0.cleanupResolution = .failed(sourceHash: "x", message: "429")
            $0.playbackErrorMessage = "Playback audio could not be prepared for Mac audio."
        }
        let notices = MeetingUIProjection.notices(for: stacked)
        #expect(notices.map(\.subject) == [.capture, .labels, .playback, .cleanup])
        #expect(notices.map(\.action) == [nil, .retryLabels, nil, .retryCleanup])
    }

    @Test("every entry that can be retried shows a way to retry it")
    func retryIsNeverHidden() {
        let states: [MeetingState] = [.completed, .partial, .failed, .cancelled]
        let passes: [MeetingEnhancementState?] = [nil, .pending, .done, .unsupported, .failed, .awaitingModels]
        for state in states {
            for pass in passes {
                for complete in [true, false, nil] as [Bool?] {
                    for retained in [true, false] {
                        for hasText in [true, false] {
                            let entry = entry {
                                $0.state = state
                                $0.enhancement = pass
                                $0.primaryTranscriptionComplete = complete
                                $0.hasRecoveryAudio = retained
                                if !hasText { $0.segments = [] }
                            }
                            let retry = MeetingUIProjection.retry(for: entry)
                            let actions = MeetingUIProjection.notices(for: entry).compactMap(\.action)
                            let failureRetries = MeetingUIProjection.failure(for: entry)?.canRetry == true
                            let reachable =
                                switch retry {
                                case .replay: failureRetries || actions.contains(.retryAudio)
                                case .pass: actions.contains(.retryLabels) || entry.segments.isEmpty
                                case nil: !failureRetries && actions.isEmpty
                                }
                            #expect(
                                reachable,
                                "\(state) \(String(describing: pass)) \(complete as Any) \(retained) \(hasText)")
                        }
                    }
                }
            }
        }
    }

    @Test("a quiet completed meeting is not a failure")
    func silentMeeting() {
        let silent = entry { $0.segments = [] }
        #expect(MeetingUIProjection.failure(for: silent) == nil)
        #expect(MeetingUIProjection.notices(for: silent).isEmpty)
        #expect(MeetingUIProjection.issue(for: silent) == nil)
    }

    @Test("a summary splits into its named parts and keeps unrecognized text whole")
    func summarySections() {
        let sections = MeetingSummarySection.sections(
            of: "Summary: Friday works.\nDecisions: Ship blue.\nHold linen.\nAction items: Mara prints")
        #expect(sections.map(\.title) == [nil, "Decisions", "Action items"])
        #expect(sections.map(\.text) == ["Friday works.", "Ship blue.\nHold linen.", "Mara prints"])
        let other = "Résumé : on ouvre vendredi.\nSummary of nothing"
        #expect(MeetingSummarySection.sections(of: other).map(\.text) == [other])
    }
}

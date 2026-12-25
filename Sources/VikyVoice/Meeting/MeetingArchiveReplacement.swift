import AVFoundation
import Foundation
import VikyEngineCore

enum MeetingArchiveReplacement {
    static func replacing(
        _ original: [MeetingTranscriptSegment],
        with replacement: [MeetingTranscriptSegment],
        archives: [MeetingAudioSource: URL]
    ) throws -> [MeetingTranscriptSegment] {
        var merged = original
        for (source, url) in archives {
            guard let file = try? AVAudioFile(forReading: url), file.length > 0,
                file.fileFormat.sampleRate == 16_000,
                file.fileFormat.channelCount == 1,
                file.fileFormat.streamDescription.pointee.mFormatID == kAudioFormatLinearPCM
            else { throw CoverageError.unverified }
            let end = Double(file.length) / file.fileFormat.sampleRate
            let incoming = replacement.filter { $0.source == source }
            guard !incoming.isEmpty else { continue }
            guard incoming.allSatisfy({ $0.startSeconds >= 0 && $0.endSeconds <= end }) else {
                throw CoverageError.unverified
            }
            let straddling = original.filter { $0.source == source && $0.startSeconds < end && $0.endSeconds > end }
            guard
                !incoming.contains(where: { candidate in
                    straddling.contains {
                        $0.startSeconds < candidate.endSeconds && candidate.startSeconds < $0.endSeconds
                    }
                })
            else { throw CoverageError.boundaryOverlap }
            merged.removeAll { $0.source == source && $0.startSeconds >= 0 && $0.endSeconds <= end }
            merged += incoming
        }
        return merged.sorted {
            if $0.startSeconds != $1.startSeconds { return $0.startSeconds < $1.startSeconds }
            if $0.endSeconds != $1.endSeconds { return $0.endSeconds < $1.endSeconds }
            if $0.source != $1.source { return $0.source.rawValue < $1.source.rawValue }
            return $0.id.uuidString < $1.id.uuidString
        }
    }

    static func coversTranscribedSpeech(
        _ segments: [MeetingTranscriptSegment], archives: [MeetingAudioSource: URL], acceptExistingLabels: Bool = true
    ) -> Bool {
        segments.allSatisfy { segment in
            if acceptExistingLabels, segment.speakerID != nil { return true }
            guard let url = archives[segment.source], let end = verifiedDuration(url) else { return false }
            return segment.endSeconds <= end
        }
    }

    static func hasRetainedSpeech(_ segments: [MeetingTranscriptSegment], archives: [MeetingAudioSource: URL]) -> Bool {
        segments.contains { segment in
            guard let url = archives[segment.source], let end = verifiedDuration(url) else { return false }
            return segment.startSeconds < end
        }
    }

    static func verifiedDuration(_ url: URL) -> Double? {
        guard let file = try? AVAudioFile(forReading: url), file.length > 0,
            file.fileFormat.sampleRate == 16_000, file.fileFormat.channelCount == 1,
            file.fileFormat.streamDescription.pointee.mFormatID == kAudioFormatLinearPCM
        else { return nil }
        return Double(file.length) / 16_000
    }

    enum CoverageError: LocalizedError {
        case unverified, boundaryOverlap
        var errorDescription: String? {
            switch self {
            case .unverified:
                MeetingStatusText.replayUnverified.rawValue
            case .boundaryOverlap:
                MeetingStatusText.replayBoundaryOverlap.rawValue
            }
        }
    }
}

import CryptoKit
import Foundation
import VikyEngineCore

enum MeetingCleanupResolution: Codable, Equatable, Sendable {
    case succeeded(sourceHash: String)
    case failed(sourceHash: String, message: String)
}

enum MeetingTextFingerprint {
    static func hash(_ segments: [MeetingTranscriptSegment]) -> String {
        var data = Data()
        for segment in segments {
            data.append(
                contentsOf:
                    "\(segment.source.rawValue)\0\(segment.startSeconds)\0\(segment.endSeconds)\0\(segment.text.utf8.count)\0"
                    .utf8)
            data.append(contentsOf: segment.text.utf8)
        }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

extension MeetingEntry {
    var primaryTranscriptSettled: Bool {
        guard state == .completed || state == .partial else { return false }
        return primaryTranscriptionComplete ?? (enhancement == .done || enhancement == .unsupported)
    }

    var cleanupSatisfied: Bool {
        guard effectiveProcessing.cleanupEnabled else { return true }
        if case .succeeded(let hash) = cleanupResolution { return hash == MeetingTextFingerprint.hash(segments) }
        return primaryTranscriptionComplete == nil && cleanupResolution == nil
            && (enhancement == .done || enhancement == .unsupported)
    }

    var cleanupNeedsWork: Bool {
        guard primaryTranscriptSettled, effectiveProcessing.cleanupEnabled, !cleanupSatisfied else { return false }
        if case .failed(let hash, _) = cleanupResolution, hash == MeetingTextFingerprint.hash(segments) { return false }
        return true
    }

    var cleanupError: String? {
        if case .failed(_, let message) = cleanupResolution { return message }
        return nil
    }
}

struct MeetingSummaryRoute: Equatable, Sendable {
    let provider: TransformProviderKind
    let model: String
    let keychainAccount: String?
}

import Foundation
import VikyEngineCore

enum MeetingTranscriptFormatter {
    static func markdown(
        _ segments: [MeetingTranscriptSegment], names: [String: String] = [:]
    ) -> String {
        let ordered = segments.sorted {
            if $0.startSeconds != $1.startSeconds { return $0.startSeconds < $1.startSeconds }
            if $0.endSeconds != $1.endSeconds { return $0.endSeconds < $1.endSeconds }
            if $0.source.rawValue != $1.source.rawValue { return $0.source.rawValue < $1.source.rawValue }
            return $0.id.uuidString < $1.id.uuidString
        }
        let ordinals = MeetingUIProjection.speakerOrdinalMap(in: ordered)
        return ordered.compactMap { segment in
            let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            let source = MeetingUIProjection.speakerLabel(
                for: segment, names: names, ordinals: ordinals)
            return "[\(timestamp(segment.startSeconds))] **\(source):** \(text)"
        }.joined(separator: "\n")
    }

    static func timestamp(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        return hours > 0
            ? String(format: "%02d:%02d:%02d", hours, minutes, secs) : String(format: "%02d:%02d", minutes, secs)
    }
}

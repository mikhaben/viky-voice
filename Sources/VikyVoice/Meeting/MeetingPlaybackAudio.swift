import AVFoundation
import Foundation

/// Errors whose messages can be shown on a meeting without exposing Core Audio internals.
enum MeetingPlaybackAudioError: LocalizedError, Equatable {
    case emptyEncode

    var errorDescription: String? {
        switch self {
        case .emptyEncode:
            "The compressed meeting audio was empty or could not be verified."
        }
    }
}

/// Derives one durable compressed stem from one finalized meeting archive.
enum MeetingPlaybackAudio {
    typealias Transcoder = @Sendable (URL, URL) throws -> Void

    /// Writes only beside the destination until the encoded file opens with actual frames. The
    /// destination is never removed on failure, so a previously committed stem remains playable.
    @concurrent
    static func encode(
        source: URL,
        destination: URL,
        transcode: @escaping Transcoder = { try AACEncoder.transcode(source: $0, to: $1) }
    ) async throws {
        let fileManager = FileManager.default
        let directory = destination.deletingLastPathComponent()
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let temporary = directory.appending(path: "\(UUID().uuidString)-inprogress.m4a")
        defer { try? fileManager.removeItem(at: temporary) }

        try transcode(source, temporary)
        guard let encoded = try? AVAudioFile(forReading: temporary), encoded.length > 0 else {
            throw MeetingPlaybackAudioError.emptyEncode
        }
        if fileManager.fileExists(atPath: destination.path) {
            _ = try fileManager.replaceItemAt(destination, withItemAt: temporary)
        } else {
            try fileManager.moveItem(at: temporary, to: destination)
        }
    }
}

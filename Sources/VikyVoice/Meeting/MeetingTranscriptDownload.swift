import Darwin
import Foundation

enum MeetingTranscriptDownload {
    static func save(
        _ entry: MeetingEntry, names: [String: String] = [:], directory: URL? = nil
    ) throws -> URL {
        let text = MeetingTranscriptFormatter.markdown(entry.segments, names: names)
        guard !text.isEmpty else { throw DownloadError.emptyTranscript }
        let directory =
            try directory
            ?? FileManager.default.url(
                for: .downloadsDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let timestamp = ISO8601DateFormatter().string(from: entry.startedAt).replacingOccurrences(of: ":", with: "-")
        let stem = "Meeting-\(timestamp)-\(entry.id.uuidString)"
        let temporary = directory.appendingPathComponent(".\(UUID().uuidString)-transcript.txt")
        defer { try? FileManager.default.removeItem(at: temporary) }
        let data = Data(text.utf8)
        try data.write(to: temporary, options: .atomic)
        guard try Data(contentsOf: temporary) == data else { throw DownloadError.verificationFailed }
        var number = 1
        while true {
            let suffix = number == 1 ? "" : " (\(number))"
            let destination = directory.appendingPathComponent("\(stem)\(suffix).txt")
            let code = temporary.path.withCString { source in
                destination.path.withCString { target in
                    renamex_np(source, target, UInt32(RENAME_EXCL)) == 0 ? Int32(0) : errno
                }
            }
            if code == 0 { return destination }
            guard code == EEXIST else { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
            number += 1
        }
    }

    private enum DownloadError: LocalizedError {
        case emptyTranscript, verificationFailed

        var errorDescription: String? {
            switch self {
            case .emptyTranscript: "There is no transcript to download."
            case .verificationFailed: "The transcript file could not be verified."
            }
        }
    }
}

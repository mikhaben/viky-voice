import Foundation

enum MeetingDiskSpace {
    enum Verdict: Equatable {
        case normal
        case transcriptOnly
        case stopArchives
    }

    /// One binary gigabyte is 1,024 × 1,024 × 1,024 = 1,073,741,824 bytes, the unit used by both
    /// disk floors.
    static let bytesPerGigabyte: Int64 = 1_073_741_824

    /// Viky's archive is 16 kHz mono Float32 CAF, so one lane costs 16_000 × 4 = 64_000 B/s and two
    /// cost 460.8 MB/h; the 32 kbps AAC playback stems derived at the end add 28.8 MB/h for the
    /// pair. 489.6 MB/h in total.
    static let bytesPerHour: Int64 = 489_600_000

    /// Below this at start, the meeting records transcript-only: no CAF archives, so no retry and
    /// no speaker pass. daisy keeps 4.3 hours of headroom at its start floor (3 GB against its
    /// ~0.7 GB/h, `daisy-app/Daisy/DiskSpace.swift:30`); the same headroom at Viky's rate is 2.1 GB.
    static let startFloorBytes: Int64 = 2 * bytesPerGigabyte

    /// Below this mid-meeting, both archives stop and transcription continues. Lower than the start
    /// floor on purpose: once a meeting is underway, cutting audio is the last resort. daisy keeps
    /// 2.1 hours here; the same headroom at Viky's rate is 1.0 GB.
    static let criticalFloorBytes: Int64 = bytesPerGigabyte

    /// Uses the volume's important-usage capacity, which includes purgeable space macOS can reclaim.
    /// An unreadable volume returns nil so callers do not block on a failed measurement.
    static func freeBytes(at url: URL) -> Int64? {
        DiskSpace.availableBytes(at: url)
    }

    static func verdict(freeBytes: Int64?) -> Verdict {
        guard let freeBytes else { return .normal }
        if freeBytes < criticalFloorBytes { return .stopArchives }
        if freeBytes < startFloorBytes { return .transcriptOnly }
        return .normal
    }
}

import Testing

@testable import VikyVoice

@Suite("Meeting disk space")
struct MeetingDiskSpaceTests {
    @Test("free space maps to the verdict that matches the floor it crossed")
    func verdictBoundaries() {
        let start = MeetingDiskSpace.startFloorBytes
        let critical = MeetingDiskSpace.criticalFloorBytes

        #expect(MeetingDiskSpace.verdict(freeBytes: nil) == .normal)
        #expect(MeetingDiskSpace.verdict(freeBytes: start + 1) == .normal)
        #expect(MeetingDiskSpace.verdict(freeBytes: start - 1) == .transcriptOnly)
        #expect(MeetingDiskSpace.verdict(freeBytes: critical + 1) == .transcriptOnly)
        #expect(MeetingDiskSpace.verdict(freeBytes: critical - 1) == .stopArchives)
        #expect(critical < start)
    }
}

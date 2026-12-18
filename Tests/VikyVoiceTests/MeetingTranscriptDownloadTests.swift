import Foundation
import Testing
import VikyEngineCore

@testable import VikyVoice

@Suite("Meeting transcript download")
struct MeetingTranscriptDownloadTests {
    @Test("download is complete UTF-8 identical to Copy for Unicode speakers and timestamps")
    func downloadedTextMatchesCopy() throws {
        let fixture = try ExportFixture()
        defer { fixture.remove() }
        let entry = try meeting()
        let names = ["a": "Ada / ../", "b": "李"]
        let expected = "[00:00] **Ada / ../:** Plan café 🚀\n[01:05] **You:** Так, дякую\n[01:01:01] **李:** 次の項目"
        #expect(MeetingTranscriptFormatter.markdown(entry.segments, names: names) == expected)

        let url = try MeetingTranscriptDownload.save(entry, names: names, directory: fixture.root)

        #expect(try Data(contentsOf: url) == Data(expected.utf8))
        #expect(url.pathExtension == "txt")
        #expect(url.deletingLastPathComponent().resolvingSymlinksInPath() == fixture.root)
        #expect(url.lastPathComponent.contains("/") == false)
        #expect(url.lastPathComponent.contains("Ada") == false)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.root.path) == [url.lastPathComponent])
    }

    @Test("repeated and concurrent exports never clobber a prior file")
    func repeatedDownloadsPreserveExistingFiles() async throws {
        let fixture = try ExportFixture()
        defer { fixture.remove() }
        let entry = try meeting()
        let first = try MeetingTranscriptDownload.save(entry, directory: fixture.root)
        let sentinel = Data("existing file must survive".utf8)
        try sentinel.write(to: first)
        let root = fixture.root
        let urls = try await withThrowingTaskGroup(of: URL.self) { group in
            for _ in 0..<4 {
                group.addTask { try MeetingTranscriptDownload.save(entry, directory: root) }
            }
            var urls: [URL] = []
            for try await url in group { urls.append(url) }
            return urls
        }

        #expect(Set(urls).count == 4)
        #expect(urls.contains(first) == false)
        #expect(try Data(contentsOf: first) == sentinel)
        for url in urls {
            #expect(try String(contentsOf: url, encoding: .utf8) == MeetingTranscriptFormatter.markdown(entry.segments))
            #expect(url.deletingLastPathComponent().resolvingSymlinksInPath() == fixture.root)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.root.path).count == 5)
    }

    @Test("a failed destination throws and leaves existing files unchanged")
    func failedWriteIsNotReportedAsSuccess() throws {
        let fixture = try ExportFixture()
        defer { fixture.remove() }
        let blocked = fixture.root.appendingPathComponent("not-a-folder")
        let sentinel = Data("keep this file".utf8)
        try sentinel.write(to: blocked)
        #expect(throws: (any Error).self) {
            try MeetingTranscriptDownload.save(try meeting(), directory: blocked)
        }
        #expect(try Data(contentsOf: blocked) == sentinel)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.root.path) == ["not-a-folder"])
    }

    @Test("an empty transcript never creates a blank download")
    func emptyTranscriptHasNoFileSideEffects() throws {
        let fixture = try ExportFixture()
        defer { fixture.remove() }
        let empty = MeetingEntry(provider: MeetingProviderSnapshot(provider: .localParakeet))
        #expect(throws: (any Error).self) {
            try MeetingTranscriptDownload.save(empty, directory: fixture.root)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.root.path).isEmpty)
    }

    private func meeting() throws -> MeetingEntry {
        let id = try #require(UUID(uuidString: "12345678-1234-1234-1234-123456789012"))
        var entry = MeetingEntry(
            id: id, startedAt: Date(timeIntervalSince1970: 0),
            provider: MeetingProviderSnapshot(provider: .localParakeet))
        entry.segments = [
            try #require(
                MeetingTranscriptSegment(
                    source: .system, startSeconds: 0, endSeconds: 2, text: "Plan café 🚀", speakerID: "a")),
            try #require(
                MeetingTranscriptSegment(source: .microphone, startSeconds: 65, endSeconds: 67, text: "Так, дякую")),
            try #require(
                MeetingTranscriptSegment(
                    source: .system, startSeconds: 3661, endSeconds: 3663, text: "次の項目", speakerID: "b")),
        ]
        return entry
    }
}

private struct ExportFixture {
    let root: URL
    private let parent: URL

    init() throws {
        parent = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL
        root = parent.appendingPathComponent("viky-transcript-export-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    func remove() {
        let canonical = root.resolvingSymlinksInPath().standardizedFileURL
        precondition(canonical.deletingLastPathComponent() == parent)
        precondition(canonical.lastPathComponent.hasPrefix("viky-transcript-export-"))
        try? FileManager.default.removeItem(at: canonical)
    }
}

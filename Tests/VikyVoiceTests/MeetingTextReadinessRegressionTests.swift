import Foundation
import Synchronization
import Testing
import VikyEngineCore

@testable import VikyVoice

@MainActor
struct MeetingTextReadinessRegressionTests {
    @Test func missingSpeakerModelsDoNotBlockConsentedTextWork() async throws {
        TestDataRoot.activate()
        let root = TestDataRoot.url.appending(path: "text-readiness-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingStore(rootURL: root)
        var entry = try await store.begin(provider: MeetingProviderSnapshot(provider: .localParakeet))
        entry.processing = MeetingProcessingSnapshot(
            speakerLabels: true, cleanupEnabled: true, cleanupProvider: .local,
            cleanupModel: LocalTextModelCatalog.qwen3Instruct.id,
            summaryModelID: LocalTextModelCatalog.qwen3Instruct.id)
        try writeMeetingPlaybackCAF(to: store.archiveURL(for: entry.id, source: .system))
        let segment = try #require(
            MeetingTranscriptSegment(
                source: .system, startSeconds: 0, endSeconds: 1, text: "Ana agreed to send the invoice tomorrow."))
        entry = try await store.finish(
            entry,
            result: MeetingResult(
                state: .completed, durationSeconds: 1, segments: [segment], archiveContainsFrames: [.system: true]))
        entry.enhancement = .pending
        try await store.persist(entry)
        let cleanups = Mutex(0)
        let runner = MeetingEnhancementRunner(
            progressSink: MeetingEnhancementProgressSink { _, _ in }, passes: .inertForTesting,
            polish: { _, _, _, _ in
                cleanups.withLock { $0 += 1 }
                return .init(replacements: [:], chunksTotal: 1, chunksApplied: 1, timedOut: false)
            })
        let saved = await runner.run(
            entry: entry, store: store,
            speakers: MeetingSpeakerStore(fileURL: root.appending(path: "speakers.json")))
        var summaries = 0
        let scheduler = MeetingSummaryScheduler(
            store: store,
            runner: MeetingSummaryRunner(
                isInstalled: { _ in true }, waitUntilInstalled: { _ in },
                generate: { _, _, _ in
                    summaries += 1
                    return "Ana will send the invoice tomorrow."
                }, names: { [:] }))
        scheduler.enqueue(entry.id)
        await scheduler.waitForIdleForTesting()
        #expect(cleanups.withLock { $0 } == 1)
        #expect(summaries == 1)
        #expect(saved.enhancement == .awaitingModels)
        #expect(FileManager.default.fileExists(atPath: store.archiveURL(for: entry.id, source: .system).path))
        scheduler.cancelAll()
    }
}

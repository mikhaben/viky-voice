import Foundation
import Testing

@testable import VikyVoice

/// The join/dedupe contract between committed streaming prefixes and window-local previews. A
/// broken composer shows duplicated or dropped words at every lock boundary — the one genuinely
/// tricky part of the live transcript.
@Suite("Live transcript composer")
struct LiveTranscriptComposerTests {
    @Test("empty committed returns the preview as-is")
    func emptyCommitted() {
        #expect(LiveTranscriptComposer.compose(committed: "", preview: "hello world") == "hello world")
        #expect(LiveTranscriptComposer.compose(committed: "  ", preview: "hello") == "hello")
    }

    @Test("nil or empty preview falls back to the committed text")
    func emptyPreview() {
        #expect(LiveTranscriptComposer.compose(committed: "hello", preview: nil) == "hello")
        #expect(LiveTranscriptComposer.compose(committed: "hello", preview: "") == "hello")
        #expect(LiveTranscriptComposer.compose(committed: "hello", preview: "   ") == "hello")
    }

    @Test("disjoint preview is appended with a single space")
    func disjointAppend() {
        #expect(
            LiveTranscriptComposer.compose(committed: "hello world", preview: "from the desk")
                == "hello world from the desk")
    }

    @Test("a cumulative preview that already carries the committed prefix replaces it, no duplication")
    func cumulativePreview() {
        // OpenAI Realtime-style previews carry the locked prefix; naive joining would duplicate it.
        #expect(
            LiveTranscriptComposer.compose(committed: "hello world", preview: "hello world from me")
                == "hello world from me")
    }

    @Test("whitespace is normalized at the seam and on the edges")
    func whitespaceNormalization() {
        #expect(
            LiveTranscriptComposer.compose(committed: "  hello  ", preview: "  world ")
                == "hello world")
    }

    @Test("a one-character overlap cannot mangle the next word")
    func shortOverlapDoesNotDropFirstCharacter() {
        #expect(
            LiveTranscriptComposer.compose(
                committed: "I think we should", preview: "deploy it tomorrow")
                == "I think we should deploy it tomorrow")
    }

    @Test("a preview overlapping the committed tail is trimmed at the boundary")
    func boundaryOverlapTrimmed() {
        // The engine's lock frontier trails its decode window, so a preview can restart inside
        // words already committed — naive joining duplicates them ("are are").
        #expect(
            LiveTranscriptComposer.compose(committed: "first pass words are", preview: "are stable now")
                == "first pass words are stable now")
        // Fully-overlapping preview adds nothing.
        #expect(
            LiveTranscriptComposer.compose(committed: "first pass", preview: "pass")
                == "first pass")
    }
}

/// The center's take lifecycle: ingest/lock accumulation, generation-scoped end-of-display, and
/// clear semantics.
@MainActor
@Suite("Live transcript center")
struct LiveTranscriptCenterTests {
    @Test("locked fragments accumulate once; previews compose on top")
    func lockAccumulation() {
        let center = LiveTranscriptCenter()
        center.beginTake()
        center.ingest(partialText: "first pass words", state: .preview)
        #expect(center.text == "first pass words")
        center.ingest(partialText: "first pass words are", state: .locked)
        #expect(center.text == "first pass words are")
        // Next preview over the uncommitted window composes after the lock.
        center.ingest(partialText: "are stable now", state: .preview)
        #expect(center.text == "first pass words are stable now")
        center.endTakeNow()
    }

    @Test("a repeated identical lock is not appended twice")
    func repeatedLockNoDuplicate() {
        let center = LiveTranscriptCenter()
        center.beginTake()
        center.ingest(partialText: "stable text", state: .locked)
        center.ingest(partialText: "stable text", state: .locked)
        #expect(center.text == "stable text")
        center.endTakeNow()
    }

    @Test("final replaces everything")
    func finalReplaces() {
        let center = LiveTranscriptCenter()
        center.beginTake()
        center.ingest(partialText: "partial view", state: .preview)
        center.ingest(partialText: "the final transcript", state: .final)
        #expect(center.text == "the final transcript")
        center.endTakeNow()
    }

    @Test("beginTake clears immediately — instant re-record never shows stale text")
    func beginTakeClears() async throws {
        let center = LiveTranscriptCenter()
        center.beginTake()
        center.ingest(partialText: "old take text", state: .preview)
        #expect(center.isActive)
        center.beginTake()
        #expect(center.text == "")
        #expect(!center.isActive)
        center.endTakeNow()
    }

    @Test("a pending delayed end is invalidated by new-take activity")
    func delayedEndInvalidation() async throws {
        let center = LiveTranscriptCenter()
        center.beginTake()
        center.ingest(partialText: "take one", state: .preview)
        center.endTake(after: 0.05)
        // Next take begins inside the delay window and starts ingesting.
        center.beginTake()
        try await Task.sleep(for: .seconds(0.12))
        center.ingest(partialText: "take two words", state: .preview)
        #expect(center.text == "take two words")
        #expect(center.isActive)
        center.endTakeNow()
    }

    @Test("an earlier take's terminal and cancel cannot end the take that replaced it")
    func earlierTakeCannotEndTheCurrentCaption() {
        let center = LiveTranscriptCenter()
        let first = UUID()
        let second = UUID()
        center.beginTake(id: first)
        center.ingest(partialText: "first words", state: .preview)
        center.beginTake(id: second)
        center.ingest(partialText: "second words", state: .preview)

        center.finish(first, linger: false)
        center.finish(first, linger: true)
        center.cancel(first)

        #expect(center.text == "second words")
        #expect(center.isActive)
        center.ingest(partialText: "second words continue", state: .preview)
        #expect(center.text == "second words continue")
        center.endTakeNow()
    }

    @Test("a cancelled earlier take does not mute the take that replaced it")
    func earlierCancelKeepsTheNextTakeIngesting() {
        let center = LiveTranscriptCenter()
        let first = UUID()
        center.beginTake(id: first)
        center.cancel(first)
        let second = UUID()
        center.beginTake(id: second)
        center.ingest(partialText: "second words", state: .preview)

        #expect(center.text == "second words")
        center.cancel(first)
        #expect(center.text == "second words")
        center.endTakeNow()
    }

    @Test(
        "an earlier lingering caption never clears the next take, which clears after its own linger",
        .timeLimit(.minutes(1)))
    func lingeringClearDoesNotReachTheNextTake() async throws {
        let center = LiveTranscriptCenter()
        let first = UUID()
        let second = UUID()
        center.beginTake(id: first)
        center.ingest(partialText: "first words", state: .final)
        center.finish(first, linger: true)
        center.beginTake(id: second)
        center.ingest(partialText: "second words", state: .preview)

        try await Task.sleep(for: .seconds(1.5))
        center.finish(second, linger: true)
        try await Task.sleep(for: .seconds(0.8))
        #expect(center.text == "second words")
        #expect(center.isActive)

        try await Task.sleep(for: .seconds(1.7))
        #expect(center.text == "")
        #expect(center.isActive == false)
    }
}

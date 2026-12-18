import Foundation
import Observation
import VikyEngineCore

/// Joins streaming STT fragments into one display string. Pure and side-effect-free so the
/// join/dedupe contract is unit-testable in isolation from the event pump.
///
/// Engine previews are cumulative for the turn, so a preview carrying the committed prefix replaces
/// it outright. The bounded overlap fallback remains for providers whose window trails the lock
/// frontier and repeats a committed suffix. Mirrors VoiceInk's `StreamingTranscriptionService` join
/// plus a boundary-overlap trim.
enum LiveTranscriptComposer {
    private static let maximumOverlapCharacters = 64
    private static let minimumOverlapCharacters = 3

    static func compose(committed: String, preview: String?) -> String {
        let committed = committed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let preview = preview?.trimmingCharacters(in: .whitespacesAndNewlines),
            !preview.isEmpty
        else { return committed }
        guard !committed.isEmpty else { return preview }
        // Cumulative provider: the preview supersedes rather than appends.
        if preview.hasPrefix(committed) { return preview }

        // The fallback is for a provider whose window does not carry the committed prefix. Lower
        // once and find the longest suffix/prefix match with KMP, rather than rebuilding two
        // Substrings for every candidate. The cap bounds the main-actor work to one sentence-sized
        // window, and word boundaries keep a one-character suffix from deleting the start of a word.
        let committedLower = Array(committed.lowercased())
        let previewLower = Array(preview.lowercased())
        let pattern = Array(previewLower.prefix(maximumOverlapCharacters))
        let scanned = committedLower.suffix(maximumOverlapCharacters)
        let failure = prefixTable(for: pattern)
        var matched = 0
        for character in scanned {
            while matched > 0 && (matched == pattern.count || pattern[matched] != character) {
                matched = failure[matched - 1]
            }
            if matched < pattern.count, pattern[matched] == character { matched += 1 }
        }

        var overlap = matched
        while overlap >= minimumOverlapCharacters {
            let committedStart = committedLower.count - overlap
            if isWordBoundary(committedLower, at: committedStart),
                isWordBoundary(previewLower, at: overlap)
            {
                break
            }
            overlap = failure[overlap - 1]
        }
        if overlap < minimumOverlapCharacters { overlap = 0 }
        let fresh = preview.dropFirst(overlap)
        let trimmed = fresh.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return committed }
        return committed + " " + trimmed
    }

    private static func prefixTable(for pattern: [Character]) -> [Int] {
        guard !pattern.isEmpty else { return [] }
        var table = Array(repeating: 0, count: pattern.count)
        var prefixLength = 0
        for index in 1..<pattern.count {
            while prefixLength > 0 && pattern[index] != pattern[prefixLength] {
                prefixLength = table[prefixLength - 1]
            }
            if pattern[index] == pattern[prefixLength] { prefixLength += 1 }
            table[index] = prefixLength
        }
        return table
    }

    private static func isWordBoundary(_ text: [Character], at index: Int) -> Bool {
        guard index > 0, index < text.count else { return true }
        return !isWordCharacter(text[index - 1]) || !isWordCharacter(text[index])
    }

    private static func isWordCharacter(_ character: Character) -> Bool {
        character.unicodeScalars.contains {
            $0.properties.isAlphabetic || $0.properties.numericType != nil
        }
    }
}

/// The widget's live partial transcript for the take in flight. Fed by `AppState`'s
/// `.sttPartial` events; read by `StatusWidgetContent` through SwiftUI observation so per-second
/// text updates never touch the widget's render identity or panel measurement.
@MainActor
@Observable
final class LiveTranscriptCenter {
    static let shared = LiveTranscriptCenter()

    /// The composed display text for the current take. Empty when idle.
    private(set) var text = ""
    /// True while there is displayable text — the widget tracks this, never `text`, so a ~1 Hz
    /// partial tick doesn't fire a full render per update.
    private(set) var isActive = false

    private(set) var isSettled = false
    private(set) var generation = 0
    private var takeID: UUID?
    private var cancelled = false
    /// Locked (stable) prefixes accumulated so far this take.
    private var committed = ""

    /// Starts a fresh take: drops any pending end-of-display clear and empties the display. Called
    /// from capture start — instant stop-and-rerecord must never show the previous take's text.
    func beginTake(id: UUID? = nil) {
        takeID = id
        cancelled = false
        generation += 1
        committed = ""
        text = ""
        isActive = false
        isSettled = false
    }

    /// Folds one engine partial into the display. `.locked` text is a stable prefix and moves into
    /// the committed buffer; `.preview` composes on top; `.final` replaces everything.
    func ingest(partialText: String, state: STTResultState) {
        guard !cancelled else { return }
        let trimmed = partialText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        switch state {
        case .preview:
            text = LiveTranscriptComposer.compose(committed: committed, preview: trimmed)
        case .locked:
            // A locked fragment is a stable prefix of the utterance; append it once.
            if !committed.hasSuffix(trimmed) {
                committed = LiveTranscriptComposer.compose(committed: committed, preview: trimmed)
            }
            text = committed
        case .final:
            committed = trimmed
            text = trimmed
            isSettled = true
        }
        isActive = true
    }

    /// Takes the display down for this take. `after` delays the clear so the user can finish
    /// reading, but any `ingest`/`beginTake` in the meantime (next take started) invalidates it.
    func endTake(after seconds: Double) {
        let token = generation
        if isActive { isSettled = true }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, self.generation == token else { return }
            self.text = ""
            self.isActive = false
        }
    }

    func cancel(_ id: UUID) {
        guard takeID == id else { return }
        endTakeNow()
        cancelled = true
    }

    func finish(_ id: UUID, linger: Bool) {
        guard takeID == id, !cancelled else { return }
        if linger { endTake(after: 2) } else { endTakeNow() }
    }

    /// Immediate teardown — cancel/error dispositions have nothing worth re-reading.
    func endTakeNow() {
        generation += 1
        committed = ""
        text = ""
        isActive = false
        isSettled = false
    }
}

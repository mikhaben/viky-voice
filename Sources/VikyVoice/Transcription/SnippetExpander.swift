import Foundation

/// Deterministic trigger → expansion replacement, applied in `AppState` right after
/// `TranscriptionOutputFilter` and before any transformation. Matching is literal and
/// case-insensitive, guarded by word boundaries on both ends (any non-letter, non-number
/// character, or a string edge), longest trigger first; expansion text is inserted verbatim
/// and never re-scanned for further triggers.
enum SnippetExpander {
    static func expand(_ text: String, snippets: [Snippet]) -> (text: String, fired: [String]) {
        let source = text.precomposedStringWithCanonicalMapping  // NFC, matching NFC-normalized triggers
        let pairs: [(trigger: String, expansion: String)] =
            snippets
            .filter(\.isEnabled)
            .flatMap { snippet in
                snippet.triggers
                    .map {
                        $0.trimmingCharacters(in: .whitespacesAndNewlines)
                            .precomposedStringWithCanonicalMapping
                    }
                    .filter { !$0.isEmpty }
                    .map { ($0, snippet.expansion) }
            }
            .sorted { $0.trigger.count > $1.trigger.count }
        guard !pairs.isEmpty else { return (text, []) }

        var claims: [(range: Range<String.Index>, expansion: String)] = []
        for (trigger, expansion) in pairs {
            var searchStart = source.startIndex
            while searchStart < source.endIndex,
                let match = source.range(
                    of: trigger, options: [.caseInsensitive], range: searchStart..<source.endIndex)
            {
                // Resume one character past the match *start*, not its end — skipping the whole
                // match after a failed boundary check could jump over a later valid occurrence.
                searchStart = source.index(after: match.lowerBound)
                guard isBoundary(before: match.lowerBound, in: source),
                    isBoundary(after: match.upperBound, in: source),
                    !claims.contains(where: { $0.range.overlaps(match) })
                else { continue }
                claims.append((match, expansion))
            }
        }
        guard !claims.isEmpty else { return (text, []) }

        claims.sort { $0.range.lowerBound < $1.range.lowerBound }
        var result = ""
        var cursor = source.startIndex
        var fired: [String] = []
        for claim in claims {
            result += source[cursor..<claim.range.lowerBound]
            result += claim.expansion
            if !fired.contains(claim.expansion) { fired.append(claim.expansion) }
            cursor = claim.range.upperBound
        }
        result += source[cursor...]
        return (result, fired)
    }

    private static func isBoundary(before index: String.Index, in text: String) -> Bool {
        guard index > text.startIndex else { return true }
        let previous = text[text.index(before: index)]
        return !previous.isLetter && !previous.isNumber
    }

    private static func isBoundary(after index: String.Index, in text: String) -> Bool {
        guard index < text.endIndex else { return true }
        let next = text[index]
        return !next.isLetter && !next.isNumber
    }
}

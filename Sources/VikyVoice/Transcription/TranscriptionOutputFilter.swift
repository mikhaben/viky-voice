import Foundation
import VikyEngineAppleSTT

/// Post-transcription cleanup pass, applied in `AppState` right after a transcript arrives and
/// before any transformation or delivery. Strips the non-speech annotation artifacts Whisper-family
/// models sometimes emit instead of silence (`[Music]`, `{inaudible}`, `<noise>…</noise>`) and,
/// optionally, filler words. A long take's gap markers (`[untranscribed 10:00–20:00]`) are the one
/// bracketed span kept: they mark audio no part transcribed. Parenthesized spans are handled separately from the other bracket
/// shapes: real dictation legitimately contains parentheses, so one is only removed when its
/// entire contents — not just part of it — match a known annotation term.
enum TranscriptionOutputFilter {
    /// Words/phrases models substitute for non-speech audio when inside parentheses. Checked
    /// against a parenthesized span's *whole*, trimmed, lowercased contents — never used to
    /// strip parentheses containing anything else, which is why this isn't just "remove all
    /// parens".
    private static let annotationVocabulary: Set<String> = [
        "music", "inaudible", "applause", "laughter", "laughing", "silence", "silent", "noise",
        "background noise", "static",
        "музыка", "неразборчиво", "аплодисменты", "смех", "тишина", "шум", "молчание",
        "музика", "нерозбірливо", "оплески", "сміх", "тиша", "шум", "мовчання",
    ]

    /// Filler words removed only when `SettingsKeys.removeFillerWords` is on. Matched whole-word,
    /// case-insensitively, punctuation-stripped — not a substring scan, so it won't touch "hum" in
    /// "human" or "но" inside a longer word.
    private static let fillerWords: Set<String> = [
        "um", "umm", "uh", "uhh", "erm", "huh",
        "эм", "ээ", "эээ", "ну", "нуу", "типа", "короче",
        "еее", "нну", "тіпа",
    ]

    /// Sentence terminators used to find the last sentence of a transcript. Local by design — the
    /// engine's own ender set is internal to `VikyEngineCore`.
    private static let enders: Set<Character> = [".", "!", "?", "…", "。", "！", "？"]

    /// Closing phrases Whisper-family models hallucinate over trailing silence, learned from the
    /// subtitle corpora they were trained on. Matched as a whole normalized sentence, never as a
    /// substring: "Thank you for watching the presentation." is real dictation.
    private static let hallucinatedTails: Set<String> = Set(
        [
            "thank you for watching", "thanks for watching", "thank you for listening",
            "subtitles by the amara.org community", "subscribe to the channel",
            "please subscribe to my channel",
            "продолжение следует", "субтитры сделал dimatorzok", "субтитры создавал dimatorzok",
            "редактор субтитров а.семкин корректор а.егорова",
            "дякую за перегляд", "підпишіться на канал",
        ].map(Self.normalize))

    /// Lowercased, with every run of non-alphanumerics collapsed to one space and the ends trimmed,
    /// so punctuation and spacing differences between two spellings of the same phrase compare equal.
    private static func normalize(_ text: String) -> String {
        var result = ""
        var pendingSpace = false
        for character in text.lowercased() {
            guard character.isLetter || character.isNumber else {
                pendingSpace = true
                continue
            }
            if pendingSpace, !result.isEmpty { result.append(" ") }
            pendingSpace = false
            result.append(character)
        }
        return result
    }

    /// Drops trailing sentences that are nothing but a known hallucinated outro. Bounded at three
    /// passes (models sometimes emit two or three in a row) and never returns an empty transcript:
    /// `AppState` discards a take whose transcript is empty, along with its audio, so a dictation
    /// that really is only "Thanks for watching." is kept intact.
    private static func stripHallucinatedTail(_ text: String) -> String {
        var current = text
        for _ in 0..<3 {
            var body = Substring(current)
            while let last = body.last, last.isWhitespace || enders.contains(last) {
                body = body.dropLast()
            }
            if body.isEmpty { return current }
            let cutIndex =
                body.lastIndex(where: { enders.contains($0) }).map { body.index(after: $0) }
                ?? body.startIndex
            guard hallucinatedTails.contains(normalize(String(body[cutIndex...]))) else {
                return current
            }
            var candidate = body[..<cutIndex]
            while let last = candidate.last, last.isWhitespace { candidate = candidate.dropLast() }
            if candidate.isEmpty { return current }
            current = String(candidate)
        }
        return current
    }

    static func filter(_ text: String, removeFillerWords: Bool) -> String {
        var result = text
        result = result.replacing(/\[[^\[\]]*\]/) { match in
            STTSegmentation.isGapMarker(match.output) ? String(match.output) : ""
        }
        result = result.replacing(/\{[^{}]*\}/, with: "")
        result = result.replacing(/<([a-zA-Z0-9_]+)>[^<>]*<\/\1>/, with: "")
        result = result.replacing(/<\/?[a-zA-Z0-9_]+\s*\/?>/, with: "")
        result = stripAnnotationParens(result)
        // `stripAnnotationParens` only strips the innermost pair of a doubly-nested annotation
        // (e.g. "((music))" → "()"), leaving an empty shell behind — drop it here.
        result = result.replacing(/\(\s*\)/, with: "")
        result = stripHallucinatedTail(result)
        if removeFillerWords { result = stripFillerWords(result) }
        result = result.replacing(/[ \t]{2,}/, with: " ")
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func stripAnnotationParens(_ text: String) -> String {
        var result = ""
        var remainder = Substring(text)
        while let match = remainder.firstMatch(of: /\([^()]*\)/) {
            result += remainder[remainder.startIndex..<match.range.lowerBound]
            let inner = remainder[match.range].dropFirst().dropLast()
                .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !annotationVocabulary.contains(inner) {
                result += remainder[match.range]
            }
            remainder = remainder[match.range.upperBound...]
        }
        result += remainder
        return result
    }

    private static func stripFillerWords(_ text: String) -> String {
        // Per line, so a multi-line transcript with no fillers on a given line keeps its newlines
        // instead of being flattened into one line by the join below.
        text.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            line.split(whereSeparator: \.isWhitespace)
                .filter { word in
                    let normalized = word.trimmingCharacters(in: .punctuationCharacters).lowercased()
                    return !fillerWords.contains(normalized)
                }
                .joined(separator: " ")
        }.joined(separator: "\n")
    }
}

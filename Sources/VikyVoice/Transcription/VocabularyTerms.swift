import Foundation

/// Parses the one free-text vocabulary setting into the terms used by STT and transformation code.
enum VocabularyTerms {
    static func parse(_ vocabulary: String) -> [String] {
        vocabulary
            .split(whereSeparator: { $0 == "," || $0.isNewline })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}

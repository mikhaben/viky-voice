import Foundation

struct TranscriptEdit: Equatable {
    let range: NSRange
    let replacement: String
    let correctedLength: Int

    var delta: Int { (replacement as NSString).length - range.length }
    var replacementLength: Int { (replacement as NSString).length }

    static func between(_ old: String, _ new: String) -> TranscriptEdit? {
        guard old != new else { return nil }
        let before = old as NSString
        let after = new as NSString
        let shared = min(before.length, after.length)
        var prefix = 0
        while prefix < shared, before.character(at: prefix) == after.character(at: prefix) { prefix += 1 }
        if !endsWord(in: before, at: prefix) || !endsWord(in: after, at: prefix) {
            prefix = wordStart(in: after, at: prefix)
        }
        var suffix = 0
        while suffix < shared - prefix,
            before.character(at: before.length - suffix - 1) == after.character(at: after.length - suffix - 1)
        { suffix += 1 }
        while suffix > 0, !isSpace(after.character(at: after.length - suffix)) { suffix -= 1 }
        let removed = NSRange(location: prefix, length: before.length - prefix - suffix)
        let added = NSRange(location: prefix, length: after.length - prefix - suffix)
        let replacement = after.substring(with: added)
        return TranscriptEdit(
            range: removed, replacement: replacement,
            correctedLength: correctedLength(removed: before.substring(with: removed), replacement: replacement))
    }

    static func words(in text: NSString, range: NSRange) -> [NSRange] {
        var words: [NSRange] = []
        var start: Int?
        for index in range.location..<NSMaxRange(range) {
            if isSpace(text.character(at: index)) {
                if let first = start { words.append(NSRange(location: first, length: index - first)) }
                start = nil
            } else if start == nil {
                start = index
            }
        }
        if let first = start { words.append(NSRange(location: first, length: NSMaxRange(range) - first)) }
        return words
    }

    static func start(ofLastWords count: Int, in text: NSString) -> Int {
        var index = text.length
        var remaining = count
        while index > 0, remaining > 0 {
            while index > 0, isSpace(text.character(at: index - 1)) { index -= 1 }
            while index > 0, !isSpace(text.character(at: index - 1)) { index -= 1 }
            remaining -= 1
        }
        return index
    }

    private static func correctedLength(removed: String, replacement: String) -> Int {
        guard !removed.isEmpty, !replacement.hasPrefix(removed) else { return 0 }
        let text = replacement as NSString
        let removedWords = words(
            in: removed as NSString, range: NSRange(location: 0, length: (removed as NSString).length))
        let newWords = words(in: text, range: NSRange(location: 0, length: text.length))
        return newWords.prefix(removedWords.count).last.map(NSMaxRange) ?? 0
    }

    private static func endsWord(in text: NSString, at index: Int) -> Bool {
        index == text.length || isSpace(text.character(at: index))
    }

    private static func wordStart(in text: NSString, at index: Int) -> Int {
        var index = min(index, text.length)
        while index > 0, !isSpace(text.character(at: index - 1)) { index -= 1 }
        return index
    }

    private static func isSpace(_ character: unichar) -> Bool {
        character == 32 || character == 10 || character == 9 || character == 0xA0
    }
}

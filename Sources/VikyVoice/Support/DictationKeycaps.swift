import KeyboardShortcuts

@MainActor
enum DictationKeycaps {
    private static let modifiers: Set<Character> = ["⌃", "⌥", "⇧", "⌘", "⇪"]

    static func current() -> [String] {
        guard let shortcut = KeyboardShortcuts.getShortcut(for: .dictate) else { return ["⌃", "⌥", "Space"] }
        return caps(in: KeyDisplay.label(for: shortcut))
    }

    static func caps(in label: String) -> [String] {
        let prefix = label.prefix { modifiers.contains($0) }
        let key = label.dropFirst(prefix.count)
        return prefix.map(String.init) + (key.isEmpty ? [] : [String(key)])
    }
}

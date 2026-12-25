import Carbon.HIToolbox
import KeyboardShortcuts
import Testing

@testable import VikyVoice

struct KeyDisplayTests {
    @MainActor
    @Test("named key with no modifiers renders its friendly name")
    func namedKeyNoModifiers() {
        let shortcut = KeyboardShortcuts.Shortcut(carbonKeyCode: kVK_PageUp, carbonModifiers: 0)
        #expect(KeyDisplay.label(for: shortcut) == "Page Up")
    }

    @MainActor
    @Test("named key with modifiers prefixes glyphs in ⌃⌥⇧⌘ order")
    func namedKeyWithModifiers() {
        let shortcut = KeyboardShortcuts.Shortcut(
            carbonKeyCode: kVK_PageUp, carbonModifiers: controlKey | optionKey)
        #expect(KeyDisplay.label(for: shortcut) == "⌃⌥Page Up")
    }

    @MainActor
    @Test("Home renders its friendly name")
    func homeKey() {
        let shortcut = KeyboardShortcuts.Shortcut(carbonKeyCode: kVK_Home, carbonModifiers: 0)
        #expect(KeyDisplay.label(for: shortcut) == "Home")
    }

    @MainActor
    @Test("a character key falls back to the library's own rendering")
    func characterKeyFallsBackToLibrary() {
        let shortcut = KeyboardShortcuts.Shortcut(carbonKeyCode: kVK_ANSI_A, carbonModifiers: 0)
        #expect(KeyDisplay.label(for: shortcut) == "\(shortcut)")
    }
}

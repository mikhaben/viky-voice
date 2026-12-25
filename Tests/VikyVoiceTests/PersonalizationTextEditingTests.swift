import AppKit
import SwiftUI
import Testing

@testable import VikyVoice

@MainActor
@Suite(
    .enabled(if: ProcessInfo.processInfo.environment["VIKY_INPUT_FIX_UI"] == "1"),
    .serialized, .timeLimit(.minutes(1)))
struct PersonalizationTextEditingTests {
    private func spin() { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    private func pump() async {
        for _ in 0..<25 {
            spin()
            await Task.yield()
        }
    }
    private func editors(_ view: NSView) -> [NSTextView] {
        (view as? NSTextView).map { [$0] } ?? view.subviews.flatMap { editors($0) }
    }

    @Test(arguments: ["vocabulary", "aboutYou"])
    func middleInsertionPreservesNativeCursorAndSavedText(field: String) async throws {
        TestDataRoot.activate()
        let suite = "personalization-native-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let original = field == "vocabulary" ? "Alpha Beta\nGamma" : "About Beta\nGamma"
        SharedVocabulary.write(field == "vocabulary" ? original : "Vocabulary fixture", in: defaults)
        defaults.set(field == "aboutYou" ? original : "About fixture", forKey: SettingsKeys.sttContextPrompt)
        NSApplication.shared.setActivationPolicy(.accessory)
        let host = NSHostingView(
            rootView: PersonalizationSettingsView(defaults: defaults)
                .padding(18).frame(width: 680, height: 650, alignment: .top))
        let window = NSWindow(
            contentRect: NSRect(x: 60, y: 60, width: 680, height: 650),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontImperceptibly()
        window.makeKey()
        defer { window.close() }
        await pump()
        let editor = try #require(editors(host).first { $0.string == original })
        #expect(window.makeFirstResponder(editor))
        let range = NSRange(location: 6, length: 0)
        editor.setSelectedRange(range)
        editor.insertText("X", replacementRange: range)
        let immediateRange = editor.selectedRange()
        let immediateText = editor.string
        await pump()
        let current = try #require(editors(host).first { $0 === editor })
        let expected = (original as NSString).replacingCharacters(in: range, with: "X")
        let saved =
            field == "vocabulary"
            ? SharedVocabulary.read(in: defaults)
            : defaults.string(forKey: SettingsKeys.sttContextPrompt)
        print(
            "native-edit field=\(field) immediateSelection=\(immediateRange) settledSelection=\(current.selectedRange()) immediateText=\(String(reflecting: immediateText)) settledText=\(String(reflecting: current.string)) saved=\(String(reflecting: saved))"
        )
        #expect(current.string == expected)
        #expect(current.selectedRange() == NSRange(location: 7, length: 0))
        #expect(saved == expected)
    }

    @Test(arguments: ["vocabulary", "aboutYou"])
    func nativeEditingRetainsUnicodeUndoCompositionAndExternalChanges(field: String) async throws {
        TestDataRoot.activate()
        let suite = "personalization-neighbors-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let original = "Alpha 😀 Beta\nCafe\u{301}"
        func saved() -> String? {
            field == "vocabulary"
                ? SharedVocabulary.read(in: defaults) : defaults.string(forKey: SettingsKeys.sttContextPrompt)
        }
        SharedVocabulary.write(field == "vocabulary" ? original : "Vocabulary fixture", in: defaults)
        defaults.set(field == "aboutYou" ? original : "About fixture", forKey: SettingsKeys.sttContextPrompt)
        NSApplication.shared.setActivationPolicy(.accessory)
        let host = NSHostingView(
            rootView: PersonalizationSettingsView(defaults: defaults)
                .padding(18).frame(width: 680, height: 650, alignment: .top))
        let window = NSWindow(
            contentRect: NSRect(x: 60, y: 60, width: 680, height: 650),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontImperceptibly()
        window.makeKey()
        defer { window.close() }
        await pump()
        let editor = try #require(editors(host).first { $0.string == original })
        #expect(window.makeFirstResponder(editor))
        let beta = (original as NSString).range(of: "Beta")
        let insertion = NSRange(location: beta.location + 2, length: 0)
        editor.setSelectedRange(insertion)
        editor.insertText("Ω", replacementRange: insertion)
        await pump()
        #expect(editor.string == (original as NSString).replacingCharacters(in: insertion, with: "Ω"))
        #expect(editor.selectedRange() == NSRange(location: insertion.location + 1, length: 0))
        editor.deleteBackward(nil)
        await pump()
        #expect(Array(editor.string.utf16) == Array(original.utf16))
        #expect(editor.selectedRange() == insertion)

        editor.breakUndoCoalescing()
        editor.setSelectedRange(beta)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("input-fixture-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("Delta\n東京", forType: .string)
        #expect(editor.readSelection(from: pasteboard, type: .string))
        await pump()
        let pasted = (original as NSString).replacingCharacters(in: beta, with: "Delta\n東京")
        #expect(editor.string == pasted)
        #expect(
            editor.selectedRange() == NSRange(location: beta.location + ("Delta\n東京" as NSString).length, length: 0))
        let undo = try #require(editor.undoManager)
        #expect(undo.canUndo)
        #expect(window.tryToPerform(NSSelectorFromString("undo:"), with: nil))
        await pump()
        print("native-undo field=\(field) selectionAfterUndo=\(editor.selectedRange())")
        #expect(Array(editor.string.utf16) == Array(original.utf16))
        #expect(editor.selectedRange() == beta)
        #expect(saved() == original)
        #expect(window.tryToPerform(NSSelectorFromString("redo:"), with: nil))
        await pump()
        #expect(editor.string == pasted)
        #expect(saved() == pasted)
        #expect(window.tryToPerform(NSSelectorFromString("undo:"), with: nil))
        await pump()
        #expect(Array(editor.string.utf16) == Array(original.utf16))
        #expect(saved() == original)

        editor.setSelectedRange(beta)
        editor.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: beta)
        await pump()
        #expect(editor.hasMarkedText())
        #expect(editor.markedRange() == NSRange(location: beta.location, length: 1))
        #expect(editor.selectedRange() == NSRange(location: beta.location + 1, length: 0))
        editor.insertText("日本", replacementRange: NSRange(location: NSNotFound, length: 0))
        await pump()
        let composed = (original as NSString).replacingCharacters(in: beta, with: "日本")
        #expect(editor.hasMarkedText() == false)
        #expect(Array(editor.string.utf16) == Array(composed.utf16))
        #expect(editor.selectedRange() == NSRange(location: beta.location + 2, length: 0))
        #expect(saved() == composed)
        if field == "vocabulary" {
            #expect(SettingsSnapshot.current(defaults: defaults, activeTransformation: nil).vocabulary == composed)
            #expect(
                MeetingEngineFactory.snapshot(provider: .localParakeet, defaults: defaults).vocabulary == [
                    "Alpha 😀 日本", "Cafe\u{301}",
                ])
        }
        #expect(window.makeFirstResponder(nil))
        let external = "External\nTerms"
        if field == "vocabulary" {
            SharedVocabulary.write(external, in: defaults)
        } else {
            defaults.set(external, forKey: SettingsKeys.sttContextPrompt)
        }
        await pump()
        #expect(editors(host).contains { $0.string == external })
    }

    @Test(arguments: [false, true])
    func appKitTextKit2UndoSkipsTextDidChange(textKit2: Bool) async throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        let original = "Alpha Beta\nGamma"
        let changes = TextDidChangeRecorder()
        let editor = NSTextView(usingTextLayoutManager: textKit2)
        editor.frame = NSRect(x: 0, y: 0, width: 300, height: 200)
        editor.string = original
        editor.allowsUndo = true
        editor.delegate = changes
        let window = NSWindow(
            contentRect: NSRect(x: 60, y: 60, width: 300, height: 200),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = editor
        window.orderFrontImperceptibly()
        window.makeKey()
        defer { window.close() }
        #expect(window.makeFirstResponder(editor))
        editor.setSelectedRange((original as NSString).range(of: "Beta"))
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("textkit-undo-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("Delta", forType: .string)
        #expect(editor.readSelection(from: pasteboard, type: .string))
        await pump()
        #expect(changes.last == "Alpha Delta\nGamma")
        #expect(window.tryToPerform(NSSelectorFromString("undo:"), with: nil))
        await pump()
        #expect(editor.string == original)
        #expect(changes.last == (textKit2 ? "Alpha Delta\nGamma" : original))
    }

    @Test func plainTextEditorMatchesTextEditorTextLayout() async throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        let host = NSHostingView(
            rootView: VStack {
                TextEditor(text: .constant("Swift")).font(.system(size: PlainTextEditor.fontSize))
                PlainTextEditor(text: .constant("Plain"))
            }.frame(width: 300, height: 300))
        let window = NSWindow(
            contentRect: NSRect(x: 60, y: 60, width: 300, height: 300),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontImperceptibly()
        window.makeKey()
        defer { window.close() }
        await pump()
        let swiftUI = try #require(editors(host).first { $0.string == "Swift" })
        let plain = try #require(editors(host).first { $0.string == "Plain" })
        print(
            "text-layout swiftUI inset=\(swiftUI.textContainerInset) padding=\(swiftUI.textContainer?.lineFragmentPadding ?? -1) font=\(String(describing: swiftUI.font)) plain inset=\(plain.textContainerInset) padding=\(plain.textContainer?.lineFragmentPadding ?? -1) font=\(String(describing: plain.font))"
        )
        #expect(plain.textLayoutManager == nil)
        #expect(plain.textContainerInset == swiftUI.textContainerInset)
        #expect(plain.textContainer?.lineFragmentPadding == swiftUI.textContainer?.lineFragmentPadding)
        #expect(plain.font?.pointSize == swiftUI.font?.pointSize)
    }
}

@MainActor
private final class TextDidChangeRecorder: NSObject, NSTextViewDelegate {
    private(set) var last: String?
    func textDidChange(_ notification: Notification) { last = (notification.object as? NSTextView)?.string }
}

struct PlainTextEditorAdoptionTests {
    private func usesSwiftUITextEditor(_ source: String) -> Bool {
        source.replacingOccurrences(of: "PlainTextEditor(", with: "").contains("TextEditor(")
    }

    @Test func detectorFlagsSwiftUITextEditorOnly() {
        #expect(usesSwiftUITextEditor("TextEditor(text: $vocabulary)"))
        #expect(usesSwiftUITextEditor("PlainTextEditor(text: $a) TextEditor(text: $b)"))
        #expect(!usesSwiftUITextEditor("PlainTextEditor(text: $vocabulary)"))
    }

    @Test func sourcesUseUndoSafePlainTextEditor() throws {
        let sources = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Sources").standardized
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        let swiftFiles = files.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        #expect(swiftFiles.contains { $0.lastPathComponent == "PlainTextEditor.swift" })
        let offenders = try swiftFiles.filter { try usesSwiftUITextEditor(String(contentsOf: $0, encoding: .utf8)) }
            .map(\.lastPathComponent)
        #expect(
            offenders.isEmpty,
            "SwiftUI TextEditor is TextKit 2 and its undo/redo never reaches the binding (appKitTextKit2UndoSkipsTextDidChange); use PlainTextEditor in \(offenders)"
        )
    }
}

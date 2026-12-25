import Foundation
import Testing

@testable import VikyVoice

@MainActor
@Suite("Snippet model & trigger conflicts")
struct SnippetStoreTests {
    @Test("Snippet survives a JSON encode→decode round trip with every field intact")
    func snippetRoundTrip() throws {
        let original = Snippet(
            id: UUID(),
            triggers: ["my email", "email address"],
            expansion: "you@example.com",
            isEnabled: false,
            dateAdded: Date(timeIntervalSince1970: 1_700_000_000))
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(Snippet.self, from: data)
        #expect(decoded.id == original.id)
        #expect(decoded.triggers == original.triggers)
        #expect(decoded.expansion == original.expansion)
        #expect(decoded.isEnabled == original.isEnabled)
        #expect(decoded.dateAdded == original.dateAdded)
    }

    private var existing: [Snippet] {
        [
            Snippet(triggers: ["my email", "email address"], expansion: "you@example.com"),
            Snippet(triggers: ["signature"], expansion: "Best, X"),
        ]
    }

    @Test("a token colliding case-insensitively with an existing trigger is flagged")
    func caseInsensitiveConflict() {
        #expect(Store.snippetTriggerConflicts(["My Email"], in: existing) == ["My Email"])
    }

    @Test("the snippet named by `excluding` is not compared against itself")
    func excludingSkipsSelf() {
        let snippets = existing
        let target = snippets[0]
        #expect(Store.snippetTriggerConflicts(["my email"], in: snippets, excluding: target.id).isEmpty)
    }

    @Test("triggers that match nothing produce no conflicts")
    func nonCollidingSetPasses() {
        #expect(Store.snippetTriggerConflicts(["brand new", "another one"], in: existing).isEmpty)
    }

    @Test("a non-Latin-script trigger differing only in case is flagged")
    func nonLatinCaseConflict() {
        let cyrillic = [Snippet(triggers: ["пароль"], expansion: "hunter2")]
        #expect(Store.snippetTriggerConflicts(["ПАРОЛЬ"], in: cyrillic) == ["ПАРОЛЬ"])
    }
}

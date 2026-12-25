import Testing

@testable import VikyVoice

@Suite("SnippetExpander")
struct SnippetExpanderTests {
    private func snippet(_ triggers: [String], _ expansion: String, enabled: Bool = true) -> Snippet {
        Snippet(triggers: triggers, expansion: expansion, isEnabled: enabled)
    }

    @Test("a whole phrase matches case-insensitively mid-sentence")
    func caseInsensitiveMidSentence() {
        let result = SnippetExpander.expand(
            "Contact My Email please", snippets: [snippet(["my email"], "you@example.com")])
        #expect(result.text == "Contact you@example.com please")
        #expect(result.fired == ["you@example.com"])
    }

    @Test("a trigger matches at the string start and at the string end")
    func matchesAtEdges() {
        let s = [snippet(["my email"], "E")]
        #expect(SnippetExpander.expand("my email is listed", snippets: s).text == "E is listed")
        #expect(SnippetExpander.expand("reach me at my email", snippets: s).text == "reach me at E")
    }

    @Test("punctuation adjacent to a trigger counts as a boundary")
    func punctuationBoundaries() {
        let s = [snippet(["sig"], "X")]
        #expect(SnippetExpander.expand("(sig)", snippets: s).text == "(X)")
        #expect(SnippetExpander.expand("end sig.", snippets: s).text == "end X.")
        #expect(SnippetExpander.expand("sig, more", snippets: s).text == "X, more")
    }

    @Test("a trigger that is a prefix of a longer word does not fire")
    func noPartialWordFiring() {
        let s = [snippet(["cat"], "DOG")]
        let prefix = SnippetExpander.expand("category", snippets: s)
        #expect(prefix.text == "category")
        #expect(prefix.fired.isEmpty)
        #expect(SnippetExpander.expand("the cat sat", snippets: s).text == "the DOG sat")
    }

    @Test("in a non-Latin script a preceding letter blocks the match")
    func nonLatinBoundary() {
        let s = [snippet(["кіт"], "X")]
        let blocked = SnippetExpander.expand("мкіт", snippets: s)
        #expect(blocked.text == "мкіт")
        #expect(blocked.fired.isEmpty)
        #expect(SnippetExpander.expand("мій кіт", snippets: s).text == "мій X")
    }

    @Test("the longest trigger wins when a shorter trigger is a substring of it")
    func longestTriggerWins() {
        let s = [snippet(["new"], "N"), snippet(["new york"], "NYC")]
        let result = SnippetExpander.expand("I love new york city", snippets: s)
        #expect(result.text == "I love NYC city")
        #expect(result.fired == ["NYC"])
    }

    @Test("every occurrence of a trigger is replaced")
    func allOccurrencesReplaced() {
        let result = SnippetExpander.expand("ok then ok now", snippets: [snippet(["ok"], "OKAY")])
        #expect(result.text == "OKAY then OKAY now")
        #expect(result.fired == ["OKAY"])
    }

    @Test("an expansion containing another snippet's trigger is not re-expanded")
    func expansionNotReScanned() {
        let s = [snippet(["greeting"], "hello world"), snippet(["world"], "PLANET")]
        let result = SnippetExpander.expand("say greeting now", snippets: s)
        #expect(result.text == "say hello world now")
        #expect(result.fired == ["hello world"])
    }

    @Test("a disabled snippet never fires")
    func disabledSnippetSkipped() {
        let result = SnippetExpander.expand(
            "please skip this", snippets: [snippet(["skip"], "X", enabled: false)])
        #expect(result.text == "please skip this")
        #expect(result.fired.isEmpty)
    }

    @Test("each trigger variant on one snippet fires")
    func multiVariantTriggers() {
        let result = SnippetExpander.expand("hi and hello", snippets: [snippet(["hi", "hello"], "GREET")])
        #expect(result.text == "GREET and GREET")
        #expect(result.fired == ["GREET"])
    }

    @Test("`fired` is deduplicated and ordered by first occurrence")
    func firedDedupInOrder() {
        let s = [snippet(["one"], "1"), snippet(["two"], "2")]
        let result = SnippetExpander.expand("two one two one", snippets: s)
        #expect(result.text == "2 1 2 1")
        #expect(result.fired == ["2", "1"])
    }

    @Test("a decomposed trigger form in the text matches the precomposed trigger (NFC)")
    func nfcNormalization() {
        let decomposedInText = "caf" + "e" + "\u{0301}"  // c a f e + combining acute
        let precomposedTrigger = "caf\u{00E9}"  // c a f é
        let result = SnippetExpander.expand(
            decomposedInText, snippets: [snippet([precomposedTrigger], "COFFEE")])
        #expect(result.text == "COFFEE")
        #expect(result.fired == ["COFFEE"])
    }

    @Test("an empty snippets list returns the input unchanged")
    func emptySnippets() {
        let result = SnippetExpander.expand("anything here", snippets: [])
        #expect(result.text == "anything here")
        #expect(result.fired.isEmpty)
    }
}

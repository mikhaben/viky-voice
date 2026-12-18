import Testing

@testable import VikyVoice

@Suite("RecordStartContext block builder + capture carrier")
struct RecordStartContextTests {

    // MARK: - contextBlock assembly

    @Test("predefined context alone emits only <user_context>")
    func predefinedOnly() throws {
        let block = try #require(RecordStartContext.contextBlock(userContext: "Q3 roadmap standup", snapshot: nil))
        #expect(block.hasPrefix("<context>\n"))
        #expect(block.hasSuffix("\n</context>"))
        #expect(block.contains("<user_context>\nQ3 roadmap standup\n</user_context>"))
        #expect(block.contains("<selected_text>") == false)
        #expect(block.contains("<clipboard>") == false)
    }

    @Test("all three sources emit their tags in user / selected / clipboard order")
    func allThreeInOrder() throws {
        let snapshot = RecordStartContext(selectedText: "the selection", clipboard: "the clipboard")
        let block = try #require(RecordStartContext.contextBlock(userContext: "predefined", snapshot: snapshot))
        let user = try #require(block.range(of: "<user_context>"))
        let selected = try #require(block.range(of: "<selected_text>"))
        let clipboard = try #require(block.range(of: "<clipboard>"))
        #expect(user.lowerBound < selected.lowerBound)
        #expect(selected.lowerBound < clipboard.lowerBound)
        #expect(block.contains("<selected_text>\nthe selection\n</selected_text>"))
        #expect(block.contains("<clipboard>\nthe clipboard\n</clipboard>"))
    }

    @Test("an empty source is omitted while its siblings remain")
    func emptySourceOmitted() throws {
        // Predefined blank (whitespace-trimmed away), selection present, clipboard absent.
        let snapshot = RecordStartContext(selectedText: "only selection", clipboard: nil)
        let block = try #require(RecordStartContext.contextBlock(userContext: "   ", snapshot: snapshot))
        #expect(block.contains("<user_context>") == false)
        #expect(block.contains("<selected_text>\nonly selection\n</selected_text>"))
        #expect(block.contains("<clipboard>") == false)
    }

    @Test("no predefined text and no captured content yields nil")
    func allEmptyIsNil() {
        #expect(RecordStartContext.contextBlock(userContext: "", snapshot: nil) == nil)
        // A snapshot whose fields are nil / empty is treated the same as no snapshot.
        let blank = RecordStartContext(selectedText: nil, clipboard: "")
        #expect(RecordStartContext.contextBlock(userContext: "  \n ", snapshot: blank) == nil)
    }

    // MARK: - Capping

    @Test("a source longer than 2000 characters is capped to exactly 2000 including the ellipsis")
    func capsLongSource() throws {
        let long = String(repeating: "a", count: 5000)
        let selected = try #require(RecordStartContext(selectedText: long, clipboard: nil).selectedText)
        #expect(selected.count == 2000)
        #expect(selected.hasSuffix("…"))
        #expect(selected.hasPrefix("aaa"))
    }

    @Test("a source at exactly 2000 characters is left untouched")
    func exactLengthUntouched() throws {
        let exact = String(repeating: "b", count: 2000)
        let clipboard = try #require(RecordStartContext(selectedText: nil, clipboard: exact).clipboard)
        #expect(clipboard.count == 2000)
        #expect(clipboard.hasSuffix("…") == false)
    }

    // MARK: - XML escaping

    @Test("angle brackets and ampersands in a source are XML-escaped")
    func escapesXML() throws {
        let snapshot = RecordStartContext(selectedText: "a < b && c > d", clipboard: nil)
        let block = try #require(RecordStartContext.contextBlock(userContext: "x <y> & z", snapshot: snapshot))
        #expect(block.contains("a &lt; b &amp;&amp; c &gt; d"))
        #expect(block.contains("x &lt;y&gt; &amp; z"))
        // The raw brackets must not survive inside a child's content — only escaped entities.
        #expect(block.contains("a < b") == false)
    }

    // MARK: - Capture carrier transfer

    @MainActor
    @Test("a contextCapture resolving after hand-off is still delivered by awaiting the handle")
    func delayedCaptureTransferred() async throws {
        let job = TakeJob(predecessorLatch: nil)
        // Simulate a capture whose value lands well after `beginDelivery` bound it — the take was so
        // short it stopped before the read finished. Awaiting the handle in `processTake` must still
        // yield the snapshot. Stubbed (no real Accessibility read).
        job.contextCapture = Task {
            try? await Task.sleep(for: .milliseconds(30))
            return RecordStartContext(selectedText: "late selection", clipboard: nil)
        }
        let snapshot = await job.contextCapture?.value
        #expect(snapshot?.selectedText == "late selection")
        // And the awaited snapshot injects: it produces the selected_text tag.
        let block = try #require(RecordStartContext.contextBlock(userContext: "", snapshot: snapshot))
        #expect(block.contains("<selected_text>\nlate selection\n</selected_text>"))
    }

    @Test("capture with both sources disabled yields an empty snapshot, touching neither AX nor the clipboard")
    func captureDisabledYieldsEmpty() async {
        // The deterministic slice of `capture`: with both flags off it skips the Accessibility read
        // and the clipboard hop, so it returns cleanly without depending on live system state.
        let snapshot = await RecordStartContext.capture(useSelectedText: false, useClipboard: false)
        #expect(snapshot.selectedText == nil)
        #expect(snapshot.clipboard == nil)
    }
}

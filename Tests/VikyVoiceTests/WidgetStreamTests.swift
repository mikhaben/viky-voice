import AppKit
import Testing

@testable import VikyVoice

@MainActor
@Suite("Widget stream")
struct WidgetStreamTests {
    private func makeScroller(
        _ axis: TranscriptScroller.Axis = .vertical, center: LiveTranscriptCenter, layout: Bool = true
    ) -> TranscriptScroller {
        let scroller = TranscriptScroller(
            style: TranscriptScroller.Style(
                axis: axis, font: .systemFont(ofSize: 14), lineHeight: 20, past: .gray, fresh: .white,
                correction: .orange, fadeLength: 18),
            center: center)
        guard layout else { return scroller }
        scroller.frame = NSRect(x: 0, y: 0, width: 240, height: axis == .vertical ? 80 : 21)
        scroller.layoutSubtreeIfNeeded()
        return scroller
    }

    private func sentence(_ count: Int) -> String {
        (0..<count).map { "word\($0)" }.joined(separator: " ")
    }

    private func show(_ text: String, in center: LiveTranscriptCenter, _ scroller: TranscriptScroller) {
        center.ingest(partialText: text, state: .preview)
        scroller.refresh()
        scroller.layoutSubtreeIfNeeded()
    }

    @Test(
        "an edit rewrites only the words that changed and always rebuilds the new text",
        arguments: [
            ("", "hello there", 11, 0), ("hello there", "hello there friend", 7, 0),
            ("send it to Nina today", "send it to Mina today", 4, 4), ("hello world", "hello", 0, 0),
            ("same", "same again", 6, 0), ("один два", "один три", 3, 3),
        ])
    func editIsMinimal(old: String, new: String, replaced: Int, corrected: Int) throws {
        let edit = try #require(TranscriptEdit.between(old, new))
        #expect((old as NSString).replacingCharacters(in: edit.range, with: edit.replacement) == new)
        #expect(edit.replacementLength == replaced)
        #expect(edit.correctedLength == corrected)
        #expect(TranscriptEdit.between(new, new) == nil)
    }

    @Test("a partial arriving before layout cannot expand the text view beyond the widget")
    func earlyPartialWaitsForWidth() throws {
        let center = LiveTranscriptCenter()
        center.beginTake()
        let words = sentence(24)
        center.ingest(partialText: words, state: .preview)
        let scroller = makeScroller(center: center, layout: false)
        let clip = try #require(scroller.subviews.compactMap { $0 as? NSClipView }.first)
        let document = try #require(clip.documentView)
        #expect(document.frame.width <= scroller.bounds.width)
        scroller.frame = NSRect(x: 0, y: 0, width: 240, height: 80)
        scroller.layoutSubtreeIfNeeded()
        #expect(document.frame.width == scroller.bounds.width)
        #expect(document.frame.height > scroller.bounds.height)
        #expect(scroller.displayedText == words)
    }

    @Test("new words keep the newest line in view until the reader scrolls back")
    func followsUntilScrolledBack() {
        let center = LiveTranscriptCenter()
        center.beginTake()
        let scroller = makeScroller(center: center)
        show(sentence(80), in: center, scroller)
        let followed = scroller.offset
        #expect(followed == scroller.contentSize.height - 80)

        scroller.scrollManually(by: -60)
        #expect(scroller.follows == false)
        let held = scroller.offset
        show(sentence(110), in: center, scroller)
        #expect(scroller.offset == held)

        scroller.scrollManually(by: 10_000)
        #expect(scroller.follows)
        show(sentence(140), in: center, scroller)
        #expect(scroller.offset == scroller.contentSize.height - 80)
    }

    @Test("a correction above a scrolled-back reader keeps the line they are reading in place")
    func correctionPreservesReadingPosition() {
        let center = LiveTranscriptCenter()
        center.beginTake()
        let scroller = makeScroller(center: center)
        show(sentence(120), in: center, scroller)
        scroller.scrollManually(by: -60)
        let before = scroller.offset
        let height = scroller.contentSize.height

        show("an inserted opening that pushes several whole lines down the card " + sentence(120), in: center, scroller)
        let grown = scroller.contentSize.height - height
        #expect(grown > 0)
        #expect(scroller.offset == before + grown)
        #expect(scroller.follows == false)
    }

    @Test("a new take starts empty and follows again")
    func newTakeResetsScrolling() {
        let center = LiveTranscriptCenter()
        center.beginTake()
        let scroller = makeScroller(center: center)
        show(sentence(120), in: center, scroller)
        scroller.scrollManually(by: -60)
        center.beginTake()
        show("fresh", in: center, scroller)
        #expect(scroller.displayedText == "fresh")
        #expect(scroller.follows)
        #expect(scroller.offset == 0)
    }

    @Test("the card grows to four lines and then scrolls")
    func heightIsCappedAtFourLines() {
        let center = LiveTranscriptCenter()
        center.beginTake()
        let scroller = makeScroller(center: center)
        show("one", in: center, scroller)
        #expect(scroller.viewportHeight == 20)
        show(sentence(200), in: center, scroller)
        #expect(scroller.viewportHeight == 80)
    }

    @Test("the inline caption keeps its newest words on the right, or on the left for right-to-left text")
    func inlineCaptionFollowsTheNewestEnd() {
        let center = LiveTranscriptCenter()
        center.beginTake()
        let scroller = makeScroller(.horizontal, center: center)
        show(sentence(60), in: center, scroller)
        #expect(scroller.offset == scroller.contentSize.width - 240)

        center.beginTake()
        show(Array(repeating: "שלום עולם", count: 40).joined(separator: " "), in: center, scroller)
        #expect(scroller.contentSize.width > 240)
        #expect(scroller.offset == 0)
    }

    @Test("the final text stays up, settled, for the linger and a new take ends it")
    func finalLingers() {
        let center = LiveTranscriptCenter()
        center.beginTake()
        center.ingest(partialText: "draft", state: .preview)
        #expect(center.isSettled == false)
        center.ingest(partialText: "final words", state: .final)
        center.endTake(after: 60)
        #expect(center.isActive)
        #expect(center.isSettled)
        #expect(center.text == "final words")
        center.beginTake()
        #expect(center.isActive == false)
        #expect(center.isSettled == false)
    }
}

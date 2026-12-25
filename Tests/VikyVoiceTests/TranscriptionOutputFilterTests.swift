import Foundation
import Testing

@testable import VikyVoice

/// Whisper-family models fill trailing silence with the closing lines of the subtitle corpora they
/// were trained on. Stripping them is only safe when the match is exact and the transcript survives:
/// an emptied transcript makes `AppState` discard the take and its audio.
struct TranscriptionOutputFilterTests {
    @Test("a hallucinated outro after real speech is dropped")
    func outroAfterSpeechIsDropped() {
        #expect(
            TranscriptionOutputFilter.filter(
                "Send the report tomorrow. Thank you for watching.", removeFillerWords: false)
                == "Send the report tomorrow.")
    }

    @Test("a gap marker survives while other bracketed artifacts are removed")
    func gapMarkerSurvives() {
        #expect(
            TranscriptionOutputFilter.filter("a [untranscribed 1:00–2:00] b [music]", removeFillerWords: false)
                == "a [untranscribed 1:00–2:00] b")
        #expect(
            TranscriptionOutputFilter.filter("[untranscribed soon] ok", removeFillerWords: false) == "ok")
    }

    @Test("a transcript that is only an outro is kept")
    func outroOnlyTranscriptIsKept() {
        #expect(
            TranscriptionOutputFilter.filter("Продолжение следует...", removeFillerWords: false)
                == "Продолжение следует...")
    }

    @Test("a Russian outro after real speech is dropped")
    func russianOutroAfterSpeechIsDropped() {
        #expect(
            TranscriptionOutputFilter.filter("Okay. Продолжение следует...", removeFillerWords: false)
                == "Okay.")
    }

    @Test("a sentence that merely starts like an outro is kept")
    func longerSentenceContainingAnOutroIsKept() {
        #expect(
            TranscriptionOutputFilter.filter(
                "Thank you for watching the presentation.", removeFillerWords: false)
                == "Thank you for watching the presentation.")
    }

    @Test("a plain thank-you is not an outro")
    func plainThanksIsKept() {
        #expect(TranscriptionOutputFilter.filter("Thank you.", removeFillerWords: false) == "Thank you.")
    }

    @Test("two stacked outros are both dropped")
    func stackedOutrosAreDropped() {
        #expect(
            TranscriptionOutputFilter.filter(
                "Okay. Thanks for watching. Thank you for watching.", removeFillerWords: false)
                == "Okay.")
    }

    @Test(
        "filler removal keeps Russian words that look like hesitation sounds",
        arguments: ["Я видел ее вчера.", "Я ем суп."])
    func realWordsAreNotFillers(_ sentence: String) {
        #expect(TranscriptionOutputFilter.filter(sentence, removeFillerWords: true) == sentence)
        #expect(TranscriptionOutputFilter.filter("Еее, " + sentence, removeFillerWords: true) == sentence)
    }

    @Test("annotations, fillers, and the outro are all removed from one transcript")
    func combinedCleanup() {
        #expect(
            TranscriptionOutputFilter.filter(
                "[Music] Um, send the report (inaudible) tomorrow. Thanks for watching.",
                removeFillerWords: true) == "send the report tomorrow.")
    }
}

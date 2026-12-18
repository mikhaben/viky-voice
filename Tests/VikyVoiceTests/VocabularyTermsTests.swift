import Testing

@testable import VikyVoice

@Suite("Vocabulary field parsing")
struct VocabularyTermsTests {
    @Test("terms split on commas and newlines and drop surrounding blanks")
    func splitAndTrim() {
        #expect(
            VocabularyTerms.parse(" Viky, ,\n Oksana \n") == ["Viky", "Oksana"])
    }
}

import CryptoKit
import Foundation
import VikyEngineCore

struct MeetingSummaryRecord: Codable, Equatable, Sendable {
    enum Phase: Codable, Equatable, Sendable {
        case pending
        case awaitingModel
        case failed(message: String)
        case ready(text: String, generatedAt: Date)
    }

    let modelID: String
    let sourceHash: String
    let phase: Phase
    var summaryProvider: TransformProviderKind? = nil

    init(modelID: String, sourceHash: String, phase: Phase, summaryProvider: TransformProviderKind? = nil) {
        self.modelID = modelID
        self.sourceHash = sourceHash
        self.phase = phase
        self.summaryProvider = summaryProvider
    }

    private enum CodingKeys: String, CodingKey { case modelID, sourceHash, phase, summaryProvider }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        modelID = try container.decode(String.self, forKey: .modelID)
        sourceHash = try container.decode(String.self, forKey: .sourceHash)
        phase = try container.decode(Phase.self, forKey: .phase)
        summaryProvider = try container.decodeIfPresent(TransformProviderKind.self, forKey: .summaryProvider)
        guard !modelID.isEmpty, !sourceHash.isEmpty else {
            throw DecodingError.dataCorruptedError(
                forKey: .sourceHash, in: container, debugDescription: "A summary record needs its model and source.")
        }
        if case .ready(let text, _) = phase, text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw DecodingError.dataCorruptedError(
                forKey: .phase, in: container, debugDescription: "A ready summary cannot be empty.")
        }
    }
}

enum MeetingSummaryLoad: Equatable, Sendable {
    case record(MeetingSummaryRecord)
    case unreadable
}

struct MeetingSummarySource: Equatable, Sendable {
    let text: String
    let hash: String

    init(segments: [MeetingTranscriptSegment], names: [String: String]) {
        text = MeetingTranscriptFormatter.markdown(segments, names: names)
        hash = SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

enum MeetingSummaryPrompt {
    static let accuracyWarning =
        "Generated summaries can miss details or misstate decisions. Check them against the transcript."

    static let system = """
        You summarize a meeting transcript for the people who attended it. Each transcript line is \
        "[time] **Speaker:** words".

        Write only what the transcript states. Keep every name, amount, currency, date, weekday and \
        deadline exactly as spoken. Keep negations, tense and certainty exactly: "has not approved \
        yet" is not "rejected" and not "approved"; "not dropping" is not "dropping"; "I am not \
        rejecting it" is a current position, not a promise about the future. Name the person who \
        stated or accepted each decision, position and action. Do not add advice, opinions, \
        assumptions or anything that was not said.

        Reply in the transcript's language with these parts, leaving out a part that has no content:
        Summary: two to four sentences.
        Decisions: one line per decision that was actually made, naming who made it. A position, a \
        refusal to decide yet, or an approval that is still pending is not a decision; list it under \
        Open questions.
        Open questions: one line per item the speakers left undecided. Do not speculate about whether \
        a plan or a commitment will be met.
        Action items: go through the transcript line by line and add one line for each time a person \
        said they or someone else will do something ("I'll…", "X will…"), as \
        "Owner — action — deadline" when a deadline was stated. A demand or condition is not an \
        action item.
        """

    static func userMessage(for source: MeetingSummarySource) -> String {
        "Transcript:\n\(source.text)"
    }
}

enum MeetingSummaryError: LocalizedError, Equatable {
    case emptyTranscript
    case emptySummary

    var errorDescription: String? {
        switch self {
        case .emptyTranscript: "The transcript has no text to summarize."
        case .emptySummary: "The model returned an empty summary."
        }
    }
}

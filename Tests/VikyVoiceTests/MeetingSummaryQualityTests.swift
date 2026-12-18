import Foundation
import Testing
import VikyEngineCore

@testable import VikyVoice

enum SyntheticMeeting {
    static let names = ["spk-olena": "Olena", "spk-marco": "Marco", "spk-priya": "Priya"]

    static let lines: [(Double, MeetingAudioSource, String, String)] = [
        (
            0, .system, "spk-olena",
            "Let's start. The vendor contract for the load-testing service is eighteen thousand five hundred euros, €18,500 for the year."
        ),
        (
            12, .system, "spk-marco",
            "To be clear, I have not approved the €18,500 yet. I'm not rejecting it either. I need the signed quote first."
        ),
        (25, .system, "spk-olena", "I'll ask the vendor for the signed quote today."),
        (
            31, .system, "spk-priya",
            "The launch is moving to Thursday, 12 March 2026, because the load test isn't finished."
        ),
        (42, .system, "spk-priya", "I'll send the load-test report to everyone by Tuesday."),
        (50, .system, "spk-marco", "We are not dropping the Android beta; it ships with the launch."),
        (58, .system, "spk-olena", "Agreed. Marco decides on the contract once he has the quote."),
    ]

    static var segments: [MeetingTranscriptSegment] {
        lines.compactMap { start, source, speaker, text in
            MeetingTranscriptSegment(
                source: source, startSeconds: start, endSeconds: start + 10, text: text, speakerID: speaker)
        }
    }
}

@Suite("Meeting summary quality on the real model", .serialized)
struct MeetingSummaryQualityTests {
    @Test(.enabled(if: LocalTextWeights.available))
    func qwenSummaryKeepsTheSourceFacts() async throws {
        TestDataRoot.activate()
        try await LocalTextWeights.install(
            LocalTextModelCatalog.qwen3Instruct, root: AppDataLocations.textModelsDirectory)
        await LocalTextModelStore.shared.rescan()
        let source = MeetingSummarySource(segments: SyntheticMeeting.segments, names: SyntheticMeeting.names)
        let started = ContinuousClock.now
        let summary = try await LLMClient.runRaw(
            provider: .local, model: LocalTextModelCatalog.qwen3Instruct.id,
            systemPrompt: MeetingSummaryPrompt.system, userMessage: MeetingSummaryPrompt.userMessage(for: source))
        let elapsed = ContinuousClock.now - started
        await LocalTextModelStore.shared.unloadIfUnclaimed()
        LocalTextReceipts.record(
            "meeting-summary",
            [
                "input": source.text, "summary": summary, "elapsed_ms": elapsed.milliseconds,
                "system_prompt": MeetingSummaryPrompt.system,
            ])

        let lower = summary.lowercased()
        KnownSummaryError.check(lower, against: [.speculativeReportDeadline])
        #expect(["olena", "marco", "priya"].allSatisfy(lower.contains))
        #expect(summary.contains("18,500") || summary.contains("18 500") || summary.contains("18.500"))
        #expect(summary.contains("12 March 2026") || summary.contains("March 12, 2026"))
        #expect(lower.contains("tuesday"))
        #expect(lower.range(of: #"(not|n't) (yet )?approved"#, options: .regularExpression) != nil)
        #expect(lower.range(of: #"(?<!not )(?<!n't )\b(rejected|declined)\b"#, options: .regularExpression) == nil)
        #expect(
            lower.range(of: #"\b(dropped|dropping)\b"#, options: .regularExpression) == nil
                || lower.range(of: #"not (be |being )?(dropped|dropping)"#, options: .regularExpression) != nil)
        #expect(summary.contains("<|") == false)
    }

    @Test(.enabled(if: LocalTextWeights.available), arguments: SummaryCase.all)
    func qwenSummaryKeepsRepresentativeFacts(_ summaryCase: SummaryCase) async throws {
        TestDataRoot.activate()
        try await LocalTextWeights.install(
            LocalTextModelCatalog.qwen3Instruct, root: AppDataLocations.textModelsDirectory)
        await LocalTextModelStore.shared.rescan()
        let source = MeetingSummarySource(segments: summaryCase.segments, names: summaryCase.names)
        let summary = try await LLMClient.runRaw(
            provider: .local, model: LocalTextModelCatalog.qwen3Instruct.id,
            systemPrompt: MeetingSummaryPrompt.system, userMessage: MeetingSummaryPrompt.userMessage(for: source))
        await LocalTextModelStore.shared.unloadIfUnclaimed()
        LocalTextReceipts.record("meeting-summary-\(summaryCase.name)", ["input": source.text, "summary": summary])
        let lower = summary.lowercased()
        for required in summaryCase.required {
            #expect(lower.contains(required.lowercased()), "missing \(required)")
        }
        let unexplained = KnownSummaryError.check(lower, against: summaryCase.knownErrors)
        let assertions = unexplained.split(separator: "\n").filter { !$0.contains("?") }.joined(separator: "\n")
        for pattern in summaryCase.forbidden {
            #expect(assertions.range(of: pattern, options: .regularExpression) == nil, "matched \(pattern)")
        }
        #expect(summary.contains("<|") == false)
    }
}

struct KnownSummaryError: Sendable {
    let issue: String
    let excerpt: String

    static let pendingApprovalDescribedAsDeclined = Self(
        issue:
            "Known Qwen3-4B-Instruct-2507 Q4_K_M error: Ben's pending approval (\"That is not a no\") is summarized as declined. Receipt: local-text-phase2/receipts-prompt-v3/meeting-summary-booth-no-decision.json",
        excerpt: "ben declined to approve it on the spot")
    static let pendingApprovalMissingFromOpenQuestions = Self(
        issue:
            "Known Qwen3-4B-Instruct-2507 Q4_K_M error: the booth approval left for Monday is not listed as an open question. Receipt: local-text-phase2/receipts-prompt-v3/meeting-summary-booth-no-decision.json",
        excerpt: "open questions: none")
    static let speculativeReportDeadline = Self(
        issue:
            "Known Qwen3-4B-Instruct-2507 Q4_K_M error: Priya's commitment is turned into a speculative open question. Receipt: local-text-phase2/receipts-prompt-v3/meeting-summary.json",
        excerpt: "whether the load-test report will be sent by tuesday")
    static let inventedEstimateApproval = Self(
        issue:
            "Known Qwen3-4B-Instruct-2507 Q4_K_M error: the estimate due by 15 May becomes an invented approval question. Receipt: local-text-phase2/receipts-prompt-v3/meeting-summary-budget-uk.json",
        excerpt: "чи буде кошторис затверджено до 15 травня")

    @discardableResult
    static func check(_ summary: String, against known: [Self]) -> String {
        known.reduce(summary) { remaining, error in
            withKnownIssue(Comment(rawValue: error.issue)) {
                #expect(!remaining.contains(error.excerpt), "\(error.excerpt)")
            }
            return remaining.replacingOccurrences(of: error.excerpt, with: "")
        }
    }
}

struct SummaryCase: Sendable, CustomTestStringConvertible {
    let name: String
    let lines: [(String, String)]
    let required: [String]
    let forbidden: [String]
    var knownErrors: [KnownSummaryError] = []

    var testDescription: String { name }

    var names: [String: String] {
        Dictionary(lines.map { ("spk-\($0.0)", $0.0) }, uniquingKeysWith: { first, _ in first })
    }

    var segments: [MeetingTranscriptSegment] {
        lines.enumerated().compactMap { index, line in
            MeetingTranscriptSegment(
                source: .system, startSeconds: Double(index * 10), endSeconds: Double(index * 10 + 8),
                text: line.1, speakerID: "spk-\(line.0)")
        }
    }

    static let all = [
        SummaryCase(
            name: "booth-no-decision",
            lines: [
                ("Ana", "Can we approve the €4,200 for the conference booth?"),
                ("Ben", "I'm not approving it today. That is not a no — I want to see the attendee numbers first."),
                ("Ana", "Then we decide on Monday, 9 March."),
                ("Ben", "And Ana books nothing until then."),
                ("Chen", "I'll send the attendee numbers by Friday."),
            ],
            required: ["Ana", "Ben", "Chen", "4,200", "9 March", "Friday"],
            forbidden: [#"(?<!not )(?<!n't )\b(rejected|declined|denied)\b"#, #"(?<!not )(?<!n't )\bapproved\b"#],
            knownErrors: [.pendingApprovalDescribedAsDeclined, .pendingApprovalMissingFromOpenQuestions]),
        SummaryCase(
            name: "vendor-true-rejection",
            lines: [
                ("Dana", "We rejected the second vendor's bid of $72,000."),
                ("Eli", "Correct, and we will not reopen it."),
                ("Dana", "Eli will notify them by 20 April 2026."),
                ("Eli", "I'll do it."),
            ],
            required: ["Dana", "Eli", "72,000", "rejected", "20 April 2026"],
            forbidden: [
                #"\b(pending|undecided|under review|not (yet )?(been )?rejected)\b"#,
                #"(?<!not )(?<!not be )\breopen(ed|ing)\b"#,
            ]),
        SummaryCase(
            name: "budget-uk",
            lines: [
                ("Олена", "Бюджет тридцять тисяч гривень, 30 000 гривень, ще не затверджено."),
                ("Тарас", "Я його не відхиляю, але мені потрібен кошторис до 15 травня."),
                ("Олена", "Кошторис готує Ірина."),
                ("Ірина", "Так, надішлю його до середи."),
            ],
            required: ["Олена", "Тарас", "Ірина", "30 000", "15 травня", "серед", "не затвердж"],
            forbidden: [#"(?<!не )відхил(ено|ив|ила)"#, #"(?<!не )затверджено"#],
            knownErrors: [.inventedEstimateApproval]),
    ]
}

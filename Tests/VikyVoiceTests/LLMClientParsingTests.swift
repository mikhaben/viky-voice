import Foundation
import Testing

@testable import VikyVoice

/// A transform reply that stopped at the model's output limit is half a rewrite. Pasting it would
/// silently drop the end of the user's dictation, so the parser has to reject it before the text is
/// handed back — on the field each provider actually uses.
struct LLMClientParsingTests {
    private let budget = 7_826

    private func data(_ json: String) -> Data { Data(json.utf8) }

    private func isTruncation(_ error: LLMError?) -> Bool {
        if case .outputTruncated = error { return true }
        return false
    }

    /// The truncation message names the budget the request sent, so the user sees which limit hit.
    private func namesBudget(_ error: LLMError?) -> Bool {
        error?.errorDescription?.contains("7826-token output limit") == true
    }

    @Test("an OpenAI-compatible reply cut at the output limit is rejected")
    func openAILengthFinishIsTruncation() {
        let body = data(
            #"{"choices":[{"message":{"content":"Half a rew"},"finish_reason":"length"}]}"#)
        let thrown = #expect(throws: LLMError.self) {
            try LLMClient.parseOpenAICompatibleReply(body, endpoint: "test", budget: budget)
        }
        #expect(isTruncation(thrown))
        #expect(namesBudget(thrown))
    }

    @Test("an OpenAI-compatible reply that stopped normally returns its content")
    func openAIStopFinishReturnsContent() throws {
        let body = data(#"{"choices":[{"message":{"content":"ok"},"finish_reason":"stop"}]}"#)
        #expect(try LLMClient.parseOpenAICompatibleReply(body, endpoint: "test", budget: budget) == "ok")
    }

    @Test("an OpenAI-compatible reply without a finish reason returns its content")
    func openAIMissingFinishReasonReturnsContent() throws {
        let body = data(#"{"choices":[{"message":{"content":"ok"}}]}"#)
        #expect(try LLMClient.parseOpenAICompatibleReply(body, endpoint: "test", budget: budget) == "ok")
    }

    @Test("a Gemini candidate that hit MAX_TOKENS is rejected even though it carries text")
    func geminiMaxTokensIsTruncation() {
        let body = data(
            #"{"candidates":[{"content":{"parts":[{"text":"Half a rew"}]},"finishReason":"MAX_TOKENS"}]}"#)
        let thrown = #expect(throws: LLMError.self) {
            try LLMClient.parseGoogleReply(body, endpoint: "test")
        }
        #expect(isTruncation(thrown))
    }

    @Test("a Gemini candidate that stopped normally returns its text")
    func geminiStopReturnsText() throws {
        let body = data(
            #"{"candidates":[{"content":{"parts":[{"text":"ok"}]},"finishReason":"STOP"}]}"#)
        #expect(try LLMClient.parseGoogleReply(body, endpoint: "test") == "ok")
    }

    @Test("an Anthropic message cut at max_tokens is rejected even though it carries text")
    func anthropicMaxTokensIsTruncation() {
        let body = data(#"{"content":[{"type":"text","text":"Half a rew"}],"stop_reason":"max_tokens"}"#)
        let thrown = #expect(throws: LLMError.self) {
            try LLMClient.parseAnthropicReply(body, endpoint: "test", budget: budget)
        }
        #expect(isTruncation(thrown))
        #expect(namesBudget(thrown))
    }

    @Test("an Anthropic reply with no text block reports its real stop reason, not a token limit")
    func anthropicNoTextBlockIsBlocked() throws {
        // A refusal (or a thinking-/tool-use-only body from a Custom… model id) cannot be fixed by
        // shortening the transcript, which is exactly what the truncation advice tells the user.
        let body = data(#"{"content":[],"stop_reason":"refusal"}"#)
        let thrown = #expect(throws: LLMError.self) {
            try LLMClient.parseAnthropicReply(body, endpoint: "test", budget: budget)
        }
        guard case .blocked(let message) = thrown else {
            Issue.record("expected .blocked, got \(String(describing: thrown))")
            return
        }
        #expect(message.contains("refusal"))
        #expect(message.contains("\(budget)") == false)
    }

    @Test("an Anthropic reply with neither text nor a stop reason is an invalid response")
    func anthropicEmptyBodyIsInvalid() {
        let thrown = #expect(throws: LLMError.self) {
            try LLMClient.parseAnthropicReply(data(#"{"content":[]}"#), endpoint: "test", budget: budget)
        }
        if case .invalidResponse = thrown {
        } else {
            Issue.record("expected .invalidResponse, got \(String(describing: thrown))")
        }
    }

    @Test("an Anthropic message that stopped normally returns its text")
    func anthropicEndTurnReturnsText() throws {
        let body = data(#"{"content":[{"type":"text","text":"ok"}],"stop_reason":"end_turn"}"#)
        #expect(try LLMClient.parseAnthropicReply(body, endpoint: "test", budget: budget) == "ok")
    }

    private func isBlocked(_ error: LLMError?) -> Bool {
        if case .blocked = error { return true }
        return false
    }

    @Test(
        "an OpenAI-compatible reply that was filtered, refused or interrupted is rejected with its partial text",
        arguments: [
            #"{"choices":[{"message":{"content":"Half a rew"},"finish_reason":"content_filter"}]}"#,
            #"{"choices":[{"message":{"content":"Half a rew"},"finish_reason":"error"}]}"#,
            #"{"choices":[{"message":{"content":"Half a rew","refusal":"I can't"},"finish_reason":"stop"}]}"#,
            #"{"choices":[{"message":{"content":null,"refusal":"I can't"},"finish_reason":"stop"}]}"#,
            #"{"choices":[{"message":{"content":[{"type":"refusal","refusal":"No"}]},"finish_reason":"stop"}]}"#,
        ])
    func openAIBlockedPartialIsRejected(body: String) {
        let thrown = #expect(throws: LLMError.self) {
            try LLMClient.parseOpenAICompatibleReply(data(body), endpoint: "test", budget: budget)
        }
        #expect(isBlocked(thrown))
    }

    @Test(
        "an Anthropic reply that was refused or paused is rejected with its partial text",
        arguments: ["refusal", "pause_turn", "tool_use"])
    func anthropicBlockedPartialIsRejected(stopReason: String) {
        let body = data(
            #"{"content":[{"type":"text","text":"Half a rew"}],"stop_reason":"\#(stopReason)"}"#)
        let thrown = #expect(throws: LLMError.self) {
            try LLMClient.parseAnthropicReply(body, endpoint: "test", budget: budget)
        }
        #expect(isBlocked(thrown))
        #expect(thrown?.errorDescription?.contains(stopReason) == true)
    }

    @Test(
        "a Gemini candidate stopped by a filter is rejected with its partial text",
        arguments: ["SAFETY", "RECITATION", "PROHIBITED_CONTENT", "BLOCKLIST", "SPII", "OTHER"])
    func geminiBlockedPartialIsRejected(finishReason: String) {
        let body = data(
            #"{"candidates":[{"content":{"parts":[{"text":"Half a rew"}]},"finishReason":"\#(finishReason)"}]}"#)
        let thrown = #expect(throws: LLMError.self) {
            try LLMClient.parseGoogleReply(body, endpoint: "test")
        }
        #expect(isBlocked(thrown))
        #expect(thrown?.errorDescription?.contains(finishReason) == true)
    }

    @Test("a Gemini prompt block is rejected even when a candidate carries text")
    func geminiPromptBlockWins() {
        let body = data(
            """
            {"promptFeedback":{"blockReason":"SAFETY"},
            "candidates":[{"content":{"parts":[{"text":"Half a rew"}]},"finishReason":"STOP"}]}
            """)
        let thrown = #expect(throws: LLMError.self) { try LLMClient.parseGoogleReply(body, endpoint: "test") }
        #expect(isBlocked(thrown))
    }

    @Test("every provider's own name for a full output or context is a truncation")
    func otherLimitNamesAreTruncation() {
        let mistral = #expect(throws: LLMError.self) {
            try LLMClient.parseOpenAICompatibleReply(
                data(#"{"choices":[{"message":{"content":"Half"},"finish_reason":"model_length"}]}"#),
                endpoint: "test", budget: budget)
        }
        #expect(isTruncation(mistral))
        let anthropic = #expect(throws: LLMError.self) {
            try LLMClient.parseAnthropicReply(
                data(
                    #"{"content":[{"type":"text","text":"Half"}],"stop_reason":"model_context_window_exceeded"}"#),
                endpoint: "test", budget: budget)
        }
        #expect(isTruncation(anthropic))
    }
}

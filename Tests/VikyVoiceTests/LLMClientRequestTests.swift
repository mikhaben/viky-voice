import Foundation
import Testing

@testable import VikyVoice

/// A transformation request with no output budget falls back to the provider's default — Groq's
/// 1,024 tokens cut a 5,778-character transcript mid-rewrite — so every request must carry a budget
/// sized to the transcript, under the field name its provider documents, and a deadline long enough
/// for the model to write it.
struct LLMClientRequestTests {
    private func json(_ data: Data) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func transcript(_ characters: Int) -> String { String(repeating: "a", count: characters) }

    private func openAIBody(_ provider: TransformProviderKind, model: String, characters: Int = 20) throws
        -> [String: Any]
    {
        try json(
            LLMClient.openAICompatibleRequestBody(
                provider: provider, model: model, systemPrompt: "prompt", transcript: transcript(characters)))
    }

    @Test(
        "the output budget is the transcript plus reasoning room, clamped to 4,096…32,768",
        arguments: [
            (0, 4_096), (20, 4_096), (2_048, 4_096), (5_778, 7_826), (30_720, 32_768), (40_000, 32_768),
        ])
    func outputBudget(characters: Int, expected: Int) {
        #expect(LLMClient.maxOutputTokens(transcriptCharacters: characters) == expected)
    }

    @Test(
        "a local summary reserves at most 8,192 reply tokens and keeps the short-transcript budget",
        arguments: [(20, 4_096), (5_778, 7_826), (60_000, 8_192), (120_000, 8_192)])
    func localSummaryBudget(characters: Int, expected: Int) {
        #expect(LLMClient.localSummaryOutputTokens(transcriptCharacters: characters) == expected)
    }

    @Test(
        "the deadline grows one second per 75 characters from 30 s, capped at 600 s",
        arguments: [
            (0, 30), (20, 30), (5_778, 107), (31_000, 443), (60_000, 600),
        ])
    func deadline(characters: Int, expectedSeconds: Int64) {
        #expect(LLMClient.transformTimeout(transcriptCharacters: characters) == .seconds(expectedSeconds))
    }

    @Test(
        "OpenAI and Groq send max_completion_tokens and never max_tokens",
        arguments: [TransformProviderKind.openai, .groq])
    func completionTokensField(provider: TransformProviderKind) throws {
        let body = try openAIBody(provider, model: "some-model", characters: 5_778)
        #expect(body["max_completion_tokens"] as? Int == 7_826)
        #expect(body["max_tokens"] == nil)
    }

    @Test(
        "OpenRouter and Mistral send max_tokens and never max_completion_tokens",
        arguments: [TransformProviderKind.openRouter, .mistral])
    func maxTokensField(provider: TransformProviderKind) throws {
        let body = try openAIBody(provider, model: "some-model", characters: 5_778)
        #expect(body["max_tokens"] as? Int == 7_826)
        #expect(body["max_completion_tokens"] == nil)
    }

    @Test("the failing take's request: Groq gpt-oss-120b gets 7,826 tokens, low reasoning, 107 s")
    func groqGPTOSSFailingTake() throws {
        let body = try openAIBody(.groq, model: "openai/gpt-oss-120b", characters: 5_778)
        #expect(body["max_completion_tokens"] as? Int == 7_826)
        #expect(body["reasoning_effort"] as? String == "low")
        #expect(LLMClient.transformTimeout(transcriptCharacters: 5_778) == .seconds(107))
    }

    @Test(
        "gpt-oss reasons at low effort on every provider that serves it",
        arguments: [
            (TransformProviderKind.groq, "openai/gpt-oss-20b"), (.openRouter, "openai/gpt-oss-120b"),
            (.openai, "gpt-oss-120b"),
        ])
    func gptOSSLowReasoning(provider: TransformProviderKind, model: String) throws {
        #expect(try openAIBody(provider, model: model)["reasoning_effort"] as? String == "low")
    }

    @Test("GPT-5.6 keeps reasoning off and sends no temperature")
    func gpt56Unchanged() throws {
        let body = try openAIBody(.openai, model: "gpt-5.6-sol")
        #expect(body["reasoning_effort"] as? String == "none")
        #expect(body["temperature"] == nil)
        #expect(body["max_completion_tokens"] as? Int == 4_096)
    }

    @Test("a model with no reasoning rule sends no reasoning_effort and keeps its temperature")
    func otherModelsOmitReasoning() throws {
        let body = try openAIBody(.groq, model: "llama-3.3-70b-versatile")
        #expect(body["reasoning_effort"] == nil)
        #expect(body["temperature"] as? Double == 0.3)
    }

    @Test("the contract tells the model to copy gap markers exactly")
    func contractMentionsGapMarkers() {
        #expect(
            TransformationContract.systemPrompt(userInstructions: "x")
                .contains("Copy every marker of the form [untranscribed …] exactly as written, in its place."))
    }

    @Test("a reply missing a gap marker the transcript carried is caught; one that keeps them is not")
    func missingGapMarkers() {
        let transcript = "one [untranscribed 10:00–20:00] two [untranscribed 1:00:00–1:10:05] three"
        #expect(
            TransformationContract.missingGapMarkers(
                output: "ONE [untranscribed 10:00–20:00] TWO THREE", transcript: transcript)
                == ["[untranscribed 1:00:00–1:10:05]"])
        #expect(
            TransformationContract.missingGapMarkers(
                output: "[untranscribed 10:00–20:00] [untranscribed 1:00:00–1:10:05]", transcript: transcript
            )
            .isEmpty)
        #expect(TransformationContract.missingGapMarkers(output: "x", transcript: "no gaps [music]").isEmpty)
    }

    @Test("Anthropic's max_tokens is the transcript-sized budget")
    func anthropicBudget() throws {
        let short = try json(
            LLMClient.anthropicRequestBody(
                model: "claude-sonnet-5", systemPrompt: "prompt", transcript: transcript(20)))
        let long = try json(
            LLMClient.anthropicRequestBody(
                model: "claude-sonnet-5", systemPrompt: "prompt", transcript: transcript(5_778)))
        #expect(short["max_tokens"] as? Int == 4_096)
        #expect(long["max_tokens"] as? Int == 7_826)
        #expect((long["thinking"] as? [String: Any])?["type"] as? String == "disabled")
    }

    @Test(
        "models that reject temperature never receive one",
        arguments: [
            (TransformProviderKind.openai, "gpt-6.3-astra"), (.openai, "gpt-6.2-sol"),
            (.openai, "gpt-6.1-terra"), (.openai, "gpt-6-luna"),
            (.openRouter, "openai/gpt-6.3-astra"), (.openRouter, "openai/gpt-6.2-sol"),
            (.openRouter, "anthropic/claude-opus-5.6"), (.openRouter, "anthropic/claude-sonnet-5.6"),
            (.openRouter, "anthropic/claude-sonnet-5.5"),
            (.openRouter, "anthropic/claude-opus-4.8"), (.openRouter, "anthropic/claude-haiku-5.5"),
            (.openRouter, "anthropic/claude-fable-5.2"),
        ])
    func temperatureOmitted(provider: TransformProviderKind, model: String) throws {
        #expect(try openAIBody(provider, model: model)["temperature"] == nil)
    }

    @Test(
        "models that accept temperature keep it",
        arguments: [
            (TransformProviderKind.openRouter, "anthropic/claude-sonnet-4.6"),
            (.openRouter, "anthropic/claude-3.5-sonnet"), (.openRouter, "google/gemini-helium"),
            (.openRouter, "google/gemini-3.8-flash"),
            (.mistral, "mistral-large-latest"), (.groq, "qwen/qwen3.8-27b"),
        ])
    func temperatureKept(provider: TransformProviderKind, model: String) throws {
        #expect(try openAIBody(provider, model: model)["temperature"] as? Double == 0.3)
    }

    @Test(
        "each reasoning model gets the lowest effort its provider accepts",
        arguments: [
            (TransformProviderKind.openai, "gpt-6.2-sol", "low"), (.openai, "gpt-6.3-astra", "low"),
            (.openai, "gpt-6.1-sol", "low"), (.openai, "gpt-6.1-terra", "none"), (.openai, "gpt-6-sol", "none"),
            (.openai, "gpt-6-luna", "none"), (.openRouter, "openai/gpt-6.3-astra", "low"),
            (.openRouter, "openai/gpt-6.2-sol", "low"),
            (.openRouter, "openai/gpt-6.1-terra-pro", "low"), (.openRouter, "anthropic/claude-opus-5.6", "low"),
            (.openRouter, "anthropic/claude-sonnet-5.6", "low"), (.openRouter, "anthropic/claude-sonnet-5.5", "low"),
            (.openRouter, "anthropic/claude-opus-5.5", "low"), (.openRouter, "anthropic/claude-haiku-5.5", "none"),
            (.openRouter, "google/gemini-4-neon", "low"), (.openRouter, "google/gemini-helium", "minimal"),
            (.openRouter, "google/gemini-3.8-flash", "low"), (.groq, "qwen/qwen3.8-27b", "none"),
            (.groq, "qwen/qwen3.6-27b", "none"), (.mistral, "mistral-large-latest", "low"),
            (.mistral, "mistral-large-4-0", "low"),
        ])
    func lowestAcceptedEffort(provider: TransformProviderKind, model: String, effort: String) throws {
        #expect(try openAIBody(provider, model: model)["reasoning_effort"] as? String == effort)
    }

    @Test(
        "models without a documented effort for this request send none",
        arguments: [
            (TransformProviderKind.openRouter, "anthropic/claude-sonnet-4.6"), (.mistral, "mistral-small-latest"),
            (.mistral, "mistral-large-2512"), (.openRouter, "mistralai/mistral-large-4-0"),
            (.openRouter, "google/gemini-3.5-flash-lite"), (.openRouter, "google/gemini-2.5-flash-lite"),
        ])
    func effortOmitted(provider: TransformProviderKind, model: String) throws {
        #expect(try openAIBody(provider, model: model)["reasoning_effort"] == nil)
    }

    @Test("Groq's Qwen 3.8 budget stops at the 16,384 output tokens its model page allows")
    func groqQwenOutputCap() throws {
        let body = try openAIBody(.groq, model: "qwen/qwen3.8-27b", characters: 40_000)
        #expect(body["max_completion_tokens"] as? Int == 16_384)
        let gptOSS = try openAIBody(.groq, model: "openai/gpt-oss-120b", characters: 40_000)
        #expect(gptOSS["max_completion_tokens"] as? Int == 32_768)
    }

    @Test("a Mistral reply split into thinking and text chunks yields only the text")
    func chunkedReplyKeepsOnlyText() throws {
        let reply = Data(
            """
            {"choices":[{"finish_reason":"stop","message":{"role":"assistant","content":[
            {"type":"thinking","thinking":[{"type":"text","text":"hidden"}]},
            {"type":"text","text":"Clean "},{"type":"text","text":"text."}]}}]}
            """.utf8)
        #expect(try LLMClient.parseOpenAICompatibleReply(reply, endpoint: "test", budget: 4_096) == "Clean text.")
        let thinkingOnly = Data(
            #"{"choices":[{"finish_reason":"stop","message":{"content":[{"type":"thinking","thinking":[]}]}}]}"#.utf8)
        #expect(throws: LLMError.self) {
            try LLMClient.parseOpenAICompatibleReply(thinkingOnly, endpoint: "test", budget: 4_096)
        }
    }

    @Test(
        "Anthropic requests use the thinking setting each model accepts",
        arguments: [
            ("claude-opus-5-6", nil, "low"), ("claude-sonnet-5-6", nil, "low"),
            ("claude-opus-5-5", nil, "low"), ("claude-fable-5-2", nil, "low"), ("claude-mythos-5-2", nil, "low"),
            ("claude-sonnet-5-5", "between_tools", nil), ("claude-haiku-5-5", "disabled", nil),
            ("claude-opus-4-8", "disabled", nil), ("claude-opus-5", "disabled", nil),
            ("claude-haiku-4-5", "disabled", nil),
        ] as [(String, String?, String?)])
    func anthropicThinking(model: String, thinking: String?, effort: String?) throws {
        let body = try json(
            LLMClient.anthropicRequestBody(model: model, systemPrompt: "prompt", transcript: transcript(20)))
        #expect((body["thinking"] as? [String: Any])?["type"] as? String == thinking)
        #expect((body["output_config"] as? [String: Any])?["effort"] as? String == effort)
        #expect(body["temperature"] == nil)
    }

    @Test(
        "Gemini 3 and 4 think at low; models that start at minimal or predate levels send no config",
        arguments: [
            ("gemini-4-neon", "low"), ("gemini-helium", "minimal"),
            ("gemini-4-hydrogen", "low"), ("gemini-3.8-flash", "low"),
            ("gemini-3.5-flash", "low"), ("gemini-3.5-flash-lite", nil), ("gemini-2.5-flash-lite", nil),
        ] as [(String, String?)])
    func geminiThinking(model: String, level: String?) throws {
        let body = try json(
            LLMClient.googleRequestBody(model: model, systemPrompt: "prompt", transcript: transcript(20)))
        let config = body["generationConfig"] as? [String: Any]
        #expect((config?["thinkingConfig"] as? [String: Any])?["thinkingLevel"] as? String == level)
    }
}

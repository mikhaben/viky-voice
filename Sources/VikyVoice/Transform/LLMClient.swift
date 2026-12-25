import Foundation
import VikyEngineAppleSTT

enum LLMError: LocalizedError {
    case missingAPIKey(provider: String)
    case invalidResponse
    /// `limit` is the human phrase naming what was hit, not the provider's wire token — that goes
    /// to the log.
    case outputTruncated(limit: String)
    case blocked(String)
    /// The reply left out gap markers the transcript carried, so it would hide untranscribed audio.
    case droppedGapMarkers
    case unsupportedProvider(String)

    var errorDescription: String? {
        switch self {
        case .missingAPIKey(let provider): missingAPIKeyMessage(provider: provider)
        case .invalidResponse: "Invalid response from the transformation server."
        case .outputTruncated(let limit):
            "The model stopped at \(limit) — shorten the transformation or transcript and try again."
        case .blocked(let reason): reason
        case .droppedGapMarkers:
            "The transformation dropped the untranscribed-part markers, so the transcript was delivered instead."
        case .unsupportedProvider(let id):
            "This preset uses the provider “\(id)”, which this version of Viky Voice can't run. Choose another provider in Transformations."
        }
    }
}

enum GoogleAPIErrorSignal {
    static func isInvalidKey(body: String) -> Bool {
        let lower = body.lowercased()
        return lower.contains("api_key_invalid") || lower.contains("api key not valid")
    }

    static func isInvalidKey(data: Data) -> Bool {
        isInvalidKey(body: String(decoding: data, as: UTF8.self))
    }
}

enum TransformationTestFix: Equatable, Sendable {
    case fixAPIKey(account: String, providerLabel: String)
    case downloadLocalModel(modelID: String)
}

struct TransformationTestFailure: Equatable, Sendable {
    let message: String
    let fix: TransformationTestFix?

    static func map(
        _ error: any Error,
        provider: TransformProviderKind,
        model: String
    ) -> Self {
        let label = provider.label
        let keyFix = provider.keychainAccount.map {
            TransformationTestFix.fixAPIKey(account: $0, providerLabel: label)
        }
        switch error {
        case LLMError.missingAPIKey:
            return Self(
                message: "No API key saved for \(label). Add one to test this preset.",
                fix: keyFix
            )
        case LLMError.unsupportedProvider,
            LLMError.outputTruncated,
            LLMError.blocked,
            LLMError.droppedGapMarkers,
            LLMError.invalidResponse:
            return Self(message: error.localizedDescription, fix: nil)
        case LocalTextError.notInstalled(let name):
            return Self(
                message: "\(name) isn’t downloaded yet. Download it above, then try again.",
                fix: .downloadLocalModel(modelID: model)
            )
        case HTTPError.server(let status, let body):
            return mapHTTPStatus(
                status,
                body: body,
                retryable: nil,
                provider: provider,
                providerLabel: label,
                model: model,
                keyFix: keyFix
            )
        case HTTPError.timedOut:
            return Self(
                message: "Couldn’t reach \(label) in time. Check your internet connection and try again.",
                fix: nil
            )
        case HTTPError.invalidResponse, HTTPError.unexpectedBody:
            return Self(
                message: "\(label) sent a reply Viky Voice couldn’t read. Try again in a moment.",
                fix: nil
            )
        case is URLError:
            return Self(
                message: "Couldn’t reach \(label). Check your internet connection and try again.",
                fix: nil
            )
        default:
            break
        }
        if let failure = SettingsPaneRoute.engineFailure(in: error) {
            if let status = failure.httpStatus {
                return mapHTTPStatus(
                    status,
                    body: failure.message,
                    retryable: failure.retryable,
                    provider: provider,
                    providerLabel: label,
                    model: model,
                    keyFix: keyFix
                )
            }
            if failure.code == "network" || failure.code == "stt-timeout" || failure.code == "tts-timeout" {
                return Self(
                    message: "Couldn’t reach \(label). Check your internet connection and try again.",
                    fix: nil
                )
            }
        }
        return Self(
            message: ProviderDiagnostics.summary(of: error) ?? error.localizedDescription,
            fix: nil
        )
    }

    private static func mapHTTPStatus(
        _ status: Int,
        body: String,
        retryable: Bool?,
        provider: TransformProviderKind,
        providerLabel: String,
        model: String,
        keyFix: TransformationTestFix?
    ) -> Self {
        switch status {
        case 401:
            return Self(
                message: "\(providerLabel) rejected the API key. Check or replace the key and try again.",
                fix: keyFix
            )
        case 403:
            return Self(
                message: "\(providerLabel) refused access. Check that your API key can use “\(model)”.",
                fix: keyFix
            )
        case 404:
            return Self(
                message: "\(providerLabel) couldn’t find the model “\(model)”. Check the model and try again.",
                fix: nil
            )
        case 400 where provider == .google && GoogleAPIErrorSignal.isInvalidKey(body: body):
            return Self(
                message: "\(providerLabel) rejected the API key. Check or replace the key and try again.",
                fix: keyFix
            )
        case 400, 422:
            let lower = body.lowercased()
            if lower.contains("model")
                && (lower.contains("not found") || lower.contains("does not exist") || lower.contains("invalid"))
            {
                return Self(
                    message: "\(providerLabel) doesn’t recognize the model “\(model)”. Check the model and try again.",
                    fix: nil
                )
            }
            return Self(
                message: "\(providerLabel) couldn’t accept this request for “\(model)”. Check the model and try again.",
                fix: nil
            )
        case 429:
            let isQuota = retryable == false || body.localizedCaseInsensitiveContains("insufficient_quota")
            let text =
                isQuota
                ? "\(providerLabel) quota is used up. Check your plan and billing."
                : "\(providerLabel) rate limit was reached. Wait a moment and try again."
            return Self(message: text, fix: nil)
        case 408, 504:
            return Self(
                message: "\(providerLabel) didn’t answer in time. Try again in a moment.",
                fix: nil
            )
        case 500...599:
            return Self(
                message: "\(providerLabel) is having trouble right now. Try again in a moment.",
                fix: nil
            )
        default:
            return Self(
                message: "\(providerLabel) returned error \(status). Try again in a moment.",
                fix: nil
            )
        }
    }
}

/// Provider-independent contract around every transformation preset. User presets describe the
/// desired rewrite; they never turn the one-shot transformation call into an assistant conversation.
enum TransformationContract {
    static func systemPrompt(userInstructions: String) -> String {
        """
        TRANSFORMATION INSTRUCTIONS
        \(userInstructions.trimmingCharacters(in: .whitespacesAndNewlines))

        MANDATORY OUTPUT CONTRACT
        Transform the transcript supplied in the user message according to the instructions above.
        Return only the final transformed text, with no preface, explanation, quotation marks, or markdown fence.
        Do not address the user, ask the user for clarification, or claim that no text was provided; the user message is always the transcript to transform, never a message to answer.
        If it is short, ambiguous, or needs no changes, return it unchanged.
        Copy every marker of the form [untranscribed …] exactly as written, in its place.
        """
    }

    /// The gap markers in `transcript` that `output` does not carry verbatim. A reply missing any of
    /// them would deliver a rewrite that hides untranscribed audio, so the caller falls back to the
    /// marked transcript.
    static func missingGapMarkers(output: String, transcript: String) -> [String] {
        transcript.matches(of: /\[untranscribed [^\[\]]*\]/)
            .map { String($0.output) }
            .filter { STTSegmentation.isGapMarker($0) && !output.contains($0) }
    }

    /// Trims the surrounding whitespace the output contract already forbids, and falls back to the
    /// raw transcript only when the model returns nothing — so a provider hiccup still delivers the
    /// dictation instead of pasting an empty string. The prior language-specific deflection scan was
    /// removed: it mis-fired on legitimate expand-style presets and never matched non-English output.
    static func finalText(output: String, transcript: String) -> String {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? transcript : trimmed
    }
}

/// One-shot chat-completion call applying a transformation preset's system prompt to a
/// transcript. Dispatches per `TransformProviderKind` to the wire shape that provider actually
/// speaks — OpenAI-compatible `/chat/completions` for Groq/OpenAI/OpenRouter/Mistral, the
/// Anthropic Messages API, or Google's `generateContent` — but it's always the same one-shot
/// call: one preset, one call, no chaining.
enum LLMClient {
    private static let openRouterBaseURL = URL(string: "https://openrouter.ai/api/v1")!  // fixed literal, always valid
    // fixed literal, always valid
    private static let anthropicMessagesURL = URL(string: "https://api.anthropic.com/v1/messages")!
    // fixed literal, always valid
    private static let googleBaseURL = URL(string: "https://generativelanguage.googleapis.com/v1beta")!

    /// Smallest output budget sent: the cap openwhispr, Daisy, and pipecat's Anthropic default ship
    /// for exactly this job, so a short dictation keeps the headroom it has always had.
    static let minimumOutputTokens = 4_096
    static let maximumOutputTokens = 32_768
    /// Room on top of the transcript for low-effort reasoning, which spends the same budget.
    static let reasoningOutputTokens = 2_048
    static let groqQwen38OutputTokens = 16_384

    /// Output budget for one transformation. No tokenizer in these model families emits more than one
    /// token per character of natural text, and a rewrite's output is the size of its input, so the
    /// transcript's character count bounds the visible output. Sent explicitly because an omitted
    /// field falls back to the provider's default — Groq's is 1,024 tokens, which cut a 668 s take's
    /// 5,778-character transcript at `finish_reason: length`.
    static func maxOutputTokens(transcriptCharacters: Int) -> Int {
        min(maximumOutputTokens, max(minimumOutputTokens, transcriptCharacters + reasoningOutputTokens))
    }

    static let maximumLocalSummaryTokens = 8_192

    static func localSummaryOutputTokens(transcriptCharacters: Int) -> Int {
        min(maximumLocalSummaryTokens, maxOutputTokens(transcriptCharacters: transcriptCharacters))
    }

    static let minimumTransformSeconds = 30
    /// Anthropic's guidance caps a non-streaming request at 10 minutes.
    static let maximumTransformSeconds = 600
    static let transformCharactersPerSecond = 75

    /// Deadline for one transform attempt, sized to the transcript so a long take's rewrite is not
    /// cut off while a short one still fails over to the raw transcript quickly.
    static func transformTimeout(transcriptCharacters: Int) -> Duration {
        .seconds(
            min(
                maximumTransformSeconds,
                minimumTransformSeconds + transcriptCharacters / transformCharactersPerSecond))
    }

    /// The human phrase for a cutoff no request field of ours controls.
    private static let providerOutputLimit = "the provider's output limit"

    /// The human phrase for a cutoff at the budget this request sent.
    private static func outputLimit(_ budget: Int) -> String { "its \(budget)-token output limit" }

    static func run(
        provider: TransformProviderKind, model: String, systemPrompt: String, transcript: String
    ) async throws -> String {
        let constrainedPrompt = TransformationContract.systemPrompt(userInstructions: systemPrompt)
        let output = try await runRaw(
            provider: provider, model: model, systemPrompt: constrainedPrompt, userMessage: transcript)
        return TransformationContract.finalText(output: output, transcript: transcript)
    }

    static func runRaw(
        provider: TransformProviderKind, model: String, systemPrompt: String, userMessage: String,
        keychainAccount: String? = nil, localOutputTokens: Int? = nil
    ) async throws -> String {
        switch provider {
        case .local:
            return try await LocalTextModelStore.shared.generate(
                modelID: model, systemPrompt: systemPrompt, userMessage: userMessage,
                maximumOutputTokens: localOutputTokens ?? maxOutputTokens(transcriptCharacters: userMessage.count),
                timeout: transformTimeout(transcriptCharacters: userMessage.count))
        case .groq:
            return try await runOpenAICompatible(
                provider: provider, baseURL: ProviderEndpoints.groq, model: model, systemPrompt: systemPrompt,
                transcript: userMessage, apiKey: apiKey(provider, account: keychainAccount))
        case .openai:
            return try await runOpenAICompatible(
                provider: provider, baseURL: ProviderEndpoints.openAI, model: model, systemPrompt: systemPrompt,
                transcript: userMessage, apiKey: apiKey(provider, account: keychainAccount))
        case .openRouter:
            return try await runOpenAICompatible(
                provider: provider, baseURL: openRouterBaseURL, model: model, systemPrompt: systemPrompt,
                transcript: userMessage, apiKey: apiKey(provider, account: keychainAccount))
        case .mistral:
            return try await runOpenAICompatible(
                provider: provider, baseURL: ProviderEndpoints.mistral, model: model, systemPrompt: systemPrompt,
                transcript: userMessage, apiKey: apiKey(provider, account: keychainAccount))
        case .anthropic:
            return try await runAnthropic(
                model: model, systemPrompt: systemPrompt, transcript: userMessage,
                apiKey: apiKey(provider, account: keychainAccount))
        case .google:
            return try await runGoogle(
                model: model, systemPrompt: systemPrompt, transcript: userMessage,
                apiKey: apiKey(provider, account: keychainAccount))
        }
    }

    private static func apiKey(_ provider: TransformProviderKind, account: String? = nil) throws -> String {
        let apiKey = (account ?? provider.keychainAccount).map { Keychain.get(account: $0) } ?? ""
        guard !apiKey.isEmpty else { throw LLMError.missingAPIKey(provider: provider.label) }
        return apiKey
    }

    // MARK: - OpenAI-compatible (Groq, OpenAI, OpenRouter, Mistral)

    /// Strips OpenRouter's vendor prefix so model checks see the bare OpenAI id
    /// ("openai/gpt-5.6-sol" → "gpt-5.6-sol").
    private static func bareModelID(_ model: String) -> String {
        let lowercased = model.lowercased()
        return lowercased.split(separator: "/").last.map(String.init) ?? lowercased
    }

    private static func rejectsTemperature(_ model: String) -> Bool {
        let bare = bareModelID(model)
        let isGPTReasoningModel = bare.hasPrefix("gpt-5") || bare.hasPrefix("gpt-6")
        return isGPTReasoningModel || isClaudeModel(bare, in: claudeModelsWithoutTemperature)
    }

    private static let claudeModelsWithoutTemperature = [
        "fable", "mythos", "opus-4-7", "opus-4-8", "opus-5", "sonnet-5", "haiku-5",
    ]
    private static let claudeModelsAlwaysThinking = ["fable", "mythos", "opus-5-5", "opus-5-6", "sonnet-5-6"]
    private static let claudeModelsWithOptionalThinking = ["opus-5", "sonnet-5", "haiku-5-5"]

    private static func isClaudeModel(_ model: String, in families: [String]) -> Bool {
        let bare = bareModelID(model).replacing(".", with: "-")
        return bare.hasPrefix("claude") && families.contains { bare.contains($0) }
    }

    private static func isClaudeSonnet55(_ model: String) -> Bool {
        isClaudeModel(model, in: ["sonnet-5-5"])
    }

    private static func lowestReasoningEffort(provider: TransformProviderKind, model: String) -> String? {
        let bare = bareModelID(model)
        if bare.hasPrefix("gpt-oss") { return "low" }
        if ["gpt-5.4", "gpt-5.5", "gpt-5.6"].contains(where: bare.hasPrefix) { return "none" }
        if bare.hasPrefix("gpt-6") {
            let acceptsNone = ["gpt-6-sol", "gpt-6-luna", "gpt-6.1-terra"].contains(where: bare.hasPrefix)
            return acceptsNone && !bare.hasSuffix("-pro") ? "none" : "low"
        }
        switch provider {
        case .groq: return bare.hasPrefix("qwen3") ? "none" : nil
        case .mistral: return bare == "mistral-large-latest" || bare.hasPrefix("mistral-large-4") ? "low" : nil
        case .openRouter:
            if isClaudeSonnet55(bare) || isClaudeModel(bare, in: claudeModelsAlwaysThinking) { return "low" }
            if isClaudeModel(bare, in: claudeModelsWithOptionalThinking) { return "none" }
            return lowestGeminiThinkingLevel(bare)
        case .openai, .anthropic, .google, .local: return nil
        }
    }

    private static func lowestGeminiThinkingLevel(_ model: String) -> String? {
        let bare = bareModelID(model)
        if bare.hasPrefix("gemini-helium") { return "minimal" }
        guard bare.hasPrefix("gemini-3") || bare.hasPrefix("gemini-4"), !bare.contains("flash-lite") else { return nil }
        return "low"
    }

    static func outputBudget(provider: TransformProviderKind, model: String, transcriptCharacters: Int) -> Int {
        let budget = maxOutputTokens(transcriptCharacters: transcriptCharacters)
        guard provider == .groq, bareModelID(model) == "qwen3.8-27b" else { return budget }
        return min(budget, groqQwen38OutputTokens)
    }

    /// OpenAI and Groq document `max_completion_tokens` (OpenAI rejects `max_tokens` on reasoning
    /// models); OpenRouter and Mistral document `max_tokens`.
    private static func usesMaxCompletionTokens(_ provider: TransformProviderKind) -> Bool {
        provider == .openai || provider == .groq
    }

    /// The exact JSON body `runOpenAICompatible` sends.
    static func openAICompatibleRequestBody(
        provider: TransformProviderKind, model: String, systemPrompt: String, transcript: String
    ) throws -> Data {
        struct Message: Encodable {
            let role: String
            let content: String
        }
        struct RequestBody: Encodable {
            let model: String
            let messages: [Message]
            // Optionals so models that reject a field can omit it entirely — `encodeIfPresent`
            // drops a nil field from the JSON rather than sending `"temperature": null`.
            let temperature: Double?
            let reasoningEffort: String?
            let maxCompletionTokens: Int?
            let maxTokens: Int?

            enum CodingKeys: String, CodingKey {
                case model, messages, temperature
                case reasoningEffort = "reasoning_effort"
                case maxCompletionTokens = "max_completion_tokens"
                case maxTokens = "max_tokens"
            }
        }
        let budget = outputBudget(provider: provider, model: model, transcriptCharacters: transcript.count)
        let requestBody = RequestBody(
            model: model,
            messages: [
                Message(role: "system", content: systemPrompt),
                Message(role: "user", content: transcript),
            ], temperature: rejectsTemperature(model) ? nil : 0.3,
            reasoningEffort: lowestReasoningEffort(provider: provider, model: model),
            maxCompletionTokens: usesMaxCompletionTokens(provider) ? budget : nil,
            maxTokens: usesMaxCompletionTokens(provider) ? nil : budget)
        return try JSONEncoder().encode(requestBody)
    }

    private static func runOpenAICompatible(
        provider: TransformProviderKind, baseURL: URL, model: String, systemPrompt: String, transcript: String,
        apiKey: String
    ) async throws -> String {
        let request = jsonPOSTRequest(
            url: baseURL.appending(path: "chat/completions"),
            headers: ["Authorization": "Bearer \(apiKey)"],
            bodyData: try openAICompatibleRequestBody(
                provider: provider, model: model, systemPrompt: systemPrompt, transcript: transcript))

        let data = try await httpData(
            for: request, timeout: transformTimeout(transcriptCharacters: transcript.count), category: .transform)
        return try parseOpenAICompatibleReply(
            data, endpoint: request.url?.absoluteString ?? "unknown endpoint",
            budget: outputBudget(provider: provider, model: model, transcriptCharacters: transcript.count))
    }

    /// A reply cut at the model's output limit is a half transformation — pasting it would silently
    /// truncate the user's dictation, so it is rejected and the raw transcript is delivered instead.
    static func parseOpenAICompatibleReply(_ data: Data, endpoint: String, budget: Int) throws -> String {
        struct ContentChunk: Decodable {
            let type: String
            let text: String?
        }
        struct MessageBody: Decodable {
            let content: String?
            let isRefused: Bool

            enum CodingKeys: String, CodingKey { case content, refusal }

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                let refusal = try container.decodeIfPresent(String.self, forKey: .refusal) ?? ""
                let chunks = try? container.decode([ContentChunk].self, forKey: .content)
                isRefused = !refusal.isEmpty || chunks?.contains { $0.type == "refusal" } == true
                if let chunks {
                    let texts = chunks.filter { $0.type == "text" }.compactMap(\.text)
                    content = texts.isEmpty ? nil : texts.joined()
                } else {
                    content = try container.decodeIfPresent(String.self, forKey: .content)
                }
            }
        }
        struct Choice: Decodable {
            let message: MessageBody
            let finishReason: String?

            enum CodingKeys: String, CodingKey {
                case message
                case finishReason = "finish_reason"
            }
        }
        struct ResponseBody: Decodable { let choices: [Choice] }
        let decoded = try decodeResponse(
            ResponseBody.self, from: data, endpoint: endpoint, category: .transform)
        guard let choice = decoded.choices.first else { throw LLMError.invalidResponse }
        switch choice.finishReason {
        case nil, "stop": break
        case "length", "model_length":
            Log.event(.transform, .notice, "transform.truncated finishReason=length budget=\(budget)")
            throw LLMError.outputTruncated(limit: outputLimit(budget))
        case let reason?:
            throw LLMError.blocked("The model's response ended: \(reason).")
        }
        guard !choice.message.isRefused else { throw LLMError.blocked("The model refused the request.") }
        guard let content = choice.message.content else { throw LLMError.invalidResponse }
        return content
    }

    // MARK: - Anthropic Messages API

    /// The exact JSON body `runAnthropic` sends.
    static func anthropicRequestBody(model: String, systemPrompt: String, transcript: String) throws -> Data {
        struct Message: Encodable {
            let role: String
            let content: String
        }
        struct Thinking: Encodable { let type: String }
        struct OutputConfig: Encodable { let effort: String }
        struct RequestBody: Encodable {
            let model: String
            let maxTokens: Int
            let system: String
            let messages: [Message]
            let thinking: Thinking?
            let outputConfig: OutputConfig?

            enum CodingKeys: String, CodingKey {
                case model, system, messages, thinking
                case maxTokens = "max_tokens"
                case outputConfig = "output_config"
            }
        }
        let alwaysThinks = isClaudeModel(model, in: claudeModelsAlwaysThinking)
        let thinkingOff = Thinking(type: isClaudeSonnet55(model) ? "between_tools" : "disabled")
        let requestBody = RequestBody(
            model: model, maxTokens: maxOutputTokens(transcriptCharacters: transcript.count), system: systemPrompt,
            messages: [Message(role: "user", content: transcript)],
            thinking: alwaysThinks ? nil : thinkingOff,
            outputConfig: alwaysThinks ? OutputConfig(effort: "low") : nil)
        return try JSONEncoder().encode(requestBody)
    }

    private static func runAnthropic(
        model: String, systemPrompt: String, transcript: String, apiKey: String
    ) async throws -> String {
        let request = jsonPOSTRequest(
            url: anthropicMessagesURL,
            headers: ["x-api-key": apiKey, "anthropic-version": "2023-06-01"],
            bodyData: try anthropicRequestBody(model: model, systemPrompt: systemPrompt, transcript: transcript))

        let data = try await httpData(
            for: request, timeout: transformTimeout(transcriptCharacters: transcript.count), category: .transform)
        return try parseAnthropicReply(
            data, endpoint: request.url?.absoluteString ?? "unknown endpoint",
            budget: maxOutputTokens(transcriptCharacters: transcript.count))
    }

    /// Anthropic reports a cutoff on the message that carries the partial text, so `stop_reason` has
    /// to be read *before* the text is handed back — otherwise a truncated rewrite pastes.
    ///
    /// A reply with no text block is a different failure and must not be reported as a token limit:
    /// a refusal, or a thinking-/tool-use-only body from a model reached through the "Custom…"
    /// escape hatch, cannot be fixed by shortening the transcript, which is exactly what the
    /// truncation advice tells the user to do. Same three-way split the Gemini parser makes.
    static func parseAnthropicReply(_ data: Data, endpoint: String, budget: Int) throws -> String {
        struct ContentBlock: Decodable {
            let type: String
            let text: String?
        }
        struct ResponseBody: Decodable {
            let content: [ContentBlock]
            let stopReason: String?

            enum CodingKeys: String, CodingKey {
                case content
                case stopReason = "stop_reason"
            }
        }
        let decoded = try decodeResponse(
            ResponseBody.self, from: data, endpoint: endpoint, category: .transform)
        let text = decoded.content.first { $0.type == "text" }?.text
        switch decoded.stopReason {
        case "max_tokens":
            Log.event(.transform, .notice, "transform.truncated finishReason=max_tokens budget=\(budget)")
            throw LLMError.outputTruncated(limit: outputLimit(budget))
        case "model_context_window_exceeded":
            throw LLMError.outputTruncated(limit: "the model's context window")
        case nil:
            guard let text else { throw LLMError.invalidResponse }
            return text
        case let reason?:
            guard let text, reason == "end_turn" || reason == "stop_sequence" else {
                throw LLMError.blocked("Anthropic response ended: \(reason).")
            }
            return text
        }
    }

    // MARK: - Google Gemini `generateContent`

    static func googleRequestBody(model: String, systemPrompt: String, transcript: String) throws -> Data {
        struct Part: Encodable { let text: String }
        struct SystemInstruction: Encodable { let parts: [Part] }
        struct Content: Encodable {
            let role: String
            let parts: [Part]
        }
        struct ThinkingConfig: Encodable { let thinkingLevel: String }
        struct GenerationConfig: Encodable { let thinkingConfig: ThinkingConfig }
        struct RequestBody: Encodable {
            let systemInstruction: SystemInstruction
            let contents: [Content]
            let generationConfig: GenerationConfig?
        }
        // No output budget: Gemini's default already equals the model's maximum (65,536 tokens).
        let requestBody = RequestBody(
            systemInstruction: SystemInstruction(parts: [Part(text: systemPrompt)]),
            contents: [Content(role: "user", parts: [Part(text: transcript)])],
            generationConfig: lowestGeminiThinkingLevel(model).map {
                GenerationConfig(thinkingConfig: ThinkingConfig(thinkingLevel: $0))
            })
        return try JSONEncoder().encode(requestBody)
    }

    private static func runGoogle(
        model: String, systemPrompt: String, transcript: String, apiKey: String
    ) async throws -> String {
        let url = googleBaseURL.appending(path: "models/\(model):generateContent")
        let request = jsonPOSTRequest(
            url: url, headers: ["x-goog-api-key": apiKey],
            bodyData: try googleRequestBody(model: model, systemPrompt: systemPrompt, transcript: transcript))

        let data = try await httpData(
            for: request, timeout: transformTimeout(transcriptCharacters: transcript.count), category: .transform)
        return try parseGoogleReply(data, endpoint: request.url?.absoluteString ?? "unknown endpoint")
    }

    /// Gemini reports a cutoff on the candidate that carries the partial text, so the finish reason
    /// has to be read *before* the text is handed back — otherwise a truncated rewrite pastes.
    static func parseGoogleReply(_ data: Data, endpoint: String) throws -> String {
        struct ResponsePart: Decodable { let text: String? }
        struct ResponseContent: Decodable { let parts: [ResponsePart]? }
        struct Candidate: Decodable {
            let content: ResponseContent?
            let finishReason: String?
        }
        struct PromptFeedback: Decodable { let blockReason: String? }
        struct ResponseBody: Decodable {
            let candidates: [Candidate]?
            let promptFeedback: PromptFeedback?
        }
        let decoded = try decodeResponse(
            ResponseBody.self, from: data, endpoint: endpoint, category: .transform)
        if let blockReason = decoded.promptFeedback?.blockReason {
            throw LLMError.blocked("Gemini blocked the request (\(blockReason)).")
        }
        let candidate = decoded.candidates?.first
        let text = candidate?.content?.parts?.first?.text
        switch candidate?.finishReason {
        case "MAX_TOKENS":
            Log.event(.transform, .notice, "transform.truncated finishReason=MAX_TOKENS")
            throw LLMError.outputTruncated(limit: providerOutputLimit)
        case nil:
            guard let text else { throw LLMError.invalidResponse }
            return text
        case let reason?:
            guard let text, reason == "STOP" else {
                throw LLMError.blocked("Gemini response ended: \(reason).")
            }
            return text
        }
    }
}

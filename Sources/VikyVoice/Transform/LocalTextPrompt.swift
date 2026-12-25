import Foundation

enum LocalTextPromptPart: Equatable, Sendable {
    case control(String)
    case content(String)
}

enum LocalTextPrompt {
    static let stopControl = "<|im_end|>"
    static let stopTokenID = 151_645

    static func parts(systemPrompt: String, userMessage: String) -> [LocalTextPromptPart] {
        [
            .control("<|im_start|>"), .content("system\n" + systemPrompt), .control(stopControl),
            .content("\n"),
            .control("<|im_start|>"), .content("user\n" + userMessage), .control(stopControl),
            .content("\n"),
            .control("<|im_start|>"), .content("assistant\n"),
        ]
    }

    static var controls: Set<String> {
        Set(
            parts(systemPrompt: "", userMessage: "").compactMap { part in
                if case .control(let text) = part { return text }
                return nil
            })
    }
}

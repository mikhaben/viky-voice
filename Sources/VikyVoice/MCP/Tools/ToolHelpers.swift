import Foundation
import MCP

// Cross-group plumbing for the MCP tool catalog: the tier→annotations mapping every tool
// declares, the argument accessors, and the JSON/failure result builders. Anything two or more
// tool-group files reach for lives here; group-local helpers stay private to their own file.

extension MCPToolCatalog {
    static func annotations(for tier: MCPToolTier) -> Tool.Annotations {
        switch tier {
        case .read:
            return Tool.Annotations(readOnlyHint: true)
        case .write:
            return Tool.Annotations(readOnlyHint: false, destructiveHint: false)
        case .destructive:
            return Tool.Annotations(readOnlyHint: false, destructiveHint: true)
        }
    }
}

// MARK: - Argument + result helpers

extension MCPToolCatalog {
    static func stringArg(_ args: [String: Value], _ key: String) -> String? {
        args[key]?.stringValue
    }

    static func intArg(_ args: [String: Value], _ key: String) -> Int? {
        args[key]?.intValue
    }

    static func stringArrayArg(_ args: [String: Value], _ key: String) -> [String]? {
        args[key]?.arrayValue?.compactMap { $0.stringValue }
    }

    static func failure(_ message: String) -> CallTool.Result {
        CallTool.Result(content: [.text(text: message, annotations: nil, _meta: nil)], isError: true)
    }

    static func json<T: Encodable>(_ value: T) -> CallTool.Result {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        guard let data = try? encoder.encode(value), let text = String(data: data, encoding: .utf8) else {
            return failure("Failed to encode the tool result.")
        }
        return CallTool.Result(content: [.text(text: text, annotations: nil, _meta: nil)])
    }
}

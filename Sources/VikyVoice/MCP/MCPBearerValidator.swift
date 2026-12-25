import Foundation
import MCP

/// The custom leg of the SDK validation pipeline: a shared-secret `Authorization: Bearer <token>`
/// check, ordered right after `OriginValidator` and before the Accept/Content-Type/protocol
/// validators. The expected token is value-captured at server start (validators are sync + Sendable
/// and cannot read live state), so rotating the token means restarting the server.
struct MCPBearerValidator: HTTPRequestValidator {
    /// The token every request must present, or `nil` when the user has turned authentication off —
    /// in which case this validator waves everything through.
    let expectedToken: String?

    func validate(_ request: HTTPRequest, context: HTTPValidationContext) -> HTTPResponse? {
        guard let expectedToken else { return nil }  // auth disabled

        guard let header = request.header(HTTPHeaderName.authorization) else {
            return unauthorized("Missing Authorization header")
        }

        let parts = header.split(separator: " ", maxSplits: 1).map(String.init)
        guard parts.count == 2,
            parts[0].caseInsensitiveCompare("Bearer") == .orderedSame
        else {
            return unauthorized("Malformed Authorization header; expected 'Bearer <token>'")
        }

        guard Self.constantTimeEquals(parts[1], expectedToken) else {
            return unauthorized("Invalid bearer token")
        }
        return nil
    }

    private func unauthorized(_ message: String) -> HTTPResponse {
        .error(statusCode: 401, .invalidRequest(message))
    }

    /// Compares two strings in time independent of where they first differ, so a network attacker
    /// can't recover the token byte-by-byte from response timing. Always walks the full length of
    /// the longer input; a length mismatch is folded in without an early return.
    static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        var difference: UInt8 = a.count == b.count ? 0 : 1
        let count = max(a.count, b.count)
        var index = 0
        while index < count {
            let x = index < a.count ? a[index] : 0
            let y = index < b.count ? b[index] : 0
            difference |= (x ^ y)
            index += 1
        }
        return difference == 0
    }
}

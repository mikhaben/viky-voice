import Foundation
import MCP
import Testing

@testable import VikyVoice

@Suite("MCP bearer validator")
struct MCPBearerValidatorTests {
    private let context = HTTPValidationContext(httpMethod: "POST")

    private func request(auth: String?) -> HTTPRequest {
        var headers: [String: String] = [:]
        if let auth { headers["Authorization"] = auth }
        return HTTPRequest(method: "POST", headers: headers, body: Data("{}".utf8), path: "/mcp")
    }

    @Test("a matching Bearer token passes")
    func matching() {
        let validator = MCPBearerValidator(expectedToken: "secret-token")
        #expect(validator.validate(request(auth: "Bearer secret-token"), context: context) == nil)
    }

    @Test("the Bearer scheme is matched case-insensitively")
    func schemeCaseInsensitive() {
        let validator = MCPBearerValidator(expectedToken: "secret-token")
        #expect(validator.validate(request(auth: "bearer secret-token"), context: context) == nil)
    }

    @Test("a mismatched token is rejected with 401")
    func mismatch() {
        let validator = MCPBearerValidator(expectedToken: "secret-token")
        #expect(validator.validate(request(auth: "Bearer wrong-token"), context: context)?.statusCode == 401)
    }

    @Test("an absent Authorization header is rejected with 401")
    func absent() {
        let validator = MCPBearerValidator(expectedToken: "secret-token")
        #expect(validator.validate(request(auth: nil), context: context)?.statusCode == 401)
    }

    @Test("malformed Authorization headers are rejected with 401")
    func malformed() {
        let validator = MCPBearerValidator(expectedToken: "secret-token")
        #expect(validator.validate(request(auth: "secret-token"), context: context)?.statusCode == 401)
        #expect(validator.validate(request(auth: "Basic secret-token"), context: context)?.statusCode == 401)
        #expect(validator.validate(request(auth: "Bearer"), context: context)?.statusCode == 401)
    }

    @Test("auth disabled lets every request through")
    func authOff() {
        let validator = MCPBearerValidator(expectedToken: nil)
        #expect(validator.validate(request(auth: nil), context: context) == nil)
        #expect(validator.validate(request(auth: "Bearer anything"), context: context) == nil)
        #expect(validator.validate(request(auth: "garbage"), context: context) == nil)
    }

    @Test("constant-time compare matches only identical strings")
    func constantTimeCompare() {
        #expect(MCPBearerValidator.constantTimeEquals("abc123", "abc123"))
        #expect(MCPBearerValidator.constantTimeEquals("", ""))
        #expect(MCPBearerValidator.constantTimeEquals("abc", "abd") == false)
        #expect(MCPBearerValidator.constantTimeEquals("abc", "abcd") == false)  // length mismatch
        #expect(MCPBearerValidator.constantTimeEquals("x", "") == false)
    }
}

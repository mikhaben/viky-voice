import Foundation
import Testing

@testable import VikyVoice

/// `extractProviderErrorMessage` pulls a human-readable message out of the various JSON error
/// shapes cloud providers return, in priority order, before the non-2xx path falls back to a raw
/// body prefix.
struct HTTPErrorExtractionTests {
    @Test("nested error.message wins over every other shape")
    func nestedErrorMessage() {
        let data = Data(#"{"error": {"message": "invalid api key", "type": "auth_error"}}"#.utf8)
        #expect(extractProviderErrorMessage(from: data) == "invalid api key")
    }

    @Test("a flat top-level message is extracted")
    func flatMessage() {
        let data = Data(#"{"message": "model not found"}"#.utf8)
        #expect(extractProviderErrorMessage(from: data) == "model not found")
    }

    @Test("FastAPI/Pydantic detail[] joins field: msg with a semicolon")
    func pydanticDetailArray() {
        let data = Data(
            #"{"detail": [{"loc": ["body", "file"], "msg": "field required"}, {"loc": ["query", "model"], "msg": "invalid"}]}"#
                .utf8)
        #expect(extractProviderErrorMessage(from: data) == "file: field required; model: invalid")
    }

    @Test("a detail[] item with no loc falls back to the bare msg")
    func detailWithoutLoc() {
        let data = Data(#"{"detail": [{"msg": "something went wrong"}]}"#.utf8)
        #expect(extractProviderErrorMessage(from: data) == "something went wrong")
    }

    @Test("error as a bare string is used last")
    func bareStringError() {
        let data = Data(#"{"error": "rate limit exceeded"}"#.utf8)
        #expect(extractProviderErrorMessage(from: data) == "rate limit exceeded")
    }

    @Test("non-JSON body returns nil")
    func nonJSONBody() {
        let data = Data("<html>Bad Gateway</html>".utf8)
        #expect(extractProviderErrorMessage(from: data) == nil)
    }

    @Test("a top-level JSON array returns nil")
    func topLevelArray() {
        let data = Data(#"[{"message": "not a real shape here"}]"#.utf8)
        #expect(extractProviderErrorMessage(from: data) == nil)
    }

    @Test("a JSON object with none of the recognized keys returns nil")
    func noRecognizedKeys() {
        let data = Data(#"{"status": "failed", "code": 42}"#.utf8)
        #expect(extractProviderErrorMessage(from: data) == nil)
    }

    @Test("unexpectedBody strips a credentialed endpoint URL from its errorDescription")
    func unexpectedBodyRedactsCredential() throws {
        struct Dummy: Decodable { let text: String }
        let nonJSON = Data("<html>Bad Gateway</html>".utf8)
        let endpoint = "https://user:secretpass@stt.example.com/v1/audio/transcriptions?key=SECRETKEY"
        let thrown = #expect(throws: HTTPError.self) {
            try decodeResponse(Dummy.self, from: nonJSON, endpoint: endpoint)
        }
        // The redaction lives in the thrown error, not just the log line: this string is surfaced in
        // a notification and persisted to recordings.json, so a credential in a custom base URL must
        // already be gone by the time the error exists.
        let description = try #require(thrown?.errorDescription)
        #expect(description.contains("secretpass") == false)
        #expect(description.contains("SECRETKEY") == false)
        #expect(description.contains("stt.example.com"))  // the diagnostic host survives
    }

    @Test("unexpectedBody masks a key echoed in the response body")
    func unexpectedBodyRedactsBodyKey() throws {
        struct Dummy: Decodable { let text: String }
        // A gateway/proxy error page that echoes the caller's Authorization header: not valid JSON, so
        // it rewraps as unexpectedBody, whose body is persisted to recordings.json. The token must be
        // masked in the thrown error, the same way the paired log line masks it.
        let body = Data("error: Authorization: Bearer sk-abc123def456ghi789 was rejected".utf8)
        let thrown = #expect(throws: HTTPError.self) {
            try decodeResponse(Dummy.self, from: body, endpoint: "https://api.example.com/v1")
        }
        let description = try #require(thrown?.errorDescription)
        #expect(description.contains("sk-abc123def456ghi789") == false)
        #expect(description.contains("was rejected"))  // the non-secret remainder stays readable
    }

    @Test("decodeResponse decodes a valid body under the default and an explicit category")
    func decodeResponseCategoryParameter() throws {
        struct Payload: Decodable { let text: String }
        let data = Data(#"{"text": "hi"}"#.utf8)
        let defaultCategory = try decodeResponse(Payload.self, from: data, endpoint: "https://api.example.com")
        let explicitCategory = try decodeResponse(
            Payload.self, from: data, endpoint: "https://api.example.com", category: .transform)
        #expect(defaultCategory.text == "hi")
        #expect(explicitCategory.text == "hi")
    }
}

import Foundation
import Testing

@testable import VikyVoice

@Suite("MCP request gate")
struct MCPGateTests {
    @Test("a top-level JSON array is rejected as a forbidden batch (400)")
    func batchArray() {
        let body = Data("[{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/list\"}]".utf8)
        #expect(MCPRequestGate.isTopLevelArray(body))
        #expect(MCPRequestGate.reject(path: "/mcp", body: body)?.statusCode == 400)
    }

    @Test("leading whitespace before the array bracket still rejects (400)")
    func batchArrayLeadingWhitespace() {
        let body = Data("  \n\t [1, 2, 3]".utf8)
        #expect(MCPRequestGate.isTopLevelArray(body))
        #expect(MCPRequestGate.reject(path: "/mcp", body: body)?.statusCode == 400)
    }

    @Test("a JSON object body passes the gate")
    func objectPasses() {
        let body = Data("{\"jsonrpc\":\"2.0\",\"method\":\"initialize\"}".utf8)
        #expect(MCPRequestGate.isTopLevelArray(body) == false)
        #expect(MCPRequestGate.reject(path: "/mcp", body: body) == nil)
    }

    @Test("an oversize body is rejected with 413")
    func oversize() {
        let body = Data(count: MCPRequestGate.maxBodyBytes + 1)
        #expect(MCPRequestGate.reject(path: "/mcp", body: body)?.statusCode == 413)
    }

    @Test("a non-array body at exactly the cap is allowed")
    func atCap() {
        var body = Data(count: MCPRequestGate.maxBodyBytes)
        body[0] = 0x7B  // '{' so it is not classified as a batch
        #expect(MCPRequestGate.reject(path: "/mcp", body: body) == nil)
    }

    @Test("a non-/mcp path is 404")
    func wrongPath() {
        #expect(MCPRequestGate.reject(path: "/", body: Data("{}".utf8))?.statusCode == 404)
        #expect(MCPRequestGate.reject(path: "/mcp/extra", body: Data("{}".utf8))?.statusCode == 404)
    }

    @Test("an empty body on the right path passes the gate")
    func emptyBody() {
        #expect(MCPRequestGate.reject(path: "/mcp", body: nil) == nil)
        #expect(MCPRequestGate.reject(path: "/mcp", body: Data())?.statusCode == nil)
    }
}

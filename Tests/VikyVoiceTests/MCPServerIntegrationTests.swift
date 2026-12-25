import Foundation
import MCP
import Network
import Testing
import VikyEngineCore

@testable import VikyVoice

/// Spins the real `MCPHTTPListener` + `MCPServerEngine` (SDK `Server` + stateless transport +
/// validation pipeline) on an OS-assigned ephemeral port and drives it over real HTTP with
/// URLSession. No sleeps: readiness is deterministic because `engine.start()` and `listener.start()`
/// are awaited before the first request.
@MainActor
@Suite("MCP server integration")
struct MCPServerIntegrationTests {
    private let initializeBody = """
        {"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25",\
        "capabilities":{},"clientInfo":{"name":"integration-test","version":"1.0"}}}
        """
    private let toolsListBody = #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#

    @Test("initialize, tools/list, tools/call, auth, origin, batch, re-init, and keep-alive")
    func endToEnd() async throws {
        let token = "test-" + UUID().uuidString
        let pipeline = StandardValidationPipeline(validators: [
            OriginValidator.localhost(),
            MCPBearerValidator(expectedToken: token),
            AcceptHeaderValidator(mode: .jsonOnly),
            ContentTypeValidator(),
            ProtocolVersionValidator(),
        ])
        let engine = MCPServerEngine(
            registry: .placeholder(),
            pipeline: pipeline,
            name: "Viky Voice",
            version: "test",
            instructionsProvider: { "" }
        )
        await engine.start()

        let listener = MCPHTTPListener()
        try await listener.start(port: 0) { [engine] request in
            await engine.handle(request)
        }
        let port = try #require(listener.boundPort, "listener did not report a bound port")
        let session = URLSession(configuration: .ephemeral)

        // initialize with a valid token succeeds.
        let initialize = await send(session, port: port, body: initializeBody, token: token)
        #expect(initialize?.status == 200)

        // tools/list with the token lists the placeholder ping tool.
        let list = await send(session, port: port, body: toolsListBody, token: token)
        #expect(list?.status == 200)
        #expect(list?.text.contains("ping") == true)

        // Without the token, the bearer validator rejects with 401.
        let noAuth = await send(session, port: port, body: toolsListBody, token: nil)
        #expect(noAuth?.status == 401)

        // A present-but-disallowed Origin trips DNS-rebinding protection with 403.
        let evilOrigin = await send(
            session, port: port, body: toolsListBody, token: token, origin: "http://evil.example")
        #expect(evilOrigin?.status == 403)

        // A top-level JSON array (forbidden batch) is rejected by the gate with 400.
        let batch = await send(
            session, port: port,
            body: #"[{"jsonrpc":"2.0","id":9,"method":"tools/list"}]"#, token: token)
        #expect(batch?.status == 400)

        // tools/call ping returns "pong".
        let call = await send(
            session, port: port,
            body: #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"ping","arguments":{}}}"#,
            token: token)
        #expect(call?.status == 200)
        #expect(call?.text.contains("pong") == true)

        // A second initialize (reconnecting/fresh client) succeeds — the re-init rebuild path.
        let reinit = await send(session, port: port, body: initializeBody, token: token)
        #expect(reinit?.status == 200)
        let listAfterReinit = await send(
            session, port: port,
            body: #"{"jsonrpc":"2.0","id":4,"method":"tools/list"}"#, token: token)
        #expect(listAfterReinit?.status == 200)

        // Two sequential requests over the same URLSession exercise keep-alive connection reuse.
        let first = await send(session, port: port, body: toolsListBody, token: token)
        let second = await send(session, port: port, body: toolsListBody, token: token)
        #expect(first?.status == 200)
        #expect(second?.status == 200)

        await listener.stop()
        await engine.stop()
    }

    @Test("a rejected initialize cannot rebuild the server or overwrite the recorded client name")
    func rejectedInitializeIsInert() async throws {
        let token = "test-" + UUID().uuidString
        let pipeline = StandardValidationPipeline(validators: [
            OriginValidator.localhost(),
            MCPBearerValidator(expectedToken: token),
            AcceptHeaderValidator(mode: .jsonOnly),
            ContentTypeValidator(),
            ProtocolVersionValidator(),
        ])
        let engine = MCPServerEngine(
            registry: .placeholder(), pipeline: pipeline,
            name: "Viky Voice", version: "test", instructionsProvider: { "" })
        await engine.start()

        let listener = MCPHTTPListener()
        try await listener.start(port: 0) { [engine] request in await engine.handle(request) }
        let port = try #require(listener.boundPort, "listener did not report a bound port")
        let session = URLSession(configuration: .ephemeral)

        // A valid initialize establishes the session and records the client name.
        let good = await send(session, port: port, body: initializeBody, token: token)
        #expect(good?.status == 200)
        #expect(engine.lastClientName == "integration-test")

        // A second initialize carrying a *different* client name, but unauthenticated, is rejected
        // before the initialize sniff — so it neither rebuilds the server nor relabels the client.
        let attackerInit = """
            {"jsonrpc":"2.0","id":10,"method":"initialize","params":{"protocolVersion":"2025-11-25",\
            "capabilities":{},"clientInfo":{"name":"attacker","version":"1.0"}}}
            """
        let noAuth = await send(session, port: port, body: attackerInit, token: nil)
        #expect(noAuth?.status == 401)
        #expect(engine.lastClientName == "integration-test")

        // Same again with an evil Origin (403 from the Origin validator, still pre-sniff).
        let evilOrigin = await send(
            session, port: port, body: attackerInit, token: token, origin: "http://evil.example")
        #expect(evilOrigin?.status == 403)
        #expect(engine.lastClientName == "integration-test")

        // The authenticated session was never torn down by those rejects: tools/list still works.
        let list = await send(session, port: port, body: toolsListBody, token: token)
        #expect(list?.status == 200)
        #expect(list?.text.contains("ping") == true)

        await listener.stop()
        await engine.stop()
    }

    @Test("a request head declaring an over-cap Content-Length is refused with 413 before any body")
    func oversizedContentLengthRejected() async throws {
        let token = "test-" + UUID().uuidString
        let pipeline = StandardValidationPipeline(validators: [
            OriginValidator.localhost(),
            MCPBearerValidator(expectedToken: token),
            AcceptHeaderValidator(mode: .jsonOnly),
            ContentTypeValidator(),
            ProtocolVersionValidator(),
        ])
        let engine = MCPServerEngine(
            registry: .placeholder(), pipeline: pipeline,
            name: "Viky Voice", version: "test", instructionsProvider: { "" })
        await engine.start()

        let listener = MCPHTTPListener()
        try await listener.start(port: 0) { [engine] request in await engine.handle(request) }
        let port = try #require(listener.boundPort, "listener did not report a bound port")

        // Send *only* the request head with an over-cap Content-Length and never the body: the
        // listener's head check must answer 413 straight away. (Sending the whole oversized body via
        // URLSession would race the server's close against the still-uploading client — the head
        // alone is deterministic and still exercises the pre-buffer rejection.)
        let head = [
            "POST /mcp HTTP/1.1",
            "Host: 127.0.0.1:\(port)",
            "Content-Type: application/json",
            "Accept: application/json",
            "Authorization: Bearer \(token)",
            "Content-Length: \(MCPRequestGate.maxBodyBytes + 1)",
            "Connection: close",
            "", "",
        ].joined(separator: "\r\n")
        let response = try #require(await sendRaw(port: port, request: head))
        #expect(response.contains("413"))

        await listener.stop()
        await engine.stop()
    }

    @Test("live HTTP server serves list_meetings and get_meeting on an ephemeral port")
    func liveServerServesListAndGetMeetings() async throws {
        let isolated = IsolatedStore()
        defer { isolated.removeFiles() }
        let meetingsDir = isolated.directory.appending(path: "Meetings")
        try FileManager.default.createDirectory(at: meetingsDir, withIntermediateDirectories: true)
        let meetingStore = MeetingStore(rootURL: meetingsDir, playbackEncoder: { _, _ in })
        let speakerStore = MeetingSpeakerStore(fileURL: meetingsDir.appending(path: "speakers.json"))
        let appState = AppState(store: isolated.store)
        let coordinator = MeetingCoordinator(
            appState: appState, store: meetingStore, speakerStore: speakerStore, resolveLabelling: { _ in nil })
        defer { coordinator.stopMeetingMonitor() }
        appState.configureMeetingCoordinator(coordinator)

        let seg1 = try #require(
            MeetingTranscriptSegment(
                source: .microphone, startSeconds: 2, endSeconds: 5, text: "HTTP integration agenda"))
        let seg2 = try #require(
            MeetingTranscriptSegment(
                source: .system, startSeconds: 6, endSeconds: 10, text: "Looks great to me", speakerID: "spk-http"))
        var entry = try await meetingStore.begin(
            provider: MeetingProviderSnapshot(provider: .localParakeet),
            startedAt: Date(timeIntervalSince1970: 1_788_000_000))
        entry.state = .completed
        entry.durationSeconds = 42
        entry.segments = [seg1, seg2]
        entry.primaryTranscriptionComplete = true
        try await meetingStore.persist(entry)
        try await speakerStore.rename(id: "spk-http", to: "Nadia")

        let suite = "mcp-http-meetings-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: SettingsKeys.mcpToolsMeetings)

        let token = "test-" + UUID().uuidString
        let pipeline = StandardValidationPipeline(validators: [
            OriginValidator.localhost(),
            MCPBearerValidator(expectedToken: token),
            AcceptHeaderValidator(mode: .jsonOnly),
            ContentTypeValidator(),
            ProtocolVersionValidator(),
        ])
        let registry = MCPToolRegistry.live(
            appState: appState, requestApproval: { _ in .denied }, defaults: defaults)
        let engine = MCPServerEngine(
            registry: registry, pipeline: pipeline,
            name: "Viky Voice", version: "test", instructionsProvider: { "" })
        await engine.start()

        let listener = MCPHTTPListener()
        try await listener.start(port: 0) { [engine] request in await engine.handle(request) }
        defer {
            Task {
                await listener.stop()
                await engine.stop()
            }
        }
        let port = try #require(listener.boundPort, "listener did not report a bound port")
        let session = URLSession(configuration: .ephemeral)

        let initReply = await send(session, port: port, body: initializeBody, token: token)
        #expect(initReply?.status == 200)

        let listMeetingsBody =
            #"{"jsonrpc":"2.0","id":20,"method":"tools/call","params":{"name":"list_meetings","arguments":{}}}"#
        let listReply = await send(session, port: port, body: listMeetingsBody, token: token)
        #expect(listReply?.status == 200)
        #expect(listReply?.text.contains(entry.id.uuidString) == true)
        #expect(listReply?.text.contains("Nadia") == true)

        let getMeetingBody = """
            {"jsonrpc":"2.0","id":21,"method":"tools/call","params":{"name":"get_meeting","arguments":{"id":"\(entry.id.uuidString)"}}}
            """
        let getReply = await send(session, port: port, body: getMeetingBody, token: token)
        #expect(getReply?.status == 200)
        #expect(getReply?.text.contains("HTTP integration agenda") == true)
        #expect(getReply?.text.contains("Looks great to me") == true)
        #expect(getReply?.text.contains(token) == false)

        await listener.stop()
        await engine.stop()
    }

    // MARK: - Helper

    /// Opens a raw TCP connection, writes `request` verbatim, and returns the server's response text
    /// (status line + headers). Used to drive the byte-level rejection paths a high-level HTTP client
    /// can't express (e.g. a declared Content-Length with no body).
    private func sendRaw(port: Int, request: String) async -> String? {
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(port)) else { return nil }
        let connection = NWConnection(host: "127.0.0.1", port: nwPort, using: .tcp)
        return await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
            let lock = NSLock()
            nonisolated(unsafe) var resumed = false
            @Sendable func finish(_ value: String?) {
                lock.lock()
                let already = resumed
                resumed = true
                lock.unlock()
                guard !already else { return }
                connection.cancel()
                continuation.resume(returning: value)
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    connection.send(content: Data(request.utf8), completion: .contentProcessed { _ in })
                    connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, _, _ in
                        finish(data.flatMap { String(data: $0, encoding: .utf8) })
                    }
                case .failed, .cancelled:
                    finish(nil)
                default:
                    break
                }
            }
            connection.start(queue: .global())
        }
    }

    private struct Reply {
        let status: Int
        let text: String
    }

    private func send(
        _ session: URLSession,
        port: Int,
        body: String,
        token: String?,
        origin: String? = nil
    ) async -> Reply? {
        guard let url = URL(string: "http://127.0.0.1:\(port)/mcp") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let origin { request.setValue(origin, forHTTPHeaderField: "Origin") }
        request.httpBody = Data(body.utf8)

        guard let (data, response) = try? await session.data(for: request),
            let http = response as? HTTPURLResponse
        else { return nil }
        return Reply(status: http.statusCode, text: String(decoding: data, as: UTF8.self))
    }
}

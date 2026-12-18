import Foundation
import MCP
@preconcurrency import NIOCore
@preconcurrency import NIOHTTP1
@preconcurrency import NIOPosix

/// The pre-transport gate: cheap, socket-free checks that reject a request before it ever reaches
/// the MCP `StatelessHTTPServerTransport`. Kept as a pure type so the rejection rules can be
/// unit-tested without standing up a listener (see `MCPGateTests`).
enum MCPRequestGate {
    /// The only path the server answers; anything else is a 404.
    static let endpointPath = "/mcp"

    /// The body-size cap. The listener enforces this pre-buffer — at `.head` from `Content-Length`
    /// and cumulatively as `.body` chunks arrive (see `MCPChannelHandler`) — so an oversized body
    /// never fully lands in memory; the check here is a post-hoc backstop for any body that reaches
    /// the gate. Real MCP requests are a few KB; a megabyte is already absurd for JSON-RPC.
    static let maxBodyBytes = 1_048_576  // 1 MB

    /// Returns a rejection response when the request must not reach the transport, or `nil` to let
    /// it through. Order matters: wrong path first (nothing else is worth checking), then size,
    /// then the batch guard.
    static func reject(path: String, body: Data?) -> HTTPResponse? {
        guard path == endpointPath else {
            return .error(statusCode: 404, .invalidRequest("Not Found"))
        }
        if let body, body.count > maxBodyBytes {
            return .error(statusCode: 413, .invalidRequest("Payload Too Large"))
        }
        if let body, isTopLevelArray(body) {
            // MCP 2025-11-25 forbids JSON-RPC batches; the SDK would otherwise decode a top-level
            // array as a batch. Reject at the door with 400 rather than let it through.
            return .error(statusCode: 400, .invalidRequest("JSON-RPC batches are not supported"))
        }
        return nil
    }

    /// Whether the first non-whitespace byte is `[` — a top-level JSON array, i.e. a batch. Scans
    /// bytes (not a full JSON parse) so a malformed/oversize body is cheap to classify.
    static func isTopLevelArray(_ body: Data) -> Bool {
        for byte in body {
            switch byte {
            case 0x20, 0x09, 0x0A, 0x0D:  // space, tab, LF, CR
                continue
            default:
                return byte == 0x5B  // '['
            }
        }
        return false
    }
}

/// A minimal NIOHTTP1 listener that binds `127.0.0.1` only and forwards `POST /mcp` bodies to a
/// caller-supplied async handler (the MCP transport). Cribbed from the SDK's own
/// `MCPConformance/Server/HTTPApp.swift` adapter, trimmed to the stateless single-endpoint case and
/// hardened per the plan: 1-thread event-loop group, the pre-transport `MCPRequestGate`, a 150 s
/// idle-connection timeout (above the destructive-tool approval park), explicit `Content-Length` on
/// every response, and keep-alive honored.
///
/// `@MainActor` because its owner (`MCPServerController`) and its callers are — the actual I/O runs
/// on the NIO event-loop threads, so the (infrequent) `start`/`stop` awaits never block the main
/// actor and the per-request handling never touches this instance off-thread.
@MainActor
final class MCPHTTPListener {
    /// The transport-forwarding entry point. `@Sendable` because it is invoked from the NIO event
    /// loop's request Task; the controller's closure hops to `@MainActor` inside.
    typealias Handler = @Sendable (HTTPRequest) async -> HTTPResponse

    private var group: MultiThreadedEventLoopGroup?
    private var channel: Channel?

    /// The port the listener actually bound. With `port: 0` the OS assigns an ephemeral port, read
    /// back here so tests can address the running server without racing on a fixed port.
    var boundPort: Int? { channel?.localAddress?.port }

    /// Binds `127.0.0.1:<port>` and starts accepting connections. A bind failure (port in use)
    /// propagates as a thrown error so the controller can surface it as an `.error` status.
    func start(port: Int, handler: @escaping Handler) async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let bootstrap = ServerBootstrap(group: group)
            .serverChannelOption(ChannelOptions.backlog, value: 256)
            .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { channel in
                // The initializer already runs on the child channel's event loop, so build the
                // pipeline synchronously there — the handlers (one of them NIO's non-Sendable
                // `IdleStateHandler`) never cross a concurrency boundary this way.
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.configureHTTPServerPipeline()
                    // The idle timeout must stay above `MCPServerController`'s approval timeout (120 s):
                    // a destructive tool call parks awaiting the user's Accept/Reject for up to that
                    // long, and closing the connection on idle first would hand the client a socket
                    // close with no result even though the approved mutation still runs.
                    try channel.pipeline.syncOperations.addHandler(
                        IdleStateHandler(allTimeout: .seconds(150)))
                    try channel.pipeline.syncOperations.addHandler(
                        MCPChannelHandler(handler: handler))
                }
            }
            .childChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelOption(ChannelOptions.maxMessagesPerRead, value: 1)

        do {
            // Bind to the loopback interface only — the server must never be reachable off-host.
            self.channel = try await bootstrap.bind(host: "127.0.0.1", port: port).get()
            self.group = group
        } catch {
            try? await group.shutdownGracefully()
            throw error
        }
    }

    func stop() async {
        try? await channel?.close()
        channel = nil
        try? await group?.shutdownGracefully()
        group = nil
    }
}

/// Converts between NIO's HTTP types and the SDK's framework-agnostic `HTTPRequest`/`HTTPResponse`,
/// applying `MCPRequestGate` before handing the request to the async handler. `@unchecked Sendable`
/// with `nonisolated(unsafe)` channel context follows the SDK's own adapter: NIO's context is only
/// ever touched back on its event loop.
private final class MCPChannelHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart

    private let handler: MCPHTTPListener.Handler
    private var head: HTTPRequestHead?
    private var bodyBuffer: ByteBuffer?
    /// Running total of body bytes buffered for the current request, enforced against
    /// `MCPRequestGate.maxBodyBytes` as chunks arrive so an oversized body is refused mid-stream
    /// instead of after the whole thing lands in memory.
    private var bufferedBytes = 0
    /// Set once a 413 has been sent and the connection is closing: the rest of the request's body
    /// and its terminator are dropped rather than processed.
    private var rejected = false

    init(handler: @escaping MCPHTTPListener.Handler) {
        self.handler = handler
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        switch unwrapInboundIn(data) {
        case .head(let head):
            self.head = head
            self.bufferedBytes = 0
            self.rejected = false
            self.bodyBuffer = context.channel.allocator.buffer(capacity: 0)
            // If the client declares an over-cap body up front, refuse it before buffering a byte.
            if let declared = head.headers.first(name: "Content-Length").flatMap(Int.init),
                declared > MCPRequestGate.maxBodyBytes
            {
                rejectOversized(context: context, version: head.version)
            }
        case .body(var buffer):
            guard !rejected else { return }
            bufferedBytes += buffer.readableBytes
            // Undeclared or chunked bodies that stream past the cap are refused here, and the partial
            // buffer discarded, so a client can't force unbounded memory growth by omitting Content-Length.
            if bufferedBytes > MCPRequestGate.maxBodyBytes {
                rejectOversized(context: context, version: head?.version ?? .http1_1)
                return
            }
            self.bodyBuffer?.writeBuffer(&buffer)
        case .end:
            guard !rejected else {
                self.head = nil
                self.bodyBuffer = nil
                return
            }
            guard let head else { return }
            let body: Data? = bodyBuffer.flatMap {
                $0.readableBytes > 0 ? Data($0.readableBytesView) : nil
            }
            self.head = nil
            self.bodyBuffer = nil

            let request = Self.makeRequest(head: head, body: body)
            let keepAlive = head.isKeepAlive
            let version = head.version
            let handler = self.handler
            let eventLoop = context.eventLoop
            // `NIOLoopBound` carries the non-Sendable context into the async Task as a `Sendable`
            // value; `.value` is only read back inside `eventLoop.execute`, i.e. on the loop.
            let boundContext = NIOLoopBound(context, eventLoop: eventLoop)

            Task {
                let response: HTTPResponse
                if let gated = MCPRequestGate.reject(path: request.path ?? "", body: request.body) {
                    Log.event(
                        .mcp, .notice,
                        "mcp.request.rejected reason=gate path=\(request.path ?? "") status=\(gated.statusCode)")
                    response = gated
                } else {
                    response = await handler(request)
                }
                eventLoop.execute {
                    self.write(
                        response, version: version, keepAlive: keepAlive,
                        context: boundContext.value)
                }
            }
        }
    }

    /// Sends a 413 and closes the connection, discarding any partially-buffered body. Runs on the
    /// event loop (called straight from `channelRead`), so it writes synchronously.
    private func rejectOversized(context: ChannelHandlerContext, version: HTTPVersion) {
        rejected = true
        head = nil
        bodyBuffer = nil
        Log.event(.mcp, .notice, "mcp.request.rejected reason=oversized status=413")
        write(
            .error(statusCode: 413, .invalidRequest("Payload Too Large")),
            version: version, keepAlive: false, context: context)
    }

    /// Idle connections (no read or write for 150 s) are closed so a stalled or abandoned client
    /// can't pin an event-loop slot indefinitely.
    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if event is IdleStateHandler.IdleStateEvent {
            context.close(promise: nil)
        } else {
            context.fireUserInboundEventTriggered(event)
        }
    }

    private static func makeRequest(head: HTTPRequestHead, body: Data?) -> HTTPRequest {
        // Fold duplicate header lines with ", " per RFC 7230, matching the SDK adapter.
        var headers: [String: String] = [:]
        for (name, value) in head.headers {
            if let existing = headers[name] {
                headers[name] = existing + ", " + value
            } else {
                headers[name] = value
            }
        }
        let path = String(head.uri.split(separator: "?").first ?? Substring(head.uri))
        return HTTPRequest(method: head.method.rawValue, headers: headers, body: body, path: path)
    }

    /// Writes a full response and always sets an explicit `Content-Length` (0 for bodyless
    /// responses) so keep-alive connections stay framed correctly. Closes the connection only when
    /// the client didn't ask to keep it alive.
    private func write(
        _ response: HTTPResponse,
        version: HTTPVersion,
        keepAlive: Bool,
        context: ChannelHandlerContext
    ) {
        var responseHead = HTTPResponseHead(
            version: version,
            status: HTTPResponseStatus(statusCode: response.statusCode)
        )
        for (name, value) in response.headers {
            responseHead.headers.add(name: name, value: value)
        }
        // Stateless mode never streams, so `bodyData` is the whole body.
        let body = response.bodyData
        responseHead.headers.remove(name: "Content-Length")
        responseHead.headers.add(name: "Content-Length", value: String(body?.count ?? 0))
        responseHead.headers.replaceOrAdd(name: "Connection", value: keepAlive ? "keep-alive" : "close")

        context.write(wrapOutboundOut(.head(responseHead)), promise: nil)
        if let body, !body.isEmpty {
            var buffer = context.channel.allocator.buffer(capacity: body.count)
            buffer.writeBytes(body)
            context.write(wrapOutboundOut(.body(.byteBuffer(buffer))), promise: nil)
        }
        let endPromise = context.eventLoop.makePromise(of: Void.self)
        context.writeAndFlush(wrapOutboundOut(.end(nil)), promise: endPromise)
        if !keepAlive {
            // Both this method and the completion callback run on the event loop, so the context is
            // never touched off-loop despite the `@Sendable` closure boundary.
            nonisolated(unsafe) let closingContext = context
            endPromise.futureResult.whenComplete { _ in closingContext.close(promise: nil) }
        }
    }
}

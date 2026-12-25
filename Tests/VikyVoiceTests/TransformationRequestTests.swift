import Foundation
import Network
import Synchronization
import Testing

@testable import VikyVoice

@Suite("Transformation requests", .timeLimit(.minutes(1)))
struct TransformationRequestTests {
    @Test("a server that accepts a transformation and never answers receives it once")
    func stalledServerReceivesOneRequest() async throws {
        let server = try LoopbackServer(.stall)
        defer { server.stop() }
        let request = try await server.request()

        await #expect {
            try await httpData(for: request, timeout: .seconds(1), category: .transform)
        } throws: { error in
            guard case HTTPError.timedOut = error else { return false }
            return true
        }
        #expect(server.requestCount == 1)
    }

    @Test("a server that drops the connection after accepting a transformation receives it once")
    func droppedConnectionReceivesOneRequest() async throws {
        let server = try LoopbackServer(.drop)
        defer { server.stop() }
        let request = try await server.request()

        await #expect(throws: URLError.self) {
            try await httpData(for: request, timeout: .seconds(5), category: .transform)
        }
        #expect(server.requestCount == 1)
    }

    @Test("a provider error keeps its status and message")
    func providerErrorKeepsStatus() async throws {
        let server = try LoopbackServer(
            .answer(status: "429 Too Many Requests", body: #"{"error":{"message":"Slow down"}}"#))
        defer { server.stop() }
        let request = try await server.request()

        await #expect {
            try await httpData(for: request, timeout: .seconds(5), category: .transform)
        } throws: { error in
            guard case HTTPError.server(429, let message) = error else { return false }
            return message.contains("Slow down")
        }
        #expect(server.requestCount == 1)
    }

    @Test("a successful answer returns its body")
    func successReturnsBody() async throws {
        let server = try LoopbackServer(.answer(status: "200 OK", body: "done"))
        defer { server.stop() }
        let request = try await server.request()

        let data = try await httpData(for: request, timeout: .seconds(5), category: .transform)
        #expect(String(decoding: data, as: UTF8.self) == "done")
    }

    @Test("cancelling a transformation ends the wait without another request")
    func cancellationStopsTheRequest() async throws {
        let server = try LoopbackServer(.stall)
        defer { server.stop() }
        let request = try await server.request()
        let sending = Task { try await httpData(for: request, timeout: .seconds(50), category: .transform) }
        while server.requestCount == 0 { try await Task.sleep(for: .milliseconds(5)) }

        let cancelledAt = ContinuousClock.now
        sending.cancel()
        await #expect(throws: (any Error).self) { try await sending.value }
        #expect(cancelledAt.duration(to: .now) < .seconds(10))
        #expect(server.requestCount == 1)
    }
}

private final class LoopbackServer: Sendable {
    enum Behavior: Sendable {
        case stall, drop
        case answer(status: String, body: String)
    }

    private let behavior: Behavior
    private let listener: NWListener
    private let queue = DispatchQueue(label: "transformation-loopback")
    private let connections = Mutex<[NWConnection]>([])
    private let requests = Mutex(0)
    var requestCount: Int { requests.withLock { $0 } }

    init(_ behavior: Behavior) throws {
        self.behavior = behavior
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    func request() async throws -> URLRequest {
        let (ready, continuation) = AsyncThrowingStream<Void, Error>.makeStream()
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready: continuation.finish()
            case .failed(let error): continuation.finish(throwing: error)
            default: break
            }
        }
        listener.newConnectionHandler = { [self] connection in
            connections.withLock { $0.append(connection) }
            connection.start(queue: queue)
            receive(on: connection, buffered: Data())
        }
        listener.start(queue: queue)
        for try await _ in ready {}
        let port = try #require(listener.port?.rawValue)
        let url = try #require(URL(string: "http://127.0.0.1:\(port)/v1/chat/completions"))
        return jsonPOSTRequest(url: url, headers: [:], bodyData: Data("{}".utf8))
    }

    private func receive(on connection: NWConnection, buffered: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [self] data, _, complete, error in
            let received = buffered + (data ?? Data())
            if received.suffix(6) == Data("\r\n\r\n{}".utf8) {
                requests.withLock { $0 += 1 }
                respond(on: connection)
            } else if complete || error != nil {
                connection.cancel()
            } else {
                receive(on: connection, buffered: received)
            }
        }
    }

    private func respond(on connection: NWConnection) {
        switch behavior {
        case .stall: break
        case .drop: connection.cancel()
        case .answer(let status, let body):
            let response =
                "HTTP/1.1 \(status)\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
            connection.send(
                content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
        }
    }

    func stop() {
        listener.cancel()
        connections.withLock { connections in
            for connection in connections { connection.cancel() }
        }
    }
}

import Foundation
import Network
import Synchronization
import Testing
import VikyEngineCore

@testable import VikyVoice

@MainActor
@Suite(
    .enabled(if: ProcessInfo.processInfo.environment["VIKY_PHASE3_HTTP"] == "1"), .serialized, .timeLimit(.minutes(1)),
    IsolatedSettings())
struct MeetingDeferredHTTPTests {
    @Test(arguments: MeetingRuntime.allCases, [false, true])
    func capturedCustomAdapterUploadsBothSourcesOnlyAfterStopThroughTheRealFactory(
        runtime: MeetingRuntime, rejected: Bool
    ) async throws {
        TestDataRoot.activate()
        let root = TestDataRoot.url.appending(path: "deferred-http-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let server = try MeetingHTTPFixture(rejected: rejected)
        let endpoint = try await server.start()
        defer { server.stop() }
        let settings = SettingsScratch()
        settings.set(STTProviderKind.custom.rawValue, for: SettingsKeys.meetingProvider)
        settings.set(endpoint.absoluteString, for: SettingsKeys.meetingCustomBaseURL)
        settings.set("captured-acoustic-model", for: SettingsKeys.meetingCustomModelID)
        settings.set(false, for: SettingsKeys.compressUploads)
        settings.set(false, for: SettingsKeys.meetingCleanupEnabled)
        settings.set(false, for: SettingsKeys.meetingSummaryEnabled)
        defer { settings.restore() }
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let system = ScriptedMeetingSystem()
        let microphone = ScriptedMeetingMicrophone()
        let store = MeetingStore(rootURL: root)
        let coordinator = MeetingCoordinator(
            appState: AppState(store: fixture.store), store: store,
            speakerStore: MeetingSpeakerStore(fileURL: root.appending(path: "speakers.json"), memoryEnabled: false),
            speakerPasses: .inertForTesting,
            assembly: runtime.assembly(
                system: system, microphone: microphone, makeSTT: runtime.makeProviderSTT),
            resolveLabelling: { _ in nil })
        try await Keychain.$backend.withValue(InMemoryKeychain()) {
            coordinator.start()
            let displayed = try #require(coordinator.pendingStart)
            #expect(displayed.provider.requiresArchive)
            #expect(displayed.consentMessage.contains("after Stop, not during recording"))
            settings.set(STTProviderKind.openai.rawValue, for: SettingsKeys.meetingProvider)
            settings.set("https://must-not-be-used.invalid/v1", for: SettingsKeys.meetingCustomBaseURL)
            await coordinator.confirmStart()?.value
            #expect(await waitForObserved(within: .seconds(5)) { coordinator.state == .recording })
            await system.push()
            await microphone.push()
            #expect(server.requests.isEmpty)
            #expect(coordinator.segments.isEmpty)
            await coordinator.stop()
            await coordinator.waitForEnhancementsForTesting()
            let saved = try #require(store.entries.first)
            #expect(saved.provider == displayed.provider)
            if rejected {
                #expect(saved.primaryTranscriptionComplete == false)
                let reopened = MeetingStore(rootURL: root)
                await reopened.load()
                let entry = try #require(reopened.entries.first)
                let failure = try #require(MeetingUIProjection.failure(for: entry))
                #expect(failure.canRetry)
                let text = ([entry.errorMessage ?? "", failure.message] + failure.details).joined(separator: " ")
                #expect(!text.contains("private-fixture"))
                #expect(!text.contains("ended early"))
                #expect(text.contains("403"))
            } else {
                #expect(saved.primaryTranscriptionComplete == true)
                #expect(saved.enhancement == .awaitingModels)
                #expect(Set(saved.segments.map(\.source)) == [.system, .microphone])
                #expect(saved.segments.allSatisfy { $0.text == "captured endpoint words" })
            }
            #expect(saved.hasRecoveryAudio)
            #expect(FileManager.default.fileExists(atPath: store.archiveURL(for: saved.id, source: .system).path))
            #expect(FileManager.default.fileExists(atPath: store.archiveURL(for: saved.id, source: .microphone).path))
            #expect(server.requests.count == 2)
            #expect(
                server.requests.allSatisfy {
                    $0.contains("captured-acoustic-model") && $0.contains("/audio/transcriptions")
                })
            #expect(coordinator.canStartMeeting)
        }
    }
    @Test(arguments: MeetingRuntime.allCases)
    func firstArchiveWriteFailureSettlesTheCoordinatorWithoutAUserStopOrDoubleLeaseRelease(
        runtime: MeetingRuntime
    ) async throws {
        TestDataRoot.activate()
        let root = TestDataRoot.url.appending(path: "deferred-forced-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let settings = SettingsScratch()
        settings.set(STTProviderKind.custom.rawValue, for: SettingsKeys.meetingProvider)
        settings.set("http://127.0.0.1:9/v1", for: SettingsKeys.meetingCustomBaseURL)
        settings.set("captured-asr", for: SettingsKeys.meetingCustomModelID)
        settings.set(false, for: SettingsKeys.meetingCleanupEnabled)
        settings.set(false, for: SettingsKeys.meetingSummaryEnabled)
        defer { settings.restore() }
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let appState = AppState(store: fixture.store)
        let system = ScriptedMeetingSystem()
        let microphone = ScriptedMeetingMicrophone()
        let store = MeetingStore(rootURL: root)
        let coordinator = MeetingCoordinator(
            appState: appState, store: store,
            speakerStore: MeetingSpeakerStore(fileURL: root.appending(path: "speakers.json"), memoryEnabled: false),
            speakerPasses: .inertForTesting,
            assembly: runtime.assembly(
                system: system, microphone: microphone, makeSTT: { _ in AmplitudeSTT(streaming: false) }),
            resolveLabelling: { _ in nil })
        await Keychain.$backend.withValue(InMemoryKeychain()) {
            coordinator.start()
            await coordinator.confirmStart()?.value
        }
        let entry = try #require(store.entries.first)
        try FileManager.default.createDirectory(
            at: store.archiveURL(for: entry.id, source: .system), withIntermediateDirectories: true)
        await system.push()
        #expect(await waitForObserved(within: .seconds(10)) { coordinator.canStartMeeting })
        let saved = try #require(store.entries.first)
        #expect(saved.state == .partial)
        #expect(saved.primaryTranscriptionComplete == false)
        #expect(saved.displayedErrorMessage?.contains("archive") == true)
        #expect(!appState.isMeetingCaptureLeased)
        #expect(await system.stops == 1)
        #expect(await microphone.stops == 1)
    }

}

private final class MeetingHTTPFixture: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "meeting-http-fixture")
    private let state = Mutex((connections: [NWConnection](), requests: [String]()))
    var requests: [String] { state.withLock { $0.requests } }
    private let rejected: Bool
    init(rejected: Bool) throws {
        self.rejected = rejected
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }
    func start() async throws -> URL {
        let ready = AsyncThrowingStream<Void, Error>.makeStream()
        listener.stateUpdateHandler = { value in
            switch value {
            case .ready:
                ready.continuation.yield()
                ready.continuation.finish()
            case .failed(let error): ready.continuation.finish(throwing: error)
            default: break
            }
        }
        listener.newConnectionHandler = { [self] connection in
            state.withLock { $0.connections.append(connection) }
            connection.start(queue: queue)
            receive(connection, body: MeetingRequestBuffer())
        }
        listener.start(queue: queue)
        var iterator = ready.stream.makeAsyncIterator()
        _ = try await iterator.next()
        let port = try #require(listener.port?.rawValue)
        return try #require(URL(string: "http://127.0.0.1:\(port)/v1"))
    }
    private func receive(_ connection: NWConnection, body: MeetingRequestBuffer) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [self] data, _, complete, error in
            guard error == nil else {
                connection.cancel()
                return
            }
            let request = body.data.withLock { bytes -> Data? in
                if let data { bytes.append(data) }
                guard let boundary = bytes.range(of: Data("\r\n\r\n".utf8)),
                    let header = String(data: bytes[..<boundary.lowerBound], encoding: .utf8),
                    let lengthLine = header.components(separatedBy: "\r\n").first(where: {
                        $0.lowercased().hasPrefix("content-length:")
                    }),
                    let length = Int(
                        lengthLine.split(separator: ":", maxSplits: 1)[1].trimmingCharacters(in: .whitespaces)),
                    bytes.count >= boundary.upperBound + length
                else { return nil }
                return bytes
            }
            if let request {
                state.withLock { $0.requests.append(String(decoding: request, as: UTF8.self)) }
                let status = rejected ? "403 Forbidden" : "200 OK"
                let payload =
                    rejected
                    ? #"{"error":{"message":"private-fixture words https://example.invalid/?token=private-fixture"}}"#
                    : #"{"text":"captured endpoint words","language":"en"}"#
                let response = Data(payload.utf8)
                let header = Data(
                    "HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(response.count)\r\nConnection: close\r\n\r\n"
                        .utf8)
                connection.send(content: header + response, completion: .contentProcessed { _ in connection.cancel() })
            } else if !complete {
                receive(connection, body: body)
            } else {
                connection.cancel()
            }
        }
    }
    func stop() {
        listener.cancel()
        state.withLock {
            for connection in $0.connections {
                connection.cancel()
            }
        }
    }
}

private final class MeetingRequestBuffer: Sendable { let data = Mutex(Data()) }

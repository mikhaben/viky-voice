import VikyEngineCore

protocol MeetingSessionProtocol: Sendable {
    func events() async -> AsyncStream<MeetingEvent>
    func start(_ request: MeetingStartRequest) async throws
    func stopArchiving() async
    func stop() async -> MeetingResult
    func cancel() async -> MeetingResult
    func replay(_ request: MeetingReplayRequest) async throws -> MeetingResult
}

extension MeetingSessionProtocol {
    func stopArchiving() async {}
}

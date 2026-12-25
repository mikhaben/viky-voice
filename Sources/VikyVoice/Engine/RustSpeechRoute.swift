import Foundation
import VikyEngineCore
import VikyRust

@MainActor
final class RustSpeechRoute {
    typealias MakeAdapter = (ResolvedTTSSelection, String) throws -> SpeechAdapter
    typealias MakeAdapterWithKey = (ResolvedTTSSelection, String, String) throws -> SpeechAdapter
    private typealias Admission = Task<Result<SpeechTicket, EngineFailure>, Never>
    private typealias Opening = Task<Result<Void, EngineFailure>, Never>

    private struct LiveRequest {
        let sourceLabel: String?
        let completion: Task<Void, Never>
    }

    weak var coordinator: SpeechCoordinator?

    private let session: RustSpeechSession
    private let makeAdapter: MakeAdapter
    private let makeAdapterWithKey: MakeAdapterWithKey?
    private var liveRequests: [TTSRequestID: LiveRequest] = [:]
    private var lastCommand: Task<Void, Never>?

    var hasLiveRequests: Bool { !liveRequests.isEmpty }

    init(
        makeAdapter: @escaping MakeAdapter,
        makeAdapterWithKey: MakeAdapterWithKey? = nil,
        audioOutput: any AudioOutput,
        policy: SessionPolicy
    ) throws(EngineFailure) {
        session = try RustSpeechSession(output: audioOutput, policy: policy)
        self.makeAdapter = makeAdapter
        self.makeAdapterWithKey = makeAdapterWithKey
        let subscription = submit { await $0.events() }
        Task { [weak self] in
            for await event in await subscription.value {
                self?.coordinator?.handle(event)
            }
        }
    }

    func sourceLabel(for request: TTSRequestID) -> String? {
        liveRequests[request]?.sourceLabel
    }

    func speak(
        _ selection: ResolvedTTSSelection, instructions: String, text: String, sourceLabel: String?,
        request requestID: TTSRequestID, apiKey: String?, mode: SpeechRequestMode,
        confirmAdmission: () throws -> Void
    ) async throws -> SpeakResult {
        let adapter: SpeechAdapter
        if let makeAdapterWithKey {
            let resolvedKey: String
            if let apiKey {
                resolvedKey = apiKey
            } else if selection.provider.needsAPIKey {
                resolvedKey = await KeyPresenceStore.currentStore().loadSecret(
                    for: selection.provider.keychainAccount)
            } else {
                resolvedKey = ""
            }
            adapter = try makeAdapterWithKey(selection, instructions, resolvedKey)
        } else {
            adapter = try makeAdapter(selection, instructions)
        }
        try confirmAdmission()
        let request = TTSRequest(id: requestID, text: text, voice: selection.voice)
        let admission = admit(request, using: adapter, mode: mode)
        let opening = mode == .interrupt ? Self.opening(of: admission) : nil
        liveRequests[request.id] = LiveRequest(
            sourceLabel: sourceLabel,
            completion: Task {
                await complete(
                    request.id, admission: admission, callerWaitsFor: opening,
                    account: selection.provider.keychainAccount)
            })

        let ticket: SpeechTicket
        switch await admission.value {
        case .success(let admitted):
            ticket = admitted
        case .failure(let refusal) where refusal.code == "speech-queue-full":
            return .queueFull
        case .failure(let refusal) where refusal.code == "session-closed":
            throw SpeechPlaybackError.sessionEnded
        case .failure(let refusal):
            throw EngineFailureMessages.error(for: refusal)
        }

        guard let opening else {
            return ticket.ahead == 0 ? .playing : .queued(position: ticket.ahead)
        }
        if case .failure(let failure) = await opening.value {
            if case .cancelled = await ticket.ended().reason { throw SpeechPlaybackError.superseded }
            throw EngineFailureMessages.error(for: failure)
        }
        return .playing
    }

    func cancel(_ request: TTSRequestID) {
        submit { await $0.cancel(request) }
    }

    func stop() {
        submit { await $0.cancelAll() }
    }

    func holdForCapture() {
        submit { await $0.holdForCapture() }
    }

    func releaseCaptureHold() {
        submit { await $0.releaseCaptureHold() }
    }

    func stopAndWait() async {
        let completions = liveRequests.values.map(\.completion)
        await submit { await $0.cancelAll() }.value
        for completion in completions { await completion.value }
    }

    private func admit(
        _ request: TTSRequest, using adapter: SpeechAdapter, mode: SpeechRequestMode
    ) -> Admission {
        let speakMode: SpeakMode = mode == .enqueue ? .enqueue : .interrupt
        return submit { session -> Result<SpeechTicket, EngineFailure> in
            do throws(EngineFailure) {
                return .success(try await session.speak(request, using: adapter, mode: speakMode))
            } catch {
                return .failure(error)
            }
        }
    }

    private static func opening(of admission: Admission) -> Opening {
        Task { () -> Result<Void, EngineFailure> in
            do throws(EngineFailure) {
                try await admission.value.get().opened()
                return .success(())
            } catch {
                return .failure(error)
            }
        }
    }

    private func complete(
        _ request: TTSRequestID, admission: Admission, callerWaitsFor opening: Opening?, account: String
    ) async {
        defer { liveRequests[request] = nil }
        guard case .success(let ticket) = await admission.value else { return }
        if let opening, case .failure = await opening.value {
            _ = await ticket.ended()
            return
        }
        guard case .failed(let failure) = await ticket.ended().reason, failure.kind == .recoverable else { return }
        coordinator?.surface(EngineFailureMessages.error(for: failure), account: account)
    }

    @discardableResult
    private func submit<Value: Sendable>(
        _ command: @escaping @Sendable (RustSpeechSession) async -> Value
    ) -> Task<Value, Never> {
        let previous = lastCommand
        let task = Task { [session] in
            await previous?.value
            return await command(session)
        }
        lastCommand = Task { _ = await task.value }
        return task
    }
}

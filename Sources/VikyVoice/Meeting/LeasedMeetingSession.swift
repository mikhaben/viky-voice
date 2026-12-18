import Synchronization
import VikyEngineAppleMeeting
import VikyEngineCore
import VikyRust

final class LeasedMeetingSession: MeetingSessionProtocol {
    private enum Admission {
        case running([ModelLease], isEntering: Bool)
        case settled(MeetingResult)
    }

    private enum Phase {
        case unstarted
        case acquiring([ModelLease])
        case decided(Admission)
    }

    let session: any MeetingSessionProtocol
    private let routes: [ModelProvisioners.Route]
    private let lifecycle: ModelLifecycle
    private let phase = Mutex<Phase>(.unstarted)

    init(
        _ session: any MeetingSessionProtocol, routes: [ModelProvisioners.Route], lifecycle: ModelLifecycle
    ) {
        self.session = session
        self.routes = routes
        self.lifecycle = lifecycle
    }

    func events() async -> AsyncStream<MeetingEvent> { await session.events() }

    func start(_ request: MeetingStartRequest) async throws {
        guard case .running(let leases, _) = try await admit() else {
            throw Self.refusal(
                code: "meeting-start-cancelled", message: "meeting start was interrupted by stop or cancel")
        }
        do {
            try await ModelUse.$leases.withValue(leases) { try await session.start(request) }
        } catch {
            finishEntering(keeping: [])
            throw error
        }
        finishEntering(keeping: leases)
    }

    func stopArchiving() async { await session.stopArchiving() }

    func stop() async -> MeetingResult { await settle { await self.session.stop() } }

    func cancel() async -> MeetingResult { await settle { await self.session.cancel() } }

    func replay(_ request: MeetingReplayRequest) async throws -> MeetingResult {
        switch try await admit() {
        case .settled(let result): return result
        case .running(let leases, _):
            do {
                return retain(try await ModelUse.$leases.withValue(leases) { try await session.replay(request) })
            } catch {
                _ = retain(Self.emptyResult(after: error))
                throw error
            }
        }
    }

    private func admit() async throws -> Admission {
        let earlier = try phase.withLock { phase -> Admission? in
            switch phase {
            case .unstarted:
                phase = .acquiring([])
                return nil
            case .decided(.settled(let result)): return .settled(result)
            case .acquiring, .decided(.running):
                throw Self.refusal(code: "meeting-already-active", message: "a meeting is already active")
            }
        }
        if let earlier { return earlier }
        let failure: (any Error)?
        do {
            try await acquireModels()
            failure = nil
        } catch { failure = error }
        return try phase.withLock { phase -> Admission in
            switch phase {
            case .decided(let admission): return admission
            case .unstarted: preconditionFailure("a meeting acquired models before it was asked to start")
            case .acquiring(let leases):
                if let failure {
                    phase = .decided(.settled(Self.emptyResult(after: failure)))
                    throw failure
                }
                let admission = Admission.running(leases, isEntering: true)
                phase = .decided(admission)
                return admission
            }
        }
    }

    private func acquireModels() async throws {
        for route in routes {
            guard let lease = try await lifecycle.acquire(route) else { continue }
            let isWanted = phase.withLock { phase -> Bool in
                guard case .acquiring(let leases) = phase else { return false }
                phase = .acquiring(leases + [lease])
                return true
            }
            guard isWanted else { return }
        }
        try Task.checkCancellation()
    }

    private func finishEntering(keeping leases: [ModelLease]) {
        phase.withLock { phase in
            if case .decided(.running) = phase { phase = .decided(.running(leases, isEntering: false)) }
        }
    }

    private func settle(_ command: @Sendable () async -> MeetingResult) async -> MeetingResult {
        while true {
            switch decideBeforeCommand() {
            case .settled(let result): return result
            case .running(let leases, let isEntering):
                let result = await ModelUse.$leases.withValue(leases) { await command() }
                let innerIsNotLiveYet = isEntering && result.state == .idle
                guard innerIsNotLiveYet else { return retain(result) }
                await Task.yield()
            }
        }
    }

    private func decideBeforeCommand() -> Admission {
        phase.withLock { phase in
            if case .decided(let admission) = phase { return admission }
            let admission = Admission.settled(Self.emptyResult(.cancelled))
            phase = .decided(admission)
            return admission
        }
    }

    private func retain(_ result: MeetingResult) -> MeetingResult {
        phase.withLock { phase in
            if case .decided(.settled(let settled)) = phase { return settled }
            phase = .decided(.settled(result))
            return result
        }
    }

    private static func emptyResult(after error: any Error) -> MeetingResult {
        emptyResult(error is CancellationError ? .cancelled : .failed)
    }

    private static func emptyResult(_ state: MeetingState) -> MeetingResult {
        MeetingResult(state: state, durationSeconds: 0, segments: [])
    }

    private static func refusal(code: String, message: String) -> EngineFailure {
        EngineFailure(module: .session, kind: .recoverable, code: code, message: message)
    }
}

extension ModelProvisioners {
    static func meetingRoutes(
        for snapshot: MeetingProviderSnapshot, labelling: MeetingLabellingModules?
    ) -> [Route] {
        let speech = snapshot.processesAudioLocally ? [stt(for: snapshot.model)] : []
        guard let labelling else { return speech }
        return speech + speakerRoutes(matchesVoices: labelling.embedderModelsDirectory != nil)
    }

    static func speakerRoutes(matchesVoices: Bool) -> [Route] {
        matchesVoices ? [nemotronDiarizer(), diarizer()] : [nemotronDiarizer()]
    }
}

extension MeetingSpeakerPasses {
    func leasing(from lifecycle: ModelLifecycle) -> MeetingSpeakerPasses {
        MeetingSpeakerPasses(
            diarizerInstalled: {
                guard await diarizerInstalled() else { return false }
                return await lifecycle.isInstalled(ModelProvisioners.nemotronDiarizer())
            },
            label: { request, makeDecoder, progress in
                let routes = ModelProvisioners.speakerRoutes(matchesVoices: request.embedderModelsDirectory != nil)
                return try await lifecycle.holding(routes) { try await label(request, makeDecoder, progress) }
            },
            repairSeams: repairSeams)
    }
}

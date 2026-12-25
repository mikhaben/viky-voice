import Foundation
import Synchronization
import VikyEngineCore

/// Gives one engine session a claim over the process-wide audio input.
///
/// A take that finishes after its successor has started must not call `stop()` on the successor's
/// graph. The claim table makes that stale lifecycle edge a no-op while still serializing a stop
/// that began before the successor claimed the input.
final class ClaimedAudioInput: AudioInput, @unchecked Sendable {
    typealias FilteredStart =
        @Sendable (
            @escaping @Sendable (AudioChunk, UInt64) -> AudioChunk?
        ) async throws(EngineFailure) -> AsyncStream<AudioChunk>

    private struct Claim {
        var owner: UInt64?
        var stopping: Task<Void, Never>?
    }

    private static let claims = Mutex<[ObjectIdentifier: Claim]>([:])
    private static let nextToken = Mutex<UInt64>(0)

    private let inner: any AudioInput
    private let token: UInt64
    private let preferredDevice = Mutex<AudioDeviceSelection>(.systemDefault)
    private let startFiltered: FilteredStart?
    private let pauseGate: CapturePauseGate

    init(
        _ inner: any AudioInput, startFiltered: FilteredStart? = nil, pauseGate: CapturePauseGate = CapturePauseGate()
    ) {
        self.inner = inner
        self.startFiltered = startFiltered
        self.pauseGate = pauseGate
        self.token = Self.nextToken.withLock { value in
            value &+= 1
            return value
        }
    }

    func devices() async throws(EngineFailure) -> [AudioDevice] {
        try await inner.devices()
    }

    func deviceEvents() -> AsyncStream<AudioDeviceEvent> {
        inner.deviceEvents()
    }

    /// The owner sees the device its graph bound; a dispossessed claim sees nothing, since the graph
    /// now belongs to its successor.
    func boundDeviceUID() async -> String? {
        guard Self.isOwner(inner, token: token) else { return nil }
        return await inner.boundDeviceUID()
    }

    func setPreferredDevice(_ selection: AudioDeviceSelection) async {
        preferredDevice.withLock { $0 = selection }
        guard Self.isOwner(inner, token: token) else { return }
        await inner.setPreferredDevice(selection)
    }

    func start() async throws(EngineFailure) -> AsyncStream<AudioChunk> {
        await acquire()
        await inner.setPreferredDevice(preferredDevice.withLock { $0 })
        do {
            guard let startFiltered else { return try await inner.start() }
            return try await startFiltered { [pauseGate] in pauseGate.filter($0, startingAt: $1) }
        } catch {
            Self.releaseFailed(inner, token: token)
            throw error
        }
    }

    func setPaused(_ paused: Bool) -> Bool {
        guard startFiltered != nil else { return false }
        pauseGate.setPaused(paused)
        return true
    }

    func stop() async {
        guard let stopTask = Self.beginStop(inner, token: token) else { return }
        await stopTask.value
    }

    func push(_ samples: [Float]) async -> Bool {
        guard Self.isOwner(inner, token: token) else { return false }
        return await inner.push(samples)
    }

    private func acquire() async {
        let key = ObjectIdentifier(inner)
        while true {
            // Takeover of a live owner is this class's contract: the successor wins, and the
            // dispossessed owner's later stop() no-ops because its token no longer matches. The
            // only wait is for an in-flight stop — claiming during one would race the teardown.
            // (True-concurrent acquirers can still hand off twice across one stop; AppState
            // serializes starts behind the capture-teardown barrier, so the window is latent.)
            let stopping = Self.claims.withLock { entries -> Task<Void, Never>? in
                if let stopping = entries[key]?.stopping { return stopping }
                entries[key, default: Claim(owner: nil, stopping: nil)].owner = token
                return nil
            }
            guard let stopping else { return }
            await stopping.value
        }
    }

    private static func isOwner(_ inner: any AudioInput, token: UInt64) -> Bool {
        claims.withLock { $0[ObjectIdentifier(inner)]?.owner == token }
    }

    private static func releaseFailed(_ inner: any AudioInput, token: UInt64) {
        claims.withLock { entries in
            let key = ObjectIdentifier(inner)
            guard entries[key]?.owner == token, entries[key]?.stopping == nil else { return }
            entries.removeValue(forKey: key)
        }
    }

    private static func beginStop(
        _ inner: any AudioInput, token: UInt64
    ) -> Task<Void, Never>? {
        let key = ObjectIdentifier(inner)
        return claims.withLock { entries in
            guard var claim = entries[key], claim.owner == token else { return nil }
            if let stopping = claim.stopping { return stopping }
            let stopping = Task {
                await inner.stop()
                claims.withLock { entries in
                    guard entries[key]?.owner == token else { return }
                    entries.removeValue(forKey: key)
                }
            }
            claim.stopping = stopping
            entries[key] = claim
            return stopping
        }
    }
}

import Dispatch
import Foundation

extension AppState {
    var isIdleForMemoryPressure: Bool {
        status == .idle && captureState == .idle
            && retranscribingIDs.isEmpty
            && !speech.hasLiveSpeechRequest
            && !sttModelWarming
            && meetingCoordinator?.holdsResidentModels != true
    }
}

/// Releases the resident local models when the system says memory is critically short, and warms
/// one back up once the pressure lifts.
///
/// Only `.critical` unloads: `.warning` fires during ordinary compaction, and an unload there would
/// cost a model reload before the next paste for nothing. `.normal` is armed too, but purely as the
/// "pressure over" edge — re-warming on anything earlier would defeat the unload it is undoing.
/// Both edges act only while the pipeline is idle: `SingleEntryCache.unload()` cancels an in-flight
/// load, so an unload over a running take would break the take that is using the model, and a warm
/// started under a live take competes with it for the same cache entry.
@MainActor
final class MemoryPressureMonitor {
    private let isIdle: @MainActor () -> Bool
    private let unload: @Sendable () async -> Void
    private let rewarm: @MainActor () -> Void
    private var source: (any DispatchSourceMemoryPressure)?
    /// Set when this monitor actually unloaded, cleared when it has re-warmed. Without it every
    /// `.normal` transition in a long session would fire a warm for an eviction that never
    /// happened — the app is not the only thing the system reports pressure about.
    private var unloadedUnderPressure = false

    /// `rewarm` defaults to a no-op so a host that has nothing to warm — or has not wired it yet —
    /// keeps the unload half on its own.
    init(
        isIdle: @escaping @MainActor () -> Bool,
        unload: @escaping @Sendable () async -> Void,
        rewarm: @escaping @MainActor () -> Void = {}
    ) {
        self.isIdle = isIdle
        self.unload = unload
        self.rewarm = rewarm
    }

    func start() {
        guard source == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.critical, .normal], queue: .main)
        source.setEventHandler { [weak self] in
            // The handler runs on the main queue, which is the main actor — no hop needed, and
            // `assumeIsolated` is what states that to the compiler. The event is read back off
            // `self.source`: capturing the local `source` would make the handler own the source
            // that owns the handler, and nothing ever cancels it.
            MainActor.assumeIsolated {
                guard let self, let data = self.source?.data else { return }
                self.handle(event: data)
            }
        }
        // Stored before the source is armed: the handler reads the event back off this property.
        self.source = source
        source.resume()
    }

    func handle(event: DispatchSource.MemoryPressureEvent) {
        if event.contains(.critical) {
            guard isIdle() else {
                Log.event(.app, .notice, "memory.pressure level=critical action=skipped reason=busy")
                return
            }
            Log.event(.app, .notice, "memory.pressure level=critical action=unloadResidentModels")
            unloadedUnderPressure = true
            Task { await unload() }
            return
        }
        guard event.contains(.normal), unloadedUnderPressure else { return }
        guard isIdle() else {
            // Not re-armed: the next take loads the model itself, and a warm started behind a live
            // take would race it for the same single-entry cache.
            Log.event(.app, .notice, "memory.pressure level=normal action=skipped reason=busy")
            unloadedUnderPressure = false
            return
        }
        Log.event(.app, .notice, "memory.pressure level=normal action=prewarmLocalModel")
        unloadedUnderPressure = false
        rewarm()
    }
}

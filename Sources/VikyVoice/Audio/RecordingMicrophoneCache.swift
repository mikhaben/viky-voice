import AVFoundation
import AppKit
import Observation
import Synchronization
import VikyEngineAppleAudio

struct RecordingMicrophoneSnapshot: Sendable, Equatable {
    let devices: [MicrophoneDevice]
    let defaultDeviceID: String?
    let bluetoothIDs: Set<String>

    static let empty = Self(devices: [], defaultDeviceID: nil, bluetoothIDs: [])

    func usesBluetooth(pinnedID: String, pinnedModelID: String) -> Bool {
        let resolvedID: String? =
            switch MicrophoneSelectionState.resolve(
                pinnedID: pinnedID,
                pinnedModelID: pinnedModelID,
                devices: devices
            ) {
            case .connected(let device), .rebound(let device):
                device.id
            case .systemDefault, .disconnected:
                defaultDeviceID
            }
        guard let resolvedID else { return false }
        return bluetoothIDs.contains(resolvedID)
    }
}

enum MicrophoneSelectionState: Equatable, Sendable {
    case systemDefault
    case connected(MicrophoneDevice)
    case rebound(MicrophoneDevice)
    case disconnected(pinnedID: String)

    static func resolve(
        pinnedID: String,
        pinnedModelID: String,
        devices: [MicrophoneDevice]
    ) -> Self {
        guard !pinnedID.isEmpty else { return .systemDefault }
        if let exact = devices.first(where: { $0.id == pinnedID }) {
            return .connected(exact)
        }
        if !pinnedModelID.isEmpty,
            let rebound = devices.first(where: { $0.modelID == pinnedModelID })
        {
            return .rebound(rebound)
        }
        return .disconnected(pinnedID: pinnedID)
    }
}

@MainActor
@Observable
final class RecordingMicrophoneStore {
    static let shared = RecordingMicrophoneStore()

    private(set) var snapshot: RecordingMicrophoneSnapshot?
    @ObservationIgnored private var generation: UInt64 = 0

    private init() {
        snapshot = RecordingMicrophoneCache.cachedSnapshot()
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            NSApplication.didBecomeActiveNotification,
            AVCaptureDevice.wasConnectedNotification,
            AVCaptureDevice.wasDisconnectedNotification,
            .macLidMoved,
        ]
        for name in names {
            center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    RecordingMicrophoneStore.shared.refresh(forceRefresh: true)
                }
            }
        }
    }

    func refresh(forceRefresh: Bool = true) {
        generation &+= 1
        let active = generation
        Task { [weak self] in
            let loaded = await RecordingMicrophoneCache.load(forceRefresh: forceRefresh)
            guard let self, self.generation == active else { return }
            if self.snapshot != loaded {
                self.snapshot = loaded
            }
        }
    }

    func publish(_ loaded: RecordingMicrophoneSnapshot) {
        if snapshot != loaded {
            snapshot = loaded
        }
    }

    func reset() {
        generation &+= 1
        snapshot = nil
    }
}

enum RecordingMicrophoneCache {
    typealias Loader = @Sendable () -> RecordingMicrophoneSnapshot

    private struct State {
        var cached: RecordingMicrophoneSnapshot?
        var generation: UInt64 = 0
        var observersInstalled = false
        var mainThreadEnumerations = 0
        var backgroundEnumerations = 0
        var customLoader: Loader?
    }

    private static let state = Mutex(State())

    static func cachedSnapshot() -> RecordingMicrophoneSnapshot? {
        installObserversIfNeeded()
        return state.withLock { $0.cached }
    }

    static func warm() {
        installObserversIfNeeded()
        let needsLoad = state.withLock { $0.cached == nil }
        guard needsLoad else { return }
        Task.detached(priority: .utility) {
            _ = await load()
        }
    }

    static func load(forceRefresh: Bool = false) async -> RecordingMicrophoneSnapshot {
        installObserversIfNeeded()
        if !forceRefresh, let cached = state.withLock({ $0.cached }) {
            return cached
        }
        let capturedGeneration = state.withLock { current -> UInt64 in
            if forceRefresh { current.generation &+= 1 }
            return current.generation
        }
        let (snapshot, isCurrent) = await Task.detached(priority: .userInitiated) {
            let loader = state.withLock { $0.customLoader }
            let discovered = loader?() ?? discoverSnapshot()
            let matches = state.withLock { current -> Bool in
                guard current.generation == capturedGeneration else { return false }
                if Thread.isMainThread {
                    current.mainThreadEnumerations += 1
                } else {
                    current.backgroundEnumerations += 1
                }
                current.cached = discovered
                return true
            }
            return (discovered, matches)
        }.value
        if isCurrent {
            await MainActor.run {
                RecordingMicrophoneStore.shared.publish(snapshot)
            }
        }
        return snapshot
    }

    static var enumerationCountsForTesting: (mainThread: Int, background: Int) {
        state.withLock { ($0.mainThreadEnumerations, $0.backgroundEnumerations) }
    }

    static func setSnapshotLoaderForTesting(_ loader: Loader?) {
        state.withLock { current in
            current.generation &+= 1
            current.customLoader = loader
            current.cached = nil
            current.mainThreadEnumerations = 0
            current.backgroundEnumerations = 0
        }
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                RecordingMicrophoneStore.shared.reset()
            }
        } else {
            Task { @MainActor in
                RecordingMicrophoneStore.shared.reset()
            }
        }
    }

    private static func installObserversIfNeeded() {
        let shouldInstall = state.withLock { current -> Bool in
            guard !current.observersInstalled else { return false }
            current.observersInstalled = true
            return true
        }
        guard shouldInstall else { return }
        let names: [Notification.Name] = [
            AVCaptureDevice.wasConnectedNotification,
            AVCaptureDevice.wasDisconnectedNotification,
            .macLidMoved,
        ]
        for name in names {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { _ in
                state.withLock { $0.cached = nil }
            }
        }
    }

    private static func discoverSnapshot() -> RecordingMicrophoneSnapshot {
        let builtInUID = BuiltInMicrophone.uid
        let lidClosed = BuiltInMicrophone.isBehindClosedLid
        let discovered = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone], mediaType: .audio, position: .unspecified
        ).devices.filter { !($0.uniqueID == builtInUID && lidClosed) }
        let devices = discovered.map {
            MicrophoneDevice(id: $0.uniqueID, name: $0.localizedName, modelID: $0.modelID)
        }
        let defaultID: String?
        if let systemDefault = AVCaptureDevice.default(for: .audio) {
            if systemDefault.uniqueID == builtInUID && lidClosed {
                defaultID = MicrophoneCatalog.workingMicrophoneUID()
            } else {
                defaultID = systemDefault.uniqueID
            }
        } else {
            defaultID = nil
        }
        var bluetoothIDs: Set<String> = []
        for device in devices where MicrophoneCatalog.isBluetooth(uniqueID: device.id) {
            bluetoothIDs.insert(device.id)
        }
        if let defaultID, MicrophoneCatalog.isBluetooth(uniqueID: defaultID) {
            bluetoothIDs.insert(defaultID)
        }
        return RecordingMicrophoneSnapshot(
            devices: devices,
            defaultDeviceID: defaultID,
            bluetoothIDs: bluetoothIDs
        )
    }
}

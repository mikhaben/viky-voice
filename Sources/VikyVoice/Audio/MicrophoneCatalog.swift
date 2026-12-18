import AVFoundation

struct MicrophoneDevice: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    /// The model identifier used to rebind a microphone whose unique ID changed.
    let modelID: String
}

/// Caches the microphone `AVCaptureDevice.DiscoverySession` enumeration — a fresh
/// `DiscoverySession` re-enumerates hardware, and building one on every recording start or VAD arm
/// sits on the hotkey-to-recording latency path. Invalidated (not eagerly recomputed) whenever a
/// device connects or disconnects, so the next access re-enumerates instead of serving a stale list.
@MainActor
enum MicrophoneCatalog {
    private static var cached: [AVCaptureDevice]?
    private static var observersInstalled = false

    static var devices: [AVCaptureDevice] {
        installObserversIfNeeded()
        if let cached { return cached }
        let discovered = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone], mediaType: .audio, position: .unspecified
        ).devices
        cached = discovered
        return discovered
    }

    /// Always re-enumerates (and refills the cache). For the settings pane, which is off the
    /// latency path and must not lose the race against the async cache invalidation above when
    /// both fire off the same connect/disconnect notification.
    static func freshDevices() -> [AVCaptureDevice] {
        cached = nil
        return devices
    }

    /// The settings-pane representation of the currently available microphones.
    static func availableDevices() -> [MicrophoneDevice] {
        freshDevices().map {
            MicrophoneDevice(id: $0.uniqueID, name: $0.localizedName, modelID: $0.modelID)
        }
    }

    private static func installObserversIfNeeded() {
        guard !observersInstalled else { return }
        observersInstalled = true
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { _ in
                Task { @MainActor in cached = nil }
            }
        }
    }

    /// Resolves the device to record/listen from: the persisted `id` if it's currently present,
    /// else — if `modelID` was remembered for it — the first present device of that same model (a
    /// mic that reconnected under a new `uniqueID`), else the system default. Never throws just
    /// because the pinned mic is gone; logs to stderr so the silent fallback is still visible in
    /// dev builds. Shared by the engine take session and `VoiceActivityMonitor`, whose capture graphs both need
    /// the same lookup.
    static func device(for id: String?, modelID: String?) -> AVCaptureDevice? {
        let discovered = devices
        if let id, !id.isEmpty {
            if let exact = discovered.first(where: { $0.uniqueID == id }) {
                Log.event(.recorder, .info, "mic.resolve resolution=exact")
                return exact
            }
            if let modelID, !modelID.isEmpty, let rebind = discovered.first(where: { $0.modelID == modelID }) {
                Log.event(.recorder, .info, "mic.resolve resolution=modelRebind")
                return rebind
            }
            Log.event(.recorder, .notice, "mic.resolve resolution=systemDefault reason=pinnedMicMissing")
        } else {
            Log.event(.recorder, .info, "mic.resolve resolution=systemDefault reason=noPinnedMic")
        }
        return AVCaptureDevice.default(for: .audio)
    }

    /// Whether the capture device reaches the Mac over Bluetooth (classic or LE). An
    /// `AVCaptureDevice.uniqueID` is the CoreAudio device UID on macOS, so the UID resolves the
    /// CoreAudio device whose transport type answers. An unresolvable UID reads as not Bluetooth.
    nonisolated static func isBluetooth(uniqueID: String) -> Bool {
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var uid = uniqueID as CFString
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let translated = withUnsafeMutablePointer(to: &uid) { uidPointer in
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject), &address,
                UInt32(MemoryLayout<CFString>.size), uidPointer, &size, &deviceID)
        }
        guard translated == noErr, deviceID != kAudioObjectUnknown else { return false }

        address.mSelector = kAudioDevicePropertyTransportType
        size = UInt32(MemoryLayout<UInt32>.size)
        var transport: UInt32 = 0
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &transport) == noErr else {
            return false
        }
        return transport == kAudioDeviceTransportTypeBluetooth
            || transport == kAudioDeviceTransportTypeBluetoothLE
    }
}

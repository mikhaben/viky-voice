import AVFoundation
import Synchronization
import VikyEngineAppleAudio

extension Notification.Name {
    static let macLidMoved = Notification.Name("com.mikeben.vikyvoice.mac-lid-moved")
}

struct CaptureDeviceLoss: Sendable {
    let deviceUID: String
    let takeID: UUID

    var workingMicrophoneUID: @Sendable () -> String? = MicrophoneCatalog.workingMicrophoneUID

    private var isByLid: Bool { deviceUID == BuiltInMicrophone.uid }
    var replacementUID: String? { isByLid ? workingMicrophoneUID() : nil }

    var message: String {
        isByLid ? "The lid is closed, so the MacBook’s microphone is off" : "Microphone disconnected"
    }
}

final class CaptureOwner: Sendable {
    private let storedID = Mutex<UUID?>(nil)

    var takeID: UUID? { storedID.withLock { $0 } }

    func set(_ id: UUID?) {
        storedID.withLock { $0 = id }
    }
}

@MainActor
final class CaptureDeviceObserver {
    private let center: NotificationCenter
    private let tokens: [any NSObjectProtocol]
    private let stopFollowingLid: @Sendable () -> Void

    init(
        center: NotificationCenter = .default,
        owner: CaptureOwner,
        deviceUID: @escaping @Sendable (Notification) -> String? = { ($0.object as? AVCaptureDevice)?.uniqueID },
        followLid: (@escaping @Sendable () -> Void) -> @Sendable () -> Void = BuiltInMicrophone.observeLid,
        hasMicrophone: @escaping @Sendable () -> Bool = { MicrophoneCatalog.workingMicrophoneUID() != nil },
        onLoss: @escaping @MainActor (CaptureDeviceLoss) -> Void,
        onConnect: @escaping @MainActor () -> Void
    ) {
        self.center = center
        tokens = [
            center.addObserver(
                forName: AVCaptureDevice.wasDisconnectedNotification, object: nil, queue: nil
            ) { notification in
                guard let takeID = owner.takeID, let uid = deviceUID(notification) else { return }
                let loss = CaptureDeviceLoss(deviceUID: uid, takeID: takeID)
                Task { @MainActor in onLoss(loss) }
            },
            center.addObserver(
                forName: AVCaptureDevice.wasConnectedNotification, object: nil, queue: nil
            ) { _ in
                Task { @MainActor in onConnect() }
            },
        ]
        stopFollowingLid = followLid {
            Task { @MainActor in
                center.post(name: .macLidMoved, object: nil)
                if hasMicrophone() { onConnect() }
            }
        }
    }

    isolated deinit {
        for token in tokens { center.removeObserver(token) }
        stopFollowingLid()
    }
}

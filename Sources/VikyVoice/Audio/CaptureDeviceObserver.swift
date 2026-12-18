import AVFoundation
import Synchronization

struct CaptureDeviceLoss: Sendable {
    let deviceUID: String
    let takeID: UUID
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

    init(
        center: NotificationCenter = .default,
        owner: CaptureOwner,
        deviceUID: @escaping @Sendable (Notification) -> String? = { ($0.object as? AVCaptureDevice)?.uniqueID },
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
    }

    isolated deinit {
        for token in tokens { center.removeObserver(token) }
    }
}

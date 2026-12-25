import Foundation
import Synchronization
import Testing

@testable import VikyVoice

@MainActor
struct LidObserverTests {
    @Test("moving the lid announces it, and reconnects only when a microphone still works")
    func lidMoves() async {
        let center = NotificationCenter()
        let lid = Mutex<(closed: Bool, handler: (@Sendable () -> Void)?)>((false, nil))
        var announced = 0
        var connects = 0
        let token = center.addObserver(forName: .macLidMoved, object: nil, queue: nil) { _ in
            MainActor.assumeIsolated { announced += 1 }
        }
        defer { center.removeObserver(token) }
        var observer: CaptureDeviceObserver? = CaptureDeviceObserver(
            center: center, owner: CaptureOwner(),
            followLid: { handler in
                lid.withLock { $0.handler = handler }
                return { lid.withLock { $0.handler = nil } }
            },
            hasMicrophone: { lid.withLock { !$0.closed } },
            onLoss: { _ in Issue.record("the engine reports the loss of a take") }, onConnect: { connects += 1 })

        func move(closed: Bool) {
            let handler = lid.withLock { lid in
                lid.closed = closed
                return lid.handler
            }
            handler?()
        }
        move(closed: true)
        #expect(await pollUntil { announced == 1 })
        #expect(connects == 0)
        move(closed: false)
        #expect(await pollUntil { announced == 2 && connects == 1 })

        withExtendedLifetime(observer) {}
        observer = nil
        #expect(lid.withLock { $0.handler == nil })
    }
}

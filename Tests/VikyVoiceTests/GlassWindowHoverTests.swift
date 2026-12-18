import AppKit
import SwiftUI
import Testing

@testable import VikyVoice

@MainActor
struct GlassWindowHoverTests {
    @Test
    func forwardsMouseMovementWithoutOrderingTheWindow() throws {
        _ = NSApplication.shared
        let frame = NSRect(x: 0, y: 0, width: 200, height: 100)
        let window = GlassWindow(
            contentRect: frame, styleMask: [.borderless, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: Button("Action") {}.pointerOnHover())
        let observer = MouseMoveObserver()
        window.nextResponder = observer

        let movement = try #require(
            NSEvent.mouseEvent(
                with: .mouseMoved, location: NSPoint(x: 30, y: 30), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
        window.sendEvent(movement)

        #expect(observer.locations == [movement.locationInWindow])
        #expect(!window.isVisible)
    }

    private final class MouseMoveObserver: NSResponder {
        var locations: [NSPoint] = []

        override func mouseMoved(with event: NSEvent) {
            locations.append(event.locationInWindow)
        }
    }
}

import AppKit

@testable import VikyVoice

@MainActor
enum AccessibilityTestSupport {
    static func allProbes(in root: NSView) -> [ControlProbeView] {
        var result: [ControlProbeView] = []
        var stack: [NSView] = [root]
        while let view = stack.popLast() {
            guard !view.isHidden else { continue }
            if let probe = view as? ControlProbeView {
                result.append(probe)
            }
            for subview in view.subviews.reversed() {
                stack.append(subview)
            }
        }
        return result
    }

    static func find(
        in root: NSView,
        identifier targetIdentifier: String? = nil,
        label targetLabel: String? = nil,
        role targetRole: NSAccessibility.Role? = nil
    ) -> ControlProbeView? {
        allProbes(in: root).first { probe in
            if let targetRole, probe.probeRole != targetRole { return false }
            if let targetIdentifier, probe.probeIdentifier != targetIdentifier { return false }
            if let targetLabel, probe.probeLabel != targetLabel { return false }
            return true
        }
    }

    static func toggles(in root: NSView) -> [ControlProbeView] {
        allProbes(in: root).filter { $0.probeRole == .checkBox }
    }

    static func isToggleOn(_ probe: ControlProbeView) -> Bool {
        probe.probeValue == "On"
    }

    @discardableResult
    static func press(_ probe: ControlProbeView, in window: NSWindow) -> Bool {
        guard !probe.bounds.isEmpty else { return false }
        let centerInWindow = probe.convert(NSPoint(x: probe.bounds.midX, y: probe.bounds.midY), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard
                let event = NSEvent.mouseEvent(
                    with: type,
                    location: centerInWindow,
                    modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber,
                    context: nil,
                    eventNumber: 0,
                    clickCount: 1,
                    pressure: 1
                )
            else { return false }
            window.sendEvent(event)
        }
        return true
    }
}

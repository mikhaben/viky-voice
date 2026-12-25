import AppKit
import CoreGraphics
import SwiftUI
import Testing

@testable import VikyVoice

private struct GuardSheetHostView: View {
    @State private var showSheet = true

    var body: some View {
        Text("Host")
            .frame(width: 320, height: 220)
            .sheet(isPresented: $showSheet) {
                Text("Sheet").frame(width: 220, height: 140)
            }
    }
}

private struct GuardPopoverHostView: View {
    @State private var showPopover = true

    var body: some View {
        Text("Host")
            .frame(width: 320, height: 220)
            .popover(isPresented: $showPopover) {
                Text("Popover").frame(width: 200, height: 120)
            }
    }
}

@MainActor
private final class CursorProbeLog {
    var states: [Bool] = []
}

private struct CursorProbeHoverView: View {
    let log: CursorProbeLog
    @State private var hovering = false

    var body: some View {
        Rectangle()
            .fill(hovering ? Color.accentColor : Color.clear)
            .frame(width: 240, height: 120)
            .onHover { value in
                hovering = value
                log.states.append(value)
            }
    }
}

@MainActor
@Suite("Test window invisibility guard", .serialized, IsolatedSettings())
struct TestWindowGuardTests {
    private func pump(milliseconds: Int) {
        let end = Date().addingTimeInterval(Double(milliseconds) / 1000)
        while Date() < end {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
    }

    @Test("visible-window detector filters by pid and alpha and names offending windows")
    func visibleWindowDetectorNamesOffendingWindow() {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 220, height: 140),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        panel.title = "Guard Probe Sheet"
        panel.isReleasedWhenClosed = false
        defer { panel.close() }

        let ownPID: pid_t = 42_420
        let entries: [[String: Any]] = [
            [
                kCGWindowOwnerPID as String: Int32(99_999),
                kCGWindowAlpha as String: 1.0,
                kCGWindowNumber as String: 1,
                kCGWindowLayer as String: 0,
                kCGWindowBounds as String: ["Width": 400.0, "Height": 300.0],
                kCGWindowName as String: "Other Process",
            ],
            [
                kCGWindowOwnerPID as String: Int32(ownPID),
                kCGWindowAlpha as String: 0.01,
                kCGWindowNumber as String: 2,
                kCGWindowLayer as String: 0,
                kCGWindowBounds as String: ["Width": 940.0, "Height": 610.0],
                kCGWindowName as String: "Imperceptible Host",
            ],
            [
                kCGWindowOwnerPID as String: Int32(ownPID),
                kCGWindowAlpha as String: 0.85,
                kCGWindowNumber as String: panel.windowNumber,
                kCGWindowLayer as String: 0,
                kCGWindowBounds as String: ["Width": 220.0, "Height": 140.0],
            ],
        ]

        let detected = TestWindowGuard.extractVisibleWindows(
            from: entries,
            pid: ownPID,
            appWindowsByNumber: [panel.windowNumber: panel]
        )
        #expect(detected.count == 1)
        let first = detected.first
        #expect(first?.windowID == panel.windowNumber)
        #expect(first?.width == 220 && first?.height == 140)
        #expect(first?.description.contains("NSPanel") == true)
        #expect(first?.description.contains("Guard Probe Sheet") == true)
        #expect(first?.description.contains("alpha=0.85") == true)
    }

    @Test(
        "visible-window detector catches a live sheet when visibility is explicitly allowed",
        .enabled(if: ProcessInfo.processInfo.environment["VIKY_TEST_VISIBLE_WINDOW_SELF_CHECK"] == "1")
    )
    func liveVisibleSheetIsCaughtByDetector() async {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let host = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 320, height: 220),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        host.isReleasedWhenClosed = false
        host.orderFrontImperceptibly()
        defer { host.close() }

        let sheet = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 220, height: 140),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        sheet.title = "Guard Probe Sheet"
        sheet.isReleasedWhenClosed = false

        var detected: [VisibleTestWindow] = []
        await TestWindowGuard.withVisibleWindowsAllowedForTesting {
            host.beginSheet(sheet, completionHandler: nil)
            defer { host.endSheet(sheet) }
            let deadline = Date().addingTimeInterval(1.0)
            while detected.isEmpty && Date() < deadline {
                pump(milliseconds: 10)
                detected = TestWindowGuard.visibleWindows()
            }
        }
        #expect(detected.contains { $0.windowID == sheet.windowNumber && $0.description.contains("Guard Probe Sheet") })
    }

    @Test("sheets, popovers, alerts and panels stay invisible while keeping window semantics")
    func sheetsPopoversAlertsAndPanelsStayInvisible() async {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)

        let host = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 320, height: 220),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        host.isReleasedWhenClosed = false
        host.orderFrontImperceptibly()
        defer { host.close() }
        #expect(host.isVisible)

        let sheet = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 220, height: 140),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        sheet.title = "Guarded Sheet"
        sheet.isReleasedWhenClosed = false
        host.beginSheet(sheet, completionHandler: nil)
        for _ in 0..<25 {
            pump(milliseconds: 15)
            #expect(TestWindowGuard.visibleWindows().isEmpty)
        }
        #expect(host.sheets.count == 1)
        host.endSheet(sheet)

        let swiftUISheetHost = NSWindow(
            contentRect: NSRect(x: 120, y: 120, width: 320, height: 220),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        swiftUISheetHost.isReleasedWhenClosed = false
        swiftUISheetHost.contentView = NSHostingView(rootView: GuardSheetHostView())
        swiftUISheetHost.orderFrontImperceptibly()
        defer { swiftUISheetHost.close() }
        for _ in 0..<25 {
            pump(milliseconds: 15)
            #expect(TestWindowGuard.visibleWindows().isEmpty)
        }
        #expect(swiftUISheetHost.sheets.count == 1)

        let popoverHost = NSWindow(
            contentRect: NSRect(x: 140, y: 140, width: 320, height: 220),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        popoverHost.isReleasedWhenClosed = false
        popoverHost.contentView = NSHostingView(rootView: GuardPopoverHostView())
        popoverHost.orderFrontImperceptibly()
        defer { popoverHost.close() }
        for _ in 0..<25 {
            pump(milliseconds: 15)
            #expect(TestWindowGuard.visibleWindows().isEmpty)
        }
        #expect((popoverHost.childWindows?.count ?? 0) >= 1)

        let alert = NSAlert()
        alert.messageText = "Guarded Alert"
        alert.beginSheetModal(for: host) { _ in }
        for _ in 0..<20 {
            pump(milliseconds: 15)
            #expect(TestWindowGuard.visibleWindows().isEmpty)
        }
        #expect(host.sheets.count == 1)
        if let alertSheet = host.sheets.first {
            host.endSheet(alertSheet)
        }

        let floating = NSPanel(
            contentRect: NSRect(x: 200, y: 200, width: 66, height: 40),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        floating.isReleasedWhenClosed = false
        floating.level = .screenSaver
        floating.orderFrontImperceptibly()
        defer { floating.close() }
        pump(milliseconds: 80)
        #expect(floating.isVisible)
        #expect(TestWindowGuard.visibleWindows().isEmpty)
    }

    @Test("synthetic cursor visibility override isolates hover from a hidden system cursor")
    func syntheticCursorVisibilityIsolatesHoverFromHiddenSystemCursor() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let log = CursorProbeLog()
        let host = NSHostingView(rootView: CursorProbeHoverView(log: log))
        let window = NSWindow(
            contentRect: NSRect(x: 9_000, y: 9_000, width: 240, height: 120),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.acceptsMouseMovedEvents = true
        window.ignoresMouseEvents = true
        window.contentView = host
        window.orderFrontImperceptibly()
        defer { window.close() }
        pump(milliseconds: 100)

        let area = try #require(host.trackingAreas.first { $0.options.contains(.mouseEnteredAndExited) })
        let inside = NSPoint(x: 120, y: 60)
        let enter = try #require(
            NSEvent.enterExitEvent(
                with: .mouseEntered,
                location: inside,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                trackingNumber: unsafeBitCast(area, to: Int.self),
                userData: nil
            )
        )
        let move = try #require(
            NSEvent.mouseEvent(
                with: .mouseMoved,
                location: inside,
                modifierFlags: [],
                timestamp: enter.timestamp,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 0,
                pressure: 0
            )
        )

        await TestCursorVisibility.withHiddenCursorForTesting {
            log.states.removeAll()
            host.mouseEntered(with: enter)
            host.mouseMoved(with: move)
            pump(milliseconds: 80)
            #expect(log.states.isEmpty)

            await TestCursorVisibility.withVisibleCursor {
                host.mouseEntered(with: enter)
                host.mouseMoved(with: move)
                pump(milliseconds: 80)
                #expect(log.states.contains(true))
            }
        }
    }

    @Test("host boundary guard blocks keyboard posting, general clipboard writes, app activation and workspace opens")
    func hostBoundaryGuardBlocksExternalSideEffects() async throws {
        let violations = await TestWindowGuard.capturingHostBoundaryViolationsForTesting {
            #expect(!Paster.postKeystrokeHandler(9, .maskCommand))
            _ = NSPasteboard.general.clearContents()
            #expect(!NSPasteboard.general.setString("blocked", forType: .string))
            #expect(!NSRunningApplication.current.activate(options: []))
            NSApp.activate(ignoringOtherApps: true)
            if let url = URL(string: "https://example.invalid/test") {
                #expect(!NSWorkspace.shared.open(url))
            }
        }

        let boundaries = Set(violations.map(\.boundary))
        #expect(boundaries.contains("Paster.postKeystroke"))
        #expect(boundaries.contains("NSPasteboard.general"))
        #expect(boundaries.contains("NSRunningApplication.activate"))
        #expect(boundaries.contains("NSApplication.activate"))
        #expect(boundaries.contains("NSWorkspace.open"))
        #expect(violations.allSatisfy { !$0.testName.isEmpty })

        let privateBoard = NSPasteboard(name: NSPasteboard.Name("viky-guard-private-\(UUID().uuidString)"))
        defer { privateBoard.releaseGlobally() }
        privateBoard.clearContents()
        #expect(privateBoard.setString("isolated", forType: .string))
        #expect(privateBoard.string(forType: .string) == "isolated")
        #expect(NSEvent.pressedMouseButtons == 0)
    }

    @Test("unhandled key events and system sounds stay silent in tests")
    func unhandledKeyEventsAndSystemSoundsStaySilent() {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 200, height: 120),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.orderFrontImperceptibly()
        defer { window.close() }

        window.noResponder(for: #selector(NSResponder.keyDown(with:)))
        SystemSounds.play("Tink")
    }
}

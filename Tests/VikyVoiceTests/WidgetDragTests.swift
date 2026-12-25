import AppKit
import Testing

@testable import VikyVoice

@MainActor
@Suite("Widget drag", .serialized, IsolatedSettings())
struct WidgetDragTests {
    private final class Displays {
        var connected: [WidgetPanelPlacement.Screen]

        init(_ connected: [WidgetPanelPlacement.Screen]) { self.connected = connected }
    }

    @MainActor
    private final class FrameLog: NSObject {
        private(set) var frames: [NSRect] = []

        init(_ panel: NSWindow) {
            super.init()
            for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
                NotificationCenter.default.addObserver(self, selector: #selector(record(_:)), name: name, object: panel)
            }
        }

        @objc private func record(_ notification: Notification) {
            if let panel = notification.object as? NSWindow { frames.append(panel.frame) }
        }

        func stop() { NotificationCenter.default.removeObserver(self) }
    }

    private static let primary = WidgetPanelPlacement.Screen(
        frame: NSRect(x: 0, y: 0, width: 1_500, height: 900), visible: NSRect(x: 0, y: 70, width: 1_500, height: 800))
    private static let left = WidgetPanelPlacement.Screen(
        frame: NSRect(x: -1_200, y: -500, width: 1_200, height: 1_000),
        visible: NSRect(x: -1_200, y: -500, width: 1_200, height: 970))
    private static let leftWithDock = WidgetPanelPlacement.Screen(
        frame: left.frame, visible: NSRect(x: -1_200, y: -430, width: 1_200, height: 900))
    private static let row = WidgetCard(
        kind: .status(.waitingForMicrophone), message: "Waiting for the microphone", keepsAnimation: true)

    private func mount(
        _ style: WidgetStyle = .matrix, on displays: Displays = Displays([primary, left]), forgets: Bool = true
    ) throws -> MountedWidget {
        if forgets { NSWindow.removeFrame(usingName: WidgetPanelPlacement.positionName) }
        return try MountedWidget(style: style, screens: { displays.connected })
    }

    private func finish(_ widget: MountedWidget) {
        widget.tearDown()
        NSWindow.removeFrame(usingName: WidgetPanelPlacement.positionName)
    }

    private func send(_ type: NSEvent.EventType, at point: NSPoint, to widget: MountedWidget) throws {
        let event = try #require(
            NSEvent.mouseEvent(
                with: type, location: widget.panel.convertPoint(fromScreen: point), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: widget.panel.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
        switch type {
        case .leftMouseDown: widget.interaction.mouseDown(with: event)
        case .leftMouseDragged: widget.interaction.mouseDragged(with: event)
        case .leftMouseUp: widget.interaction.mouseUp(with: event)
        default: widget.interaction.rightMouseDown(with: event)
        }
    }

    private func drag(_ widget: MountedWidget, by offset: CGVector) throws {
        let start = NSPoint(x: widget.panel.frame.midX, y: widget.panel.frame.midY)
        try send(.leftMouseDown, at: start, to: widget)
        for step in [0.25, 0.5, 1] {
            let point = NSPoint(x: start.x + offset.dx * step, y: start.y + offset.dy * step)
            try send(.leftMouseDragged, at: point, to: widget)
        }
        try send(.leftMouseUp, at: NSPoint(x: start.x + offset.dx, y: start.y + offset.dy), to: widget)
    }

    @Test(
        "the widget stays where it was dropped through a card and a relaunch",
        arguments: [CGVector(dx: -300, dy: -200), CGVector(dx: -1_900, dy: -700)])
    func dropIsKept(offset: CGVector) async throws {
        let widget = try mount()
        await widget.show(nil)
        let dropped = widget.panel.frame.offsetBy(dx: offset.dx, dy: offset.dy)
        try drag(widget, by: offset)
        #expect(widget.panel.frame == dropped)
        await widget.show(Self.row)
        #expect(widget.panel.frame.midX == dropped.midX)
        #expect(widget.panel.frame.maxY == dropped.maxY)
        await widget.show(nil)
        #expect(widget.panel.frame == dropped)
        widget.tearDown()

        for _ in 0..<2 {
            let relaunched = try mount(forgets: false)
            #expect(relaunched.panel.frame == dropped)
            relaunched.tearDown()
        }
        NSWindow.removeFrame(usingName: WidgetPanelPlacement.positionName)
    }

    @Test("rapid opening and closing never moves the top edge, leaves the centre or overshoots")
    func rapidMorphs() async throws {
        let widget = try mount()
        defer { finish(widget) }
        await widget.show(nil)
        try drag(widget, by: CGVector(dx: -600, dy: -200))
        let resting = widget.panel.frame
        await widget.show(Self.row)
        let open = widget.panel.frame
        await widget.show(nil)
        let log = FrameLog(widget.panel)
        defer { log.stop() }
        for card in [Self.row, nil, Self.row, nil, Self.row, nil] as [WidgetCard?] {
            widget.controller.testCard = card
            widget.controller.render()
            try await Task.sleep(for: .milliseconds(50))
        }
        await widget.settle()
        #expect(log.frames.count > 12)
        #expect(log.frames.allSatisfy { $0.maxY == resting.maxY && abs($0.midX - resting.midX) <= 0.5 })
        #expect(log.frames.allSatisfy { $0.width >= resting.width && $0.width <= open.width })
        #expect(widget.panel.frame == resting)
    }

    @Test("a morph that is running when the drag starts keeps the widget under the pointer and where it lands")
    func dragInterruptsMorph() async throws {
        let widget = try mount()
        defer { finish(widget) }
        await widget.show(nil)
        try drag(widget, by: CGVector(dx: -600, dy: -200))
        widget.controller.testCard = Self.row
        widget.controller.render()
        try await Task.sleep(for: .milliseconds(50))

        var pointer = NSPoint(x: widget.panel.frame.midX - 25, y: widget.panel.frame.midY)
        let log = FrameLog(widget.panel)
        defer { log.stop() }
        try send(.leftMouseDown, at: pointer, to: widget)
        for step in 0..<24 {
            pointer.x -= 12
            pointer.y -= 6
            try send(.leftMouseDragged, at: pointer, to: widget)
            #expect(widget.panel.frame.contains(pointer))
            if step.isMultiple(of: 4) {
                widget.controller.testCard = step.isMultiple(of: 8) ? nil : Self.row
                widget.controller.render()
                #expect(widget.panel.frame.contains(pointer))
            }
            try await Task.sleep(for: .milliseconds(16))
        }
        widget.controller.testCard = nil
        widget.controller.render()
        await widget.settle()
        let held = widget.panel.frame
        #expect(held.contains(pointer))
        try send(.leftMouseUp, at: pointer, to: widget)
        await widget.settle()
        #expect(widget.panel.frame == held)
        await widget.show(Self.row)
        await widget.show(nil)
        #expect(widget.panel.frame == held)
    }

    @Test("text that streams in during a drag grows the card below the pointer")
    func streamingDuringDrag() async throws {
        let widget = try mount()
        defer { finish(widget) }
        widget.controller.testVisualState = .recording
        let center = LiveTranscriptCenter.shared
        center.beginTake()
        center.ingest(partialText: "one", state: .preview)
        await widget.settle()
        let first = widget.panel.frame
        var pointer = NSPoint(x: first.midX, y: first.maxY - 15)
        try send(.leftMouseDown, at: pointer, to: widget)
        for count in [10, 25, 60] {
            pointer.x -= 100
            pointer.y -= 50
            try send(.leftMouseDragged, at: pointer, to: widget)
            center.ingest(partialText: Array(repeating: "word", count: count).joined(separator: " "), state: .preview)
            await widget.settle()
            #expect(widget.panel.frame.maxY == pointer.y + 15)
            #expect(abs(widget.panel.frame.midX - pointer.x) <= 0.5)
        }
        let held = widget.panel.frame
        #expect(held.height > first.height)
        try send(.leftMouseUp, at: pointer, to: widget)
        #expect(widget.panel.frame == held)
    }

    @Test("a row opened at the right edge stays on screen and closes back to the same spot")
    func edgeRowReturns() async throws {
        let widget = try mount()
        defer { finish(widget) }
        await widget.show(nil)
        try drag(widget, by: CGVector(dx: 40, dy: 0))
        await widget.settle()
        let resting = widget.panel.frame
        #expect(resting.maxX == Self.primary.visible.maxX)
        let log = FrameLog(widget.panel)
        defer { log.stop() }
        await widget.show(Self.row)
        #expect(widget.panel.frame.maxX == resting.maxX)
        await widget.show(nil)
        #expect(widget.panel.frame == resting)
        #expect(log.frames.allSatisfy { $0.maxX == resting.maxX })
        for style in [WidgetStyle.voiceWave, .fluid, .ember, .voiceBars, .matrix] {
            widget.settings.set(style.rawValue, for: SettingsKeys.widgetStyle)
            widget.controller.refreshStyle()
            await widget.settle()
            #expect(Self.primary.visible.contains(widget.panel.frame))
        }
        #expect(widget.panel.frame == resting)
    }

    @Test(
        "a drop beside the Dock is kept down to the bottom of its display through a card and a relaunch",
        arguments: [
            (NSPoint(x: 700, y: 10), 10), (NSPoint(x: 700, y: -30), 0), (NSPoint(x: -700, y: -490), -490),
            (NSPoint(x: -700, y: -530), -500),
        ] as [(NSPoint, CGFloat)])
    func dockDrop(release: NSPoint, restingY: CGFloat) async throws {
        let displays = Displays([Self.primary, Self.leftWithDock])
        let holder = release.x < 0 ? Self.leftWithDock : Self.primary
        let widget = try mount(on: displays)
        await widget.show(nil)
        let start = widget.panel.frame
        try drag(widget, by: CGVector(dx: release.x - start.minX, dy: release.y - start.minY))
        await widget.settle()
        let dropped = NSRect(x: release.x, y: restingY, width: start.width, height: start.height)
        #expect(widget.panel.frame == dropped)
        await widget.show(WidgetCard(kind: .approval, message: "Client", detail: "Wants to delete it."))
        #expect(widget.panel.frame.height > dropped.height + 10)
        #expect(widget.panel.frame.minY == holder.frame.minY)
        await widget.show(nil)
        #expect(widget.panel.frame == dropped)
        widget.tearDown()

        for _ in 0..<2 {
            let relaunched = try mount(on: displays, forgets: false)
            #expect(relaunched.panel.frame == dropped)
            relaunched.tearDown()
        }
        NSWindow.removeFrame(usingName: WidgetPanelPlacement.positionName)
    }

    @Test("the menu bar and a Dock on the side still hold the widget back")
    func reservedEdges() async throws {
        let sideDock = WidgetPanelPlacement.Screen(
            frame: Self.primary.frame, visible: NSRect(x: 70, y: 0, width: 1_430, height: 870))
        let widget = try mount(on: Displays([sideDock]))
        defer { finish(widget) }
        await widget.show(nil)
        let start = widget.panel.frame
        #expect(start.maxX == 1_484)
        #expect(start.maxY == 854)
        try drag(widget, by: CGVector(dx: 10 - start.minX, dy: 30))
        await widget.settle()
        #expect(widget.panel.frame == NSRect(x: 70, y: 870 - start.height, width: start.width, height: start.height))
    }

    @Test("a widget on a display that goes away comes back with it")
    func displayReturns() async throws {
        let displays = Displays([Self.primary, Self.left])
        let widget = try mount(on: displays)
        defer { finish(widget) }
        await widget.show(nil)
        let corner = widget.panel.frame
        try drag(widget, by: CGVector(dx: -1_900, dy: -700))
        let dropped = widget.panel.frame
        #expect(Self.left.visible.contains(dropped))
        widget.controller.testCard = WidgetCard(kind: .approval, message: "Client")
        for (connected, expected) in [([Self.primary], corner), ([Self.primary, Self.left], dropped)] {
            displays.connected = connected
            widget.controller.rebuildPanelIfIdle()
            #expect(widget.panel.frame.maxY == expected.maxY || connected.count == 1)
            widget.controller.testCard = nil
            widget.controller.render()
            await widget.settle()
            let shown = try #require(widget.interaction.window)
            #expect(shown.frame == expected)
        }
    }

    @Test("a still pointer clicks even when the panel moves under it, and a drag never clicks")
    func clickOrDrag() async throws {
        let widget = try mount()
        defer { finish(widget) }
        await widget.show(nil)
        var events: [String] = []
        widget.interaction.onPressBegan = { events.append("press") }
        widget.interaction.onLeftClick = { events.append("click") }
        widget.interaction.contextMenu = nil
        let pointer = NSPoint(x: widget.panel.frame.midX, y: widget.panel.frame.midY)
        try send(.leftMouseDown, at: pointer, to: widget)
        widget.panel.setFrameOrigin(NSPoint(x: widget.panel.frame.minX - 20, y: widget.panel.frame.minY))
        try send(.leftMouseDragged, at: NSPoint(x: pointer.x + 2, y: pointer.y + 1), to: widget)
        try send(.leftMouseUp, at: pointer, to: widget)
        #expect(events == ["press", "click"])

        events = []
        try drag(widget, by: CGVector(dx: -80, dy: -40))
        #expect(events == ["press"])
        try send(.rightMouseDown, at: pointer, to: widget)
        #expect(events == ["press"])
    }

    @Test("a drag cut off by a right click or by hiding the panel ends where it was", arguments: [true, false])
    func interruptedDrag(byRightClick: Bool) async throws {
        let widget = try mount()
        defer { finish(widget) }
        await widget.show(nil)
        widget.interaction.contextMenu = nil
        let start = widget.panel.frame
        let pointer = NSPoint(x: start.midX, y: start.midY)
        let end = NSPoint(x: pointer.x - 200, y: pointer.y - 100)
        try send(.leftMouseDown, at: pointer, to: widget)
        try send(.leftMouseDragged, at: end, to: widget)
        if byRightClick { try send(.rightMouseDown, at: end, to: widget) } else { widget.panel.orderOut(nil) }
        try send(.leftMouseDragged, at: pointer, to: widget)
        try send(.leftMouseUp, at: pointer, to: widget)
        let dropped = start.offsetBy(dx: -200, dy: -100)
        #expect(widget.panel.frame == dropped)
        await widget.show(Self.row)
        await widget.show(nil)
        #expect(widget.panel.frame == dropped)
    }

    @Test("Ember's caption stays under the pointer near an edge and lands without sliding")
    func emberCaption() async throws {
        let widget = try mount(.ember)
        defer { finish(widget) }
        widget.controller.testVisualState = .recording
        let center = LiveTranscriptCenter.shared
        center.beginTake()
        center.ingest(partialText: "some live words here", state: .preview)
        await widget.settle()
        await widget.settle()
        let caption = try #require(widget.views(of: EmberCaptionView.self).first)
        func capsule() -> NSRect {
            CATransaction.flush()
            return widget.panel.convertToScreen(caption.convert(caption.displayedCapsuleFrame, to: nil))
        }
        let first = capsule()
        #expect(Self.primary.visible.contains(first))
        for offset in [CGVector(dx: -40, dy: -30), CGVector(dx: -500, dy: -200), CGVector(dx: 520, dy: 0)] {
            let before = capsule()
            let start = NSPoint(x: before.midX, y: before.midY)
            try send(.leftMouseDown, at: start, to: widget)
            let end = NSPoint(x: start.x + offset.dx, y: start.y + offset.dy)
            try send(.leftMouseDragged, at: end, to: widget)
            let expected = before.offsetBy(dx: offset.dx, dy: offset.dy)
            #expect(abs(capsule().midX - expected.midX) <= 1)
            #expect(capsule().maxY == expected.maxY)
            try send(.leftMouseUp, at: end, to: widget)
            #expect(abs(capsule().midX - expected.midX) <= 1)
            await widget.settle()
            await widget.settle()
            let settled = min(expected.maxX, Self.primary.visible.maxX)
            #expect(abs(capsule().maxX - settled) <= 1)
        }
    }

    @Test("the animation keeps to the leading edge while a row opens and closes around it")
    func animationDoesNotTeleport() async throws {
        let widget = try mount()
        defer { finish(widget) }
        await widget.show(nil, state: .recording)
        for card in [Self.row, nil] as [WidgetCard?] {
            widget.controller.testCard = card
            widget.controller.render()
            for _ in 0..<12 {
                widget.interaction.layoutSubtreeIfNeeded()
                let host = try #require(widget.views(of: WidgetAnimationHostView.self).first)
                #expect(abs(host.convert(host.bounds, to: nil).minX) <= 1)
                try await Task.sleep(for: .milliseconds(16))
            }
            await widget.settle()
        }
    }

    private func press(
        _ type: NSEvent.EventType, at point: NSPoint, in widget: MountedWidget,
        time: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) throws {
        widget.panel.sendEvent(
            try #require(
                NSEvent.mouseEvent(
                    with: type, location: widget.panel.convertPoint(fromScreen: point), modifierFlags: [],
                    timestamp: time, windowNumber: widget.panel.windowNumber, context: nil, eventNumber: 0,
                    clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)))
    }

    private func click(
        _ point: NSPoint, in widget: MountedWidget, time: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) throws {
        try press(.leftMouseDown, at: point, in: widget, time: time)
        try press(.leftMouseUp, at: point, in: widget, time: time)
    }

    private func controls(_ widget: MountedWidget) -> [NSPoint] {
        widget.interaction.layoutSubtreeIfNeeded()
        return widget.views(of: WidgetInteractiveRegionView.self).map {
            let center = NSPoint(x: $0.bounds.midX, y: $0.bounds.midY)
            return widget.panel.convertPoint(toScreen: $0.convert(center, to: nil))
        }
    }

    private enum Arrival: CaseIterable {
        case clickWhileFading, pressHeldAcross, pressHeldFromFade, clickQueuedBefore
    }

    @Test(
        "a click meant for one request never answers the request that replaces it",
        arguments: Arrival.allCases, [(false, false), (true, false), (true, true)])
    private func replacedApproval(arrival: Arrival, replacement: (sameClient: Bool, afterGap: Bool)) async throws {
        let widget = try mount()
        defer { finish(widget) }
        var answered: [String] = []
        func request(_ id: String) -> WidgetCard {
            WidgetCard(
                kind: .approval, message: replacement.sameClient ? "Client" : id, detail: "Wants to delete it.",
                actions: [WidgetCard.Action(label: "Approve", role: .destructive) { answered.append(id) }],
                identitySuffix: id)
        }
        await widget.show(request("first"))
        let button = try #require(controls(widget).first)
        let before = ProcessInfo.processInfo.systemUptime
        if arrival == .pressHeldAcross { try press(.leftMouseDown, at: button, in: widget) }
        if replacement.afterGap {
            widget.controller.testCard = nil
            widget.controller.render()
            try await Task.sleep(for: .milliseconds(15))
        }
        widget.controller.testCard = request("second")
        widget.controller.render()
        try await Task.sleep(for: .milliseconds(20))
        switch arrival {
        case .clickWhileFading:
            try click(button, in: widget)
        case .pressHeldAcross:
            await widget.settle()
            try press(.leftMouseUp, at: button, in: widget)
        case .pressHeldFromFade:
            try press(.leftMouseDown, at: button, in: widget)
            await widget.settle()
            try press(.leftMouseUp, at: button, in: widget)
        case .clickQueuedBefore:
            await widget.settle()
            try click(button, in: widget, time: before)
        }
        await widget.settle()
        #expect(answered.isEmpty)
        try click(try #require(controls(widget).first), in: widget)
        await widget.settle()
        #expect(answered == ["second"])
    }

    @Test("a Stop button that is still appearing takes a drag but neither stops nor pauses the take")
    func appearingStop() async throws {
        let widget = try mount()
        defer { finish(widget) }
        var stopped = 0
        var clicks = 0
        widget.interaction.onLeftClick = { clicks += 1 }
        await widget.show(nil, state: .recording)
        widget.controller.testCard = StatusWidgetController.resolveActiveCard(
            take: TimedTake(id: UUID(), startedAt: Date(), stopsAt: nil), stopTake: { _ in stopped += 1 })
        widget.controller.render()
        try await Task.sleep(for: .milliseconds(120))
        try click(try #require(controls(widget).first), in: widget)
        #expect(stopped == 0)
        #expect(clicks == 0)
        let start = try #require(controls(widget).first)
        let pressed = widget.panel.frame
        try send(.leftMouseDown, at: start, to: widget)
        try send(.leftMouseDragged, at: NSPoint(x: start.x - 90, y: start.y - 60), to: widget)
        #expect(widget.panel.frame.maxY == pressed.maxY - 60)
        try send(.leftMouseUp, at: NSPoint(x: start.x - 90, y: start.y - 60), to: widget)
        await widget.settle()
        try click(try #require(controls(widget).first), in: widget)
        await widget.settle()
        #expect(stopped == 1)
        #expect(clicks == 0)
    }

    @Test("clicking where a dismissed request was neither answers it nor starts a recording")
    func dismissedApproval() async throws {
        let widget = try mount()
        defer { finish(widget) }
        var answers = 0
        await widget.show(
            WidgetCard(
                kind: .approval, message: "Client", detail: "Wants to delete it.",
                actions: [WidgetCard.Action(label: "Approve", role: .accent) { answers += 1 }]))
        let button = try #require(controls(widget).first)
        widget.controller.testCard = nil
        widget.controller.testVisualState = nil
        widget.controller.render()
        try await Task.sleep(for: .milliseconds(20))
        let hosting = try #require(widget.interaction.subviews.first)
        #expect(hosting.fittingSize == WidgetStyle.matrix.widgetSize)
        try click(button, in: widget)
        let claimed = widget.appState.captureState
        if claimed == .recording { await widget.appState.cancelDictation() }
        await widget.settle()
        #expect(answers == 0)
        #expect(claimed == .idle)
    }

    @Test("Ember opens its caption from the widget and closes it from the caption, at any moment")
    func emberMorphs() async throws {
        let widget = try mount(.ember)
        defer { finish(widget) }
        await widget.show(nil)
        let resting = widget.panel.frame
        let transcript = WidgetCard(kind: .transcript, message: "Recording")
        func shape() throws -> NSRect {
            CATransaction.flush()
            widget.interaction.layoutSubtreeIfNeeded()
            guard let caption = widget.views(of: EmberCaptionView.self).first else { return widget.panel.frame }
            return widget.panel.convertToScreen(caption.convert(caption.displayedCapsuleFrame, to: nil))
        }
        func strayGhosts() -> [NSView] { widget.interaction.subviews.filter { $0 is WidgetPanelGhost } }
        let changes: [(WidgetCard?, Int)] = [
            (transcript, 500), (nil, 70), (transcript, 70), (Self.row, 500), (nil, 30), (transcript, 500), (nil, 500),
        ]
        for (card, pause) in changes {
            let before = try shape()
            widget.controller.testCard = card
            if card?.kind == .transcript {
                LiveTranscriptCenter.shared.beginTake()
                LiveTranscriptCenter.shared.ingest(partialText: "some live words for the caption", state: .preview)
            } else {
                LiveTranscriptCenter.shared.endTakeNow()
            }
            widget.controller.render()
            let after = try shape()
            #expect(abs(after.minX - before.minX) <= 4 && abs(after.maxX - before.maxX) <= 4)
            #expect(abs(after.maxY - before.maxY) <= 1)
            #expect(card?.kind != .transcript || strayGhosts().isEmpty)
            try await Task.sleep(for: .milliseconds(pause))
        }
        #expect(widget.views(of: WidgetPanelGhost.self).isEmpty)
        #expect(widget.panel.frame == resting)
    }

    @Test("a style change grows or shrinks around the same centre")
    func styleMorph() async throws {
        let widget = try mount(.fluid)
        defer { finish(widget) }
        await widget.show(nil)
        try drag(widget, by: CGVector(dx: -400, dy: -100))
        let resting = widget.panel.frame
        let log = FrameLog(widget.panel)
        defer { log.stop() }
        widget.settings.set(WidgetStyle.voiceWave.rawValue, for: SettingsKeys.widgetStyle)
        widget.controller.refreshStyle()
        #expect(widget.panel.frame == resting)
        await widget.settle()
        #expect(log.frames.count > 2)
        #expect(log.frames.allSatisfy { abs($0.midX - resting.midX) <= 0.5 && $0.maxY == resting.maxY })
        #expect(widget.panel.frame.size == WidgetStyle.voiceWave.widgetSize)
        #expect(widget.views(of: WidgetPanelGhost.self).isEmpty)
    }

    @Test("the animation is painted in the same turn it comes back")
    func noBlankReturn() async throws {
        let widget = try mount()
        defer { finish(widget) }
        await widget.show(nil, state: .recording)
        await widget.show(WidgetCard(kind: .approval, message: "Client"), state: .recording)
        widget.controller.testCard = nil
        widget.controller.render()
        widget.interaction.layoutSubtreeIfNeeded()
        let view = try #require(widget.views(of: WidgetMotionView.self).first)
        #expect(view.displayedPicture != nil || view.fallbackFill != nil)
    }
}

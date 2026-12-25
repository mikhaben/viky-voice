import AppKit
import Testing
import VikyEngineCore

@testable import VikyVoice

@Suite("Widget presentation geometry")
struct WidgetPresentationGeometryTests {
    private let visible = NSRect(x: 0, y: 0, width: 1_000, height: 700)
    private let base = NSRect(x: 900, y: 640, width: 64, height: 40)

    @Test("a card grows down and stays centred on the widget until the screen edge pushes it in")
    func surfacePlacement() {
        let roomy = NSRect(x: 400, y: 640, width: 64, height: 40)
        let free = WidgetPanelGeometry.surfaceFrame(
            base: roomy, size: CGSize(width: 288, height: 130), outsets: .init(), visible: visible)
        #expect(free.midX == roomy.midX)
        #expect(free.maxY == roomy.maxY)

        let outsets = WidgetPanelGeometry.Outsets(top: 4, side: 4)
        let pushed = WidgetPanelGeometry.surfaceFrame(
            base: base, size: CGSize(width: 288, height: 130), outsets: outsets, visible: visible)
        #expect(pushed.maxX == visible.maxX - 4)
        #expect(visible.contains(WidgetPanelGeometry.expand(pushed, by: outsets)))
    }

    @Test("the badge and route tag reserve room around the widget without moving it")
    func overhangDoesNotMoveTheWidget() {
        let roomy = NSRect(x: 400, y: 300, width: 64, height: 40)
        for (badge, route) in [(true, nil), (false, 200), (true, 200)] as [(Bool, CGFloat?)] {
            let outsets = WidgetPanelGeometry.outsets(surfaceWidth: 64, hasBadge: badge, routeTagWidth: route)
            let surface = WidgetPanelGeometry.surfaceFrame(
                base: roomy, size: roomy.size, outsets: outsets, visible: visible)
            #expect(surface == roomy)
            let panel = WidgetPanelGeometry.expand(surface, by: outsets)
            #expect(WidgetPanelGeometry.contract(panel, by: outsets) == roomy)
            if let route { #expect(panel.width >= route) }
        }
    }

    @Test("a widget saved on a screen that is gone comes back onto the one that overlaps it most")
    func screenSelection() {
        let second = NSRect(x: 1_000, y: 0, width: 800, height: 700)
        let straddling = NSRect(x: 980, y: 300, width: 64, height: 40)
        #expect(WidgetPanelGeometry.visibleFrame(for: straddling, screens: [visible, second]) == second)
        #expect(WidgetPanelGeometry.visibleFrame(for: straddling.offsetBy(dx: 5_000, dy: 0), screens: [visible]) == nil)
        #expect(WidgetPanelGeometry.clamp(straddling, to: visible).maxX == visible.maxX)
    }

    @Test("a morph redirected at any moment heads for its new size without overshooting or jumping")
    func motionIsContinuous() {
        let small = NSRect(x: -520, y: 100, width: 40, height: 40)
        let large = NSRect(x: -620, y: 40, width: 240, height: 100)
        for turn in 1..<30 {
            var motion = WidgetPanelMotion()
            motion.jump(to: small)
            motion.head(to: large)
            var widths = [motion.frame.width]
            for step in 0..<90 {
                if step == turn { motion.head(to: small) }
                motion.advance(by: 1 / 120)
                widths.append(motion.frame.width)
                #expect(motion.frame.maxY == small.maxY)
                #expect(abs(motion.frame.midX - small.midX) < 0.001)
            }
            #expect(motion.frame == small)
            #expect(widths.allSatisfy { $0 >= small.width && $0 <= large.width })
            #expect(zip(widths, widths.dropFirst()).allSatisfy { abs($1 - $0) < 24 })
        }
    }
}

@MainActor
@Suite("Widget presentation", .serialized, IsolatedSettings())
struct WidgetPresentationTests {
    private static func approval() -> WidgetCard {
        StatusWidgetController.approvalCard(
            MCPApprovalRequest(
                id: UUID(), clientLabel: MCPApprovalRequest.claimPrefix + "Client", summary: "delete the recording",
                isDestructive: true))
    }

    private static func failure() throws -> WidgetCard {
        let center = WidgetCardCenter()
        center.postError(HTTPError.server(500, "body"), phase: .transcription)
        return StatusWidgetController.errorCard(try #require(center.errorCard))
    }

    @Test(
        "an approval or error hides the idle animation, keeps a live take's animation, and restores cleanly",
        arguments: [
            WidgetStyle.matrix, .fluid, .voiceBars, .voiceWave, .ember,
        ])
    func blockingCardsHoldNoAnimation(style: WidgetStyle) async throws {
        let widget = try MountedWidget(style: style)
        defer { widget.tearDown() }
        await widget.show(nil, state: .recording)
        #expect(widget.views(of: WidgetAnimationHostView.self).count == 1)
        for card in [Self.approval(), try Self.failure()] {
            await widget.show(card, state: .idle)
            #expect(widget.views(of: WidgetAnimationHostView.self).isEmpty)
            await widget.show(card, state: .recording)
            #expect(widget.views(of: WidgetAnimationHostView.self).count == 1)
        }
        await widget.show(nil, state: .recording)
        #expect(widget.views(of: WidgetAnimationHostView.self).first?.mountedComponent != nil)
    }

    @Test("every card fits its panel and leaves the widget where it was")
    func cardsReturnToTheSameSpot() async throws {
        let widget = try MountedWidget()
        defer { widget.tearDown() }
        await widget.show(nil)
        let resting = widget.panel.frame
        let screen = try #require(NSScreen.screens.first { $0.visibleFrame.intersects(resting) }).visibleFrame
        let take = TimedTake(id: UUID(), startedAt: Date(), stopsAt: Date().addingTimeInterval(60))
        let meeting = MeetingWidgetSnapshot(
            phase: .recording, startedAt: Date(), lostSources: [.microphone, .system], stop: {})
        let cards: [WidgetCard?] = [
            Self.approval(), try Self.failure(), StatusWidgetController.resolveActiveCard(take: take),
            StatusWidgetController.resolveActiveCard(meeting: meeting),
            StatusWidgetController.resolveActiveCard(preparingModel: true),
            StatusWidgetController.resolveActiveCard(status: .microphoneUnavailable("gone")),
        ]
        for card in cards {
            await widget.show(card, state: .recording, badge: WidgetBadge(count: 3, failed: false))
            let hosting = try #require(widget.interaction.subviews.first)
            #expect(hosting.fittingSize == widget.panel.frame.size)
            #expect(screen.contains(widget.panel.frame))
        }
        await widget.show(nil)
        #expect(widget.panel.frame == resting)
    }

    @Test("a card without buttons fits its panel after a busy main thread slows the resize")
    func slowedResizeFinishes() async throws {
        let widget = try MountedWidget()
        defer { widget.tearDown() }
        let meeting = MeetingWidgetSnapshot(
            phase: .recording, startedAt: Date(), lostSources: [.microphone, .system], stop: {})
        await widget.show(StatusWidgetController.resolveActiveCard(meeting: meeting), state: .recording)
        let wide = widget.panel.frame.width
        let stall = Timer(timeInterval: 0.001, repeats: true) { _ in Thread.sleep(forTimeInterval: 0.15) }
        RunLoop.main.add(stall, forMode: .common)
        defer { stall.invalidate() }
        await widget.show(StatusWidgetController.resolveActiveCard(preparingModel: true), state: .recording)
        let hosting = try #require(widget.interaction.subviews.first)
        #expect(hosting.fittingSize.width < wide)
        #expect(hosting.fittingSize == widget.panel.frame.size)
    }

    @Test(
        "a streaming card grows downward to four lines while its top edge stays put",
        arguments: [
            WidgetStyle.matrix, .ember,
        ])
    func transcriptGrowth(style: WidgetStyle) async throws {
        let widget = try MountedWidget(style: style)
        defer { widget.tearDown() }
        widget.controller.testVisualState = .recording
        let center = LiveTranscriptCenter.shared
        center.beginTake()
        center.ingest(partialText: "one", state: .preview)
        await widget.settle()
        let first = widget.panel.frame
        var heights: [CGFloat] = []
        for count in [12, 60, 120] {
            center.ingest(partialText: Array(repeating: "word", count: count).joined(separator: " "), state: .preview)
            await widget.settle()
            heights.append(widget.panel.frame.height)
            #expect(widget.panel.frame.maxY == first.maxY)
            #expect(widget.panel.frame.width == first.width)
        }
        if style == .ember {
            #expect(heights == [first.height, first.height, first.height])
        } else {
            #expect(heights[0] > first.height)
            #expect(heights[1] - first.height == 60)
            #expect(heights[2] == heights[1])
        }
    }

    @Test("text that arrives while the card is still opening gets its full height")
    func growthDuringOpeningIsKept() async throws {
        let widget = try MountedWidget()
        defer { widget.tearDown() }
        await widget.show(nil, state: .recording)
        widget.controller.testVisualState = .recording
        let center = LiveTranscriptCenter.shared
        center.beginTake()
        for count in stride(from: 2, through: 60, by: 6) {
            center.ingest(partialText: Array(repeating: "word", count: count).joined(separator: " "), state: .preview)
            try await Task.sleep(for: .milliseconds(12))
        }
        await widget.settle()
        await widget.settle()
        let hosting = try #require(widget.interaction.subviews.first)
        #expect(widget.panel.frame.height == 100)
        #expect(widget.panel.frame.size == hosting.fittingSize)
    }

    @Test("the caption's light stops while its view is hidden or its window is out of sight, and resumes after")
    func captionRestsOutOfSight() {
        let caption = EmberCaptionView(center: LiveTranscriptCenter())
        let window = OccludableWindow(
            contentRect: NSRect(x: 200, y: 200, width: EmberCaptionView.maxWidth, height: 40), styleMask: .borderless,
            backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let content = NSView(frame: NSRect(x: 0, y: 0, width: EmberCaptionView.maxWidth, height: 40))
        window.contentView = content
        content.addSubview(caption)
        caption.present(EmberCaptionView.Configuration(), anchorX: 100)
        caption.setSignal(color: WidgetAnimationPalette.emberCapture, level: { -20 })
        #expect(caption.isAnimating == false)
        window.isCovered = false
        #expect(caption.isAnimating)
        content.isHidden = true
        #expect(caption.isAnimating == false)
        content.isHidden = false
        #expect(caption.isAnimating)
        window.isCovered = true
        #expect(caption.isAnimating == false)
        window.isCovered = false
        #expect(caption.isAnimating)
        caption.park()
        #expect(caption.isAnimating == false)
    }

    @Test("word fades and following settle at once out of sight, run when visible and stop once nothing moves")
    func transcriptClockRunsOnlyForVisibleWork() async throws {
        let center = LiveTranscriptCenter()
        center.beginTake()
        let scroller = TranscriptScroller(
            style: TranscriptScroller.Style(
                axis: .vertical, font: .systemFont(ofSize: 14), lineHeight: 20, past: .gray, fresh: .white,
                correction: .orange, fadeLength: 18),
            center: center)
        let window = OccludableWindow(
            contentRect: NSRect(x: 200, y: 200, width: 240, height: 80), styleMask: .borderless, backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        scroller.frame = NSRect(x: 0, y: 0, width: 240, height: 80)
        window.contentView?.addSubview(scroller)
        scroller.layoutSubtreeIfNeeded()
        window.orderFrontImperceptibly()
        func show(_ count: Int) {
            center.ingest(partialText: Array(repeating: "word", count: count).joined(separator: " "), state: .preview)
            scroller.refresh()
        }
        func isAtNewest() -> Bool { scroller.offset == scroller.contentSize.height - 80 }

        show(60)
        #expect(scroller.isAnimating == false)
        #expect(isAtNewest())
        window.isCovered = false
        #expect(scroller.isAnimating == false)
        show(90)
        #expect(scroller.isAnimating)
        window.isCovered = true
        #expect(scroller.isAnimating == false)
        #expect(isAtNewest())
        window.isCovered = false
        show(120)
        #expect(scroller.isAnimating)
        for _ in 0..<300 where scroller.isAnimating { try await Task.sleep(for: .milliseconds(10)) }
        #expect(scroller.isAnimating == false)
        #expect(isAtNewest())
        scroller.scrollManually(by: -60)
        #expect(scroller.isAnimating == false)
    }

    @Test("only a live meeting lane drives the level, and the louder one wins")
    func meetingLevel() {
        let levels: [MeetingAudioSource: Float] = [.microphone: -20, .system: -35]
        #expect(StatusWidgetController.meetingLevelDB(levels: levels, states: [:]) == -20)
        let failure = EngineFailure(module: .audioInput, kind: .recoverable, code: "gone", message: "gone")
        #expect(StatusWidgetController.meetingLevelDB(levels: levels, states: [.microphone: .failed(failure)]) == -35)
    }
}

private final class OccludableWindow: NSWindow {
    var isCovered = true {
        didSet { NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: self) }
    }

    override var occlusionState: NSWindow.OcclusionState { isCovered ? [] : .visible }
}

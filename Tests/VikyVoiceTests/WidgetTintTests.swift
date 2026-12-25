import AppKit
import Testing

@testable import VikyVoice

@MainActor
struct WidgetTintTests {
    @Test(arguments: WidgetStyle.allCases)
    func cancellationKeepsIntermediateColorsAfterAMissedFrame(style: WidgetStyle) {
        var pace = WidgetMotionPace(style: style)
        let recording = WidgetAnimationInput(state: .recording)
        let cancelled = WidgetAnimationInput(state: .cancelled)
        let goal = WidgetAnimationPalette.color(for: .cancelled, style: style)
        var colors = [pace.frame(recording, after: 0, at: 0, reduced: false).tint]
        pace.enter(.cancelled, at: 0)
        var time = 0.0
        let frame = 1.0 / 30
        for elapsed in [WidgetMotionPace.firstStep, 2 * frame, frame, frame, frame, frame, frame] {
            time += elapsed
            let color = pace.frame(cancelled, after: elapsed, at: time, reduced: false).tint
            if color != colors.last { colors.append(color) }
        }
        let left = colors.map { $0.distance(to: goal) }
        #expect(left == left.sorted(by: >))
        #expect(left.count > 6)
        #expect(colors.last == goal)
    }

    @Test(arguments: WidgetStyle.allCases, [30, 60])
    func captureAndDeliveryUseTheSwiftMainCurve(style: WidgetStyle, refreshRate: Int) {
        var pace = WidgetMotionPace(style: style)
        let arming = WidgetAnimationInput(state: .starting)
        var start = pace.frame(arming, after: 0, at: 0, reduced: false).tint
        var time = 0.0
        let inputs = [
            WidgetAnimationInput(state: .recording, levelProvider: { -20 }),
            WidgetAnimationInput(state: .processing),
            WidgetAnimationInput(state: .speaking, levelProvider: { 0.72 }),
        ]
        for input in inputs {
            let goal = WidgetAnimationPalette.color(for: input.state, style: style)
            let distance = start.distance(to: goal)
            pace.enter(input.state, at: time)
            var elapsed = 0.0
            var largestError = 0.0
            var travel: [Double] = []
            var levels: [Double] = []
            for frame in 0...(refreshRate / 2) {
                let step = frame == 0 ? 1.0 / 60 : 1.0 / Double(refreshRate)
                elapsed += step
                time += step
                let actual = pace.frame(input, after: step, at: time, reduced: false)
                let p = min(1, elapsed / 0.34)
                let expected = p == 1 ? goal : start.mixed(toward: goal, fraction: p * p * (3 - 2 * p))
                largestError = max(largestError, actual.tint.distance(to: expected))
                travel.append(1 - actual.tint.distance(to: goal) / distance)
                levels.append(actual.level)
            }
            let samples = [0, refreshRate / 30, refreshRate / 10, refreshRate / 5, refreshRate / 2]
            let tintSamples = samples.map { travel[$0] }
            let levelSamples = samples.map { levels[$0] }
            let trace =
                "\(style) \(input.state) at \(refreshRate) Hz, tint travel \(tintSamples), levels \(levelSamples)"
            print(trace)
            #expect(largestError == 0, Comment(rawValue: trace))
            #expect(pace.tint == goal)
            #expect(travel == travel.sorted())
            start = goal
        }
    }

    @Test(arguments: WidgetStyle.allCases)
    func stopPaintsIntermediateColors(style: WidgetStyle) async throws {
        let stage = try await WidgetStage(style: style)
        let recording = WidgetAnimationInput(state: .recording, levelProvider: { -20 })
        let processing = WidgetAnimationInput(state: .processing)
        let before = try stage.play(recording, frames: 60, drawsAll: false)
        let frames = try before + stage.play(processing, frames: 30)
        let timestamps = [0, 2, 6, 12, 24, 30]
        let tint = try timestamps.map { index in
            let color = try #require(frames[index].color)
            return color.green / (color.red + color.green + color.blue)
        }
        let travel = try #require(tint.last) - tint[0]
        try #require(travel > 0)
        let progress = tint.map { ($0 - tint[0]) / travel }
        let trace = "\(style) painted green travel at 0/33/100/200/400/500 ms: \(progress)"
        print(trace)
        #expect(progress[1] < 0.45, Comment(rawValue: trace))
        #expect(progress[2] > progress[1] && progress[2] < 0.85)
        #expect(progress[3] > progress[2])
    }

    @Test
    func aNewTakeReversesFromTheColorOnScreen() {
        var pace = WidgetMotionPace(style: .ember)
        let recording = WidgetAnimationInput(state: .recording, levelProvider: { -20 })
        let processing = WidgetAnimationInput(state: .processing)
        let start = pace.frame(recording, after: 0, at: 0, reduced: false).tint
        let step = WidgetMotionPace.firstStep
        pace.enter(.processing, at: 0)
        var shown = start
        for frame in 1...8 {
            shown = pace.frame(processing, after: step, at: Double(frame) * step, reduced: false).tint
        }
        pace.enter(.recording, at: 8 * step)
        let reversed = pace.frame(recording, after: step, at: 9 * step, reduced: false).tint
        #expect(reversed.distance(to: start) < shown.distance(to: start))
        #expect(reversed.distance(to: shown) < 0.1 * shown.distance(to: start))
    }

    @Test
    func transientOcclusionDuringRemountKeepsTheShownTint() async throws {
        _ = NSApplication.shared
        let style = WidgetStyle.matrix
        let panel = UnorderedTintPanel(size: style.widgetSize)
        defer { panel.closeTestPanel() }
        let host = try #require(panel.contentView)
        let view = style.makeView(renderers: WidgetRendererCache(makeDevice: { nil }))
        view.reduceMotion(false)
        host.addSubview(view)
        await view.preparation?.value
        view.update(WidgetAnimationInput(state: .recording, levelProvider: { -20 }))
        panel.exposesWidget = true
        view.update(WidgetAnimationInput(state: .processing))
        let during = try #require(view.shownColor)
        #expect(during != WidgetAnimationPalette.recording && during != WidgetAnimationPalette.processing)

        view.removeFromSuperview()
        panel.exposesWidget = false
        host.addSubview(view)
        #expect(view.frameRate == 0)
        panel.exposesWidget = true

        #expect(view.shownColor == during)
        #expect(panel.isVisible == false)
    }

    @Test
    func compactEmberKeepsTheCaptionTintAtFirstMount() async throws {
        _ = NSApplication.shared
        let style = WidgetStyle.ember
        let panel = UnorderedTintPanel(size: style.widgetSize)
        defer { panel.closeTestPanel() }
        let host = try #require(panel.contentView)
        let caption = EmberCaptionView(center: LiveTranscriptCenter())
        caption.setSignal(color: WidgetAnimationPalette.emberCapture, level: { -20 })
        let view = style.makeView(renderers: WidgetRendererCache(makeDevice: { nil }))
        await view.preparation?.value
        let source = try #require(caption.displayedTint)

        view.update(WidgetAnimationInput(state: .processing), carryingTint: source)
        host.addSubview(view)
        #expect(view.shownColor == source)
        #expect(view.frameRate == 0)
        panel.exposesWidget = true

        #expect(view.shownColor == source)
        #expect(view.frameRate == 60)
        #expect(panel.isVisible == false)
    }
}

@MainActor
private final class UnorderedTintPanel: NSPanel {
    var exposesWidget = false {
        didSet { NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: self) }
    }

    override var occlusionState: NSWindow.OcclusionState { exposesWidget ? .visible : [] }

    init(size: CGSize) {
        super.init(
            contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        alphaValue = 0
    }

    func closeTestPanel() {
        exposesWidget = false
        close()
    }
}

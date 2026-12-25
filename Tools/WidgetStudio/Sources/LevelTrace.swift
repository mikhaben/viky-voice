import SwiftUI

struct LevelTrace: NSViewRepresentable {
    let voice: VoiceInput
    let isLive: Bool
    let isMoving: Bool

    func makeNSView(context: Context) -> LevelTraceView { LevelTraceView(voice: voice) }
    func updateNSView(_ view: LevelTraceView, context: Context) { view.show(isLive: isLive, isMoving: isMoving) }
}

final class LevelTraceView: NSView {
    private static let pitch: CGFloat = 5
    private static let barWidth: CGFloat = 2.5
    private static let rate: Float = 30

    private let voice: VoiceInput
    private let bars = CAShapeLayer()
    private var history: [CGFloat] = []
    private var link: CADisplayLink?
    private var isLive = false
    private var isMoving = false

    init(voice: VoiceInput) {
        self.voice = voice
        super.init(frame: .zero)
        wantsLayer = true
        bars.lineWidth = Self.barWidth
        bars.lineCap = .round
        bars.actions = ["path": NSNull(), "strokeColor": NSNull()]
        layer?.addSublayer(bars)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(isLive: Bool, isMoving: Bool) {
        self.isLive = isLive
        self.isMoving = isMoving
        updateClock()
        draw()
    }

    override func layout() {
        super.layout()
        draw()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateClock()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        draw()
    }

    private var capacity: Int { max(0, Int(bounds.width / Self.pitch)) }

    private var isSettled: Bool { !isMoving && history.allSatisfy { $0 == 0 } }

    private func updateClock() {
        guard window != nil, !isSettled else {
            link?.invalidate()
            link = nil
            return
        }
        guard link == nil else { return }
        let link = displayLink(target: self, selector: #selector(step))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: Self.rate, preferred: Self.rate)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func step() {
        history.append(CGFloat(WidgetVoiceSignal.normalizedMicrophone(voice.decibels)))
        history.removeFirst(max(0, history.count - capacity))
        draw()
        updateClock()
    }

    private func draw() {
        let path = CGMutablePath()
        let reach = bounds.height / 2 - Self.barWidth
        for slot in 0..<capacity {
            let age = history.count - 1 - slot
            let level = history.indices.contains(age) ? history[age] : 0
            let x = bounds.width - (CGFloat(slot) + 0.5) * Self.pitch
            let height = max(0.25, level * reach)
            path.move(to: CGPoint(x: x, y: bounds.midY - height))
            path.addLine(to: CGPoint(x: x, y: bounds.midY + height))
        }
        bars.frame = bounds
        bars.path = path
        effectiveAppearance.performAsCurrentDrawingAppearance {
            bars.strokeColor = (isLive ? NSColor.systemRed : NSColor.secondaryLabelColor).cgColor
        }
    }
}

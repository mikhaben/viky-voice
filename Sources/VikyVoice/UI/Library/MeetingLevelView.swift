import AppKit
import QuartzCore
import SwiftUI

struct MeetingLevelView: View {
    let trace: MeetingLevelTrace
    let color: Color.Resolved
    let isListening: Bool
    let height: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        MeetingLevelBars(
            revision: trace.revision, levels: trace.levels, color: color, isListening: isListening,
            scrolls: !reduceMotion
        )
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

private struct MeetingLevelBars: NSViewRepresentable {
    let revision: UInt64
    let levels: [Float]
    let color: Color.Resolved
    let isListening: Bool
    let scrolls: Bool

    func makeNSView(context: Context) -> MeetingLevelBarsView { MeetingLevelBarsView() }

    func updateNSView(_ view: MeetingLevelBarsView, context: Context) {
        view.show(revision: revision, levels: levels, color: color, isListening: isListening, scrolls: scrolls)
    }
}

@MainActor
final class MeetingLevelBarsView: NSView {
    private final class Strip: NSView {
        var levels: [Float] = []
        var color = ThemePalette.folio.accent.light
        var isListening = false
        var pitch: CGFloat = 1

        override func draw(_ dirtyRect: NSRect) {
            guard let context = NSGraphicsContext.current?.cgContext else { return }
            let capacity = MeetingLevelTrace.capacity
            let missing = capacity - levels.count
            let width = max(1.5, pitch * 0.5)
            context.setFillColor(color.cgColorValue)
            for index in 0..<capacity {
                let level = isListening && index >= missing ? levels[index - missing] : -60
                let height = max(3, bounds.height * MeetingUIProjection.levelFraction(level))
                let age = CGFloat(index) / CGFloat(capacity - 1)
                context.setAlpha(isListening ? 0.4 + 0.55 * age : 0.23)
                context.addPath(
                    CGPath(
                        roundedRect: CGRect(
                            x: CGFloat(index) * pitch, y: (bounds.height - height) / 2, width: width, height: height),
                        cornerWidth: width / 2, cornerHeight: width / 2, transform: nil))
                context.fillPath()
            }
        }
    }

    private let strip = Strip()
    private var revision: UInt64?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        strip.wantsLayer = true
        addSubview(strip)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        strip.frame = bounds
        strip.pitch = bounds.width / CGFloat(MeetingLevelTrace.capacity)
        strip.needsDisplay = true
    }

    func show(revision: UInt64, levels: [Float], color: Color.Resolved, isListening: Bool, scrolls: Bool) {
        let advanced = self.revision.map { $0 &+ 1 == revision } ?? false
        guard self.revision != revision || strip.isListening != isListening || strip.color != color else { return }
        self.revision = revision
        strip.levels = levels
        strip.color = color
        strip.isListening = isListening
        strip.needsDisplay = true
        if scrolls, advanced, isListening { slideIn() } else { strip.layer?.removeAnimation(forKey: "slide") }
    }

    private func slideIn() {
        let slide = CABasicAnimation(keyPath: "transform.translation.x")
        slide.fromValue = strip.pitch
        slide.toValue = 0
        slide.duration = 0.2
        slide.timingFunction = CAMediaTimingFunction(name: .linear)
        strip.layer?.add(slide, forKey: "slide")
    }
}

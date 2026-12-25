import AppKit
import QuartzCore

@MainActor
final class TranscriptScroller: NSView {
    enum Axis { case vertical, horizontal }

    struct Style: Equatable {
        let axis: Axis
        let font: NSFont
        let lineHeight: CGFloat
        let past: NSColor
        let fresh: NSColor
        let correction: NSColor
        let fadeLength: CGFloat
    }

    private enum Tone {
        case past
        case fresh
        case correction
        case arrivingPast
        case arrivingFresh

        func color(in style: Style) -> NSColor {
            switch self {
            case .past: style.past
            case .fresh: style.fresh
            case .correction: style.correction
            case .arrivingPast: style.past.withAlphaComponent(0.08)
            case .arrivingFresh: style.fresh.withAlphaComponent(0.08)
            }
        }
    }

    private struct Fade {
        var range: NSRange
        let from: Tone
        let to: Tone
        let start: CFTimeInterval
        let duration: CFTimeInterval
        let settlesToPast: Bool
    }

    static let visibleLines = 4
    private static let freshWordCount = 6
    private static let followFraction = 0.23
    private static let followRate: Float = 60
    private static let fadeRate: Float = 30
    private static let followResumeDistance: CGFloat = 10
    private static let arrivalDuration: CFTimeInterval = 0.24
    private static let arrivalStagger: CFTimeInterval = 0.048
    private static let correctionDuration: CFTimeInterval = 0.43
    private static let pastDuration: CFTimeInterval = 0.45

    private var style: Style
    private let center: LiveTranscriptCenter
    private let clip = NSClipView()
    private let textView: NSTextView
    private let storage = NSTextStorage()
    private let layoutManager = NSLayoutManager()
    private let container: NSTextContainer
    private let edgeMask = CAGradientLayer()
    private var fades: [Fade] = []
    private var freshStart = 0
    private var shownGeneration: Int?
    private var isSettled = false
    private var link: CADisplayLink?
    private(set) var follows = true
    private(set) var contentSize = CGSize.zero
    var onContentSizeChange: ((CGSize) -> Void)?

    init(style: Style, center: LiveTranscriptCenter = .shared) {
        self.style = style
        self.center = center
        container = NSTextContainer(
            size: CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        textView = NSTextView(frame: .zero, textContainer: container)
        super.init(frame: .zero)
        wantsLayer = true
        textView.isEditable = false
        textView.isSelectable = false
        textView.drawsBackground = false
        textView.textContainerInset = .zero
        textView.isVerticallyResizable = false
        textView.isHorizontallyResizable = false
        textView.setAccessibilityElement(false)
        clip.drawsBackground = false
        clip.documentView = textView
        addSubview(clip)
        edgeMask.startPoint = style.axis == .vertical ? CGPoint(x: 0.5, y: 1) : CGPoint(x: 0, y: 0.5)
        edgeMask.endPoint = style.axis == .vertical ? CGPoint(x: 0.5, y: 0) : CGPoint(x: 1, y: 0.5)
        layer?.mask = edgeMask
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel("Live transcript")
        refresh()
        observeRecurring(owner: self) { owner in
            _ = owner.center.text
            _ = owner.center.generation
            _ = owner.center.isSettled
        } onChange: { owner in
            owner.refresh()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    var viewportHeight: CGFloat {
        min(CGFloat(Self.visibleLines) * style.lineHeight, max(style.lineHeight, contentSize.height))
    }

    func update(style next: Style) {
        guard next != style else { return }
        style = next
        let all = NSRange(location: 0, length: storage.length)
        if all.length > 0 {
            storage.addAttribute(.foregroundColor, value: style.past, range: all)
            layoutManager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: all)
            let start = isSettled ? 0 : min(freshStart, all.length)
            paint(NSRange(location: start, length: all.length - start), style.fresh)
            step(now)
        }
        updateEdgeMask()
        textView.needsDisplay = true
    }

    var offset: CGFloat { style.axis == .vertical ? clip.bounds.minY : clip.bounds.minX }
    var displayedText: String { storage.string }
    var isAnimating: Bool { link != nil }

    private var isRightToLeft: Bool {
        style.axis == .horizontal && storage.length > 0
            && storage.string.unicodeScalars.prefix(64).first { $0.properties.isAlphabetic }.map {
                (0x590...0x8FF).contains($0.value) || (0xFB1D...0xFEFC).contains($0.value)
            } == true
    }

    private var farthestOffset: CGFloat {
        style.axis == .vertical
            ? max(0, contentSize.height - bounds.height) : max(0, contentSize.width - bounds.width)
    }

    private var newestOffset: CGFloat { isRightToLeft ? 0 : farthestOffset }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        clip.frame = bounds
        edgeMask.frame = bounds
        if style.axis == .vertical, container.size.width != bounds.width { measure() }
        if follows { scroll(to: newestOffset) } else { scroll(to: min(offset, farthestOffset)) }
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        let name = NSWindow.didChangeOcclusionStateNotification
        center.removeObserver(self, name: name, object: nil)
        if let window {
            center.addObserver(self, selector: #selector(visibilityChanged), name: name, object: window)
        }
        visibilityChanged()
    }

    override func viewDidHide() {
        super.viewDidHide()
        visibilityChanged()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        visibilityChanged()
    }

    private var isOnScreen: Bool {
        window?.occlusionState.contains(.visible) == true && !isHiddenOrHasHiddenAncestor
    }

    @objc private func visibilityChanged() {
        if !isOnScreen { stopLink() }
        refresh()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        textView.needsDisplay = true
    }

    override func accessibilityValue() -> Any? { storage.string }

    override func scrollWheel(with event: NSEvent) {
        let scale: CGFloat = event.hasPreciseScrollingDeltas ? 1 : style.lineHeight
        let horizontal = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
        scrollManually(by: -(horizontal ? event.scrollingDeltaX : event.scrollingDeltaY) * scale)
    }

    func scrollManually(by distance: CGFloat) {
        guard distance != 0, farthestOffset > 0 else { return }
        scroll(to: min(max(0, offset + distance), farthestOffset))
        let towardNewest = isRightToLeft ? distance < 0 : distance > 0
        follows = towardNewest && abs(newestOffset - offset) < Self.followResumeDistance
        if follows { startLinkIfNeeded() }
    }

    func refresh() {
        if shownGeneration != center.generation {
            shownGeneration = center.generation
            follows = true
            isSettled = false
            fades.removeAll()
            freshStart = 0
            storage.setAttributedString(NSAttributedString())
        }
        if let edit = TranscriptEdit.between(storage.string, center.text) { apply(edit) }
        if center.isSettled != isSettled {
            isSettled = center.isSettled
            if isSettled { settle() }
        }
        startLinkIfNeeded()
    }

    private func apply(_ edit: TranscriptEdit) {
        let anchor = follows ? nil : visibleAnchor()
        let previousWidth = contentSize.width
        storage.replaceCharacters(
            in: edit.range, with: NSAttributedString(string: edit.replacement, attributes: attributes))
        moveFades(around: edit)
        addFades(for: edit)
        measure()
        if let anchor {
            restore(anchor, across: edit)
        } else if isRightToLeft {
            scroll(to: min(farthestOffset, offset + max(0, contentSize.width - previousWidth)))
        }
    }

    private var attributes: [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = style.lineHeight
        paragraph.maximumLineHeight = style.lineHeight
        if style.axis == .horizontal { paragraph.alignment = .left }
        let natural = style.font.ascender - style.font.descender
        return [
            .font: style.font, .foregroundColor: style.past, .paragraphStyle: paragraph, .kern: -0.1,
            .baselineOffset: max(0, (style.lineHeight - natural) / 2),
        ]
    }

    private func measure() {
        if style.axis == .vertical {
            guard bounds.width > 0 else { return }
            if container.size.width != bounds.width { container.size.width = bounds.width }
        }
        layoutManager.ensureLayout(for: container)
        let used = layoutManager.usedRect(for: container)
        let size = CGSize(width: ceil(used.maxX), height: ceil(used.maxY))
        textView.frame = NSRect(
            x: 0, y: 0, width: style.axis == .vertical ? bounds.width : max(size.width, bounds.width),
            height: max(size.height, style.axis == .vertical ? bounds.height : style.lineHeight))
        guard size != contentSize else { return }
        contentSize = size
        onContentSizeChange?(size)
    }

    private var now: CFTimeInterval { CACurrentMediaTime() }

    private var reducesMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    private func moveFades(around edit: TranscriptEdit) {
        fades = fades.compactMap { fade in
            var fade = fade
            if NSMaxRange(fade.range) <= edit.range.location { return fade }
            guard fade.range.location >= NSMaxRange(edit.range) else { return nil }
            fade.range.location += edit.delta
            return fade
        }
        if freshStart >= NSMaxRange(edit.range) { freshStart += edit.delta }
        freshStart = min(freshStart, edit.range.location)
    }

    private func addFades(for edit: TranscriptEdit) {
        let text = storage.string as NSString
        let added = NSRange(location: edit.range.location, length: edit.replacementLength)
        let nextFresh = isSettled ? 0 : TranscriptEdit.start(ofLastWords: Self.freshWordCount, in: text)
        if nextFresh > freshStart {
            let retired = NSRange(location: freshStart, length: min(nextFresh, added.location) - freshStart)
            if retired.length > 0 {
                fades.append(
                    Fade(
                        range: retired, from: .fresh, to: .past, start: now,
                        duration: Self.pastDuration, settlesToPast: true))
            }
        }
        freshStart = nextFresh
        paint(NSRange(location: freshStart, length: text.length - freshStart), style.fresh)
        let correctedEnd = added.location + edit.correctedLength
        for (index, word) in TranscriptEdit.words(in: text, range: added).enumerated() {
            let corrected = word.location < correctedEnd
            let isPast = word.location < freshStart
            let target: Tone = isPast ? .past : .fresh
            let origin: Tone = corrected ? .correction : (isPast ? .arrivingPast : .arrivingFresh)
            fades.append(
                Fade(
                    range: word, from: origin, to: target,
                    start: now + (corrected ? 0 : Double(min(index, 8)) * Self.arrivalStagger),
                    duration: corrected ? Self.correctionDuration : Self.arrivalDuration, settlesToPast: isPast))
        }
        step(now)
    }

    private func settle() {
        fades.removeAll()
        let all = NSRange(location: 0, length: storage.length)
        layoutManager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: all)
        paint(all, style.fresh)
        freshStart = 0
    }

    private func paint(_ range: NSRange, _ color: NSColor) {
        guard range.length > 0 else { return }
        layoutManager.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: range)
    }

    private func step(_ time: CFTimeInterval) {
        guard !fades.isEmpty else { return }
        let finishesNow = !isOnScreen || reducesMotion
        fades.removeAll { fade in
            let progress = finishesNow ? 1 : min(1, max(0, (time - fade.start) / fade.duration))
            let targetColor = fade.to.color(in: style)
            if progress < 1 {
                paint(fade.range, blend(fade.from.color(in: style), targetColor, fraction: progress))
                return false
            }
            if fade.settlesToPast {
                layoutManager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: fade.range)
            } else {
                paint(fade.range, targetColor)
            }
            return true
        }
    }

    private func blend(_ from: NSColor, _ to: NSColor, fraction: CGFloat) -> NSColor {
        WidgetTheme.blend(from, to, fraction: fraction, appearance: effectiveAppearance)
    }

    private struct Anchor {
        let character: Int
        let distance: CGFloat
    }

    private func visibleAnchor() -> Anchor? {
        guard storage.length > 0 else { return nil }
        let glyph = layoutManager.glyphIndex(for: clip.bounds.origin, in: container)
        let character = layoutManager.characterIndexForGlyph(at: glyph)
        return Anchor(character: character, distance: offset - position(ofCharacter: character))
    }

    private func position(ofCharacter character: Int) -> CGFloat {
        guard storage.length > 0 else { return 0 }
        let glyph = layoutManager.glyphIndexForCharacter(at: min(max(0, character), storage.length - 1))
        let line = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        return style.axis == .vertical ? line.minY : line.minX + layoutManager.location(forGlyphAt: glyph).x
    }

    private func restore(_ anchor: Anchor, across edit: TranscriptEdit) {
        var character = anchor.character
        if character >= NSMaxRange(edit.range) {
            character += edit.delta
        } else if character > edit.range.location {
            character = min(character, edit.range.location + edit.replacementLength)
        }
        scroll(to: min(max(0, position(ofCharacter: character) + anchor.distance), farthestOffset))
    }

    private func scroll(to target: CGFloat) {
        clip.setBoundsOrigin(style.axis == .vertical ? CGPoint(x: 0, y: target) : CGPoint(x: target, y: 0))
        updateEdgeMask()
    }

    private func updateEdgeMask() {
        let length = style.axis == .vertical ? bounds.height : bounds.width
        guard length > 0 else { return }
        let hidden = isRightToLeft ? farthestOffset - offset : offset
        let edge: CGColor = hidden > 2 ? .clear : .black
        let stop = NSNumber(value: min(1, style.fadeLength / length))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        edgeMask.colors = isRightToLeft ? [CGColor.black, .black, edge] : [edge, CGColor.black, .black]
        edgeMask.locations = isRightToLeft ? [0, NSNumber(value: 1 - stop.doubleValue), 1] : [0, stop, 1]
        CATransaction.commit()
    }

    private var isFollowing: Bool { follows && abs(newestOffset - offset) > 0.01 }
    private var needsFrames: Bool { !fades.isEmpty || isFollowing }

    private func startLinkIfNeeded() {
        guard needsFrames else { return }
        guard isOnScreen, !reducesMotion else {
            finishImmediately()
            return
        }
        if link == nil {
            link = displayLink(target: self, selector: #selector(frame(_:)))
            link?.add(to: .main, forMode: .common)
        }
        limitFrameRate()
    }

    private func limitFrameRate() {
        let rate = isFollowing ? Self.followRate : Self.fadeRate
        guard let link, link.preferredFrameRateRange.maximum != rate else { return }
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: rate, preferred: rate)
    }

    private func finishImmediately() {
        step(.greatestFiniteMagnitude)
        if follows { scroll(to: newestOffset) }
    }

    private func stopLink() {
        link?.invalidate()
        link = nil
    }

    @objc private func frame(_ link: CADisplayLink) {
        step(now)
        if follows {
            let gap = newestOffset - offset
            let snaps = isSettled || abs(gap) < 3
            let elapsed = min(0.1, max(0, link.targetTimestamp - link.timestamp))
            let fraction = 1 - pow(1 - Self.followFraction, elapsed * Double(Self.followRate))
            if gap != 0 { scroll(to: snaps ? newestOffset : offset + gap * fraction) }
        }
        if needsFrames { limitFrameRate() } else { stopLink() }
    }
}

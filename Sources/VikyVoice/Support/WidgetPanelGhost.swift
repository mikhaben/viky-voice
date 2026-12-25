import AppKit

@MainActor
final class WidgetPanelGhost: NSView {
    enum Anchor {
        case fill(stretches: Bool)
        case leading(CGFloat)
        case center
    }

    private static let maximumRadius: CGFloat = 21
    private static let trailingPadding: CGFloat = 14
    private static let rowHeight: CGFloat = 42

    private let anchor: Anchor
    private let topInset: CGFloat
    private let sheet = NSView()
    private let picture = CALayer()

    init?(of view: NSView, in rect: NSRect, anchor: Anchor, topInset: CGFloat = 0, showsMaterial: Bool = false) {
        guard rect.width >= 1, rect.height >= 1, let bitmap = view.bitmapImageRepForCachingDisplay(in: rect)
        else { return nil }
        let materials = showsMaterial ? Self.materials(in: view).filter { !$0.isHidden } : []
        for material in materials { material.isHidden = true }
        view.cacheDisplay(in: rect, to: bitmap)
        for material in materials { material.isHidden = false }
        self.anchor = anchor
        self.topInset = topInset
        super.init(frame: NSRect(origin: .zero, size: rect.size))
        wantsLayer = true
        layer?.masksToBounds = true
        autoresizingMask = [.width, .height]
        setAccessibilityElement(false)
        sheet.frame = bounds
        sheet.wantsLayer = true
        sheet.layer?.masksToBounds = true
        sheet.layer?.cornerRadius = min(rect.height / 2, Self.maximumRadius)
        addSubview(sheet)
        if showsMaterial {
            let glass = NSVisualEffectView(frame: sheet.bounds)
            glass.material = .hudWindow
            glass.blendingMode = .behindWindow
            glass.state = .active
            glass.autoresizingMask = [.width, .height]
            sheet.addSubview(glass)
        }
        let scale = CGFloat(bitmap.pixelsWide) / rect.width
        picture.contents = bitmap.cgImage
        picture.contentsScale = scale
        picture.contentsGravity = .center
        picture.zPosition = 1
        picture.actions = ["bounds": NSNull(), "position": NSNull()]
        sheet.layer?.addSublayer(picture)
        if case .fill(stretches: true) = anchor, rect.height <= Self.rowHeight, rect.width > Self.trailingPadding * 2 {
            let kept = bitmap.pixelsWide - Int(Self.trailingPadding * scale)
            picture.contents = bitmap.cgImage?.cropping(
                to: CGRect(x: 0, y: 0, width: kept, height: bitmap.pixelsHigh))
            picture.contentsGravity = .resize
            picture.contentsCenter = CGRect(x: 1 - 1 / CGFloat(kept), y: 0, width: 1 / CGFloat(kept), height: 1)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        layer?.cornerRadius = min(bounds.height / 2, Self.maximumRadius)
        let top = bounds.height - sheet.frame.height - topInset
        switch anchor {
        case .fill: sheet.frame = bounds
        case .leading(let inset): sheet.setFrameOrigin(NSPoint(x: inset, y: top))
        case .center: sheet.setFrameOrigin(NSPoint(x: (bounds.width - sheet.frame.width) / 2, y: top))
        }
        picture.frame = sheet.bounds
    }

    func fade(over view: NSView, in frame: NSRect) {
        self.frame = frame
        view.addSubview(self)
        layoutSubtreeIfNeeded()
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated { self?.removeFromSuperview() }
        }
        layer?.fade(from: 1, to: 0)
        CATransaction.commit()
    }

    private static func materials(in view: NSView) -> [NSVisualEffectView] {
        view.subviews.flatMap { ($0 as? NSVisualEffectView).map { [$0] } ?? materials(in: $0) }
    }
}

extension CALayer {
    @MainActor
    func fade(from start: Float, to end: Float) {
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = start
        animation.duration = WidgetFadeIn.duration
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        opacity = end
        add(animation, forKey: "widget.fade")
    }
}

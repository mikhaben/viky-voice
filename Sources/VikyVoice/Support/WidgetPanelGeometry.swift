import AppKit

enum WidgetPanelGeometry {
    struct Outsets: Equatable {
        var top: CGFloat = 0
        var bottom: CGFloat = 0
        var side: CGFloat = 0

        var size: CGSize { CGSize(width: side * 2, height: top + bottom) }

        func covering(_ other: Outsets) -> Outsets {
            Outsets(top: max(top, other.top), bottom: max(bottom, other.bottom), side: max(side, other.side))
        }
    }

    static let badgeOverhang: CGFloat = 4
    static let routeTagHeight: CGFloat = 22
    static let routeTagGap: CGFloat = 6
    static let screenMargin: CGFloat = 16
    private static let gripInset: CGFloat = 4

    static func outsets(surfaceWidth: CGFloat, hasBadge: Bool, routeTagWidth: CGFloat?) -> Outsets {
        let badge = hasBadge ? badgeOverhang : 0
        guard let routeTagWidth else { return Outsets(top: badge, side: badge) }
        return Outsets(
            top: routeTagHeight + routeTagGap,
            side: max(badge, ((routeTagWidth - surfaceWidth) / 2).rounded(.up)))
    }

    static func surfaceFrame(base: NSRect, size: CGSize, outsets: Outsets, visible: NSRect?) -> NSRect {
        let surface = NSRect(
            x: base.midX - size.width / 2, y: base.maxY - size.height, width: size.width, height: size.height)
        guard let visible else { return surface }
        return clamp(surface, with: outsets, to: visible)
    }

    static func recentre(_ frame: NSRect, size: CGSize) -> NSRect {
        NSRect(
            x: frame.midX - size.width / 2, y: frame.midY - size.height / 2, width: size.width, height: size.height)
    }

    static func reach(_ surface: NSRect, to point: NSPoint) -> NSRect {
        surface.offsetBy(
            dx: max(0, point.x + gripInset - surface.maxX) + min(0, point.x - gripInset - surface.minX),
            dy: max(0, point.y + gripInset - surface.maxY) + min(0, point.y - gripInset - surface.minY))
    }

    static func aligned(_ frame: NSRect) -> NSRect {
        let left = (frame.minX + 0.5).rounded(.down)
        let bottom = (frame.minY + 0.5).rounded(.down)
        return NSRect(
            x: left, y: bottom, width: (frame.maxX + 0.5).rounded(.down) - left,
            height: (frame.maxY + 0.5).rounded(.down) - bottom)
    }

    static func base(under surface: NSRect, size: CGSize, visible: NSRect?) -> NSRect {
        let base = NSRect(
            x: surface.midX - size.width / 2, y: surface.maxY - size.height, width: size.width, height: size.height)
        return visible.map { clamp(base, to: $0) } ?? base
    }

    static func expand(_ surface: NSRect, by outsets: Outsets) -> NSRect {
        NSRect(
            x: surface.minX - outsets.side, y: surface.minY - outsets.bottom,
            width: surface.width + outsets.size.width, height: surface.height + outsets.size.height)
    }

    static func contract(_ panel: NSRect, by outsets: Outsets) -> NSRect {
        NSRect(
            x: panel.minX + outsets.side, y: panel.minY + outsets.bottom,
            width: panel.width - outsets.size.width, height: panel.height - outsets.size.height)
    }

    static func clamp(_ surface: NSRect, with outsets: Outsets, to visible: NSRect) -> NSRect {
        contract(clamp(expand(surface, by: outsets), to: visible), by: outsets)
    }

    static func clamp(_ frame: NSRect, to visible: NSRect) -> NSRect {
        var frame = frame
        frame.origin.x = max(min(frame.minX, visible.maxX - frame.width), visible.minX)
        frame.origin.y = min(max(frame.minY, visible.minY), visible.maxY - frame.height)
        return frame
    }

    static func visibleFrame(for frame: NSRect, screens: [NSRect]) -> NSRect? {
        screens.filter { $0.intersects(frame) }.max {
            let first = $0.intersection(frame)
            let second = $1.intersection(frame)
            return first.width * first.height < second.width * second.height
        }
    }

    static func defaultBase(size: CGSize, visible: NSRect) -> NSRect {
        NSRect(
            x: visible.maxX - size.width - screenMargin, y: visible.maxY - size.height - screenMargin,
            width: size.width, height: size.height)
    }
}

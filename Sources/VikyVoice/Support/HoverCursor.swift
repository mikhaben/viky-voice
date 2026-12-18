import AppKit
import SwiftUI

// MARK: - Cursor inside a non-activating panel

// The floating widget is a nonactivating `NSPanel` that never becomes key while another app is
// frontmost, so SwiftUI's `.pointerStyle`/`.onHover` cursor and AppKit's `resetCursorRects`/
// `cursorUpdate` (all key-window-only) never fire inside it — that's why the main window's
// `pointerOnHover` (native `.pointerStyle`) can't drive the widget's cursor. `HoverCursor` drives it
// from an `.activeAlways` `NSTrackingArea` instead, serialized through `CursorArbiter`. Ported from
// Hivemind, which solved the same nonactivating-panel cursor problem.

// WindowServer silently drops `NSCursor.set()` from an app that isn't active — fatal for a widget the
// user hovers while their editor stays frontmost: every `CursorArbiter` assertion would be discarded
// (event DELIVERY is fine — `.activeAlways` tracking still fires — only the cursor WRITES are dropped).
// The private-but-stable CGS connection property "SetsCursorInBackground" (shipped by AltTab / Rectangle
// / DockDoor for years for exactly this) opts our connection out. Symbols are resolved via `dlsym`, so a
// future macOS removing them degrades to active-app-only cursors — one stderr line, no crash, no
// link-time dependency on private frameworks.
@MainActor enum BackgroundCursor {
    static func enable() {
        typealias CGSMainConnectionID = @convention(c) () -> Int32
        typealias CGSSetConnectionProperty = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32
        guard let handle = dlopen(nil, RTLD_LAZY),
            let mainID = dlsym(handle, "CGSMainConnectionID"),
            let setProperty = dlsym(handle, "CGSSetConnectionProperty")
        else {
            FileHandle.standardError.write(
                Data("Viky-voice: CGS SetsCursorInBackground unavailable — cursor limited to active app\n".utf8))
            return
        }
        let cid = unsafeBitCast(mainID, to: CGSMainConnectionID.self)()
        _ = unsafeBitCast(setProperty, to: CGSSetConnectionProperty.self)(
            cid, cid, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
    }
}

// Overlapping hover regions resolve by priority (higher wins). The widget's base surface asserts the
// arrow; a button on top of it asserts the pointing hand.
enum HoverPriority {
    static let base = 0  // the whole widget surface
    static let control = 1  // a button
}

// The single owner of the on-screen cursor for every hover-tracked region. Regions report themselves on
// every enter AND every moved event — the re-assertion that beats the frontmost app's own cursor writes
// (a single set-on-enter loses the race from a background app) — and remove themselves on exit. But exit
// events are advisory, never load-bearing: an `.activeAlways` area fires geometrically even under an
// occluding window, and a torn-down panel can pull a view without an exit. So every pass re-validates each
// (weakly-held) region against reality — still in a window, pointer inside its visible rect in screen
// coordinates, and that window the one actually under the pointer per `NSWindow.windowNumber(at:)` (which
// sees other apps' windows, so occlusion disqualifies) — pruning failures via `hoverPruned`. The
// highest-priority survivor's cursor is set; when none survive the arrow is restored ONCE, only if the
// arbiter was the last setter, then it goes quiet instead of fighting other apps' cursor writes.
@MainActor final class CursorArbiter {
    static let shared = CursorArbiter()

    private struct Region {
        weak var view: HoverCursor.TrackingView?
        let priority: Int
        let cursor: NSCursor
    }
    private var regions: [ObjectIdentifier: Region] = [:]
    private var lastAsserted: NSCursor?  // non-nil while the arbiter owns the on-screen cursor

    // Register/refresh a region and run an assertion pass. Returns whether the region survived validation,
    // so the caller derives its hover state from the same pass instead of trusting the raw event.
    fileprivate func hover(_ view: HoverCursor.TrackingView, cursor: NSCursor, priority: Int) -> Bool {
        let key = ObjectIdentifier(view)
        regions[key] = Region(view: view, priority: priority, cursor: cursor)
        assertWinner()
        return regions[key] != nil
    }
    fileprivate func leave(_ view: HoverCursor.TrackingView) {
        guard regions.removeValue(forKey: ObjectIdentifier(view)) != nil else { return }
        assertWinner()
    }

    private func assertWinner() {
        var winner: Region?
        for (key, region) in regions {
            guard let view = region.view, Self.pointerIsOver(view) else {
                regions.removeValue(forKey: key)
                region.view?.hoverPruned()
                continue
            }
            if region.priority > (winner?.priority ?? .min) { winner = region }
        }
        if let winner {
            // Re-assert even when unchanged — from a non-frontmost app a single set() loses the race
            // against the frontmost app's own cursor writes. Safe: a winner exists only while the pointer
            // is verifiably over our own window. Never push/pop — a dropped exit would imbalance the stack.
            winner.cursor.set()
            lastAsserted = winner.cursor
        } else if lastAsserted != nil {
            lastAsserted = nil
            NSCursor.arrow.set()  // restore once as the last setter, then go quiet
        }
    }

    // The live test that replaces trust in exit events: the pointer must sit inside the view's visible
    // rect (screen coords), and the view's window must be the window actually under the pointer.
    private static func pointerIsOver(_ view: NSView) -> Bool {
        guard let window = view.window else { return false }
        let mouse = NSEvent.mouseLocation
        guard NSWindow.windowNumber(at: mouse, belowWindowWithWindowNumber: 0) == window.windowNumber
        else { return false }
        let rect = window.convertToScreen(view.convert(view.visibleRect, to: nil))
        return NSMouseInRect(mouse, rect, false)
    }
}

extension View {
    // Pointing-hand cursor on hover that holds even while Viky Voice is NOT the frontmost app — for
    // controls inside the nonactivating widget panel. Key windows (main window, settings) use
    // `pointerOnHover` instead: SwiftUI manages their cursor natively and an AppKit area would lose to it.
    func panelPointerOnHover(priority: Int = HoverPriority.control, onHover: ((Bool) -> Void)? = nil) -> some View {
        overlay(HoverCursor(cursor: .pointingHand, priority: priority, onHover: onHover).allowsHitTesting(false))
    }

    // Re-asserts the arrow over the whole widget surface so a background app's cursor (e.g. an editor's
    // I-beam, whose tracking fires under our occluding panel) can't bleed through; buttons overlay this
    // at a higher priority to win the pointing hand.
    func panelBaseCursor() -> some View {
        overlay(HoverCursor(cursor: .arrow, priority: HoverPriority.base).allowsHitTesting(false))
    }
}

// An overlaid AppKit tracking view that drives the cursor (via `CursorArbiter`) while the pointer is
// inside it. A single set-on-enter is not enough from a background app — the frontmost app's own cursor
// machinery races us as the pointer crosses in and usually lands last, leaving the wrong cursor with no
// further event to recover on. Re-asserting on every `.mouseMoved` while inside wins that race: our panel
// occludes the app beneath, so once inside we get every moved event. Clicks pass straight through
// (`hitTest` → nil, plus SwiftUI hit-testing disabled at the call site) so the overlay only affects the
// cursor, never the control beneath it.
struct HoverCursor: NSViewRepresentable {
    let cursor: NSCursor
    var priority: Int = HoverPriority.control
    var onHover: ((Bool) -> Void)? = nil

    func makeNSView(context: Context) -> NSView {
        TrackingView(cursor: cursor, priority: priority, onHover: onHover)
    }
    func updateNSView(_ nsView: NSView, context: Context) {
        guard let v = nsView as? TrackingView else { return }
        v.onHover = onHover
        v.cursor = cursor
    }

    fileprivate final class TrackingView: NSView {
        // Re-assert on change mid-hover. Guarded on identity (the `NSCursor` class properties are
        // singletons) so the every-update `updateNSView` assignment doesn't run a redundant pass.
        var cursor: NSCursor {
            didSet { if inside, cursor !== oldValue { report() } }
        }
        let priority: Int
        var onHover: ((Bool) -> Void)?
        private var inside = false

        init(cursor: NSCursor, priority: Int, onHover: ((Bool) -> Void)?) {
            self.cursor = cursor
            self.priority = priority
            self.onHover = onHover
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { fatalError("not from a nib") }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(
                NSTrackingArea(
                    rect: .zero, options: [.activeAlways, .mouseEnteredAndExited, .mouseMoved, .inVisibleRect],
                    owner: self))
        }
        override func mouseEntered(with event: NSEvent) { report() }
        // Win the race against the frontmost app's cursor writes by re-asserting on every moved event
        // while inside. Also our enter-recovery: a moved event with a dropped/coalesced entered still
        // registers the region.
        override func mouseMoved(with event: NSEvent) { report() }
        override func mouseExited(with event: NSEvent) { unreport() }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }  // cursor only — pass clicks through
        // A panel rebuild can pull the view mid-hover without an exit event; withdraw from the arbiter so
        // this region can't hold the cursor forever — but only when the pointer is actually inside, so a
        // torn-down sibling (the widget rebuilds on state changes) doesn't fire a spurious onHover(false).
        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if newWindow == nil, inside { unreport() }
        }

        private func report() {
            // Hover state derives from the arbiter's validation pass, not the raw event: an `.activeAlways`
            // area fires geometrically even under an occluding window, so an enter proves nothing.
            let valid = CursorArbiter.shared.hover(self, cursor: cursor, priority: priority)
            if valid != inside {
                inside = valid
                onHover?(valid)
            }
        }
        private func unreport() {
            guard inside else { return }
            inside = false
            onHover?(false)
            CursorArbiter.shared.leave(self)
        }
        // The arbiter pruned this region (stale after a swallowed exit, occluded, or torn down): drop the
        // hover state without re-entering the arbiter — the region is already removed.
        func hoverPruned() {
            guard inside else { return }
            inside = false
            onHover?(false)
        }
    }
}

import AppKit
import SwiftUI

// Ported from mac-utils' GlassKit (both are the author's own apps): the frosted-glass chrome, the
// draggable header, the reusable setting components (cards / rows / toggle / popup / buttons)
// and the one adaptive `cs*` palette that lets the glass read on a light OR dark desktop. Self-contained
// (AppKit + SwiftUI only) — mac-utils' own GlassKit has no dependency on its app-specific modules either.
// `GlassTextField` at the bottom is new: mac-utils' panes never take free text, so the source design
// system has no bespoke text field — this fills that one gap for viky-voice's model/API-key fields.

// MARK: - Chrome

extension View {
    // The frosted-glass card: vibrancy + an adaptive density tint (the legibility floor), rounded clip,
    // adaptive hairline border and an inset specular top highlight. The tint sits OVER the vibrancy and
    // UNDER the content, so text keeps contrast whether the desktop behind is pure white or pure black.
    // `tintGradient`/`borderColor` recolor the existing glass in place (used only by the floating
    // widget's `.speaking` state); both default to `nil`, leaving every other caller's chrome
    // byte-for-byte unchanged. The tint sits OVER the vibrancy and UNDER the content, exactly like the
    // legibility `glassTint`.
    // `radiusForSize` lets the corner follow the view's own live bounds — the floating widget
    // passes it so a mid-resize animation frame draws the corner for the size the glass currently
    // has instead of the settled size's. `nil` (every other caller) keeps the constant radius.
    func glassChrome(
        radius: CGFloat = 15, tintGradient: LinearGradient? = nil, borderColor: Color? = nil,
        borderLineWidth: CGFloat = 2, radiusForSize: (@Sendable (CGSize) -> CGFloat)? = nil
    ) -> some View {
        let shape = GlassChromeShape(fixed: radius, live: radiusForSize)
        return
            self
            .background {
                // The vibrancy mask keeps the CONSTANT radius: its `capInsets` image stretches
                // fine, but swapping it per animation frame would fire `invalidateShadow()` per
                // frame (see `updateNSView`) — and the clip below is an intersection, so it alone
                // defines the silhouette whenever the live radius exceeds the material's.
                VisualEffectBackground(radius: radius)
                    .overlay(Color.glassTint)
                    .overlay { tintGradient }  // nil → nothing drawn
            }
            .overlay {
                // Inner border: the clip trims the outer half, so the visible rim is half the width.
                shape.stroke(borderColor ?? Color.csBorder, lineWidth: borderLineWidth)
            }
            .overlay(alignment: .top) {
                // Inset specular top highlight, fading from the top edge to the vertical center.
                shape.stroke(
                    LinearGradient(
                        colors: [Color.white.opacity(0.14), .clear], startPoint: .top, endPoint: .bottom),
                    lineWidth: 2
                )
                .mask(LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .center))
            }
            .clipShape(shape)
    }
}

/// `glassChrome`'s rounded rect. `live` derives the corner from the rect the shape is drawn in,
/// so glass whose window is animating between sizes rounds the corner it currently has.
struct GlassChromeShape: Shape {
    let fixed: CGFloat
    let live: (@Sendable (CGSize) -> CGFloat)?  // @Sendable: Shape is Sendable, paths build off-main

    func path(in rect: CGRect) -> Path {
        RoundedRectangle(cornerRadius: live?(rect.size) ?? fixed, style: .continuous).path(in: rect)
    }
}

extension View {
    /// The solid modal-sheet surface — one glass per screen: vibrancy marks the window layer, so a
    /// sheet above it is an opaque elevated panel (never a second `glassChrome`), with a hairline
    /// border. The sheet window's own shadow, computed from this drawn silhouette, does the layer
    /// separation.
    func sheetChrome() -> some View {
        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
        return
            self
            .background(shape.fill(Color.csSheet))
            .clipShape(shape)
            .overlay { shape.strokeBorder(Color.csBorder, lineWidth: 1) }
    }
}

// Glass behind the SwiftUI content. Inherits its effective appearance from the window (no hard-pinned
// .darkAqua), so the system light/dark setting decides light vs dark glass. Rounded via the effect view's
// own `maskImage` (not a layer cornerRadius) so the vibrancy clips cleanly and the shadow conforms.
struct VisualEffectBackground: NSViewRepresentable {
    var radius: CGFloat

    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        v.state = .active
        v.maskImage = Self.cornerMask(radius: radius)
        return v
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.maskImage = Self.cornerMask(radius: radius)
        nsView.window?.invalidateShadow()  // the drop shadow follows the mask
    }

    // A resizable mask with equal corner radii; capInsets keep the corners fixed while the 1px middle
    // stretches to the window's actual size.
    private static func cornerMask(radius r: CGFloat) -> NSImage {
        let side = max(r, 0.5)
        let img = NSImage(size: NSSize(width: side * 2 + 1, height: side * 2 + 1), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill()
            return true
        }
        img.capInsets = NSEdgeInsets(top: r, left: side, bottom: r, right: side)
        img.resizingMode = .stretch
        return img
    }
}

// MARK: - Header

// The header bar: a non-hit-testable title (so the whole strip drags the window) + a Spacer that justifies
// the trailing buttons right. The strip IS the window's drag handle (behind everything); the buttons sit on
// top so they stay clickable. The rest of the window is not draggable.
struct GlassHeader<Accessory: View, Trailing: View>: View {
    let title: String
    @ViewBuilder let accessory: () -> Accessory
    @ViewBuilder let trailing: () -> Trailing

    /// `accessory` renders immediately after the title — e.g. the missing-permissions alert badge.
    init(
        title: String, @ViewBuilder accessory: @escaping () -> Accessory,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.title = title
        self.accessory = accessory
        self.trailing = trailing
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .tracking(0.1)
                    .foregroundStyle(Color.csTitle)
                    .allowsHitTesting(false)
                    .padding(.leading, 14)
                accessory()
                    .padding(.leading, 6)
                Spacer(minLength: 0)
                HStack(spacing: 5) { trailing() }
                    .padding(.trailing, 14)
            }
            .frame(height: 40)
            .background(WindowDragHandle())  // whole header strip drags; buttons on top stay clickable
            GlassDivider()
        }
    }
}

// MARK: - Atoms

// Ghost icon button: subtle adaptive hover highlight, `hoverTint` recolors the glyph (+ a matching backdrop)
// while hovering.
struct GhostIconButton: View {
    let systemName: String
    /// Fixed glyph color that wins in both hover states — for transient status glyphs (e.g. the
    /// copy button's green confirmation checkmark) that hover must not recolor.
    var tint: Color? = nil
    var hoverTint: Color? = nil
    let action: () -> Void
    @State private var hovering = false

    private var foreground: Color { tint ?? (hovering ? (hoverTint ?? Color.csTitle) : Color.csLabel) }
    private var fill: Color { hovering ? (hoverTint?.opacity(0.15) ?? Color.csControlHover) : .clear }

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(foreground)
                .frame(width: 22, height: 22)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(fill))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerOnHover { hovering = $0 }
        .animation(.easeInOut(duration: 0.12), value: hovering)
    }
}

// Owns the click-to-flash-confirm timing shared by every copy affordance: a click bumps an
// internal counter, `content` builds the button(s) from the current `(isConfirming, trigger)`
// state, and the confirmation reverts a second later unless another `trigger()` call (keyed on
// the counter) restarts the timer.
struct CopyConfirmingButton<Content: View>: View {
    @ViewBuilder var content: (_ isConfirming: Bool, _ trigger: @escaping () -> Void) -> Content
    @State private var clickCount = 0

    var body: some View {
        content(clickCount > 0) { clickCount += 1 }
            .task(id: clickCount) {
                guard clickCount > 0 else { return }
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                clickCount = 0
            }
    }
}

/// A standard selectable radio used by model and voice lists.
struct SelectionRadio: View {
    let isSelected: Bool
    let isEnabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                .font(.system(size: 15))
                .foregroundStyle(isSelected ? Color.csAccent : Color.csLabel)
        }
        .buttonStyle(.plain)
        .pointerOnHover()
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.35)
    }
}

/// A copy button with the shared one-second confirmation flash.
struct CopyIconButton: View {
    let systemName: String
    let action: () -> Void

    var body: some View {
        CopyConfirmingButton { isConfirming, trigger in
            GhostIconButton(
                systemName: isConfirming ? "checkmark" : systemName,
                tint: isConfirming ? .csOk : nil
            ) {
                action()
                trigger()
            }
        }
    }
}

// The 1px adaptive divider used between the header and content and between setting rows.
struct GlassDivider: View {
    var body: some View { Rectangle().fill(Color.csDivider).frame(height: 1) }
}

// MARK: - Window drag handle

// A bare AppKit view that starts a window drag on mouse-down, used as the background of `GlassHeader`'s
// title strip so the window is draggable ONLY by its header (not by content rows or cards).
struct WindowDragHandle: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class DragView: NSView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }
}

extension View {
    func pointerOnHover(onHover: ((Bool) -> Void)? = nil) -> some View {
        modifier(GlassPointer(onHover: onHover))
    }

    func glassHoverHighlight(cornerRadius: CGFloat, fill: Color = .csControlHover) -> some View {
        modifier(GlassHoverHighlight(cornerRadius: cornerRadius, fill: fill))
    }
}

private struct GlassPointer: ViewModifier {
    let onHover: ((Bool) -> Void)?
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    func body(content: Content) -> some View {
        let target = content.pointerStyle(isEnabled ? .link : nil)
        if let onHover {
            target
                .onHover { hovering = $0 }
                .onChange(of: isEnabled && hovering) { _, highlighted in onHover(highlighted) }
                .onDisappear {
                    if isEnabled && hovering { onHover(false) }
                    hovering = false
                }
        } else {
            target
        }
    }
}

private struct GlassHoverHighlight: ViewModifier {
    let cornerRadius: CGFloat
    let fill: Color
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(hovering ? fill : .clear)
            }
            .contentShape(Rectangle())
            .pointerOnHover { hovering = $0 }
    }
}

// MARK: - Provider key probe

extension View {
    /// Reads whether the Keychain has a key for `account` into `missing`, once per appearance and
    /// on every `account` change — not in `body`: `Keychain.get` is synchronous SecItem IPC, and
    /// `body` re-evaluates far more often than the stored key can change. The read isn't live: a key
    /// added elsewhere while the view is on screen won't re-probe until `account` changes.
    func providerKeyProbe(
        account: String?, missing: Binding<Bool>, backend: (any KeychainBackend)? = nil
    ) -> some View {
        task(id: account) {
            if let backend {
                missing.wrappedValue = Keychain.$backend.withValue(backend) {
                    account.map { Keychain.get(account: $0).isEmpty } ?? false
                }
            } else {
                missing.wrappedValue = account.map { Keychain.get(account: $0).isEmpty } ?? false
            }
        }
    }
}

// MARK: - Library view mode

/// Per-pane list/grid display mode for the Library panes (Recordings/Transformations/Snippets),
/// persisted via `SettingsKeys`/`SettingsDefaults`.
enum LibraryViewMode: String, CaseIterable, Identifiable, Hashable {
    case list, grid
    var id: Self { self }
    var icon: String {
        switch self {
        case .list: "list.bullet"
        case .grid: "square.grid.2x2"
        }
    }
}

/// The small segmented list/grid icon switcher for a Library pane's toolbar. 24 pt tall to match
/// `GlassButton`'s fixed chip height, so toolbar neighbors align regardless of text vs glyph
/// content. The active segment stays neutral — bright glyph on a subtle fill, no accent: a view
/// toggle isn't important enough to spend the violet on. Its fill spans the segment's whole half
/// flush to the chip border (no inset seam), clipped by the chip's radius.
struct ViewModeSwitcher: View {
    @Binding var mode: LibraryViewMode

    var body: some View {
        HStack(spacing: 0) {
            ForEach(LibraryViewMode.allCases) { option in
                let selected = option == mode
                Button {
                    mode = option
                } label: {
                    Image(systemName: option.icon)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(selected ? Color.csTitle : Color.csLabel)
                        .frame(width: 28, height: 24)
                        .glassHoverHighlight(cornerRadius: 0, fill: .csSidebarSel)
                        .background(selected ? Color.csControlHover : .clear)
                }
                .buttonStyle(.plain)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .chipBackground()
    }
}

// MARK: - Grouped cards

/// Central vertical rhythm + label sizing for every settings pane, so all screens match.
enum SettingsMetrics {
    static let sectionGap: CGFloat = 20  // between independent top-level sections in a pane
    static let contentGap: CGFloat = 10  // within one logical section: caption→card, hint→editor, card→footnote
    static let labelHintGap: CGFloat = 6  // an eyebrow label → its tightly-related hint
    static let eyebrowFontSize: CGFloat = 10  // group-label size (was 9)
}

// The small uppercase label above a grouped card, a sidebar section, or a free-text editor.
struct EyebrowCaption: View {
    let text: String
    var body: some View {
        Text(text.uppercased())
            .font(.system(size: SettingsMetrics.eyebrowFontSize, weight: .semibold))
            .tracking(0.5)
            .foregroundStyle(Color.csFaint)
    }
}

// A quiet wrapping caption — 11 pt `csFaint`, `fixedSize` vertical so it grows instead of
// truncating — for a hint below a control or list.
struct Footnote: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(Color.csFaint)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// An uppercase caption above a clipped, bordered glass card; rows go inside, separated by `GlassDivider`.
struct SettingsGroup<Content: View>: View {
    let caption: String
    @ViewBuilder var content: () -> Content

    init(_ caption: String, @ViewBuilder content: @escaping () -> Content) {
        self.caption = caption
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsMetrics.contentGap) {
            EyebrowCaption(text: caption)
            VStack(spacing: 0) { content() }
                .background(Color.csCard)
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(Color.csBorder, lineWidth: 1)
                }
        }
    }
}

// The red alert triangle + a `csFaint` caption, for a subtitle or hint that needs the user's
// attention. Only the icon carries the urgency; the text keeps its normal styling.
struct AlertHint: View {
    let text: String
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(Color.csRed)
            Text(text)
                .font(.system(size: 10.5))
                .foregroundStyle(Color.csFaint)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// One setting row: a label (+ optional subtitle) on the left, its control on the right.
struct SettingsRow<Control: View>: View {
    let label: String
    var subtitle: String?
    /// Renders the red alert triangle (same glyph as the window header's permissions badge)
    /// before the subtitle — for rows that need the user's attention. Subtitle text keeps
    /// its normal styling; only the icon carries the urgency.
    var alert: Bool = false
    @ViewBuilder var control: () -> Control

    init(
        _ label: String, subtitle: String? = nil, alert: Bool = false,
        @ViewBuilder control: @escaping () -> Control
    ) {
        self.label = label
        self.subtitle = subtitle
        self.alert = alert
        self.control = control
    }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Color.csTitle)
                if let subtitle {
                    if alert {
                        AlertHint(text: subtitle)
                    } else {
                        Text(subtitle)
                            .font(.system(size: 10.5))
                            .foregroundStyle(Color.csFaint)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Spacer(minLength: 8)
            control()
                .accessibilityLabel(label)
        }
        .padding(.vertical, 11)
        .padding(.horizontal, 14)
    }
}

// MARK: - Controls

// The rounded, filled-and-bordered "chip" background shared by text fields, popups, buttons, and
// the shortcut recorder.
extension View {
    func chipBackground(fill: Color = .csWell, border: Color = .csBorder, radius: CGFloat = 7) -> some View {
        self
            .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(fill))
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(border, lineWidth: 1)
            }
    }

    // The filled, bordered card behind a free-text editor — a `SettingsGroup` card's look without
    // the caption or clipped rows.
    func cardBackground(radius: CGFloat = 11) -> some View {
        self
            .background(Color.csCard)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Color.csBorder, lineWidth: 1)
            }
    }
}

// A native macOS switch. No `.tint` override, so the on-state uses the user's chosen system accent color.
struct SettingsToggle: View {
    @Binding var isOn: Bool
    var body: some View {
        Toggle("", isOn: $isOn)
            .labelsHidden()
            .toggleStyle(.switch)
            .tint(Color.csVoice)  // the violet highlight, not the system accent
            .pointerOnHover()
    }
}

// A borderless text field styled like `PopupControl`'s chip: csWell fill, csBorder stroke, trailing-aligned
// (control sits at a `SettingsRow`'s trailing edge). `isSecure` fields get a trailing eye toggle that swaps
// SecureField ↔ TextField — SwiftUI treats those as different view identities, so the swap drops focus; the
// toggle re-requests it on the field that appears, which is the best a SecureField/TextField swap can do.
// `leadingIcon` switches the field to a left-aligned search-bar shape (glyph before the text, no trailing
// chip) for header search fields — existing settings-row call sites never set it, so they're unaffected.
struct GlassTextField: View {
    let placeholder: String
    @Binding var text: String
    var isSecure: Bool = false
    var leadingIcon: String? = nil
    var width: CGFloat? = nil
    /// Shows a trailing "clear" button while the field is non-empty. Opt-in — used for API keys,
    /// where wiping the stored value is a common action.
    var clearable: Bool = false
    /// Fired when the field gains/loses key focus — lets a caller commit an edit on blur instead of
    /// on every keystroke (API keys would otherwise write the Keychain per character).
    var onFocusChange: ((Bool) -> Void)? = nil
    /// Fired after the clear button blanks the binding, so a caller can commit the new value.
    var onCommit: (() -> Void)? = nil
    @State private var isRevealed = false
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 4) {
            HStack(spacing: 6) {
                if let leadingIcon {
                    Image(systemName: leadingIcon)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Color.csFaint)
                }
                Group {
                    if isSecure && !isRevealed {
                        SecureField(placeholder, text: $text)
                    } else {
                        TextField(placeholder, text: $text)
                    }
                }
                .textFieldStyle(.plain)
                .multilineTextAlignment(leadingIcon == nil ? .trailing : .leading)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Color.csTitle)
                .focused($isFocused)
                .onChange(of: isFocused) { _, focused in onFocusChange?(focused) }
            }
            .padding(.horizontal, 9)
            // Same chip-level 24 pt as `GlassButton` — toolbar neighbors must align exactly.
            .frame(width: width ?? (isSecure ? 168 : 200), height: 24)
            .chipBackground()

            if isSecure {
                GhostIconButton(systemName: isRevealed ? "eye.slash" : "eye") {
                    let wasFocused = isFocused
                    isRevealed.toggle()
                    if wasFocused { isFocused = true }
                }
                .help(isRevealed ? "Hide key" : "Show key")
            }
            if clearable && !text.isEmpty {
                GhostIconButton(systemName: "xmark", hoverTint: .csRed) {
                    text = ""
                    onCommit?()
                }
                .help("Clear")
            }
        }
    }
}

/// The chevron and count that expand a row's children in place.
struct CountDisclosureButton: View {
    let title: String
    let subject: String
    @Binding var isExpanded: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    var body: some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { isExpanded.toggle() }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .semibold))
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                Text(title)
                    .font(.system(size: 10.5).monospacedDigit())
            }
            .foregroundStyle(hovering ? Color.csTitle : Color.csLabel)
            .fixedSize()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerOnHover { hovering = $0 }
        .help(isExpanded ? "Hide \(subject)" : "Show \(subject)")
        .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
    }
}

// A chip that opens a popover list. A popover (not a SwiftUI `Menu`) so the chip's layout is fully ours:
// the selected value, then a trailing chevron — no native disclosure indicator sneaking in before it.
struct PopupControl<Value: Hashable>: View {
    let options: [(String, Value)]
    @Binding var selection: Value
    @State private var open = false

    private var currentLabel: String {
        options.first { $0.1 == selection }?.0 ?? options.first?.0 ?? ""
    }

    var body: some View {
        Button {
            open.toggle()
        } label: {
            HStack(spacing: 5) {
                Text(currentLabel)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color.csTitle)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(Color.csAccent)
            }
            .padding(.horizontal, 9)
            // Same chip-level 24 pt as `GlassButton` — popup chips sit beside buttons in rows.
            .frame(height: 24)
            .glassHoverHighlight(cornerRadius: 7)
            .chipBackground()
        }
        .buttonStyle(.plain)
        .popover(isPresented: $open, arrowEdge: .bottom) {
            // ViewThatFits picks the plain list while it fits under the 320pt cap, so the popover
            // sizes to the rows exactly — no empty tail and no scroller for a handful of options —
            // and only falls back to the scrolling list once the options actually overflow.
            let list = VStack(alignment: .leading, spacing: 1) {
                ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                    optionRow(option.0, option.1)
                }
            }
            .padding(6)

            ViewThatFits(in: .vertical) {
                list
                ScrollView { list }
            }
            .frame(minWidth: 150, maxHeight: 320)
        }
    }

    private func optionRow(_ label: String, _ value: Value) -> some View {
        let selected = value == selection
        return Button {
            selection = value
            open = false
        } label: {
            HStack(spacing: 10) {
                Text(label).font(.system(size: 12)).foregroundStyle(Color.csTitle)
                Spacer(minLength: 12)
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.csAccent)
                    .opacity(selected ? 1 : 0)
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassHoverHighlight(cornerRadius: 6)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(selected ? Color.csWell : Color.clear)
            )
        }
        .buttonStyle(.plain)
    }
}

/// The paired bindings behind a "Custom…" popup — a model/voice picker with a free-text escape
/// hatch — folding the one subtle mapping every such picker repeats: the popup shows `sentinel`
/// while the value is custom, and a text field backs the real id. `isCustom` is the call site's own
/// custom test (a value outside the catalog, an exact sentinel match, or — ElevenLabs — an empty
/// fetched-voice list). `storage` is `.shared` when the custom id lives in the picker's own value
/// (cleared when entering custom so the field starts empty), or `.separate(customText)` when the
/// custom id has its own binding (then the value parks on the sentinel while custom).
struct CustomSentinelPicker {
    enum Storage {
        /// The custom id shares the picker's `value` — a value outside the options IS the custom id.
        case shared
        /// The custom id lives in its own binding; `value` holds the sentinel while custom.
        case separate(Binding<String>)
    }

    /// Bind the `PopupControl` to this — it maps the stored value to the "Custom…" sentinel.
    let popup: Binding<String>
    /// Bind the free-text `GlassTextField` (shown while `isCustom`) to this.
    let field: Binding<String>

    init(value: Binding<String>, isCustom: Bool, sentinel: String, storage: Storage) {
        popup = Binding(
            get: { isCustom ? sentinel : value.wrappedValue },
            set: { newValue in
                if newValue == sentinel {
                    switch storage {
                    case .shared:
                        if !isCustom { value.wrappedValue = "" }  // enter custom mode: clear for the text field
                    case .separate:
                        value.wrappedValue = sentinel
                    }
                } else {
                    value.wrappedValue = newValue
                }
            })
        switch storage {
        case .shared:
            field = value
        case .separate(let customText):
            // Typing an id commits to custom mode so the resolver actually sends it (it only reads
            // the separate custom binding when the value is the sentinel).
            field = Binding(
                get: { customText.wrappedValue },
                set: { newValue in
                    customText.wrappedValue = newValue
                    if value.wrappedValue != sentinel { value.wrappedValue = sentinel }
                })
        }
    }
}

/// Brand imagery shared by the settings sidebar, About pane, and onboarding: the neon butterfly
/// on its black ground, bundled as an SPM resource so the bare `make run` binary shows it too
/// (`applicationIconImage` would fall back to the generic executable icon there). Views round
/// its corners themselves — the source art is square.
@MainActor
enum BrandAssets {
    /// Pre-baked @2x renditions (scripts/make-inapp-icons.sh): each is drawn 1:1 at device
    /// pixels inside its point frame — live GPU minification of one big bitmap aliases badly.
    /// 30 pt — the settings sidebar account card.
    static let sidebarIcon: NSImage = sizedIcon("icon-inapp-60")
    /// 58 pt — the About & License identity strip.
    static let aboutIcon: NSImage = sizedIcon("icon-inapp-116")

    /// SPM's generated `Bundle.module` resolves the resource bundle beside the executable — for a
    /// `.app` that is the bundle root, not the `Contents/Resources` where `build.sh` installs it
    /// (and where a bundle's resources have to live to stay inside the signature seal). Resolve it
    /// by hand from both layouts, and hand back nil rather than trapping the way `Bundle.module`
    /// does: a missing brand icon falls back to the app icon, it never takes the app down at launch.
    private static let resources: Bundle? = {
        let name = "VikyVoice_VikyVoice.bundle"  // <package>_<target>, as SPM names it
        // Installed .app: Contents/Resources. Bare `make run` binary: next to the executable.
        let roots = [Bundle.main.resourceURL, Bundle.main.bundleURL]
        return roots.lazy
            .compactMap { $0?.appendingPathComponent(name) }
            .compactMap(Bundle.init(url:))
            .first
    }()

    private static func sizedIcon(_ resource: String) -> NSImage {
        if let url = resources?.url(forResource: resource, withExtension: "png"),
            let image = NSImage(contentsOf: url)
        {
            return image
        }
        return NSApplication.shared.applicationIconImage
    }

    /// The butterfly silhouette SVG as a template image — SwiftUI call sites tint it via
    /// `.renderingMode(.template)` + `foregroundStyle`. Nil when the resource is missing.
    static let butterfly: NSImage? = {
        guard let url = resources?.url(forResource: "menubar-icon", withExtension: "svg"),
            let image = NSImage(contentsOf: url)
        else { return nil }
        image.isTemplate = true
        return image
    }()

    /// The menu-bar butterfly, tinted the voice violet. Deliberately NOT a template image — the
    /// status bar repaints template glyphs monochrome, which would erase the tint. The drawing
    /// handler runs per render, so the dynamic violet re-resolves with the menu bar's appearance.
    static let menuBarIcon: NSImage? = {
        guard let butterfly else { return nil }
        let height: CGFloat = 18
        let ratio = butterfly.size.height > 0 ? butterfly.size.width / butterfly.size.height : 1
        return NSImage(size: NSSize(width: height * ratio, height: height), flipped: false) { rect in
            butterfly.draw(in: rect)
            NSColor.csVoice.set()
            rect.fill(using: .sourceAtop)
            return true
        }
    }()
}

extension NSColor {
    /// The voice violet for AppKit call sites — the same appearance-adaptive values as
    /// `Color.csVoice` (which wraps this).
    static let csVoice = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.588, green: 0.427, blue: 1.0, alpha: 1)
            : NSColor(srgbRed: 0.416, green: 0.247, blue: 0.941, alpha: 1)
    }
}

/// The one "glow" call-to-action: the voice-violet fill with a soft violet halo. Reserved for a
/// surface's single primary action (onboarding Continue, the approval drawer's Approve, the
/// unlock/update CTA) — never two glows on screen at once.
struct GlowButton: View {
    let title: String
    var systemImage: String? = nil
    /// Fills the available width (side-by-side drawer buttons); intrinsic width otherwise.
    var expands = false
    /// The fill + halo color — the voice violet everywhere except an error card's fix action,
    /// which glows in the error red instead.
    var tint: Color = .csVoice
    let action: () -> Void
    @State private var hovering = false

    init(
        _ title: String, systemImage: String? = nil, expands: Bool = false, tint: Color = .csVoice,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.expands = expands
        self.tint = tint
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let systemImage {
                    Image(systemName: systemImage).font(.system(size: 11, weight: .semibold))
                }
                Text(title).font(.system(size: 11.5, weight: .semibold))
            }
            .foregroundStyle(.white)
            .frame(maxWidth: expands ? .infinity : nil)
            .padding(.vertical, 6)
            .padding(.horizontal, 14)
            .background {
                let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
                shape.fill(tint)
                    // Subtle top sheen — reads as the design study's violet gradient fill.
                    .overlay(
                        LinearGradient(
                            colors: [.white.opacity(0.16), .clear], startPoint: .top, endPoint: .bottom
                        )
                        .clipShape(shape)
                    )
                    .opacity(hovering ? 0.92 : 1)
            }
            .shadow(color: tint.opacity(0.5), radius: 7, x: 0, y: 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerOnHover { hovering = $0 }
    }
}

// A small bordered action chip. Dims itself when the environment disables it. `systemImage`, when
// set, renders a glyph before the title (e.g. a gear before "Settings").
struct GlassButton: View {
    let title: String
    var systemImage: String? = nil
    var foreground: Color = .csTitle
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    init(
        _ title: String, systemImage: String? = nil, foreground: Color = .csTitle,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.foreground = foreground
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let systemImage {
                    Image(systemName: systemImage).font(.system(size: 10.5, weight: .semibold))
                }
                if !title.isEmpty {
                    Text(title).font(.system(size: 11, weight: .medium))
                }
            }
            .foregroundStyle(foreground)
            .padding(.horizontal, 12)
            // Chip-level fixed height: every toolbar control (buttons, search field, popup chips,
            // the view-mode switcher) locks to the same 24 pt, independent of font metrics — a
            // content-derived height lands on fractions and renders a visible pixel taller.
            .frame(height: 24)
            .glassHoverHighlight(cornerRadius: 7)
            .chipBackground()
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.45)
    }
}

// MARK: - Adaptive palette

// Resolve a color per the view/window effective appearance (light vs dark glass), so the window reads
// cleanly on any desktop regardless of the system appearance.
private func csDyn(_ light: NSColor, _ dark: NSColor) -> Color {
    Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light })
}

private func nhex(_ v: Int, _ a: Double = 1) -> NSColor {
    NSColor(
        srgbRed: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255,
        blue: Double(v & 0xFF) / 255, alpha: a)
}
private func nwhite(_ a: Double) -> NSColor { NSColor(srgbRed: 1, green: 1, blue: 1, alpha: a) }
private func nblack(_ a: Double) -> NSColor { NSColor(srgbRed: 0, green: 0, blue: 0, alpha: a) }
private func rgb(_ r: Double, _ g: Double, _ b: Double) -> Color {
    Color(red: r / 255, green: g / 255, blue: b / 255)
}

extension Color {
    // Contrast-floor tint laid over the vibrancy inside `glassChrome` (light glass → white, dark → black).
    static let glassTint = csDyn(nwhite(0.55), nblack(0.48))

    // Text / labels — dark ink on light glass, light ink on dark glass.
    static let csTitle = csDyn(nhex(0x1A1A_1F), nhex(0xF2F2_F5))  // primary text
    static let csLabel = csDyn(nhex(0x6A6A_72), nhex(0xA6A6_B0))  // secondary labels, ghost glyphs
    static let csFaint = csDyn(nhex(0x9A9A_A2), nhex(0x7A7C_88))  // dimmest captions

    // Structure — borders, dividers, wells, cards, sidebar tiles. Subtle in both modes.
    static let csBorder = csDyn(nblack(0.08), nwhite(0.12))
    static let csDivider = csDyn(nblack(0.075), nwhite(0.08))
    static let csWell = csDyn(nblack(0.06), nwhite(0.08))  // control well
    static let csCard = csDyn(nwhite(0.45), nwhite(0.06))
    /// The opaque editor-sheet panel (`sheetChrome`) — solid, unlike the translucent wells/cards,
    /// because a modal surface must read as its own layer above the glass window.
    static let csSheet = csDyn(nhex(0xF2F1_F6), nhex(0x2321_28))
    static let csSidebar = csDyn(nblack(0.04), nwhite(0.03))
    static let csSidebarSel = csDyn(nblack(0.07), nwhite(0.10))
    static let csTile = csDyn(nblack(0.06), nwhite(0.07))
    static let csControlHover = csDyn(nblack(0.06), nwhite(0.12))

    // Monochrome accent (popup chevron, selected sidebar tile) + its on-accent glyph.
    static let csAccent = csDyn(nhex(0x1111_14), nhex(0xF2F2_F5))
    /// The voice-spectrum violet — the app's "live" accent (the recording violet), adaptive per
    /// appearance. `GlowButton` and the onboarding accents draw from it; AppKit sites use the
    /// underlying `NSColor.csVoice`.
    static let csVoice = Color(nsColor: .csVoice)
    static let csOnAccent = csDyn(nhex(0xFFFF_FF), nhex(0x1111_14))

    // Status dots + the destructive/Quit tint.
    static let csOk = rgb(91, 208, 140)  // #5BD08C granted
    static let csRed = rgb(235, 90, 82)  // #EB5A52 Quit / destructive
}

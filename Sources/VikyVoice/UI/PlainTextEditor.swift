import AppKit
import SwiftUI

struct PlainTextEditor: NSViewRepresentable {
    static let fontSize: CGFloat = 13

    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme

    @Binding var text: String
    var onFocusChange: ((Bool) -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, onFocusChange: onFocusChange)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        let textContainer = NSTextContainer(
            containerSize: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        )
        textContainer.widthTracksTextView = true
        layoutManager.addTextContainer(textContainer)
        storage.addLayoutManager(layoutManager)

        let textView = ThemedPlainTextView(frame: .zero, textContainer: textContainer)
        textView.delegate = context.coordinator
        textView.onFocusChange = { [weak coordinator = context.coordinator] focused in
            coordinator?.onFocusChange?(focused)
        }
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.textContainerInset = .zero
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        textView.string = text

        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.documentView = textView

        applyTheme(to: textView, scrollView: scrollView)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.text = $text
        context.coordinator.onFocusChange = onFocusChange
        guard let textView = scrollView.documentView as? NSTextView else { return }
        applyTheme(to: textView, scrollView: scrollView)
        guard textView.string != text else { return }
        textView.string = text
    }

    private func applyTheme(to textView: NSTextView, scrollView: NSScrollView) {
        let appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
        let font = theme.type.detail.nsFont
        let textColor = theme.nsColor(.title, for: appearance)
        let insertionColor = theme.nsColor(.accent, for: appearance)
        let selectionBackground = theme.nsColor(.accentFill, for: appearance).withAlphaComponent(
            colorScheme == .dark ? 0.35 : 0.22
        )

        scrollView.appearance = appearance
        if textView.font != font {
            textView.font = font
        }
        textView.textColor = textColor
        textView.insertionPointColor = insertionColor
        textView.selectedTextAttributes = [
            .backgroundColor: selectionBackground,
            .foregroundColor: textColor,
        ]
        var typing = textView.typingAttributes
        typing[.font] = font
        typing[.foregroundColor] = textColor
        textView.typingAttributes = typing
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        var onFocusChange: ((Bool) -> Void)?

        init(text: Binding<String>, onFocusChange: ((Bool) -> Void)?) {
            self.text = text
            self.onFocusChange = onFocusChange
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            text.wrappedValue = textView.string
        }
    }
}

private final class ThemedPlainTextView: NSTextView {
    var onFocusChange: ((Bool) -> Void)?

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onFocusChange?(true) }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { onFocusChange?(false) }
        return resigned
    }
}

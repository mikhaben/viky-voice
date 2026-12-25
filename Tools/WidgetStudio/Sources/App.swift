import AppKit
import SwiftUI

@main
enum Launcher {
    static func main() async {
        if let folder = StudioCheck.requestedFolder {
            await StudioCheck.run(savingTo: folder)
        } else {
            StudioApp.main()
        }
    }
}

struct StudioApp: App {
    static let windowID = "studio"

    @NSApplicationDelegateAdaptor(StudioDelegate.self) private var delegate

    var body: some Scene {
        Window("Viky Widget Studio", id: Self.windowID) {
            StudioView(model: delegate.model)
        }
        .defaultSize(width: 1280, height: 800)
        .windowToolbarStyle(.unified)
        .commands {
            CommandMenu("Widget") {
                Button("Next State") { delegate.model.step(1) }.keyboardShortcut(.rightArrow, modifiers: [])
                Button("Previous State") { delegate.model.step(-1) }.keyboardShortcut(.leftArrow, modifiers: [])
                Divider()
                ForEach(Array(WidgetStyle.allCases.enumerated()), id: \.element) { index, style in
                    Button(style.label) { delegate.model.show(style) }
                        .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: [])
                }
                Button("Compare Styles") { delegate.model.isComparing.toggle() }.keyboardShortcut("c", modifiers: [])
            }
        }
    }
}

@MainActor
final class StudioDelegate: NSObject, NSApplicationDelegate {
    let model = StudioModel()
    private var desk: DeskWidget?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowWillClose(_:)), name: NSWindow.willCloseNotification, object: nil)
        observeRecurring(owner: self) { owner in
            _ = owner.model.isFloating
        } onChange: { owner in
            owner.updateDesk()
        }
    }

    @objc private func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
            window.identifier?.rawValue.hasPrefix(StudioApp.windowID) == true
        else { return }
        Task {
            await model.shutDown()
            NSApp.terminate(nil)
        }
    }

    private func updateDesk() {
        if model.isFloating, desk == nil {
            desk = DeskWidget(model: model)
        } else if !model.isFloating {
            desk?.close()
            desk = nil
        }
    }
}

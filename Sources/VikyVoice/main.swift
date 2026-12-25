import AppKit
import VikyEngineCore

// Bare NSApplication, no SwiftUI scenes: MenuBarExtra's `.menu` style blocks the run loop during
// menu tracking, so it can't reliably drive the animated recording indicator (StatusItemController
// owns that via NSStatusItem + CALayer, which keeps animating on the render server regardless).
// Top-level code is only legal in a file literally named `main.swift`.

// Fallback for a bare `swift run` binary (no Info.plist); the assembled .app bundle also sets
// LSUIElement. `NSApplication.shared` (not `NSApp`, which is still nil this early) creates the
// instance.
let application = NSApplication.shared
ThemeAppearance.apply()
application.setActivationPolicy(.accessory)

// A bare NSApplication has NO main menu, and ⌘V/⌘C/⌘X/⌘A resolve through the Edit menu's key
// equivalents — without one, every paste into a text field is an unhandled key event (system
// beep). LSUIElement hides the menu bar, but key-equivalent routing still works through it.
let mainMenu = NSMenu()
let appItem = NSMenuItem()
mainMenu.addItem(appItem)
let appMenu = NSMenu()
appMenu.addItem(withTitle: "Quit Viky Voice", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
appItem.submenu = appMenu

let editItem = NSMenuItem()
mainMenu.addItem(editItem)
let editMenu = NSMenu(title: "Edit")
editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
let redo = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
editMenu.addItem(redo)
editMenu.addItem(.separator())
editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
editItem.submenu = editMenu
application.mainMenu = mainMenu

do throws(EngineFailure) {
    let delegate = AppDelegate(assembly: try VoiceAssembly.rustForLaunch())
    application.delegate = delegate
    withExtendedLifetime(delegate) { application.run() }
} catch {
    let alert = NSAlert()
    alert.alertStyle = .critical
    alert.messageText = "Viky Voice couldn’t start"
    alert.informativeText = "Reopen Viky Voice. If this keeps happening, reinstall the app. Error code \(error.code)."
    alert.addButton(withTitle: "Quit")
    application.activate()
    alert.runModal()
    exit(EXIT_FAILURE)
}

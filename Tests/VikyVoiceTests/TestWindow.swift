import AVFoundation
import AppKit
import CoreGraphics
import ObjectiveC
import Synchronization
import Testing
import XCTest

@testable import VikyVoice

struct VisibleTestWindow: Equatable, CustomStringConvertible, Sendable {
    let windowID: Int
    let layer: Int
    let alpha: Double
    let width: Int
    let height: Int
    let className: String
    let title: String

    var description: String {
        let titlePart = title.isEmpty ? "" : " title=\(String(reflecting: title))"
        return "\(className) id=\(windowID) layer=\(layer) alpha=\(String(format: "%.2f", alpha)) "
            + "size=\(width)x\(height)\(titlePart)"
    }
}

struct HostBoundaryViolation: Equatable, CustomStringConvertible, Sendable {
    let boundary: String
    let detail: String
    let testName: String

    var description: String {
        let testPart = testName.isEmpty ? "" : " in \(testName)"
        return "\(boundary)\(testPart): \(detail)"
    }
}

enum TestWindowGuard {
    static let maxAlpha: CGFloat = 0.01
    static let visibilityThreshold: Double = 0.05

    private struct State {
        var installed = false
        var allowVisibleDepth = 0
        var captureBoundaryDepth = 0
        var activeTestName = ""
        var capturedViolations: [HostBoundaryViolation] = []
        var unrecordedViolations: [HostBoundaryViolation] = []
    }

    private static let state = Mutex(State())

    static var allowsVisibleWindows: Bool {
        state.withLock { $0.allowVisibleDepth > 0 }
    }

    static func install() {
        let shouldInstall = state.withLock { current -> Bool in
            guard !current.installed else { return false }
            current.installed = true
            return true
        }
        guard shouldInstall else { return }
        installWindowInvisibility()
        installSoundSilencing()
        installHostBoundaryGuards()
    }

    private static func installWindowInvisibility() {
        exchange(
            NSWindow.self,
            #selector(setter: NSWindow.alphaValue),
            #selector(NSWindow.vikyTestSetAlphaValue(_:))
        )
        exchange(
            NSWindow.self,
            #selector(NSWindow.order(_:relativeTo:)),
            #selector(NSWindow.vikyTestOrder(_:relativeTo:))
        )
        exchange(
            NSWindow.self,
            #selector(NSWindow.orderFront(_:)),
            #selector(NSWindow.vikyTestOrderFront(_:))
        )
        exchange(
            NSWindow.self,
            #selector(NSWindow.orderFrontRegardless),
            #selector(NSWindow.vikyTestOrderFrontRegardless)
        )
        exchange(
            NSWindow.self,
            #selector(NSWindow.makeKeyAndOrderFront(_:)),
            #selector(NSWindow.vikyTestMakeKeyAndOrderFront(_:))
        )
        exchange(
            NSWindow.self,
            #selector(NSWindow.orderBack(_:)),
            #selector(NSWindow.vikyTestOrderBack(_:))
        )
        exchange(
            NSWindow.self,
            #selector(NSWindow.beginSheet(_:completionHandler:)),
            #selector(NSWindow.vikyTestBeginSheet(_:completionHandler:))
        )
        exchange(
            NSWindow.self,
            #selector(NSWindow.beginCriticalSheet(_:completionHandler:)),
            #selector(NSWindow.vikyTestBeginCriticalSheet(_:completionHandler:))
        )
        exchange(
            NSWindow.self,
            #selector(NSWindow.addChildWindow(_:ordered:)),
            #selector(NSWindow.vikyTestAddChildWindow(_:ordered:))
        )
    }

    private static func installSoundSilencing() {
        exchange(
            NSResponder.self,
            #selector(NSResponder.noResponder(for:)),
            #selector(NSResponder.vikyTestNoResponder(for:))
        )
        exchange(
            NSMenu.self,
            #selector(NSMenu.performKeyEquivalent(with:)),
            #selector(NSMenu.vikyTestPerformKeyEquivalent(with:))
        )
        exchange(
            NSApplication.self,
            #selector(NSApplication.sendEvent(_:)),
            #selector(NSApplication.vikyTestSendEvent(_:))
        )
        exchange(
            NSSound.self,
            #selector(NSSound.play),
            #selector(NSSound.vikyTestPlay)
        )
        exchange(
            AVAudioPlayer.self,
            #selector(setter: AVAudioPlayer.volume),
            #selector(AVAudioPlayer.vikyTestSetVolume(_:))
        )
        exchange(
            AVAudioPlayer.self,
            #selector(AVAudioPlayer.play as (AVAudioPlayer) -> () -> Bool),
            #selector(AVAudioPlayer.vikyTestPlay as (AVAudioPlayer) -> () -> Bool)
        )
        exchange(
            AVAudioPlayer.self,
            #selector(AVAudioPlayer.play(atTime:)),
            #selector(AVAudioPlayer.vikyTestPlay(atTime:))
        )
    }

    private static func installHostBoundaryGuards() {
        exchange(
            NSPasteboard.self,
            #selector(NSPasteboard.clearContents),
            #selector(NSPasteboard.vikyTestClearContents)
        )
        exchange(
            NSPasteboard.self,
            #selector(NSPasteboard.setString(_:forType:)),
            #selector(NSPasteboard.vikyTestSetString(_:forType:))
        )
        exchange(
            NSPasteboard.self,
            #selector(NSPasteboard.setData(_:forType:)),
            #selector(NSPasteboard.vikyTestSetData(_:forType:))
        )
        exchange(
            NSPasteboard.self,
            #selector(NSPasteboard.writeObjects(_:)),
            #selector(NSPasteboard.vikyTestWriteObjects(_:))
        )
        exchange(
            NSRunningApplication.self,
            #selector(NSRunningApplication.activate(options:)),
            #selector(NSRunningApplication.vikyTestActivate(options:))
        )
        exchange(
            NSRunningApplication.self,
            #selector(NSRunningApplication.activate(from:options:)),
            #selector(NSRunningApplication.vikyTestActivate(from:options:))
        )
        exchange(
            NSApplication.self,
            #selector(NSApplication.activate(ignoringOtherApps:)),
            #selector(NSApplication.vikyTestActivate(ignoringOtherApps:))
        )
        exchange(
            NSApplication.self,
            #selector(NSApplication.activate as (NSApplication) -> () -> Void),
            #selector(NSApplication.vikyTestActivate as (NSApplication) -> () -> Void)
        )
        exchange(
            NSWorkspace.self,
            #selector(NSWorkspace.open(_:)),
            #selector(NSWorkspace.vikyTestOpen(_:))
        )
        exchange(
            NSWorkspace.self,
            #selector(NSWorkspace.open(_:configuration:completionHandler:)),
            #selector(NSWorkspace.vikyTestOpen(_:configuration:completionHandler:))
        )
        exchangeClass(
            NSEvent.self,
            #selector(getter: NSEvent.pressedMouseButtons),
            #selector(getter: NSEvent.vikyTestPressedMouseButtons)
        )
        if Thread.isMainThread {
            MainActor.assumeIsolated { installPasterKeystrokeGuard() }
        } else {
            DispatchQueue.main.sync {
                MainActor.assumeIsolated { installPasterKeystrokeGuard() }
            }
        }
    }

    @MainActor
    private static func installPasterKeystrokeGuard() {
        Paster.postKeystrokeHandler = { keyCode, flags in
            recordHostBoundaryViolation(
                boundary: "Paster.postKeystroke",
                detail: "keyCode=\(keyCode) flags=\(flags.rawValue)"
            )
            return false
        }
    }

    private static func exchange(_ cls: AnyClass, _ original: Selector, _ replacement: Selector) {
        guard let originalMethod = class_getInstanceMethod(cls, original),
            let replacementMethod = class_getInstanceMethod(cls, replacement)
        else { return }
        method_exchangeImplementations(originalMethod, replacementMethod)
    }

    private static func exchangeClass(_ cls: AnyClass, _ original: Selector, _ replacement: Selector) {
        guard let originalMethod = class_getClassMethod(cls, original),
            let replacementMethod = class_getClassMethod(cls, replacement)
        else { return }
        method_exchangeImplementations(originalMethod, replacementMethod)
    }

    static func withActiveTestName<T>(
        _ name: String,
        operation: () async throws -> T
    ) async rethrows -> T {
        let previous = state.withLock { current -> String in
            let saved = current.activeTestName
            current.activeTestName = name
            return saved
        }
        defer { state.withLock { $0.activeTestName = previous } }
        return try await operation()
    }

    static func recordHostBoundaryViolation(boundary: String, detail: String) {
        let (capturing, violation) = state.withLock { current -> (Bool, HostBoundaryViolation) in
            let currentName = Test.current?.name ?? current.activeTestName
            let entry = HostBoundaryViolation(boundary: boundary, detail: detail, testName: currentName)
            if current.captureBoundaryDepth > 0 {
                current.capturedViolations.append(entry)
                return (true, entry)
            }
            if Test.current == nil {
                current.unrecordedViolations.append(entry)
            }
            return (false, entry)
        }
        if !capturing && Test.current != nil {
            Issue.record("Test reached host boundary: \(violation.description)")
        }
    }

    static func expectNoHostBoundaryViolations(
        context: String = "",
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let pending = state.withLock { current -> [HostBoundaryViolation] in
            let drained = current.unrecordedViolations
            current.unrecordedViolations.removeAll()
            return drained
        }
        guard !pending.isEmpty else { return }
        let suffix = context.isEmpty ? "" : " (\(context))"
        let details = pending.map(\.description).joined(separator: "; ")
        Issue.record(
            "Test reached host boundary\(suffix): \(details)",
            sourceLocation: sourceLocation
        )
    }

    @MainActor
    static func capturingHostBoundaryViolationsForTesting(
        _ operation: () async throws -> Void
    ) async rethrows -> [HostBoundaryViolation] {
        install()
        state.withLock { current in
            current.captureBoundaryDepth += 1
            current.capturedViolations.removeAll()
        }
        defer {
            state.withLock { current in
                current.captureBoundaryDepth = max(0, current.captureBoundaryDepth - 1)
                current.capturedViolations.removeAll()
            }
        }
        try await operation()
        return state.withLock { $0.capturedViolations }
    }

    @MainActor
    static func withVisibleWindowsAllowedForTesting<T>(
        _ operation: () async throws -> T
    ) async rethrows -> T {
        install()
        state.withLock { $0.allowVisibleDepth += 1 }
        defer { state.withLock { $0.allowVisibleDepth = max(0, $0.allowVisibleDepth - 1) } }
        return try await operation()
    }

    @MainActor
    static func visibleWindows(threshold: Double = visibilityThreshold) -> [VisibleTestWindow] {
        guard
            let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID)
                as? [[String: Any]]
        else { return [] }
        var appWindowsByNumber: [Int: NSWindow] = [:]
        for window in NSApp?.windows ?? [] {
            appWindowsByNumber[window.windowNumber] = window
        }
        return extractVisibleWindows(
            from: list,
            pid: getpid(),
            threshold: threshold,
            appWindowsByNumber: appWindowsByNumber
        )
    }

    @MainActor
    static func extractVisibleWindows(
        from list: [[String: Any]],
        pid: pid_t,
        threshold: Double = visibilityThreshold,
        appWindowsByNumber: [Int: NSWindow] = [:]
    ) -> [VisibleTestWindow] {
        var found: [VisibleTestWindow] = []
        for info in list {
            guard (info[kCGWindowOwnerPID as String] as? Int32) == pid else { continue }
            let alpha = info[kCGWindowAlpha as String] as? Double ?? 0
            guard alpha > threshold else { continue }
            let windowID = info[kCGWindowNumber as String] as? Int ?? 0
            let layer = info[kCGWindowLayer as String] as? Int ?? 0
            let bounds = info[kCGWindowBounds as String] as? [String: Any] ?? [:]
            let width = Int(bounds["Width"] as? Double ?? 0)
            let height = Int(bounds["Height"] as? Double ?? 0)
            let window = appWindowsByNumber[windowID]
            let className = window.map { String(describing: type(of: $0)) } ?? "NSWindow"
            let cgName = info[kCGWindowName as String] as? String ?? ""
            let title = window?.title.isEmpty == false ? (window?.title ?? "") : cgName
            found.append(
                VisibleTestWindow(
                    windowID: windowID,
                    layer: layer,
                    alpha: alpha,
                    width: width,
                    height: height,
                    className: className,
                    title: title
                )
            )
        }
        return found
    }

    @MainActor
    static func expectNoVisibleWindows(
        context: String = "",
        threshold: Double = visibilityThreshold,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let visible = visibleWindows(threshold: threshold)
        guard !visible.isEmpty else { return }
        let suffix = context.isEmpty ? "" : " (\(context))"
        let details = visible.map(\.description).joined(separator: "; ")
        Issue.record(
            "Test process showed visible window(s) above alpha \(threshold)\(suffix): \(details)",
            sourceLocation: sourceLocation
        )
    }
}

final class TestWindowGuardBootstrap: XCTestCase {
    override class var defaultTestSuite: XCTestSuite {
        TestWindowGuard.install()
        return super.defaultTestSuite
    }
}

final class SilentFileAudioPlayer: LibraryAudioPlayer {
    let duration: TimeInterval
    var currentTime: TimeInterval = 0
    var deviceCurrentTime: TimeInterval { ProcessInfo.processInfo.systemUptime }
    private(set) var isPlaying = false
    weak var delegate: (any AVAudioPlayerDelegate)?

    init(contentsOf url: URL) throws {
        let file = try AVAudioFile(forReading: url)
        let rate = file.processingFormat.sampleRate
        duration = rate > 0 ? Double(file.length) / rate : 0
    }

    @discardableResult
    func prepareToPlay() -> Bool { true }

    @discardableResult
    func play() -> Bool {
        isPlaying = true
        return true
    }

    @discardableResult
    func play(atTime time: TimeInterval) -> Bool {
        isPlaying = true
        return true
    }

    func stop() {
        isPlaying = false
    }
}

enum TestCursorVisibility {
    private enum OverrideMode {
        case system
        case forceVisible
        case forceHidden
    }

    private struct State {
        var swizzled = false
        var mode: OverrideMode = .system
    }

    private static let state = Mutex(State())

    private static func installIfNeeded() {
        let shouldSwizzle = state.withLock { current -> Bool in
            guard !current.swizzled else { return false }
            current.swizzled = true
            return true
        }
        guard shouldSwizzle else { return }
        let original = NSSelectorFromString("_isHidden")
        let replacement = #selector(NSCursor.vikyTestIsHidden)
        guard let originalMethod = class_getClassMethod(NSCursor.self, original),
            let replacementMethod = class_getClassMethod(NSCursor.self, replacement)
        else { return }
        method_exchangeImplementations(originalMethod, replacementMethod)
    }

    fileprivate static func overriddenHiddenValue() -> Bool? {
        state.withLock { current in
            switch current.mode {
            case .system: nil
            case .forceVisible: false
            case .forceHidden: true
            }
        }
    }

    @MainActor
    static func withVisibleCursor<T>(_ operation: () async throws -> T) async rethrows -> T {
        installIfNeeded()
        let previous = state.withLock { current -> OverrideMode in
            let saved = current.mode
            current.mode = .forceVisible
            return saved
        }
        defer { state.withLock { $0.mode = previous } }
        return try await operation()
    }

    @MainActor
    static func withHiddenCursorForTesting<T>(_ operation: () async throws -> T) async rethrows -> T {
        installIfNeeded()
        let previous = state.withLock { current -> OverrideMode in
            let saved = current.mode
            current.mode = .forceHidden
            return saved
        }
        defer { state.withLock { $0.mode = previous } }
        return try await operation()
    }
}

extension NSCursor {
    @objc class func vikyTestIsHidden() -> Bool {
        if let overridden = TestCursorVisibility.overriddenHiddenValue() {
            return overridden
        }
        return vikyTestIsHidden()
    }
}

extension NSEvent {
    @objc fileprivate class var vikyTestPressedMouseButtons: Int { 0 }
}

extension NSResponder {
    @objc fileprivate func vikyTestNoResponder(for eventSelector: Selector) {}
}

extension NSMenu {
    @MainActor
    @objc fileprivate func vikyTestPerformKeyEquivalent(with event: NSEvent) -> Bool {
        if vikyTestPerformKeyEquivalent(with: event) { return true }
        return self === NSApp?.mainMenu && NSApp?.keyWindow == nil
    }
}

extension NSSound {
    @objc fileprivate func vikyTestPlay() -> Bool { true }
}

extension AVAudioPlayer {
    @objc fileprivate func vikyTestSetVolume(_ value: Float) {
        vikyTestSetVolume(0)
    }

    @objc fileprivate func vikyTestPlay() -> Bool {
        vikyTestSetVolume(0)
        return vikyTestPlay()
    }

    @objc fileprivate func vikyTestPlay(atTime time: TimeInterval) -> Bool {
        vikyTestSetVolume(0)
        return vikyTestPlay(atTime: time)
    }
}

extension NSPasteboard {
    @objc fileprivate func vikyTestClearContents() -> Int {
        if self === NSPasteboard.general {
            TestWindowGuard.recordHostBoundaryViolation(
                boundary: "NSPasteboard.general", detail: "clearContents()")
            return changeCount
        }
        return vikyTestClearContents()
    }

    @objc fileprivate func vikyTestSetString(_ string: String, forType dataType: NSPasteboard.PasteboardType) -> Bool {
        if self === NSPasteboard.general {
            TestWindowGuard.recordHostBoundaryViolation(
                boundary: "NSPasteboard.general", detail: "setString(forType: \(dataType.rawValue))")
            return false
        }
        return vikyTestSetString(string, forType: dataType)
    }

    @objc fileprivate func vikyTestSetData(_ data: Data?, forType dataType: NSPasteboard.PasteboardType) -> Bool {
        if self === NSPasteboard.general {
            TestWindowGuard.recordHostBoundaryViolation(
                boundary: "NSPasteboard.general", detail: "setData(forType: \(dataType.rawValue))")
            return false
        }
        return vikyTestSetData(data, forType: dataType)
    }

    @objc fileprivate func vikyTestWriteObjects(_ objects: [any NSPasteboardWriting]) -> Bool {
        if self === NSPasteboard.general {
            TestWindowGuard.recordHostBoundaryViolation(
                boundary: "NSPasteboard.general", detail: "writeObjects(count: \(objects.count))")
            return false
        }
        return vikyTestWriteObjects(objects)
    }
}

extension NSRunningApplication {
    @objc fileprivate func vikyTestActivate(options: NSApplication.ActivationOptions) -> Bool {
        TestWindowGuard.recordHostBoundaryViolation(
            boundary: "NSRunningApplication.activate",
            detail: "pid=\(processIdentifier) name=\(localizedName ?? "unknown")"
        )
        return false
    }

    @objc fileprivate func vikyTestActivate(
        from application: NSRunningApplication,
        options: NSApplication.ActivationOptions
    ) -> Bool {
        TestWindowGuard.recordHostBoundaryViolation(
            boundary: "NSRunningApplication.activate",
            detail: "pid=\(processIdentifier) name=\(localizedName ?? "unknown")"
        )
        return false
    }
}

extension NSApplication {
    @objc fileprivate func vikyTestSendEvent(_ event: NSEvent) {
        if event.type == .keyDown && keyWindow == nil && mainMenu == nil {
            mainMenu = NSMenu()
        }
        vikyTestSendEvent(event)
    }

    @objc fileprivate func vikyTestActivate(ignoringOtherApps flag: Bool) {
        if flag {
            TestWindowGuard.recordHostBoundaryViolation(
                boundary: "NSApplication.activate",
                detail: "ignoringOtherApps=true"
            )
        }
    }

    @objc fileprivate func vikyTestActivate() {
        TestWindowGuard.recordHostBoundaryViolation(
            boundary: "NSApplication.activate",
            detail: "activate()"
        )
    }
}

extension NSWorkspace {
    @objc fileprivate func vikyTestOpen(_ url: URL) -> Bool {
        TestWindowGuard.recordHostBoundaryViolation(
            boundary: "NSWorkspace.open",
            detail: url.absoluteString
        )
        return false
    }

    @objc fileprivate func vikyTestOpen(
        _ url: URL,
        configuration: NSWorkspace.OpenConfiguration,
        completionHandler: (@Sendable (NSRunningApplication?, (any Error)?) -> Void)?
    ) {
        TestWindowGuard.recordHostBoundaryViolation(
            boundary: "NSWorkspace.open",
            detail: url.absoluteString
        )
        completionHandler?(nil, nil)
    }
}

extension NSWindow {
    func orderFrontImperceptibly() {
        TestWindowGuard.install()
        animationBehavior = .none
        alphaValue = TestWindowGuard.maxAlpha
        orderFrontRegardless()
    }

    private func vikyTestPrepareInvisible() {
        guard !TestWindowGuard.allowsVisibleWindows else { return }
        animationBehavior = .none
        if alphaValue > TestWindowGuard.maxAlpha {
            vikyTestSetAlphaValue(TestWindowGuard.maxAlpha)
        }
    }

    @objc fileprivate func vikyTestSetAlphaValue(_ value: CGFloat) {
        let clamped = TestWindowGuard.allowsVisibleWindows ? value : min(value, TestWindowGuard.maxAlpha)
        vikyTestSetAlphaValue(clamped)
    }

    @objc fileprivate func vikyTestOrder(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
        if place != .out {
            vikyTestPrepareInvisible()
        }
        vikyTestOrder(place, relativeTo: otherWin)
    }

    @objc fileprivate func vikyTestOrderFront(_ sender: Any?) {
        vikyTestPrepareInvisible()
        vikyTestOrderFront(sender)
    }

    @objc fileprivate func vikyTestOrderFrontRegardless() {
        vikyTestPrepareInvisible()
        vikyTestOrderFrontRegardless()
    }

    @objc fileprivate func vikyTestMakeKeyAndOrderFront(_ sender: Any?) {
        vikyTestPrepareInvisible()
        vikyTestMakeKeyAndOrderFront(sender)
    }

    @objc fileprivate func vikyTestOrderBack(_ sender: Any?) {
        vikyTestPrepareInvisible()
        vikyTestOrderBack(sender)
    }

    @objc fileprivate func vikyTestBeginSheet(
        _ sheetWindow: NSWindow,
        completionHandler handler: ((NSApplication.ModalResponse) -> Void)?
    ) {
        sheetWindow.vikyTestPrepareInvisible()
        vikyTestBeginSheet(sheetWindow, completionHandler: handler)
    }

    @objc fileprivate func vikyTestBeginCriticalSheet(
        _ sheetWindow: NSWindow,
        completionHandler handler: ((NSApplication.ModalResponse) -> Void)?
    ) {
        sheetWindow.vikyTestPrepareInvisible()
        vikyTestBeginCriticalSheet(sheetWindow, completionHandler: handler)
    }

    @objc fileprivate func vikyTestAddChildWindow(_ childWin: NSWindow, ordered place: NSWindow.OrderingMode) {
        childWin.vikyTestPrepareInvisible()
        vikyTestAddChildWindow(childWin, ordered: place)
    }
}

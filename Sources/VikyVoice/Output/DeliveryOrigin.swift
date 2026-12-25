import AppKit

/// The app a take started in, remembered so delivery can bring it back before pasting. Captured at
/// record start (the user may switch away while speaking) and carried on the take's job, so a
/// settings change or a later take can never redirect a paste that is already in flight.
struct DeliveryOrigin: Sendable, Equatable {
    let pid: pid_t
    /// For the log line only: `localizedName`, else `bundleIdentifier`, else "pid <n>".
    let name: String

    /// The frontmost app right now, or nil when it is not a regular app or is this process.
    @MainActor
    static func current() -> DeliveryOrigin? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        return make(
            pid: app.processIdentifier,
            activationPolicy: app.activationPolicy,
            ownPID: ProcessInfo.processInfo.processIdentifier,
            name: app.localizedName,
            bundleIdentifier: app.bundleIdentifier)
    }

    /// The rule `current()` applies. A menu-bar utility with a popover up is `.accessory`, and Viky
    /// itself is our own pid: neither is somewhere the user was typing, so both yield nil and the
    /// take delivers into whatever is frontmost at paste time. The own-process test is by pid
    /// because `Bundle.main.bundleIdentifier` is nil in the bare `make run` binary.
    static func make(
        pid: pid_t, activationPolicy: NSApplication.ActivationPolicy,
        ownPID: pid_t, name: String?, bundleIdentifier: String?
    ) -> DeliveryOrigin? {
        guard activationPolicy == .regular, pid != ownPID else { return nil }
        return DeliveryOrigin(pid: pid, name: name ?? bundleIdentifier ?? "pid \(pid)")
    }

    enum ActivationPlan: Equatable {
        case alreadyFront
        case activate(unhideFirst: Bool)
        case gone
    }

    /// What delivery should do for this origin given what is frontmost now. `isRunning` is false
    /// when `NSRunningApplication(processIdentifier:)` is nil or the app has terminated. `isHidden`
    /// is the app's ⌘H state: `activate()` brings forward only the main and key windows, and a
    /// hidden app has none showing, so the switch lands with nothing on screen to paste into.
    static func plan(
        for origin: DeliveryOrigin, frontmostPID: pid_t?, isRunning: Bool, isHidden: Bool
    ) -> ActivationPlan {
        guard isRunning else { return .gone }
        return frontmostPID == origin.pid ? .alreadyFront : .activate(unhideFirst: isHidden)
    }
}

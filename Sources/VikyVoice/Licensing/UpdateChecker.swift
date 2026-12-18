import Foundation
import Observation
import Sparkle

/// Sparkle-backed update checker. `updateAvailable` tracks the standard user-driver's own
/// found/no-update/session-finished signals; a DEBUG default (`updateDebugAvailable`) overrides
/// it so the Update Ready chip and the About pane's update block are QA-able without a real
/// appcast. `start()` is a no-op without a bundle identifier (the bare `make run` binary) —
/// Sparkle needs a real host bundle, same precedent as `Notifier`.
@MainActor
@Observable
final class UpdateChecker: NSObject {
    static let shared = UpdateChecker()

    private(set) var updateAvailable = false
    private(set) var lastChecked: Date?
    var automaticUpdatesEnabled = true {
        didSet { controller?.updater.automaticallyChecksForUpdates = automaticUpdatesEnabled }
    }

    @ObservationIgnored private var controller: SPUStandardUpdaterController?
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        super.init()
        #if DEBUG
            updateAvailable = defaults.bool(forKey: "updateDebugAvailable")
        #endif
    }

    /// Called from `AppDelegate.applicationDidFinishLaunching`. No-op without a bundle
    /// identifier (the bare `make run` binary) — Sparkle needs a real host bundle, same
    /// precedent as `Notifier`.
    func start() {
        guard Bundle.main.bundleIdentifier != nil, controller == nil else { return }
        let c = SPUStandardUpdaterController(
            startingUpdater: true, updaterDelegate: self, userDriverDelegate: self)
        automaticUpdatesEnabled = c.updater.automaticallyChecksForUpdates
        controller = c
    }

    /// User-initiated check; Sparkle's standard UI drives the rest (progress, found/not-found,
    /// download, install).
    func checkNow() {
        controller?.updater.checkForUpdates()
    }

    /// Resurfaces the found update's window in focus.
    func installUpdate() {
        checkNow()
    }

    // Seams the delegate conformances below call; unit tests drive these directly.

    func noteUpdateFound() {
        updateAvailable = true
    }

    func noteNoUpdate() {
        updateAvailable = false
        #if DEBUG
            if defaults.bool(forKey: "updateDebugAvailable") {
                updateAvailable = true
            }
        #endif
    }

    func noteSessionFinished() {
        updateAvailable = false
        #if DEBUG
            if defaults.bool(forKey: "updateDebugAvailable") {
                updateAvailable = true
            }
        #endif
    }

    func noteCheckCompleted() {
        lastChecked = Date()
    }
}

// SPUUpdaterDelegate is NS_SWIFT_UI_ACTOR (already @MainActor) — plain conformance.
extension UpdateChecker: SPUUpdaterDelegate {
    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        noteUpdateFound()
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: any Error) {
        noteNoUpdate()
    }

    func updater(
        _ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck,
        error: (any Error)?
    ) {
        noteCheckCompleted()
    }
}

extension UpdateChecker: @preconcurrency SPUStandardUserDriverDelegate {
    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
        immediateFocus
    }

    func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState
    ) {
        if !handleShowingUpdate {
            noteUpdateFound()
        }
    }

    func standardUserDriverWillFinishUpdateSession() {
        noteSessionFinished()
    }
}

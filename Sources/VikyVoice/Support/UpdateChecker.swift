import Foundation
import Observation
import Sparkle

/// Sparkle-backed update checker. `updateAvailable` tracks the standard user-driver's own
/// found/no-update/session-finished signals; a DEBUG default (`updateDebugAvailable`) overrides
/// it so the Update Ready chip and the About pane's update block are QA-able without a real
/// appcast. `start()` is a no-op without a bundle identifier (the bare `make run` binary) —
/// Sparkle needs a real host bundle, same precedent as `Notifier`.
enum UpdateCheckState: Equatable, Sendable {
    case unknown
    case checking
    case upToDate
    case updateAvailable
    case failed(String)
}

@MainActor
@Observable
final class UpdateChecker: NSObject {
    static let shared = UpdateChecker()
    nonisolated static let errorDomain = SUSparkleErrorDomain

    private(set) var updateAvailable = false
    private(set) var lastChecked: Date?
    private(set) var checkState: UpdateCheckState = .unknown
    private(set) var lastError: String?
    var automaticUpdatesEnabled = true {
        didSet { controller?.updater.automaticallyChecksForUpdates = automaticUpdatesEnabled }
    }

    @ObservationIgnored private var controller: SPUStandardUpdaterController?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var sawNoUpdateInCycle = false

    init(defaults: UserDefaults = SettingsPreferences.defaults) {
        self.defaults = defaults
        super.init()
        #if DEBUG
            updateAvailable = defaults.bool(forKey: "updateDebugAvailable")
            if updateAvailable {
                checkState = .updateAvailable
            }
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
        noteLaunched(lastCheck: c.updater.lastUpdateCheckDate)
    }

    /// User-initiated check; Sparkle's standard UI drives the rest (progress, found/not-found,
    /// download, install).
    func checkNow() {
        guard let controller else { return }
        noteCheckStarted()
        controller.updater.checkForUpdates()
    }

    /// Resurfaces the found update's window in focus.
    func installUpdate() {
        checkNow()
    }

    // Seams the delegate conformances below call; unit tests drive these directly.

    func noteLaunched(lastCheck: Date?) {
        lastChecked = lastChecked ?? lastCheck
    }

    func noteCheckStarted() {
        sawNoUpdateInCycle = false
        lastError = nil
        if !updateAvailable {
            checkState = .checking
        }
    }

    func noteUpdateFound() {
        updateAvailable = true
        lastError = nil
        checkState = .updateAvailable
    }

    func noteNoUpdate() {
        updateAvailable = false
        lastError = nil
        #if DEBUG
            if defaults.bool(forKey: "updateDebugAvailable") {
                updateAvailable = true
            }
        #endif
        checkState = updateAvailable ? .updateAvailable : .upToDate
    }

    func noteSessionFinished() {
        updateAvailable = false
        #if DEBUG
            if defaults.bool(forKey: "updateDebugAvailable") {
                updateAvailable = true
            }
        #endif
        if updateAvailable {
            checkState = .updateAvailable
        } else if let lastError {
            checkState = .failed(lastError)
        } else if checkState == .checking {
            checkState = .unknown
        }
    }

    func noteCheckCompleted() {
        lastChecked = Date()
        lastError = nil
        if updateAvailable {
            checkState = .updateAvailable
        } else if checkState == .checking {
            checkState = .unknown
        }
    }

    func noteCheckFailed(_ message: String) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let reason = trimmed.isEmpty ? "Could not check for updates." : trimmed
        lastError = reason
        if !updateAvailable {
            checkState = .failed(reason)
        }
    }

    func noteCycleFinished(error: (any Error)?) {
        let hadNoUpdate = sawNoUpdateInCycle
        sawNoUpdateInCycle = false
        let nsError = error as NSError?
        let isSparkle = nsError?.domain == Self.errorDomain
        if hadNoUpdate || (isSparkle && nsError?.code == 1001) {
            noteNoUpdate()
            noteCheckCompleted()
            return
        }
        if error == nil {
            noteCheckCompleted()
            return
        }
        if isSparkle, nsError?.code == 4007 {
            lastError = nil
            if checkState == .checking {
                checkState = .unknown
            }
            return
        }
        noteCheckFailed(error?.localizedDescription ?? "Could not check for updates.")
    }
}

// SPUUpdaterDelegate is NS_SWIFT_UI_ACTOR (already @MainActor) — plain conformance.
extension UpdateChecker: SPUUpdaterDelegate {
    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        noteUpdateFound()
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: any Error) {
        sawNoUpdateInCycle = true
        noteNoUpdate()
    }

    func updater(
        _ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck,
        error: (any Error)?
    ) {
        noteCycleFinished(error: error)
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

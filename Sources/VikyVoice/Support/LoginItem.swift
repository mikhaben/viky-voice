import AppKit
import Foundation
import Observation
import ServiceManagement
import Synchronization

// Launch-at-login via SMAppService. Only an app running from an /Applications location may register;
// a dev build (run from build/ or .build/) can never register itself — enabling the toggle there
// just unregisters any stale entry. We check the location explicitly rather than relying on
// SMAppService to throw, so a dev build can't slip a login item in.
enum LoginItem {
    enum RegistrationState: Equatable, Sendable {
        case enabled
        case disabled
        case requiresApproval
        case unavailable(String)
        case failed(String)

        var isToggleOn: Bool {
            switch self {
            case .enabled, .requiresApproval: true
            case .disabled, .unavailable, .failed: false
            }
        }
    }

    // Pure so it's independently testable. The bundle must be an `.app` living *under* /Applications
    // or ~/Applications. Both halves carry weight: a lookalike path (e.g. ~/Desktop/Applications)
    // fails the root test, and a loose executable fails the `.app` test — `Bundle.main.bundlePath`
    // for a non-bundled binary is only its enclosing directory, so a toolchain helper hosting
    // `swift test` reports a path under /Applications/Xcode.app and clears the root test on its own.
    static func installed(bundlePath: String) -> Bool {
        let url = URL(fileURLWithPath: bundlePath).standardizedFileURL
        guard url.pathExtension == "app" else { return false }
        let allowedRoots = [
            URL(fileURLWithPath: "/Applications"),
            FileManager.default.homeDirectoryForCurrentUser.appending(path: "Applications"),
        ].map(\.standardizedFileURL.path)
        return allowedRoots.contains { url.path.hasPrefix($0 + "/") }
    }

    static var isInstalled: Bool { installed(bundlePath: Bundle.main.bundlePath) }

    /// Why the toggle can't take effect here, or nil when it can. A dev build silently unregisters
    /// on enable, so without this the toggle reads "on" against nothing.
    static var installHint: String? {
        isInstalled
            ? nil
            : "Move Viky Voice to Applications to launch it at login."
    }

    static func state(
        isInstalled: Bool = LoginItem.isInstalled,
        status: SMAppService.Status = SMAppService.mainApp.status
    ) -> RegistrationState {
        guard isInstalled else {
            return .unavailable("Move Viky Voice to Applications to launch it at login.")
        }
        return switch status {
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        case .notRegistered, .notFound: .disabled
        @unknown default: .disabled
        }
    }

    /// What `SettingsKeys.launchAtLogin` should hold, given what the system actually has
    /// registered. The persisted bool is fire-and-forget: `setEnabled` swallows every error, a dev
    /// build unregisters instead of registering, and the user can remove the login item in System
    /// Settings without the app ever hearing about it — so the toggle drifts into showing "on"
    /// while no login item exists.
    ///
    /// `persisted` survives only an unrecognized future status: a status macOS adds later must not
    /// silently flip a setting the user chose.
    static func reconciled(persisted: Bool, status: SMAppService.Status) -> Bool {
        switch status {
        // `.requiresApproval` means the item IS registered and is waiting on the user in System
        // Settings — reporting "off" there would invite a re-register that changes nothing.
        case .enabled, .requiresApproval: true
        case .notRegistered, .notFound: false
        @unknown default: persisted
        }
    }

    @MainActor
    @discardableResult
    static func setEnabled(_ enabled: Bool) -> RegistrationState {
        if enabled && !isInstalled {
            try? SMAppService.mainApp.unregister()
            return state(isInstalled: false, status: .notRegistered)
        }
        do {
            if enabled {
                if SMAppService.mainApp.status != .enabled { try SMAppService.mainApp.register() }
            } else {
                try SMAppService.mainApp.unregister()
            }
            return state()
        } catch {
            Log.event(
                .app, .error,
                "loginItem.setEnabled enabled=\(enabled) error=\(LogRedact.message(error.localizedDescription))")
            return .failed(error.localizedDescription)
        }
    }

    @MainActor
    static func request(
        _ enabled: Bool,
        update: (Bool) -> RegistrationState = { setEnabled($0) },
        actual: () -> RegistrationState = { state() }
    ) -> (state: RegistrationState, isOn: Bool) {
        let result = update(enabled)
        if case .failed = result { return (result, actual().isToggleOn) }
        return (result, result.isToggleOn)
    }

    @MainActor
    static func openLoginItemsSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") else {
            return
        }
        NSWorkspace.shared.open(url)
    }
}

@MainActor
@Observable
final class LoginItemStore {
    static let shared = LoginItemStore()

    typealias StatusProbe = @Sendable () -> (isInstalled: Bool, status: SMAppService.Status)
    typealias UpdateHandler = @Sendable (Bool) -> LoginItem.RegistrationState

    private struct ProbeOverrides {
        var status: StatusProbe?
        var update: UpdateHandler?
    }

    nonisolated private static let overrides = Mutex(ProbeOverrides())

    private(set) var registrationState: LoginItem.RegistrationState?
    private(set) var isInstalled: Bool?
    @ObservationIgnored private var operationGeneration: UInt64 = 0
    @ObservationIgnored private var pendingEnabled: (requested: Bool, defaults: UserDefaults)?
    @ObservationIgnored private var updateTask: Task<Void, Never>?

    private init() {
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                LoginItemStore.shared.refresh()
            }
        }
    }

    static func setProbeForTesting(status: StatusProbe?, update: UpdateHandler? = nil) {
        overrides.withLock {
            $0.status = status
            $0.update = update
        }
        shared.operationGeneration &+= 1
        shared.updateTask?.cancel()
        shared.updateTask = nil
        shared.pendingEnabled = nil
        shared.registrationState = nil
        shared.isInstalled = nil
    }

    func refresh(defaults: UserDefaults = SettingsPreferences.defaults) {
        guard updateTask == nil else { return }
        operationGeneration &+= 1
        let generation = operationGeneration
        Task { @MainActor [weak self] in
            let (installed, status) = await Task.detached(priority: .utility) {
                Self.readStatus()
            }.value
            guard let self, self.operationGeneration == generation, self.updateTask == nil else { return }
            let state = LoginItem.state(isInstalled: installed, status: status)
            if self.isInstalled != installed { self.isInstalled = installed }
            if self.registrationState != state { self.registrationState = state }
            let persisted = defaults.setting(SettingsKeys.launchAtLogin, default: SettingsDefaults.launchAtLogin)
            let actual = installed ? LoginItem.reconciled(persisted: persisted, status: status) : false
            if persisted != actual {
                defaults.set(actual, forKey: SettingsKeys.launchAtLogin)
            }
        }
    }

    func reconcileAtLaunch(defaults: UserDefaults = SettingsPreferences.defaults) {
        guard updateTask == nil else { return }
        operationGeneration &+= 1
        let persisted = defaults.setting(SettingsKeys.launchAtLogin, default: SettingsDefaults.launchAtLogin)
        let generation = operationGeneration
        Task { @MainActor [weak self] in
            let (installed, status) = await Task.detached(priority: .utility) {
                Self.readStatus()
            }.value
            guard let self, self.operationGeneration == generation, self.updateTask == nil else { return }
            let actual = installed ? LoginItem.reconciled(persisted: persisted, status: status) : false
            let state = LoginItem.state(isInstalled: installed, status: status)
            if actual != persisted {
                defaults.set(actual, forKey: SettingsKeys.launchAtLogin)
            }
            if self.isInstalled != installed { self.isInstalled = installed }
            if self.registrationState != state { self.registrationState = state }
            Log.event(
                .app, actual == persisted ? .info : .notice,
                "loginItem.reconcile persisted=\(persisted) actual=\(actual) installed=\(installed)")
        }
    }

    func setEnabled(_ requested: Bool, defaults: UserDefaults = SettingsPreferences.defaults) {
        operationGeneration &+= 1
        if isInstalled != false {
            defaults.set(requested, forKey: SettingsKeys.launchAtLogin)
            registrationState = requested ? .enabled : .disabled
        }
        pendingEnabled = (requested, defaults)
        guard updateTask == nil else { return }
        updateTask = Task { @MainActor [weak self] in
            await self?.drainPendingUpdates()
        }
    }

    private func drainPendingUpdates() async {
        while let pending = pendingEnabled {
            pendingEnabled = nil
            let requested = pending.requested
            let defaults = pending.defaults
            let outcome = await Task.detached(priority: .userInitiated) {
                Self.applyUpdate(requested)
            }.value
            if pendingEnabled == nil {
                if isInstalled != outcome.isInstalled { isInstalled = outcome.isInstalled }
                if registrationState != outcome.state { registrationState = outcome.state }
                let currentDefault = defaults.setting(
                    SettingsKeys.launchAtLogin, default: SettingsDefaults.launchAtLogin)
                if currentDefault != outcome.isOn {
                    defaults.set(outcome.isOn, forKey: SettingsKeys.launchAtLogin)
                }
            }
        }
        updateTask = nil
    }

    nonisolated private static func readStatus() -> (isInstalled: Bool, status: SMAppService.Status) {
        if let override = overrides.withLock({ $0.status }) {
            return override()
        }
        let installed = LoginItem.isInstalled
        let status = installed ? SMAppService.mainApp.status : .notRegistered
        return (installed, status)
    }

    nonisolated private static func applyUpdate(
        _ enabled: Bool
    ) -> (state: LoginItem.RegistrationState, isOn: Bool, isInstalled: Bool) {
        if let customUpdate = overrides.withLock({ $0.update }) {
            let result = customUpdate(enabled)
            if case .failed = result {
                let (installed, status) = readStatus()
                let actual = LoginItem.state(isInstalled: installed, status: status)
                return (result, actual.isToggleOn, installed)
            }
            let installed: Bool =
                if case .unavailable = result { false } else { true }
            return (result, result.isToggleOn, installed)
        }
        let installed = LoginItem.isInstalled
        if enabled && !installed {
            try? SMAppService.mainApp.unregister()
            let state = LoginItem.state(isInstalled: false, status: .notRegistered)
            return (state, false, false)
        }
        do {
            if enabled {
                if SMAppService.mainApp.status != .enabled { try SMAppService.mainApp.register() }
            } else {
                try SMAppService.mainApp.unregister()
            }
            let status = SMAppService.mainApp.status
            let state = LoginItem.state(isInstalled: installed, status: status)
            return (state, state.isToggleOn, installed)
        } catch {
            Log.event(
                .app, .error,
                "loginItem.setEnabled enabled=\(enabled) error=\(LogRedact.message(error.localizedDescription))")
            let actual = LoginItem.state(isInstalled: installed, status: SMAppService.mainApp.status)
            return (.failed(error.localizedDescription), actual.isToggleOn, installed)
        }
    }
}

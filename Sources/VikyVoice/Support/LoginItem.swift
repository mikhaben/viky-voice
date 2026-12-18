import Foundation
import ServiceManagement

// Launch-at-login via SMAppService. Only an app running from an /Applications location may register;
// a dev build (run from build/ or .build/) can never register itself — enabling the toggle there
// just unregisters any stale entry. We check the location explicitly rather than relying on
// SMAppService to throw, so a dev build can't slip a login item in.
enum LoginItem {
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
            : "Launch at login needs Viky Voice installed in Applications — this build can't register one."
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

    /// Called once at launch. Writes the reconciled value back so the toggle reflects reality.
    @MainActor static func reconcileAtLaunch(defaults: UserDefaults = .standard) {
        let persisted = defaults.setting(SettingsKeys.launchAtLogin, default: SettingsDefaults.launchAtLogin)
        let status = SMAppService.mainApp.status
        let actual = reconciled(persisted: persisted, status: status)
        if actual != persisted { defaults.set(actual, forKey: SettingsKeys.launchAtLogin) }
        Log.event(
            .app, actual == persisted ? .info : .notice,
            "loginItem.reconcile persisted=\(persisted) actual=\(actual) installed=\(isInstalled)")
    }

    @MainActor static func setEnabled(_ enabled: Bool) {
        do {
            if enabled && isInstalled {
                if SMAppService.mainApp.status != .enabled { try SMAppService.mainApp.register() }
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            // Best-effort: throws when not run from /Applications, or already in the requested state.
        }
    }
}

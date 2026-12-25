import AVFoundation
import AppKit
@preconcurrency import ApplicationServices
import CoreGraphics
import Observation
import Synchronization

/// Live status of the two TCC permissions the pipeline needs: microphone (recording) and the
/// paste-at-cursor grant (posting the synthetic ⌘V). Drives the red alert badge in the window
/// header and the Permissions group in General.
///
/// The paste grant uses **Accessibility** (`AXIsProcessTrusted`) as the primary signal, matching
/// mac-utils: an accessibility-trusted process can post CGEvents, and — crucially —
/// `AXIsProcessTrusted()` reflects a grant made while the app is running, whereas
/// `CGPreflightPostEventAccess()` caches its result for the whole process lifetime (it keeps
/// returning the value it read at launch, so a grant is invisible until restart). We OR the two so
/// either grant counts, and the General pane polls `refresh()` while it is open so the UI
/// updates within seconds of the toggle rather than waiting for a relaunch.
@MainActor
@Observable
final class PermissionsMonitor {
    static let shared = PermissionsMonitor()
    static let systemAudioPermissionCopy = "Checked when Start Meeting runs."
    static let systemAudioSettingsURLString =
        "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"

    private(set) var micStatus: AVAuthorizationStatus?
    private(set) var pasteGrantedState: Bool?
    @ObservationIgnored private var refreshGeneration: UInt64 = 0

    typealias Probe = @Sendable () -> (mic: AVAuthorizationStatus, paste: Bool)
    nonisolated private static let probeOverride = Mutex<Probe?>(nil)

    var micGranted: Bool { micStatus == .authorized }
    var pasteGranted: Bool { pasteGrantedState == true }

    var allGranted: Bool {
        (micStatus.map { $0 == .authorized } ?? true) && (pasteGrantedState ?? true)
    }

    private init() {
        refresh()
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { PermissionsMonitor.shared.refresh() }
        }
    }

    static func setProbeForTesting(_ probe: Probe?) {
        probeOverride.withLock { $0 = probe }
        shared.refreshGeneration &+= 1
        shared.micStatus = nil
        shared.pasteGrantedState = nil
    }

    func refresh() {
        refreshGeneration &+= 1
        let activeGeneration = refreshGeneration
        Task.detached(priority: .utility) {
            let result = Self.readSystemPermissions()
            await MainActor.run {
                let monitor = PermissionsMonitor.shared
                guard monitor.refreshGeneration == activeGeneration else { return }
                monitor.apply(result)
            }
        }
    }

    func refreshNow() async {
        refreshGeneration &+= 1
        let activeGeneration = refreshGeneration
        let result = await Task.detached(priority: .userInitiated) {
            Self.readSystemPermissions()
        }.value
        guard refreshGeneration == activeGeneration else { return }
        apply(result)
    }

    private func apply(_ result: (mic: AVAuthorizationStatus, paste: Bool)) {
        if micStatus != result.mic { micStatus = result.mic }
        if pasteGrantedState != result.paste { pasteGrantedState = result.paste }
    }

    nonisolated private static func readSystemPermissions() -> (mic: AVAuthorizationStatus, paste: Bool) {
        if let override = probeOverride.withLock({ $0 }) {
            return override()
        }
        let mic = AVCaptureDevice.authorizationStatus(for: .audio)
        let paste = AXIsProcessTrusted() || CGPreflightPostEventAccess()
        return (mic, paste)
    }

    func requestMic() {
        Task { @MainActor in
            let granted = await AVCaptureDevice.requestAccess(for: .audio)
            if granted {
                micStatus = .authorized
            }
            refresh()
        }
    }

    /// Prompts for Accessibility AND registers the app in the Accessibility list so the user can
    /// toggle it. `refresh()` (polled by the pane) then picks up the grant live.
    func requestPaste() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    func openMicSettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
    }

    func openAccessibilitySettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    func openSystemAudioSettings() {
        open(Self.systemAudioSettingsURLString)
    }

    private func open(_ urlString: String) {
        guard let url = URL(string: urlString) else { return }
        NSWorkspace.shared.open(url)
    }
}

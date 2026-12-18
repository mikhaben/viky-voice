import AVFoundation
import AppKit
@preconcurrency import ApplicationServices
import CoreGraphics
import Observation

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

    private(set) var micGranted = false
    private(set) var pasteGranted = false

    var allGranted: Bool { micGranted && pasteGranted }

    private init() {
        refresh()
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { PermissionsMonitor.shared.refresh() }
        }
    }

    func refresh() {
        micGranted = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        pasteGranted = AXIsProcessTrusted() || CGPreflightPostEventAccess()
    }

    func requestMic() {
        Task { @MainActor in
            _ = await AVCaptureDevice.requestAccess(for: .audio)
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

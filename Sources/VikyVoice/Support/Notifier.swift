import Foundation
import UserNotifications

/// Local notifications for the dictation pipeline. `UNUserNotificationCenter` is thread-safe, so
/// these are plain static functions with no actor isolation of their own.
enum Notifier {
    /// Best-effort local notification; requests notification authorization lazily, on first use,
    /// rather than upfront at launch. Never surfaces a further error if the notification itself
    /// can't be delivered — there's nowhere left to report it.
    static func notify(title: String, body: String) async {
        // UNUserNotificationCenter.current() traps in a process without a bundle
        // identifier (the bare `swift run` / `make run` binary) — log to stderr there.
        guard Bundle.main.bundleIdentifier != nil else {
            FileHandle.standardError.write(Data("Viky-voice: \(body)\n".utf8))
            return
        }
        let center = UNUserNotificationCenter.current()
        if await center.notificationSettings().authorizationStatus == .notDetermined {
            _ = try? await center.requestAuthorization(options: [.alert])
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        try? await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    /// `phase` headlines the notification with the pipeline step that failed, matching the widget's
    /// error card — see `ErrorPresenter.present(_:phase:)`.
    static func notifyFailure(_ error: Error, phase: FailurePhase? = nil) async {
        let content = failureContent(error, phase: phase)
        await notify(title: content.title, body: content.body)
    }

    static func failureContent(_ error: Error, phase: FailurePhase? = nil) -> (title: String, body: String) {
        if let summary = ProviderDiagnostics.summary(of: error) {
            return (phase?.failedLabel ?? "Viky Voice", summary)
        }
        let presented = ErrorPresenter.present(error, phase: phase)
        return (presented.title, presented.detail ?? presented.raw)
    }

    static func notifyNoSpeech() async {
        await notify(title: "Viky-voice", body: "Nothing transcribed — no speech detected")
    }
}

import AVFoundation
import Foundation

/// The eight first-run steps, in order. Backed by `Int` so `next`/`previous`/`progress` are pure
/// index arithmetic — the navigation logic is unit-tested without any UI.
enum OnboardingStep: Int, CaseIterable, Identifiable, Hashable {
    case welcome, mic, paste, hotkey, engine, widget, tryIt, done

    var id: Int { rawValue }

    var next: OnboardingStep? { OnboardingStep(rawValue: rawValue + 1) }
    var previous: OnboardingStep? { OnboardingStep(rawValue: rawValue - 1) }
    var isFirst: Bool { previous == nil }
    var isLast: Bool { next == nil }

    /// Small uppercase card eyebrow, e.g. "Step 2 · Microphone".
    var eyebrow: String { "Step \(rawValue + 1) · \(name)" }

    /// Short name used in the eyebrow and (for tests) as a stable label.
    var name: String {
        switch self {
        case .welcome: "Welcome"
        case .mic: "Microphone"
        case .paste: "Accessibility"
        case .hotkey: "Shortcut"
        case .engine: "Transcription"
        case .widget: "The widget"
        case .tryIt: "Try it"
        case .done: "You're set"
        }
    }
}

/// The three action states a permission row can present, mapped from live system state.
enum PermissionDisplayState: Equatable {
    /// Not yet decided — show the accent "Grant Access" button.
    case ask
    /// Granted — show the green check.
    case granted
    /// Refused (or asked once and still not granted) — deep-link to System Settings.
    case denied
}

/// Pure mappings from raw system permission state to the row's display state — no UI, unit-tested.
enum OnboardingPermission {
    static func mic(_ status: AVAuthorizationStatus) -> PermissionDisplayState {
        switch status {
        case .authorized: .granted
        case .denied, .restricted: .denied
        case .notDetermined: .ask
        @unknown default: .ask
        }
    }

    /// Accessibility has no "not determined" system state, so we track whether we've prompted this
    /// session: an unprompted user gets "Grant Access" (which shows the system prompt), a user who
    /// already declined the prompt gets the "Open System Settings" deep link.
    static func paste(granted: Bool, prompted: Bool) -> PermissionDisplayState {
        if granted { return .granted }
        return prompted ? .denied : .ask
    }
}

/// Which transcription engine the onboarding step is configuring.
enum OnboardingEngineMode: Hashable {
    case cloud
    case local
}

/// First-run onboarding state machine. Owns step position, the engine-step draft, and completion.
/// Live settings (hotkey mode, widget style, launch-at-login) are written straight through
/// `@AppStorage` in the step views; only the engine draft is deferred and committed on Continue.
@MainActor
@Observable
final class OnboardingModel {
    private(set) var step: OnboardingStep = .welcome

    /// Set once the user taps "Grant" on the Accessibility row, so a later visit shows the
    /// System-Settings deep link instead of re-prompting.
    var pastePrompted = false

    // Engine step draft — initialized from current settings so a replayed tour reflects reality.
    var engineMode: OnboardingEngineMode
    var cloudProvider: STTProviderKind
    var apiKeyDraft = "" {
        didSet { engineError = nil }  // typing again clears a stale save-failure message
    }
    var localModelID: String
    /// Surfaced under the key field when committing the engine draft fails (e.g. a locked
    /// Keychain) — the step refuses to advance so the failure can't pass silently. Also carries the
    /// key-verification messages (rejected / could-not-verify) set by `requestForward`.
    private(set) var engineError: String?
    /// True while an API-key probe is in flight, so the UI can block every forward-nav path (Continue
    /// *and* the progress dots) and freeze the engine controls until the snapshot resolves.
    private(set) var verifying = false
    /// The engine draft is only committed when the user actually engages the step, so pressing
    /// Continue straight through never overwrites an existing provider/model with defaults.
    var engineTouched = false

    /// Pre-checked consent draft — written and registered only in `complete()`, so
    /// closing the tour early never registers a login item.
    var launchAtLoginDraft: Bool

    // Try-it step — the sample field's live text; success is any non-whitespace content.
    var tryText = ""
    var didTryDictation: Bool {
        !tryText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Called after the flag is written on completion — the window controller closes the window.
    private let onFinish: () -> Void

    /// The API-key verifier, injected so tests drive the gate without hitting the network. Defaults
    /// to the live per-provider probe.
    private let verify: (STTProviderKind, String) async -> KeyVerifyResult

    /// Cloud providers offered in the engine step (those that take an API key); `custom` and `local`
    /// are excluded — advanced/local setup lives in Settings → Transcription.
    static let cloudProviders: [STTProviderKind] = STTProviderKind.allCases.filter(\.needsAPIKey)

    init(
        onFinish: @escaping () -> Void,
        verify: @escaping (STTProviderKind, String) async -> KeyVerifyResult = { await $0.verifyAPIKey($1) }
    ) {
        self.onFinish = onFinish
        self.verify = verify
        launchAtLoginDraft =
            SettingsPreferences.defaults.object(forKey: SettingsKeys.launchAtLogin) as? Bool
            ?? SettingsDefaults.launchAtLogin
        let providerRaw = SettingsPreferences.defaults.string(forKey: SettingsKeys.sttProvider)
        let provider = providerRaw.flatMap(STTProviderKind.init(rawValue:)) ?? SettingsDefaults.sttProvider
        if provider == .local {
            engineMode = .local
            cloudProvider = .groq
            localModelID =
                SettingsPreferences.defaults.string(forKey: SettingsKeys.sttModel) ?? LocalModelStore.defaultModelID
        } else {
            engineMode = .cloud
            cloudProvider = provider.needsAPIKey ? provider : .groq
            localModelID = LocalModelStore.defaultModelID
        }
    }

    func back() {
        if let previous = step.previous { step = previous }
    }

    /// The single gate every forward navigation passes through (Continue and the progress dots),
    /// so an unverified cloud key can never be committed by an ungated path. `target == nil` means
    /// "advance past the last step" (completion). Leaving the engine step toward a *different* step,
    /// in cloud mode, with a non-empty key, runs the async probe first; every other move proceeds
    /// synchronously.
    func requestForward(to target: OnboardingStep?) {
        guard !verifying else { return }  // one probe at a time; a second click is a no-op
        let key = apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let leavingEngine = step == .engine && target != .engine
        guard leavingEngine, engineMode == .cloud, !key.isEmpty else {
            proceed(to: target)
            return
        }
        let provider = cloudProvider
        let origin = step
        verifying = true
        Task {
            let result = await verify(provider, key)
            verifying = false
            // The probe suspends; the user can Back / edit the key / switch provider meanwhile.
            // Only act if the snapshot the probe was launched for still holds.
            guard step == origin, engineMode == .cloud, cloudProvider == provider,
                apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines) == key
            else { return }
            switch result {
            case .rejected:
                engineError = "This key was rejected by \(provider.label). Check it and try again."
            case .valid, .inconclusive:
                engineError = result == .inconclusive ? "Couldn't verify the key (offline?) — saved anyway." : nil
                proceed(to: target)
            }
        }
    }

    /// The synchronous forward-move body shared by every `requestForward` path. Commits the engine
    /// draft only when actually leaving the engine step for a different one (so it persists the key
    /// only on the verified path), and blocks the move if `commitEngine` fails (locked Keychain).
    private func proceed(to target: OnboardingStep?) {
        if step == .engine, target != .engine, !commitEngine() { return }  // stay put; `engineError` explains why
        if let target {
            step = target
        } else {
            complete()
        }
    }

    /// Leaves the tour for good without committing anything: the engine draft is dropped and no
    /// login item is registered — only the flag that keeps the tour from returning is written.
    func skip() {
        SettingsPreferences.defaults.set(true, forKey: SettingsKeys.onboardingCompleted)
        onFinish()
    }

    private func complete() {
        SettingsPreferences.defaults.set(launchAtLoginDraft, forKey: SettingsKeys.launchAtLogin)
        LoginItem.setEnabled(launchAtLoginDraft)
        SettingsPreferences.defaults.set(true, forKey: SettingsKeys.onboardingCompleted)
        onFinish()
    }

    /// Persists the engine draft only when the user engaged the step. Cloud commits require a
    /// non-empty key (an empty key leaves the existing provider intact so first dictation still
    /// works); local commits require an explicit selection. Returns false — and sets
    /// `engineError` — when the key can't be saved, so navigation away is blocked.
    @discardableResult
    private func commitEngine() -> Bool {
        guard engineTouched else { return true }
        switch engineMode {
        case .cloud:
            let key = apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { return true }
            // `Keychain.set` restores the previous value and returns false on failure (locked
            // keychain, ACL) — never switch the provider to one whose key didn't actually land.
            guard Keychain.set(key, account: cloudProvider.keychainAccount) else {
                engineError =
                    "Couldn't save the key to your Keychain. Unlock it (or try again), or skip this step and add the key later in Settings → API Keys."
                return false
            }
            engineError = nil
            _ = commitTranscriptionSelection(
                provider: cloudProvider, model: TranscriptionCatalog.defaultModel(for: cloudProvider))
        case .local:
            _ = commitTranscriptionSelection(provider: .local, model: localModelID)
        }
        return true
    }

    @discardableResult
    private func commitTranscriptionSelection(provider: STTProviderKind, model: String) -> String {
        if let appState = StatusMenuSelectors.shared.appState {
            return appState.commitTranscriptionSelection(provider: provider, model: model)
        }
        return AppState.commitTranscriptionSelection(
            provider: provider, model: model, defaults: SettingsPreferences.defaults)
    }
}

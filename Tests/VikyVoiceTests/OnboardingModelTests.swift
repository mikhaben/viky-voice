import AVFoundation
import Foundation
import Testing

@testable import VikyVoice

/// Pure onboarding logic — step order/navigation, skip flags, and permission-state mapping. Nothing
/// here touches UI; the completion test snapshots and restores the settings keys it writes so it
/// leaves no shared state behind.
@MainActor
@Suite("Onboarding model", IsolatedSettings())
struct OnboardingModelTests {

    // MARK: Step order & anatomy

    @Test("steps are in the fixed eight-step order")
    func stepOrder() {
        #expect(OnboardingStep.allCases == [.welcome, .mic, .paste, .hotkey, .engine, .widget, .tryIt, .done])
        #expect(OnboardingStep.allCases.count == 8)
    }

    @Test("first/last boundaries and neighbor links")
    func boundaries() {
        #expect(OnboardingStep.welcome.isFirst)
        #expect(OnboardingStep.welcome.previous == nil)
        #expect(OnboardingStep.done.isLast)
        #expect(OnboardingStep.done.next == nil)
        #expect(OnboardingStep.mic.next == .paste)
        #expect(OnboardingStep.mic.previous == .welcome)
    }

    @Test("eyebrow reads Step N · Name")
    func eyebrow() {
        #expect(OnboardingStep.welcome.eyebrow == "Step 1 · Welcome")
        #expect(OnboardingStep.paste.eyebrow == "Step 3 · Accessibility")
        #expect(OnboardingStep.done.eyebrow == "Step 8 · You're set")
    }

    // MARK: Permission-state mapping

    @Test("microphone display state maps from authorization status")
    func micMapping() {
        #expect(OnboardingPermission.mic(.authorized) == .granted)
        #expect(OnboardingPermission.mic(.notDetermined) == .ask)
        #expect(OnboardingPermission.mic(.denied) == .denied)
        #expect(OnboardingPermission.mic(.restricted) == .denied)
    }

    @Test("accessibility display state folds the granted and prompted flags")
    func pasteMapping() {
        #expect(OnboardingPermission.paste(granted: true, prompted: false) == .granted)
        #expect(OnboardingPermission.paste(granted: true, prompted: true) == .granted)
        #expect(OnboardingPermission.paste(granted: false, prompted: false) == .ask)
        #expect(OnboardingPermission.paste(granted: false, prompted: true) == .denied)
    }

    // MARK: Navigation

    @Test("advance walks forward through every step in order")
    func advanceForward() {
        let model = OnboardingModel(onFinish: {})
        #expect(model.step == .welcome)
        var seen: [OnboardingStep] = [model.step]
        for _ in 0..<(OnboardingStep.allCases.count - 1) {
            model.requestForward(to: model.step.next)
            seen.append(model.step)
        }
        #expect(seen == OnboardingStep.allCases)
        #expect(model.step == .done)
    }

    @Test("back walks backward and clamps at the first step")
    func backClamps() {
        let model = OnboardingModel(onFinish: {})
        model.requestForward(to: .hotkey)
        model.back()
        #expect(model.step == .paste)
        model.requestForward(to: .welcome)
        model.back()
        #expect(model.step == .welcome)
    }

    @Test("goTo jumps directly to any step")
    func goToJumps() {
        let model = OnboardingModel(onFinish: {})
        model.requestForward(to: .widget)
        #expect(model.step == .widget)
    }

    @Test("advancing past the last step completes exactly once and sets the flag")
    func completion() {
        let key = SettingsKeys.onboardingCompleted
        let loginKey = SettingsKeys.launchAtLogin
        let original = SettingsPreferences.defaults.object(forKey: key)
        let originalLogin = SettingsPreferences.defaults.object(forKey: loginKey)
        defer {
            if let original {
                SettingsPreferences.defaults.set(original, forKey: key)
            } else {
                SettingsPreferences.defaults.removeObject(forKey: key)
            }
            if let originalLogin {
                SettingsPreferences.defaults.set(originalLogin, forKey: loginKey)
            } else {
                SettingsPreferences.defaults.removeObject(forKey: loginKey)
            }
        }
        SettingsPreferences.defaults.set(false, forKey: key)

        var finishCount = 0
        let model = OnboardingModel(onFinish: { finishCount += 1 })
        model.requestForward(to: .done)
        #expect(model.step == .done)

        model.requestForward(to: nil)  // past the last step → completion
        #expect(finishCount == 1)
        #expect(SettingsPreferences.defaults.bool(forKey: key) == true)
        #expect(model.step == .done)  // stays on the last step, no phantom index
    }

    @Test("skip sets the completed flag without committing the launch-at-login draft")
    func skipCompletesWithoutDrafts() {
        let key = SettingsKeys.onboardingCompleted
        let loginKey = SettingsKeys.launchAtLogin
        let original = SettingsPreferences.defaults.object(forKey: key)
        let originalLogin = SettingsPreferences.defaults.object(forKey: loginKey)
        defer {
            if let original {
                SettingsPreferences.defaults.set(original, forKey: key)
            } else {
                SettingsPreferences.defaults.removeObject(forKey: key)
            }
            if let originalLogin {
                SettingsPreferences.defaults.set(originalLogin, forKey: loginKey)
            } else {
                SettingsPreferences.defaults.removeObject(forKey: loginKey)
            }
        }
        SettingsPreferences.defaults.set(false, forKey: key)
        SettingsPreferences.defaults.removeObject(forKey: loginKey)

        var finishCount = 0
        let model = OnboardingModel(onFinish: { finishCount += 1 })
        model.skip()

        #expect(finishCount == 1)
        #expect(SettingsPreferences.defaults.bool(forKey: key) == true)
        // The draft defaults to true — writing it here would register a login item the user
        // never confirmed.
        #expect(SettingsPreferences.defaults.object(forKey: loginKey) == nil)
    }
}

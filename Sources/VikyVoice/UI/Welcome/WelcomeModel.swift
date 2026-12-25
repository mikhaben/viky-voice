import Foundation
import Observation

@MainActor
@Observable
final class WelcomeModel {
    enum SpeechReadiness: Equatable {
        case checking
        case ready
        case downloading(Double)
        case failed(String)
        case needsKey
    }

    enum Obstacle: Equatable {
        case microphone
        case speech
        case paused
        case meeting
    }

    enum Sheet: Equatable {
        case shortcut
        case cloud
    }

    enum CaptureNeed: Equatable {
        case none
        case level
        case practice(WelcomeStep)
    }

    struct LocalSpeech {
        var readiness: @MainActor (String) -> SpeechReadiness
        var download: @MainActor (String) async -> Void

        @MainActor
        static func live(_ models: LocalModelStore) -> LocalSpeech {
            LocalSpeech(
                readiness: { id in
                    if models.downloadedModelIDs.contains(id) { return .ready }
                    if let progress = models.downloadProgress[id] { return .downloading(progress) }
                    guard models.hasCheckedInventory else { return .checking }
                    return models.downloadErrors[id].map(SpeechReadiness.failed) ?? .downloading(0)
                },
                download: { id in
                    await models.whenInventoryChecked()
                    guard !models.downloadedModelIDs.contains(id), models.downloadProgress[id] == nil else { return }
                    await models.download(id)
                })
        }
    }

    private static let voicedLevel: Float = -38
    private static let secondsPerWord = 0.28
    private static let voiceTick = 0.06
    private static let microphoneCheckLimit: Duration = .seconds(90)

    private(set) var step: WelcomeStep
    private(set) var heard: [WelcomeStep: HeardWords] = [:]
    private(set) var problem: String?
    private(set) var spokenWords = 0
    private(set) var askedForTyping = false
    private(set) var isCheckingMicrophone = false
    private(set) var provider = SettingsDefaults.sttProvider
    private(set) var modelID = SettingsDefaults.sttModel
    var rewrite: WelcomeRewrite = .email
    var scene: WelcomeScene = .meetings
    var sheet: Sheet?
    var isInFront = true
    var opensAtLogin: Bool

    let appState: AppState
    let script: WelcomeScript
    let cloud: CloudKeySetup
    let permissions: PermissionsMonitor
    @ObservationIgnored let defaults: UserDefaults
    @ObservationIgnored private let localSpeech: LocalSpeech
    @ObservationIgnored private let onClose: @MainActor (_ opensApp: Bool) -> Void
    private var isRetired = false
    @ObservationIgnored private var appliedNeed = CaptureNeed.none
    @ObservationIgnored private var microphoneCheck: (id: UUID, limit: Task<Void, Never>)?

    init(
        appState: AppState,
        step: WelcomeStep = .hello,
        script: WelcomeScript = WelcomeScript(),
        permissions: PermissionsMonitor = .shared,
        localSpeech: LocalSpeech,
        defaults: UserDefaults = SettingsPreferences.defaults,
        verifyKey: @escaping (STTProviderKind, String) async -> KeyVerifyResult = { await $0.verifyAPIKey($1) },
        onClose: @escaping @MainActor (_ opensApp: Bool) -> Void
    ) {
        self.appState = appState
        self.step = step
        self.script = script
        self.permissions = permissions
        self.localSpeech = localSpeech
        self.defaults = defaults
        self.onClose = onClose
        cloud = CloudKeySetup(
            verify: verifyKey,
            select: {
                _ = appState.commitTranscriptionSelection(
                    provider: $0, model: TranscriptionCatalog.defaultModel(for: $0))
            })
        opensAtLogin =
            !Self.isTourCompleted(in: defaults)
            || defaults.setting(SettingsKeys.launchAtLogin, default: SettingsDefaults.launchAtLogin)
        reloadSpeechSelection()
    }

    static func isTourCompleted(in defaults: UserDefaults) -> Bool {
        defaults.setting(SettingsKeys.onboardingCompleted, default: SettingsDefaults.onboardingCompleted)
    }

    static func savedStep(in defaults: UserDefaults) -> WelcomeStep {
        defaults.string(forKey: SettingsKeys.onboardingStep).flatMap(WelcomeStep.init(rawValue:)) ?? .hello
    }

    var isTourCompleted: Bool { Self.isTourCompleted(in: defaults) }
    var isMicrophoneAllowed: Bool { permissions.micGranted }
    var isTypingAllowed: Bool { permissions.pasteGranted }
    var isMicrophoneBlocked: Bool { permissions.micStatus == .denied || permissions.micStatus == .restricted }

    func start() {
        prepareSpeech()
        move(to: .microphone)
    }

    func next() {
        switch step {
        case .hello: start()
        case .microphone: move(to: isMicrophoneAllowed ? .firstWords : .typing)
        case .firstWords: move(to: .typing)
        case .typing: move(to: .rewrite)
        case .rewrite: move(to: .more)
        case .more: move(to: .look)
        case .look:
            saveLoginChoice()
            finish()
        }
    }

    func back() {
        switch step {
        case .hello: break
        case .microphone: move(to: .hello)
        case .firstWords: move(to: .microphone)
        case .typing: move(to: isMicrophoneAllowed ? .firstWords : .microphone)
        case .rewrite: move(to: .typing)
        case .more: move(to: .rewrite)
        case .look: move(to: .more)
        }
    }

    var canGoBack: Bool { step != .hello }

    func finish() {
        defaults.set(true, forKey: SettingsKeys.onboardingCompleted)
        defaults.removeObject(forKey: SettingsKeys.onboardingStep)
        onClose(true)
    }

    var canOpenAtLogin: Bool { LoginItemStore.shared.isInstalled == true }

    private func saveLoginChoice() {
        guard canOpenAtLogin else { return }
        defaults.set(opensAtLogin, forKey: SettingsKeys.launchAtLogin)
        LoginItemStore.shared.setEnabled(opensAtLogin)
    }

    func dismiss() {
        if sheet != nil {
            sheet = nil
        } else {
            onClose(false)
        }
    }

    private func move(to target: WelcomeStep) {
        sheet = nil
        problem = nil
        spokenWords = 0
        askedForTyping = false
        step = target
        if !isTourCompleted { defaults.set(target.rawValue, forKey: SettingsKeys.onboardingStep) }
    }
}

extension WelcomeModel {
    var speech: SpeechReadiness {
        guard provider == .local else {
            guard provider.needsAPIKey else { return .ready }
            let presence = KeyPresenceStore.currentStore().presence(for: provider.keychainAccount)
            return presence.isMissing ? .needsKey : .ready
        }
        return localSpeech.readiness(modelID)
    }

    var modelMegabytes: Int? {
        LocalModelStore.models.first { $0.id == modelID && $0.downloadBytes > 0 }
            .map { Int($0.downloadBytes / 1_000_000) }
    }

    func reloadSpeechSelection() {
        provider =
            defaults.string(forKey: SettingsKeys.sttProvider).flatMap(STTProviderKind.init(rawValue:))
            ?? SettingsDefaults.sttProvider
        modelID = defaults.string(forKey: SettingsKeys.sttModel) ?? TranscriptionCatalog.defaultModel(for: provider)
    }

    func prepareSpeech() {
        reloadSpeechSelection()
        guard provider == .local else { return }
        let id = modelID
        Task {
            await localSpeech.download(id)
            if localSpeech.readiness(id) == .ready { appState.prewarmLocalModelIfNeeded() }
        }
    }

    func saveCloudKey() async {
        guard await cloud.submit() else { return }
        reloadSpeechSelection()
        if sheet == .cloud { sheet = nil }
    }
}

extension WelcomeModel {
    var obstacle: Obstacle? {
        if appState.isMeetingCaptureLeased { return .meeting }
        if appState.isPaused { return .paused }
        if !isMicrophoneAllowed { return .microphone }
        return speech == .ready ? nil : .speech
    }

    var captureNeed: CaptureNeed {
        guard sheet == nil, !isRetired, isInFront || appState.practice.isWaiting else { return .none }
        switch step {
        case .microphone where isMicrophoneAllowed && !appState.isMeetingCaptureLeased && !appState.isPaused:
            return .level
        case .firstWords where obstacle == nil:
            return .practice(step)
        case .typing where obstacle == nil && isTypingAllowed:
            return .practice(step)
        default:
            return .none
        }
    }

    var isTalking: Bool { appState.practice.takeID != nil && appState.activeTake != nil }
    var isTyping: Bool { appState.isPracticeTakeProcessing }
    var hotkeyMode: HotkeyMode {
        defaults.string(forKey: SettingsKeys.hotkeyMode).flatMap(HotkeyMode.init(rawValue:))
            ?? SettingsDefaults.hotkeyMode
    }

    func meetCaptureNeed() {
        let need = captureNeed
        guard need != appliedNeed else { return }
        receive(appState.practice.outcome)
        appliedNeed = need
        endMicrophoneCheck()
        appState.closePractice()
        switch need {
        case .none: break
        case .level: beginMicrophoneCheck()
        case .practice: appState.practice.open()
        }
    }

    func retire() {
        isRetired = true
        releaseCapture()
    }

    func releaseCapture() {
        appliedNeed = .none
        endMicrophoneCheck()
        appState.closePractice()
    }

    func toggleTalking() {
        guard case .practice = captureNeed else { return }
        problem = nil
        if hotkeyMode == .voiceActivated {
            appState.toggleListening()
        } else if let take = appState.activeTake {
            appState.stopTake(take.id)
        } else {
            appState.startRecording()
        }
    }

    func sayAgain() {
        heard[step] = nil
        problem = nil
        spokenWords = 0
        appState.practice.clear()
    }

    func receive(_ outcome: PracticeDictation.Outcome?) {
        guard case .practice(let step) = appliedNeed, let outcome else { return }
        spokenWords = 0
        switch outcome {
        case .typed(let text, let seconds):
            problem = nil
            heard[step] = HeardWords(text: text, seconds: seconds)
        case .nothingHeard:
            problem =
                switch hotkeyMode {
                case .hold: "I didn’t catch that. Hold the keys while you talk."
                case .toggle: "I didn’t catch that. Press the keys, talk, then press them again."
                case .voiceActivated: "I didn’t catch that. Try once more."
                }
        case .failed(let message):
            problem = message
        }
    }

    func followVoice() async {
        guard isTalking else { return }
        heard[step] = nil
        problem = nil
        spokenWords = 0
        let count = script.words(for: step).count
        var voiced = 0.0
        while !Task.isCancelled, isTalking {
            guard (try? await Task.sleep(for: .seconds(Self.voiceTick))) != nil else { return }
            if appState.currentMicrophoneLevelDB > Self.voicedLevel { voiced += Self.voiceTick }
            let spoken = min(count, Int(voiced / Self.secondsPerWord))
            if spoken != spokenWords { spokenWords = spoken }
        }
    }

    func allowMicrophone() {
        if permissions.micStatus == .notDetermined || permissions.micStatus == nil {
            permissions.requestMic()
        } else {
            permissions.openMicSettings()
        }
    }

    func allowTyping() {
        if askedForTyping {
            permissions.openAccessibilitySettings()
        } else {
            askedForTyping = true
            permissions.requestPaste()
        }
    }

    func watchPermissions() async {
        while !Task.isCancelled {
            permissions.refresh()
            guard (try? await Task.sleep(for: .milliseconds(700))) != nil else { return }
        }
    }

    private func beginMicrophoneCheck() {
        let id = UUID()
        appState.practice.open()
        let limit = Task { [weak self] in
            guard (try? await Task.sleep(for: Self.microphoneCheckLimit)) != nil else { return }
            self?.endMicrophoneCheck()
        }
        microphoneCheck = (id, limit)
        Task { [weak self, appState] in
            let started = await appState.startVoiceSample(id)
            guard let self, self.microphoneCheck?.id == id else { return appState.cancelVoiceSample(id) }
            self.isCheckingMicrophone = started
            if !started { self.problem = appState.voiceSampleError }
        }
    }

    private func endMicrophoneCheck() {
        guard let check = microphoneCheck else { return }
        microphoneCheck = nil
        check.limit.cancel()
        isCheckingMicrophone = false
        appState.cancelVoiceSample(check.id)
    }
}

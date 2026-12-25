import Foundation

enum SettingsPreferences {
    @TaskLocal static var suiteName: String?

    static var defaults: UserDefaults {
        guard let suiteName else { return .standard }
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            preconditionFailure("Cannot open settings suite at \(suiteName)")
        }
        return defaults
    }

    static var theme: AppTheme {
        let stored = defaults.string(forKey: SettingsKeys.appTheme)
        return stored.flatMap(AppTheme.init(rawValue:)) ?? SettingsDefaults.appTheme
    }

    static var themeColors: ThemeColors {
        let theme = theme
        let stored = defaults.string(forKey: theme.colorsKey).flatMap(ThemeColors.init(rawValue:))
        guard let stored, stored.theme == theme else { return theme.defaultColors }
        return stored
    }

    static var appearanceMode: AppearanceMode {
        let stored = defaults.string(forKey: SettingsKeys.appearanceMode)
        return stored.flatMap(AppearanceMode.init(rawValue:)) ?? SettingsDefaults.appearanceMode
    }
}

/// UserDefaults keys shared between `AppState` (reads settings to drive the pipeline),
/// the settings panes (write them via `@AppStorage` bindings), and the MCP settings tools.
enum SettingsKeys {
    static let copyToClipboard = "copyToClipboard"
    static let pasteAtCursor = "pasteAtCursor"
    static let pressEnterAfterPaste = "pressEnterAfterPaste"
    static let restoreClipboard = "restoreClipboard"
    static let pasteIntoOriginApp = "pasteIntoOriginApp"
    static let launchAtLogin = "launchAtLogin"
    static let hotkeyMode = "hotkeyMode"
    static let inputDeviceID = "inputDeviceID"
    static let inputDeviceModelID = "inputDeviceModelID"
    static let keepBluetoothMicWarm = "keepBluetoothMicWarm"
    static let sttProvider = "sttProvider"
    static let sttModel = "sttModel"
    static let customBaseURL = "customBaseURL"
    static let customModelID = "customModelID"
    static let languageHint = "languageHint"
    static let personalizationVocabulary = "personalizationVocabulary"
    static let personalizationVocabularyMigrated = "personalizationVocabularyMigrated"
    static let sttVocabulary = "sttVocabulary"
    static let sttContextPrompt = "sttContextPrompt"
    static let contextUseSelectedText = "contextUseSelectedText"
    static let contextUseClipboard = "contextUseClipboard"
    static let removeFillerWords = "removeFillerWords"
    static let soundsEnabled = "soundsEnabled"
    static let startSoundName = "startSoundName"
    static let stopSoundName = "stopSoundName"
    static let completeSoundName = "completeSoundName"
    static let compressUploads = "compressUploads"
    static let maxRecordings = "maxRecordings"
    static let deleteToTrash = "deleteToTrash"
    static let recordingsPath = "recordingsPath"
    static let widgetStyle = "widgetStyle"
    static let appTheme = "appTheme"
    static let folioColors = "folioColors"
    static let prismColors = "prismColors"
    static let appearanceMode = "appearanceMode"
    static let widgetDetailedView = "widgetDetailedView"
    static let widgetOverFullScreen = "widgetOverFullScreen"
    static let widgetLiveTranscript = "widgetLiveTranscript"
    static let ttsProvider = "ttsProvider"
    static let ttsModel = "ttsModel"
    static let ttsVoice = "ttsVoice"
    static let ttsCustomVoiceID = "ttsCustomVoiceID"
    static let ttsVoiceInstructions = "ttsVoiceInstructions"
    static let mcpServerEnabled = "mcpServerEnabled"
    static let mcpServerPort = "mcpServerPort"
    static let mcpRequireAuth = "mcpRequireAuth"
    static let mcpResponseInstructions = "mcpResponseInstructions"
    static let mcpToolsSettings = "mcpToolsSettings"
    static let mcpToolsTransformations = "mcpToolsTransformations"
    static let mcpToolsRecordings = "mcpToolsRecordings"
    static let mcpToolsMeetings = "mcpToolsMeetings"
    static let mcpToolsSnippets = "mcpToolsSnippets"
    static let mcpToolsDictation = "mcpToolsDictation"
    static let debugModeEnabled = "debugModeEnabled"
    static let onboardingCompleted = "onboardingCompleted"
    static let onboardingStep = "onboardingStep"
    static let recordingsViewMode = "recordingsViewMode"
    static let meetingProvider = "meetingProvider"
    static let meetingModel = "meetingModel"
    static let meetingCustomBaseURL = "meetingCustomBaseURL"
    static let meetingCustomModelID = "meetingCustomModelID"
    static let meetingVocabulary = "meetingVocabulary"
    static let meetingSpeakerLabels = "meetingSpeakerLabels"
    static let meetingSpeakerMemory = "meetingSpeakerMemory"
    static let meetingCleanupEnabled = "meetingCleanupEnabled"
    static let meetingCleanupProvider = "meetingCleanupProvider"
    static let meetingCleanupModel = "meetingCleanupModel"
    static let meetingSummaryEnabled = "meetingSummaryEnabled"
    static let meetingSummaryProvider = "meetingSummaryProvider"
    static let meetingSummaryModel = "meetingSummaryModel"
    static let meetingAutoDetect = "meetingAutoDetect"
    static let meetingAutoStopAsk = "meetingAutoStopAsk"
    static let meetingLiveWindow = "meetingLiveWindow"
    static let meetingStartMuted = "meetingStartMuted"
    static let meetingWarnSpeakerPickup = "meetingWarnSpeakerPickup"
    static let meetingUsesDictationShortcuts = "meetingUsesDictationShortcuts"
    static let meetingPreferLocalRetry = "meetingPreferLocalRetry"
    static let meetingConfirmedDisclosure = "meetingConfirmedDisclosure"
    static let transformationsViewMode = "transformationsViewMode"
    static let snippetsViewMode = "snippetsViewMode"
    static let meetingsViewMode = "meetingsViewMode"
}

/// Single source of truth for every `@AppStorage` default across `AppState` and the settings
/// views — one constant per `SettingsKeys` member that has an explicit default, named identically
/// to it.
enum SettingsDefaults {
    // The delivery triple must equal one canonical `DeliveryMode.storage` value, or a fresh
    // install lands in a mode nobody chose. `copyToClipboard = true` alongside
    // `restoreClipboard = true` resolved to `.pasteKeep` — the transcript stayed on the clipboard
    // and the previous contents were never put back, which made the whole deferred-restore
    // machinery (marker, transient type, 4 s timer, flush-on-quit) unreachable out of the box.
    // `SettingsSchemaTests` pins the triple as a fixed point of `DeliveryMode.resolve`.
    static let copyToClipboard = false
    static let pasteAtCursor = true
    static let pressEnterAfterPaste = false
    static let restoreClipboard = true
    static let pasteIntoOriginApp = false
    static let launchAtLogin = false
    static let hotkeyMode = HotkeyMode.toggle
    static let inputDeviceID = ""
    static let inputDeviceModelID = ""
    static let keepBluetoothMicWarm = false
    static let sttProvider = STTProviderKind.local
    static let sttModel = TranscriptionCatalog.defaultModel(for: Self.sttProvider)
    static let customBaseURL = ""
    static let customModelID = ""
    static let languageHint = LanguageHint.auto
    static let personalizationVocabulary = ""
    static let personalizationVocabularyMigrated = false
    static let sttVocabulary = ""
    static let sttContextPrompt = ""
    static let contextUseSelectedText = false
    static let contextUseClipboard = false
    static let removeFillerWords = false
    static let soundsEnabled = false
    static let startSoundName = "Pop"
    static let stopSoundName = "Bottle"
    static let completeSoundName = "Glass"
    static let compressUploads = true
    static let maxRecordings = 100
    static let deleteToTrash = true
    static let recordingsPath = ""
    static let widgetStyle = WidgetStyle.fluid
    static let appTheme = AppTheme.folio
    static let folioColors = ThemeColors.lilac
    static let prismColors = ThemeColors.dusk
    static let appearanceMode = AppearanceMode.system
    static let widgetDetailedView = false
    static let widgetOverFullScreen = false
    static let widgetLiveTranscript = false
    static let ttsProvider = TTSProviderKind.system
    static let ttsModel = ""
    static let ttsVoice = ""
    static let ttsCustomVoiceID = ""
    static let ttsVoiceInstructions = ""
    static let mcpServerEnabled = true
    static let mcpServerPort = 52737
    static let mcpRequireAuth = true
    static let mcpResponseInstructions = ""
    static let mcpToolsSettings = false
    static let mcpToolsTransformations = false
    static let mcpToolsRecordings = false
    static let mcpToolsMeetings = false
    static let mcpToolsSnippets = false
    static let mcpToolsDictation = false
    static let debugModeEnabled = false
    static let onboardingCompleted = false
    static let recordingsViewMode = LibraryViewMode.list
    static let meetingProvider = MeetingProviderKind.localParakeet
    static let meetingModel = ""
    static let meetingCustomBaseURL = ""
    static let meetingCustomModelID = ""
    static let meetingVocabulary = ""
    static let meetingSpeakerLabels = true
    static let meetingSpeakerMemory = true
    static let meetingCleanupEnabled = false
    static let meetingCleanupProvider = TransformProviderKind.groq
    static let meetingCleanupModel = TranscriptionCatalog.defaultTransformModel(for: Self.meetingCleanupProvider)
    static let meetingSummaryEnabled = false
    static let meetingSummaryProvider = TransformProviderKind.local
    static let meetingSummaryModel = TranscriptionCatalog.defaultTransformModel(for: .local)
    static let meetingAutoDetect = false
    static let meetingAutoStopAsk = true
    static let meetingLiveWindow = true
    static let meetingStartMuted = false
    static let meetingWarnSpeakerPickup = true
    static let meetingUsesDictationShortcuts = true
    static let meetingPreferLocalRetry = false
    static let transformationsViewMode = LibraryViewMode.list
    static let snippetsViewMode = LibraryViewMode.list
    static let meetingsViewMode = LibraryViewMode.list
}

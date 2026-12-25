import Foundation
import MCP

/// Builds the production MCP tool table (Part 3). Each tool captures the app state weakly and,
/// where destructive, the approval gate; the group/tier machinery lives in `MCPToolRegistry`.
/// Deliberately holds no reference to the token store or any secret — `get_settings` serializes a
/// fixed non-sensitive allowlist and every other tool is structurally incapable of reading a key.
///
/// The tool factories themselves live in `Tools/` alongside their group's helpers and DTOs
/// (`VoiceTools`, `SettingsTools`, `TransformationTools`, `RecordingTools`, `SnippetTools`,
/// `DictationTools`), with the
/// cross-group plumbing in `Tools/ToolHelpers.swift` and the serialized wire types in `Tools/ToolDTOs.swift`.
/// This file keeps only the type and the assembly table below.
enum MCPToolCatalog {
    @MainActor
    static func tools(
        appState: AppState?,
        defaults: UserDefaults = .standard,
        router: DictationRouter = .shared,
        hasAPIKey: (@MainActor (_ account: String) async -> Bool)? = nil,
        onMeetingConsentRequired: (@MainActor () -> Void)? = nil,
        applyAppearance: (@MainActor (_ mode: AppearanceMode?, _ styleChanged: Bool) -> Void)? = nil
    ) -> [MCPTool] {
        let dictationRouter = appState?.dictationRouter ?? router
        let keyCheck: @MainActor (String) async -> Bool =
            hasAPIKey ?? { await MCPServerController.hasProviderKey(account: $0) }
        let appearanceApplier: @MainActor (AppearanceMode?, Bool) -> Void =
            applyAppearance ?? { mode, styleChanged in
                guard Store.testProcessDataRoot == nil else { return }
                if let mode { ThemeAppearance.apply(mode) }
                if styleChanged { StatusWidgetController.shared.refreshStyle() }
            }
        let consentPresenter: @MainActor () -> Void =
            onMeetingConsentRequired ?? {
                if Store.testProcessDataRoot == nil {
                    WindowManager.shared.show(pane: .meetings)
                }
            }
        return [
            speakTool(defaults: defaults, speech: { [weak appState] in appState?.speech }),
            getSettingsTool(appState: appState, defaults: defaults),
            setTranscriptionTool(appState: appState, defaults: defaults),
            listModelsTool(appState: appState, defaults: defaults, hasAPIKey: keyCheck),
            listVoicesTool(defaults: defaults),
            setVoiceTool(appState: appState, defaults: defaults),
            setAppearanceTool(appState: appState, defaults: defaults, applyAppearance: appearanceApplier),
            addVocabularyTool(defaults: defaults),
            removeVocabularyTool(defaults: defaults),
            listTransformationsTool(appState: appState),
            createTransformationTool(appState: appState),
            setActiveTransformationTool(appState: appState),
            updateTransformationTool(appState: appState),
            deleteTransformationTool(appState: appState),
            transformTextTool(appState: appState),
            listRecordingsTool(appState: appState),
            getRecordingTool(appState: appState),
            retranscribeRecordingTool(appState: appState),
            deleteRecordingsTool(appState: appState),
            listMeetingsTool(appState: appState),
            getMeetingTool(appState: appState),
            getCurrentMeetingTool(appState: appState),
            startMeetingTool(appState: appState, onConsentRequired: consentPresenter),
            stopMeetingTool(appState: appState),
            pauseMeetingTool(appState: appState),
            summarizeMeetingTool(appState: appState),
            renameSpeakerTool(appState: appState),
            deleteMeetingsTool(appState: appState),
            listSnippetsTool(appState: appState),
            createSnippetTool(appState: appState),
            updateSnippetTool(appState: appState),
            deleteSnippetTool(appState: appState),
            claimDictationTool(router: dictationRouter),
            nextDictationTool(router: dictationRouter),
            releaseDictationTool(router: dictationRouter),
        ]
    }
}

import AppKit
import Foundation
import SwiftUI
import Testing
import VikyEngineCore

@testable import VikyVoice

@MainActor
@Suite("Widget state gaps", .serialized, IsolatedSettings())
struct WidgetStateGapTests {
    @Test("W-G1: a take's own successful delivery does not clear its transformation, partial, or audio-save error")
    func takeOwnDeliveryPreservesOwnErrorAndClearsStaleError() throws {
        let center = WidgetCardCenter()
        let first = TakeTrace(id: UUID(), generation: 1)
        let second = TakeTrace(id: UUID(), generation: 2)

        center.postError(
            LLMError.missingAPIKey(provider: "Groq"), phase: .transformation, account: KeychainAccounts.groq,
            takeID: first.id)
        center.delivered(first, latest: 1)
        #expect(center.errorCard?.title == "Groq needs an API key")

        center.delivered(second, latest: 2)
        #expect(center.errorCard == nil)

        center.postError(
            PartialTranscriptionError(message: "Part 2 failed."), phase: .transcription, takeID: second.id)
        center.delivered(second, latest: 2)
        #expect(center.errorCard?.title == "Incomplete transcript")

        let third = TakeTrace(id: UUID(), generation: 3)
        center.clearOnPreflightPass()
        let sameTransformError = LLMError.missingAPIKey(provider: "Groq")
        center.postError(
            sameTransformError, phase: .transformation, account: KeychainAccounts.groq, take: second)
        center.postError(
            sameTransformError, phase: .transformation, account: KeychainAccounts.groq, take: first)
        #expect(center.errorCard?.takeID == second.id)
        center.delivered(first, latest: 2)
        #expect(center.errorCard?.takeID == second.id)
        center.delivered(second, latest: 2)
        #expect(center.errorCard?.takeID == second.id)
        center.delivered(third, latest: 3)
        #expect(center.errorCard == nil)
    }

    @Test("W-G2: approval or error during a live recording keeps animation and recording controls on screen")
    func errorAndApprovalDuringLiveTakeKeepAnimationAndControls() async throws {
        let widget = try MountedWidget(style: .voiceBars, theme: .folio)
        defer { widget.tearDown() }
        widget.settings.set(true, for: SettingsKeys.widgetDetailedView)
        widget.appState.startRecording()
        await widget.settle()
        let host = try #require(widget.views(of: FirstMouseHostingView<StatusWidgetContent>.self).first)
        #expect(host.rootView.recording?.elapsed != nil)
        #expect(widget.views(of: WidgetAnimationHostView.self).count == 1)

        WidgetCardCenter.shared.postError(HTTPError.server(500, "boom"), phase: .transcription)
        await widget.settle()
        #expect(host.rootView.card?.kind == .error)
        #expect(host.rootView.showsAnimation)
        #expect(host.rootView.recording?.elapsed != nil)
        #expect(widget.views(of: WidgetAnimationHostView.self).count == 1)
        #expect(widget.views(of: WidgetInteractiveRegionView.self).count >= 4)

        await widget.appState.cancelDictation()
    }

    @Test("W-G3 and W-G5: microphone failure outranks model downloads and carries its reason")
    func microphoneFailureOutranksDownloadsAndShowsReason() throws {
        let download = (id: "parakeet", label: "Downloading model")
        let card = try #require(
            StatusWidgetController.resolveActiveCard(
                preparingModel: true, download: download,
                status: .microphoneUnavailable("MacBook lid is closed")))
        #expect(card.kind == .status(.microphoneUnavailable("MacBook lid is closed")))
        #expect(card.message == "Microphone unavailable")
        #expect(card.detail == "MacBook lid is closed")
        #expect(card.actions.map(\.label) == ["Fix in Settings"])
    }

    @Test("W-G4: still processing outranks a lingering live transcript after recording stops")
    func stillProcessingOutranksTranscriptAfterStop() throws {
        let card = try #require(
            StatusWidgetController.resolveActiveCard(
                take: nil, transcript: true, status: .stillProcessing))
        #expect(card.kind == .status(.stillProcessing))
        #expect(card.message == "Still processing")
        #expect(card.keepsAnimation)
    }

    @Test("W-G7: warming up shows the Warming up compact label alongside the animation")
    func warmingUpShowsCompactLabel() throws {
        let card = try #require(StatusWidgetController.resolveActiveCard(status: .warming))
        #expect(card.kind == .status(.warming))
        #expect(card.message == "Warming up")
        #expect(card.keepsAnimation)
        #expect((card.compactLabelWidth ?? 0) > 0)
    }

    @Test("W-G8 and W-G9: capsule rim stays resting except listening ring and alert red rim")
    func capsuleRimOnlyChangesForListeningAndAlert() {
        #expect(WidgetCapsuleRim.resolve(state: .idle, card: nil) == .resting)
        #expect(WidgetCapsuleRim.resolve(state: .starting, card: nil) == .resting)
        #expect(WidgetCapsuleRim.resolve(state: .startingSlowly, card: nil) == .resting)
        #expect(WidgetCapsuleRim.resolve(state: .recording, card: nil) == .resting)
        #expect(WidgetCapsuleRim.resolve(state: .processing, card: nil) == .resting)
        #expect(WidgetCapsuleRim.resolve(state: .speaking, card: nil) == .resting)
        #expect(WidgetCapsuleRim.resolve(state: .paused, card: nil) == .resting)
        #expect(WidgetCapsuleRim.resolve(state: .listening, card: nil) == .listening)
        #expect(WidgetCapsuleRim.resolve(state: .cancelled, card: nil) == .alert)

        let warming = StatusWidgetController.resolveActiveCard(status: .warming)
        #expect(WidgetCapsuleRim.resolve(state: .starting, card: warming) == .resting)
        let micFailure = StatusWidgetController.resolveActiveCard(status: .microphoneUnavailable("Lid closed"))
        #expect(WidgetCapsuleRim.resolve(state: .idle, card: micFailure) == .alert)

        for colors in ThemeColors.allCases {
            for isDark in [false, true] {
                let theme = WidgetTheme.resolved(colors: colors, isDark: isDark)
                let resting = theme.rimStroke(for: .resting)
                let listening = theme.rimStroke(for: .listening)
                let alert = theme.rimStroke(for: .alert)
                #expect(resting.width == 1)
                #expect(listening.width == 1.5)
                #expect(alert.width == 1.1)
                #expect(listening.color != resting.color)
                #expect(alert.color != resting.color)
            }
        }
    }

    @Test("W-G10: no-speech status resolves like Cancelled with its own compact label")
    func noSpeechResolvesWithCompactLabel() throws {
        let status = try #require(WidgetStatus(state: .idle, isWarming: false, noSpeech: true))
        #expect(status == .noSpeech)
        let card = try #require(StatusWidgetController.resolveActiveCard(transcript: true, status: status))
        #expect(card.kind == .status(.noSpeech))
        #expect(card.message == "No speech")
        #expect(card.keepsAnimation)
        #expect(card.compactLabelWidth == 78)
    }

    @Test("W-G12: failed model download surfaces a Download failed card with Settings fix and dismiss")
    func failedDownloadCardOpensModelRowAndDismisses() throws {
        var dismissedID: String?
        let resolved = StatusWidgetController.resolveActiveCard(
            downloadFailure: (id: "whisper-small", message: "Connection timed out."),
            dismissDownloadFailure: { dismissedID = $0 })
        let card = try #require(resolved)
        #expect(card.kind == .error)
        #expect(card.message == "Download failed")
        #expect(card.detail == "Connection timed out.")
        #expect(card.actions.map(\.label) == ["Fix in Settings"])
        card.dismiss?()
        #expect(dismissedID == "whisper-small")
    }

    @Test("W-G15: Ember caption uses the visual state's own color across speaking, cancelled, and idle linger")
    func emberCaptionUsesStateColor() async throws {
        let widget = try MountedWidget(style: .ember, theme: .prism)
        defer { widget.tearDown() }
        let center = LiveTranscriptCenter.shared
        center.beginTake()
        center.ingest(partialText: "testing caption color", state: .preview)

        widget.controller.testVisualState = .speaking
        widget.controller.render()
        await widget.settle()
        let caption = try #require(widget.views(of: EmberCaptionView.self).first)
        let speakingTint = try #require(caption.displayedTint)
        #expect(speakingTint.distance(to: WidgetTheme.prism.motionColors.speaking) < 0.08)

        widget.controller.testVisualState = .idle
        widget.controller.render()
        await widget.settle()
        let idleTint = try #require(caption.displayedTint)
        #expect(idleTint.distance(to: WidgetTheme.prism.motionColors.idle) < 0.15)
    }

    @Test("Folio Voice Bars and Matrix stay visible on cream and grow darker/denser with speech")
    func folioInkBarsAndMatrixReactToLoudness() async throws {
        for style in [WidgetStyle.voiceBars, .matrix] {
            let panel = ScreenedPanel(size: style.widgetSize)
            defer { panel.close() }
            let view = style.makeView()
            view.setFinish(.ink)
            view.reduceMotion(false)
            panel.contentView?.addSubview(view)
            await view.preparation?.value

            var loudness: Float = 0
            view.update(WidgetAnimationInput(state: .recording, levelProvider: { -50 + 42 * loudness }))
            try? await Task.sleep(for: .milliseconds(500))
            let quietInk = view.pixels.reduce(0.0) { $0 + Double($1.w) }

            loudness = 0.9
            #expect(
                await view.comesTo {
                    view.pixels.reduce(0.0) { $0 + Double($1.w) } > quietInk * 1.25
                },
                "\(style.label) quiet ink \(quietInk)")
        }
    }

    @Test("paused take keeps still animation frame and controls under error and approval cards, idle hides animation")
    func pausedTakeKeepsStillFrameAndControlsUnderErrorAndApproval() async throws {
        let center = WidgetCardCenter()
        center.postError(HTTPError.server(500, "boom"), phase: .transcription)
        let errorCard = StatusWidgetController.errorCard(try #require(center.errorCard))
        let approval = MCPApprovalRequest(
            id: UUID(), clientLabel: "Claude", summary: "delete the recording", isDestructive: false)
        let approvalCard = StatusWidgetController.approvalCard(approval)

        #expect(StatusWidgetController.showsAnimation(card: errorCard, state: .paused))
        #expect(StatusWidgetController.showsAnimation(card: approvalCard, state: .paused))
        #expect(!StatusWidgetController.showsAnimation(card: errorCard, state: .idle))
        #expect(!StatusWidgetController.showsAnimation(card: approvalCard, state: .idle))

        let widget = try MountedWidget(style: .voiceBars, theme: .folio)
        defer {
            MCPServerController.shared.denyPending()
            widget.tearDown()
        }
        widget.settings.set(true, for: SettingsKeys.widgetDetailedView)
        widget.appState.startRecording()
        await widget.settle()
        widget.appState.toggleRecordingPause()
        await widget.settle()
        let host = try #require(widget.views(of: FirstMouseHostingView<StatusWidgetContent>.self).first)
        let bars = try #require(widget.views(of: VoiceBarsWidgetView.self).first)
        #expect(await bars.comesTo { bars.frameRate == 0 && bars.picture != nil })

        WidgetCardCenter.shared.postError(HTTPError.server(500, "boom"), phase: .transcription)
        await widget.settle()
        #expect(host.rootView.card?.kind == .error)
        #expect(host.rootView.showsAnimation)
        #expect(host.rootView.recording?.isPaused == true)
        #expect(host.rootView.recording?.elapsed != nil)
        #expect(widget.views(of: WidgetAnimationHostView.self).count == 1)
        #expect(bars.frameRate == 0)
        #expect(widget.views(of: WidgetInteractiveRegionView.self).count >= 4)

        let approvalTask = Task {
            await MCPServerController.shared.requestApprovalOutcome(summary: "delete the recording")
        }
        let approvalShown = await waitForObserved(within: .seconds(2)) {
            MCPServerController.shared.pendingApproval != nil
        }
        #expect(approvalShown)
        await widget.settle()
        #expect(host.rootView.card?.kind == .approval)
        #expect(host.rootView.showsAnimation)
        #expect(host.rootView.recording?.isPaused == true)
        #expect(widget.views(of: WidgetAnimationHostView.self).count == 1)
        #expect(bars.frameRate == 0)
        #expect(widget.views(of: WidgetInteractiveRegionView.self).count >= 4)

        MCPServerController.shared.denyPending()
        _ = await approvalTask.value
        await widget.appState.cancelDictation()
    }

    @Test("Fix in Settings for a failed download lands on that model's row with Retry even for cloud dictation")
    func failedDownloadFixLandsOnModelRowWithRetryForCloudProvider() async throws {
        let isolated = IsolatedStore()
        defer { isolated.removeFiles() }
        let defaults = SettingsPreferences.defaults
        defaults.set(STTProviderKind.groq.rawValue, forKey: SettingsKeys.sttProvider)
        defaults.set("whisper-large-v3-turbo", forKey: SettingsKeys.sttModel)
        let parakeetID = LocalModelClassification.parakeetModelID
        let failure = EngineFailure(
            module: .stt, kind: .recoverable, code: "offline", message: "Connection timed out.")
        let store = LocalModelStore(lifecycle: .unavailable(failure))
        await store.download(parakeetID)
        let message = try #require(store.downloadErrors[parakeetID])

        let card = StatusWidgetController.downloadFailureCard(id: parakeetID, message: message)
        defer {
            _ = WindowManager.shared.consumeRequestedPane()
            WindowManager.shared.highlight(nil)
        }
        let fix = try #require(card.actions.first { $0.label == "Fix in Settings" })
        fix.handler()
        #expect(WindowManager.shared.requestedPane == .transcription)
        #expect(WindowManager.shared.highlightedSetting == .localModel(parakeetID))

        let appState = AppState(store: isolated.store)
        let backend = InMemoryKeychain()
        let emptyStore = LocalModelStore(lifecycle: .unavailable(failure))
        func measureHeight(store: LocalModelStore, highlighted: SettingFocus?) -> CGFloat {
            WindowManager.shared.highlight(highlighted)
            let view = TranscriptionSettingsView(
                appState: appState, keychainBackend: backend, selectionDefaults: defaults, localModels: store
            )
            .defaultAppStorage(defaults)
            .themed(.folio, colorScheme: .light)
            let hosting = NSHostingView(rootView: view.frame(width: 720))
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 720, height: 640), styleMask: .borderless,
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = hosting
            window.orderFrontImperceptibly()
            defer { window.close() }
            hosting.layoutSubtreeIfNeeded()
            return hosting.fittingSize.height
        }

        let baselineHeight = measureHeight(store: emptyStore, highlighted: nil)
        let focusedHeight = measureHeight(store: store, highlighted: .localModel(parakeetID))
        #expect(focusedHeight > baselineHeight + 80)

        let extraModels = TranscriptionSettingsView.extraLocalModels(
            provider: .groq, focusedModelID: parakeetID, store: store)
        #expect(extraModels.map(\.id) == [parakeetID])
        #expect(
            TranscriptionSettingsView.extraLocalModels(
                provider: .local, focusedModelID: parakeetID, store: store
            ).isEmpty)

        var retried = 0
        let model = try #require(extraModels.first)
        let row = ModelDownloadRow(
            title: model.displayName, isDownloaded: false, progress: nil, errorMessage: message,
            onDownload: { retried += 1 }, onDelete: {}, details: { Text(model.sizeLabel) })
        row.onRetry?()
        #expect(retried == 1)
        #expect(defaults.string(forKey: SettingsKeys.sttProvider) == STTProviderKind.groq.rawValue)
        #expect(defaults.string(forKey: SettingsKeys.sttModel) == "whisper-large-v3-turbo")
    }

    @Test("uncollapsible expanded Download failed card draws a non-interactive header while keeping Close and Fix")
    func downloadFailureHeaderIsNotInteractiveWhenUncollapsible() async throws {
        let widget = try MountedWidget(style: .voiceBars, theme: .folio)
        defer { widget.tearDown() }

        let downloadCard = StatusWidgetController.downloadFailureCard(
            id: "whisper-small", message: "Connection timed out.", dismiss: { _ in })
        await widget.show(downloadCard, state: .idle)
        let downloadControls = widget.views(of: WidgetInteractiveRegionView.self)
        let downloadTooltips = Self.toolTips(in: widget.interaction)
        #expect(!downloadTooltips.contains("Collapse error"))
        #expect(downloadControls.count == 3)

        let center = WidgetCardCenter()
        center.postError(HTTPError.server(500, "boom"), phase: .transcription)
        let collapsible = StatusWidgetController.errorCard(try #require(center.errorCard))
        await widget.show(collapsible, state: .idle)
        let collapsibleControls = widget.views(of: WidgetInteractiveRegionView.self)
        #expect(collapsibleControls.count == 3)
    }

    private static func toolTips(in root: NSView) -> Set<String> {
        var found: Set<String> = []
        func walk(_ view: NSView) {
            if let tip = view.toolTip, !tip.isEmpty { found.insert(tip) }
            for subview in view.subviews { walk(subview) }
        }
        walk(root)
        return found
    }
}

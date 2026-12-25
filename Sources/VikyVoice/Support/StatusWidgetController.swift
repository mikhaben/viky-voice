import AppKit
import KeyboardShortcuts
import SwiftUI
import VikyEngineCore

@MainActor
final class StatusWidgetController: NSObject {
    static let shared = StatusWidgetController()

    private struct RenderKey: Equatable {
        let widgetTheme: WidgetTheme
        let rim: WidgetCapsuleRim
        let style: WidgetStyle
        let card: String?
        let badge: WidgetBadge?
        let route: String?
        let showsAnimation: Bool
        let face: String?
        let control: String?
        let hasStop: Bool
        let recording: WidgetCommand?
        let microphone: WidgetCommand?
        let recordingDetails: Bool

        func hasSameLayout(as other: RenderKey) -> Bool {
            style == other.style && card == other.card && badge == other.badge && route == other.route
                && showsAnimation == other.showsAnimation && face == other.face && control == other.control
                && hasStop == other.hasStop && recording == other.recording && microphone == other.microphone
                && recordingDetails == other.recordingDetails
        }
    }

    private static let chromeEdge: CGFloat = 2

    var meetingLiveWindow: MeetingLiveWindowController?
    var testVisualState: WidgetVisualState?
    var testCard: WidgetCard?
    var testBadge: WidgetBadge?
    var testTranscriptTask: Task<Void, Never>?

    private let slowStart: SlowStartTimer
    private let placement: WidgetPanelPlacement
    private let presentPanel: @MainActor (NSWindow) -> Void
    private var appState: AppState?
    private var dictationRouter: DictationRouter { appState?.dictationRouter ?? .shared }
    private var panel: WidgetPanel?
    private var hostingView: FirstMouseHostingView<StatusWidgetContent>?
    private var interaction: WidgetInteractionView?
    private var fullScreenVisibility: WidgetFullScreenVisibility?

    private lazy var fluidView = FluidWidgetView(frame: Self.frame(for: .fluid), theme: currentWidgetTheme())
    private lazy var matrixView = MatrixDotView(frame: Self.frame(for: .matrix), theme: currentWidgetTheme())
    private lazy var voiceBarsView = VoiceBarsWidgetView(
        frame: Self.frame(for: .voiceBars), theme: currentWidgetTheme())
    private lazy var voiceWaveView = VoiceWaveWidgetView(
        frame: Self.frame(for: .voiceWave), theme: currentWidgetTheme())
    private lazy var emberView = EmberWidgetView(frame: Self.frame(for: .ember), theme: currentWidgetTheme())
    private lazy var captionView = EmberCaptionView(widgetTheme: currentWidgetTheme())

    private var activeComponent: WidgetMotionView?
    private var appliedVisualState: WidgetVisualState?
    private var appliedWidgetTheme: WidgetTheme?
    private var appliedCaptionState: WidgetVisualState?
    private var appliedCaptionTheme: WidgetTheme?
    private var appliedKey: RenderKey?
    private var activeCard: WidgetCard?
    private var isApplyingAppearance = false
    private var appAppearanceObservation: NSKeyValueObservation?

    private var outsets = WidgetPanelGeometry.Outsets()
    private var overhang = WidgetPanelGeometry.Outsets()
    private var isShowingCaption = false
    private var keepsLeading = false
    private var refitPending = false
    private var rebuildPending = false
    private var controlsAppearance: UUID?
    private let controlsGate = WidgetControlsGate()

    private var showingStopTransient = false
    private var showingNoSpeechTransient = false
    private var lastCancellation: UUID?
    private var lastNoSpeech: UUID?
    private var pressedCommand: WidgetCommand?
    private var accessibilityCommand: WidgetCommand?
    private var stopTransientTask: Task<Void, Never>?
    private var noSpeechTransientTask: Task<Void, Never>?
    private var dismissedDownloadErrors: [String: String] = [:]

    init(
        appState: AppState? = nil,
        slowStart: SlowStartTimer = SlowStartTimer(),
        screens: @escaping @MainActor () -> [WidgetPanelPlacement.Screen] = WidgetPanelPlacement.connectedScreens,
        presentPanel: @escaping @MainActor (NSWindow) -> Void = { $0.orderFrontRegardless() }
    ) {
        self.appState = appState
        self.slowStart = slowStart
        self.presentPanel = presentPanel
        placement = WidgetPanelPlacement(screens: screens)
        super.init()
    }

    var isCaptureIdle: Bool { appState?.captureState == .idle }
    var isPanelMoving: Bool { placement.isMoving }

    func clearAllTestOverrides() {
        testVisualState = nil
        testCard = nil
        testBadge = nil
        if testTranscriptTask != nil {
            testTranscriptTask?.cancel()
            testTranscriptTask = nil
            if isCaptureIdle { LiveTranscriptCenter.shared.endTakeNow() }
        }
        render()
    }

    func configure(appState: AppState) {
        guard panel == nil else { return }
        self.appState = appState
        let style = widgetStyle
        let mode = SettingsPreferences.appearanceMode
        let panel = WidgetPanel(
            frame: placement.restore(size: style.widgetSize), collectionBehavior: collectionBehavior)
        self.panel = panel
        placement.panel = panel
        placement.onSettled = { [weak self] in self?.readyControls() }
        let initialTheme = currentWidgetTheme(mode: mode)
        let hostingView = FirstMouseHostingView(
            rootView: StatusWidgetContent(
                widgetTheme: initialTheme, style: style, componentView: component(for: style).contentView))
        isApplyingAppearance = true
        hostingView.appearance = mode.appearance
        isApplyingAppearance = false
        hostingView.onEffectiveAppearanceChange = { [weak self] in
            guard let self, !self.isApplyingAppearance else { return }
            self.render()
        }
        hostingView.sizingOptions = [.intrinsicContentSize]
        hostingView.autoresizingMask = [.width, .height]
        self.hostingView = hostingView
        appAppearanceObservation = NSApp?.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self, !self.isApplyingAppearance else { return }
                self.render()
            }
        }

        let interaction = WidgetInteractionView(frame: NSRect(origin: .zero, size: style.widgetSize))
        interaction.autoresizingMask = [.width, .height]
        hostingView.frame = interaction.bounds
        interaction.addSubview(hostingView)
        lastCancellation = appState.lastCancelledTakeID
        lastNoSpeech = appState.lastNoSpeechTakeID
        interaction.onPressBegan = { [weak self] in
            guard let self else { return }
            let command = self.primaryCommand
            let closing = self.placement.isMoving && (self.activeCard == nil || command == .start)
            self.pressedCommand = closing ? nil : command
        }
        interaction.onLeftClick = { [weak self] in
            guard let self, let command = self.pressedCommand else { return }
            self.pressedCommand = nil
            if self.primaryCommand == command { self.performCommand(command) }
        }
        interaction.onDragBegan = { [weak self] in self?.grab(at: $0) }
        interaction.onDragMoved = { [weak self] in self?.placement.drag(to: $0) }
        interaction.onDragEnded = { [weak self] in self?.drop() }
        let menu = NSMenu()
        menu.delegate = self
        interaction.contextMenu = menu
        interaction.setAccessibilityElement(true)
        interaction.setAccessibilityRole(.group)
        panel.contentView = interaction
        self.interaction = interaction

        observe()
        render()
        interaction.layoutSubtreeIfNeeded()
        presentPanel(panel)
        panel.invalidateShadow()
        refreshFullScreenBehavior()
        armTestTranscriptForcerIfNeeded()
    }

    private var widgetStyle: WidgetStyle {
        SettingsPreferences.defaults.string(forKey: SettingsKeys.widgetStyle)
            .flatMap(WidgetStyle.init(rawValue:)) ?? SettingsDefaults.widgetStyle
    }

    private var widgetOverFullScreen: Bool {
        SettingsPreferences.defaults.setting(
            SettingsKeys.widgetOverFullScreen, default: SettingsDefaults.widgetOverFullScreen)
    }

    private var widgetDetailedView: Bool {
        SettingsPreferences.defaults.bool(forKey: SettingsKeys.widgetDetailedView)
    }

    private var collectionBehavior: NSWindow.CollectionBehavior {
        widgetOverFullScreen ? [.canJoinAllSpaces, .fullScreenAuxiliary] : [.canJoinAllSpaces]
    }

    func refreshFullScreenBehavior() {
        guard let panel else { return }
        if fullScreenVisibility == nil {
            fullScreenVisibility = WidgetFullScreenVisibility(panel: panel, presentPanel: presentPanel)
        }
        fullScreenVisibility?.refresh(overFullScreen: widgetOverFullScreen)
    }

    func refreshStyle() {
        guard panel != nil else { return }
        placement.restyle(size: widgetStyle.widgetSize)
        render()
    }

    func refreshTheme() {
        guard panel != nil else { return }
        render()
    }

    private func observe() {
        observeRecurring(owner: self) { owner in
            let appState = owner.appState
            _ = appState?.presentationState
            _ = appState?.widgetMicrophoneFailure
            _ = appState?.queuedProcessingCount
            _ = appState?.processingFailureFlashActive
            _ = appState?.isStartingListening
            _ = appState?.timedTake
            _ = appState?.activeTake
            _ = appState?.processingTakeID
            _ = appState?.lastCancelledTakeID
            _ = appState?.lastNoSpeechTakeID
            _ = appState?.retranscribingIDs
            _ = appState?.sttModelWarming
            _ = appState?.sttModelPreparing
            _ = appState?.meetingCoordinator?.state
            _ = appState?.meetingCoordinator?.sourceStates
            _ = appState?.meetingCoordinator?.canControlRecording
            _ = appState?.meetingCoordinator?.isRecordingPaused
            _ = appState?.meetingCoordinator?.isMicrophoneMuted
            _ = appState?.meetingCoordinator?.canStop
            _ = appState?.speech.isSpeaking
            _ = WidgetCardCenter.shared.errorCard
            _ = MCPServerController.shared.pendingApproval
            _ = owner.dictationRouter.holder
            _ = LocalModelStore.shared.downloadProgress
            _ = LocalModelStore.shared.downloadErrors
            _ = LiveTranscriptCenter.shared.isActive
        } onChange: { owner in
            owner.render()
        }
    }

    func render() {
        guard let appState, let hostingView else { return }
        if lastCancellation != appState.lastCancelledTakeID {
            lastCancellation = appState.lastCancelledTakeID
            showCancelled()
        }
        if lastNoSpeech != appState.lastNoSpeechTakeID {
            lastNoSpeech = appState.lastNoSpeechTakeID
            showNoSpeech()
        }
        if showingStopTransient || showingNoSpeechTransient,
            appState.activeTake != nil || appState.meetingCoordinator?.isActive == true
        {
            stopTransientTask?.cancel()
            showingStopTransient = false
            noSpeechTransientTask?.cancel()
            showingNoSpeechTransient = false
        }
        let activeDownloadErrors = LocalModelStore.shared.downloadErrors
        dismissedDownloadErrors = dismissedDownloadErrors.filter { activeDownloadErrors[$0.key] == $0.value }
        let mode = SettingsPreferences.appearanceMode
        if hostingView.appearance?.name != mode.appearance?.name {
            isApplyingAppearance = true
            hostingView.appearance = mode.appearance
            isApplyingAppearance = false
        }
        let widgetTheme = currentWidgetTheme(mode: mode)
        let style = widgetStyle
        let state = testVisualState ?? currentVisualState(for: appState)
        let card = testCard ?? currentCard(for: appState, state: state)
        let rim = WidgetCapsuleRim.resolve(state: state, card: card)
        let showsRecordingControls = testVisualState == nil && testCard == nil
        let controls = showsRecordingControls ? WidgetCommand.recordingControls(in: appState) : nil
        let recording = controls.map { recordingPresentation(for: appState, pause: $0.pause, mute: $0.mute) }
        let badge = testBadge ?? currentBadge(for: appState)
        let route = dictationRouter.holder?.clientLabel
        let usesCaption = style == .ember && card?.kind == .transcript && recording?.isVisible != true
        let showsAnimation = !usesCaption && Self.showsAnimation(card: card, state: state)
        let sameTheme = appliedWidgetTheme == nil || appliedWidgetTheme == widgetTheme
        let captionTint = sameTheme && usesCaption && activeComponent === emberView ? emberView.currentTint : nil
        let motionTint =
            sameTheme && style == .ember && isShowingCaption && showsAnimation ? captionView.displayedTint : nil
        activeCard = card
        updateSignal(
            style: style, state: state, widgetTheme: widgetTheme, isDrawn: showsAnimation, appState: appState,
            carryingTint: motionTint)
        updateCaptionSignal(
            state: usesCaption ? state : nil, widgetTheme: widgetTheme, appState: appState, carryingTint: captionTint)
        updatePressAction(card: card, state: state, badge: badge, feedback: recording?.feedback)

        let key = RenderKey(
            widgetTheme: widgetTheme, rim: rim, style: style, card: card?.renderIdentity, badge: badge,
            route: route, showsAnimation: showsAnimation, face: card?.fadeIdentity, control: card?.controlIdentity,
            hasStop: card?.stop != nil, recording: controls?.pause, microphone: controls?.mute,
            recordingDetails: recording?.elapsed != nil)
        guard appliedKey != key else {
            retryRebuild()
            return
        }
        let shown = appliedKey
        let paintOnly = shown.map { $0.hasSameLayout(as: key) } ?? false
        let previous = shown == nil ? nil : displayedShape
        let ghost = paintOnly ? nil : shown.flatMap { makeGhost(of: $0, before: key, opensCaption: usesCaption) }
        appliedKey = key
        if paintOnly {
            hostingView.rootView = StatusWidgetContent(
                widgetTheme: widgetTheme, rim: rim, style: style,
                componentView: component(for: style).contentView,
                card: card, showsAnimation: showsAnimation, keepsLeading: keepsLeading,
                caption: usesCaption ? captionView : nil, badge: badge, routeLabel: route, recording: recording,
                controlsGate: controlsGate, outsets: outsets, onResize: { [weak self] in self?.scheduleRefit() })
            if shown?.widgetTheme != widgetTheme {
                panel?.invalidateShadow()
            }
            retryRebuild()
            return
        }
        keepsLeading =
            showsAnimation && shown?.showsAnimation == true
            && (card != nil || shown?.card != nil || recording?.isVisible == true || keepsLeading)
        let surfaceWidth = style.widgetSize.width + (card?.compactLabelWidth ?? 0)
        overhang = WidgetPanelGeometry.outsets(
            surfaceWidth: card == nil || card?.compactLabelWidth != nil
                ? surfaceWidth : max(surfaceWidth, WidgetRouteTag.maxWidth),
            hasBadge: badge != nil, routeTagWidth: route.map(WidgetRouteTag.width))
        outsets = usesCaption ? overhang.covering(EmberCaptionView.bleed) : overhang
        hostingView.rootView = StatusWidgetContent(
            widgetTheme: widgetTheme, rim: rim, style: style,
            componentView: component(for: style).contentView,
            card: card, showsAnimation: showsAnimation, keepsLeading: keepsLeading,
            caption: usesCaption ? captionView : nil, badge: badge, routeLabel: route, recording: recording,
            controlsGate: controlsGate, outsets: outsets, onResize: { [weak self] in self?.scheduleRefit() })
        isShowingCaption = usesCaption
        let opensRecordingDetails = key.recordingDetails && shown?.recordingDetails != true
        if opensRecordingDetails || (key.control != nil && key.control != shown?.control) {
            holdControls()
        }
        layoutPanel(from: previous)
        if let ghost { show(ghost) }
        retryRebuild()
    }

    private func currentVisualState(for appState: AppState) -> WidgetVisualState {
        let state = visualState(for: appState)
        guard let meeting = appState.widgetMeeting else { return state }
        return meeting.isRecordingPaused ? .paused : (Self.meetingVisualState(for: meeting.state) ?? state)
    }

    private func currentCard(for appState: AppState, state: WidgetVisualState) -> WidgetCard? {
        let downloadFailure: (id: String, message: String)? = LocalModelStore.shared.downloadErrors
            .keys.sorted()
            .first { id in
                LocalModelStore.shared.downloadProgress[id] == nil
                    && dismissedDownloadErrors[id] != LocalModelStore.shared.downloadErrors[id]
            }
            .flatMap { id in LocalModelStore.shared.downloadErrors[id].map { (id: id, message: $0) } }
        return Self.resolveActiveCard(
            approval: MCPServerController.shared.pendingApproval, error: WidgetCardCenter.shared.errorCard,
            meeting: meetingSnapshot(for: appState), take: appState.timedTake,
            stopTake: nil,
            transcript: LiveTranscriptCenter.shared.isActive, preparingModel: appState.sttModelPreparing,
            download: LocalModelStore.shared.downloadProgress.keys.min().map { (id: $0, label: "Downloading model") },
            downloadFailure: downloadFailure,
            dismissDownloadFailure: { [weak self] id in
                if let message = LocalModelStore.shared.downloadErrors[id] {
                    self?.dismissedDownloadErrors[id] = message
                }
                self?.render()
            },
            status: WidgetStatus(
                state: state == .paused && appState.activeTake != nil ? .recording : state,
                isWarming: appState.sttModelWarming,
                microphoneFailure: appState.presentationState == .microphoneUnavailable
                    ? appState.widgetMicrophoneFailure : nil,
                noSpeech: showingNoSpeechTransient))
    }

    private func meetingSnapshot(for appState: AppState) -> MeetingWidgetSnapshot? {
        guard let coordinator = appState.widgetMeeting, let id = coordinator.activeEntry?.id,
            let startedAt = coordinator.startedAt, let phase = MeetingWidgetPhase(coordinator.state)
        else { return nil }
        return MeetingWidgetSnapshot(
            id: id, phase: phase, startedAt: startedAt, canStop: false, showsElapsed: false,
            lostSources: MeetingWidgetSnapshot.lostSources(in: coordinator.sourceStates))
    }

    private func recordingPresentation(for appState: AppState, pause: WidgetCommand, mute: WidgetCommand)
        -> WidgetRecordingControls
    {
        let meeting = appState.widgetMeeting
        let take = appState.activeTake
        let elapsed: (@MainActor (Date) -> TimeInterval)?
        if !widgetDetailedView {
            elapsed = nil
        } else if let meeting {
            elapsed = { [weak meeting] in meeting?.recordingElapsed(at: $0) ?? 0 }
        } else if let take {
            elapsed = { (take.pausedAt ?? $0).timeIntervalSince(take.startedAt) }
        } else {
            elapsed = nil
        }
        return WidgetRecordingControls(
            isPaused: meeting?.isRecordingPaused ?? take?.isPaused ?? false,
            isMicMuted: meeting?.isMicrophoneMuted ?? appState.isRecordingMicMuted, elapsed: elapsed,
            pause: recordingAction(pause), mute: recordingAction(mute))
    }

    private func recordingAction(_ command: WidgetCommand) -> WidgetCard.Action {
        WidgetCard.Action(label: command.title, role: .ghost) { [weak self] in self?.performAvailable(command) }
    }

    private func currentBadge(for appState: AppState) -> WidgetBadge? {
        Self.resolveQueueBadge(
            recording: appState.status == .recording, queuedCount: appState.queuedProcessingCount,
            retranscribeCount: appState.retranscribingIDs.count,
            failureFlash: appState.processingFailureFlashActive)
    }

    private func currentWidgetTheme(mode: AppearanceMode? = nil) -> WidgetTheme {
        let resolvedMode = mode ?? SettingsPreferences.appearanceMode
        let appearance = hostingView?.effectiveAppearance ?? panel?.effectiveAppearance ?? NSApp?.effectiveAppearance
        return WidgetTheme.resolved(
            colors: SettingsPreferences.themeColors,
            mode: resolvedMode,
            appearance: appearance)
    }

    private func updateSignal(
        style: WidgetStyle, state: WidgetVisualState, widgetTheme: WidgetTheme, isDrawn: Bool, appState: AppState,
        carryingTint: StateColor?
    ) {
        let selected = component(for: style)
        guard isDrawn else {
            activeComponent?.update(.parked)
            activeComponent = nil
            appliedVisualState = nil
            return
        }
        let themeChanged = selected.theme != widgetTheme || appliedWidgetTheme != widgetTheme
        guard activeComponent !== selected || appliedVisualState != state || themeChanged else { return }
        if activeComponent === selected, appliedVisualState == state, themeChanged {
            appliedWidgetTheme = widgetTheme
            selected.setTheme(widgetTheme)
            return
        }
        if activeComponent !== selected { activeComponent?.update(.parked) }
        if selected.theme != widgetTheme { selected.setTheme(widgetTheme) }
        activeComponent = selected
        appliedVisualState = state
        appliedWidgetTheme = widgetTheme
        selected.update(
            WidgetAnimationInput(state: state, levelProvider: levelProvider(for: state, appState: appState)),
            carryingTint: carryingTint)
    }

    private func updateCaptionSignal(
        state: WidgetVisualState?, widgetTheme: WidgetTheme, appState: AppState, carryingTint: StateColor?
    ) {
        guard let state else {
            if appliedCaptionState != nil { captionView.park() }
            appliedCaptionState = nil
            appliedCaptionTheme = nil
            return
        }
        let themeChanged = captionView.widgetTheme != widgetTheme || appliedCaptionTheme != widgetTheme
        guard appliedCaptionState != state || themeChanged else { return }
        if captionView.widgetTheme != widgetTheme { captionView.setTheme(widgetTheme) }
        appliedCaptionState = state
        appliedCaptionTheme = widgetTheme
        let color = widgetTheme.motionColors.color(for: state, style: .ember)
        let provider: (() -> Float)? =
            switch state {
            case .recording, .listening: levelProvider(for: .recording, appState: appState)
            case .speaking: levelProvider(for: .speaking, appState: appState)
            default: nil
            }
        captionView.setSignal(
            color: color, level: provider, carryingTint: themeChanged ? nil : carryingTint,
            resetTint: themeChanged)
    }

    private func levelProvider(for state: WidgetVisualState, appState: AppState) -> (() -> Float)? {
        switch state {
        case .recording, .listening:
            { [weak appState] in
                guard let coordinator = appState?.widgetMeeting else {
                    return appState?.currentMicrophoneLevelDB ?? AudioLevelMath.unmeteredPeakLevel
                }
                return Self.meetingLevelDB(levels: coordinator.sourceLevels, states: coordinator.sourceStates)
            }
        case .speaking: { [speech = appState.speech] in speech.speechLevel }
        default: nil
        }
    }

    static func meetingVisualState(for state: MeetingCoordinatorState) -> WidgetVisualState? {
        MeetingWidgetPhase(state)?.visualState
    }

    private func component(for style: WidgetStyle) -> WidgetMotionView {
        switch style {
        case .fluid: fluidView
        case .matrix: matrixView
        case .voiceBars: voiceBarsView
        case .voiceWave: voiceWaveView
        case .ember: emberView
        }
    }

    private static func frame(for style: WidgetStyle) -> NSRect { NSRect(origin: .zero, size: style.widgetSize) }

    private func visualState(for appState: AppState) -> WidgetVisualState {
        let state: WidgetVisualState =
            appState.activeTake?.isPaused == true
            ? .paused
            : Self.resolveWidgetVisualState(
                pipeline: appState.presentationState, isSpeaking: appState.speech.isSpeaking,
                showingStopTransient: showingStopTransient)
        return slowStart.resolve(state) { [weak self] in self?.render() }
    }

    static func resolveWidgetVisualState(
        pipeline: AppState.PresentationState, isSpeaking: Bool, showingStopTransient: Bool
    ) -> WidgetVisualState {
        if showingStopTransient { return .cancelled }
        if pipeline == .starting { return .starting }
        if isSpeaking, pipeline != .recording, pipeline != .processingStalled { return .speaking }
        switch pipeline {
        case .idle, .microphoneUnavailable: return .idle
        case .starting: return .starting
        case .processing: return .processing
        case .processingStalled: return .processingStalled
        case .listening: return .listening
        case .recording: return .recording
        case .paused: return .paused
        }
    }
}

extension StatusWidgetController {
    private var displayedShape: NSRect {
        guard isShowingCaption else { return placement.surface }
        CATransaction.flush()
        return captionView.displayedCapsuleFrame.offsetBy(dx: placement.surface.minX, dy: placement.surface.minY)
    }

    private var targetShape: NSRect {
        guard isShowingCaption else { return placement.target }
        return captionView.capsuleFrame.offsetBy(dx: placement.surface.minX, dy: placement.surface.minY)
    }

    private func layoutPanel(from start: NSRect?) {
        guard let panel, let hostingView else { return }
        let fitting = hostingView.fittingSize.ceiled
        let size = CGSize(
            width: fitting.width - outsets.size.width, height: fitting.height - outsets.size.height)
        panel.hasShadow = !isShowingCaption
        placement.place(size, overhang: overhang, outsets: outsets, from: isShowingCaption ? nil : start)
        guard isShowingCaption, let activeCard else { return }
        let surface = placement.surface
        captionView.present(
            EmberCaptionView.Configuration(
                message: activeCard.message, readout: activeCard.readout, stop: activeCard.stop,
                badge: appliedKey?.badge),
            anchorX: placement.parkedBase.midX - surface.minX,
            from: start?.offsetBy(dx: -surface.minX, dy: -surface.minY))
    }

    private func makeGhost(of shown: RenderKey, before next: RenderKey, opensCaption: Bool) -> WidgetPanelGhost? {
        let switches = shown.style != next.style || isShowingCaption != opensCaption
        let keepsAnimation = shown.showsAnimation && next.showsAnimation
        let leaves = shown.face != nil && shown.face != next.face || shown.showsAnimation && !next.showsAnimation
        guard switches || leaves else { return nil }
        if isShowingCaption { return opensCaption ? nil : captionView.makeGhost() }
        guard let interaction, let hostingView else { return nil }
        var surface = WidgetPanelGeometry.contract(interaction.bounds, by: outsets)
        let anchor: WidgetPanelGhost.Anchor
        if opensCaption {
            anchor = .fill(stretches: !shown.hasStop)
        } else {
            surface = surface.insetBy(dx: Self.chromeEdge, dy: Self.chromeEdge)
            let width = shown.style.widgetSize.width
            if !switches, keepsAnimation {
                surface.origin.x += width - Self.chromeEdge
                surface.size.width -= width - Self.chromeEdge
                anchor = .leading(width)
            } else {
                anchor = .center
            }
        }
        return WidgetPanelGhost(
            of: hostingView, in: interaction.convert(surface, to: hostingView), anchor: anchor,
            topInset: opensCaption ? 0 : Self.chromeEdge,
            showsMaterial: shown.widgetTheme.usesVibrancy && (shown.style != .ember || shown.card != nil))
    }

    private func show(_ ghost: WidgetPanelGhost) {
        guard let interaction else { return }
        if isShowingCaption {
            for stale in interaction.subviews where stale is WidgetPanelGhost { stale.removeFromSuperview() }
            captionView.fade(ghost)
        } else {
            ghost.fade(over: interaction, in: WidgetPanelGeometry.contract(interaction.bounds, by: outsets))
        }
    }

    private func holdControls() {
        let appearance = UUID()
        controlsAppearance = appearance
        interaction?.controlsReadyAt = .infinity
        controlsGate.isReady = false
        CATransaction.begin()
        CATransaction.setCompletionBlock {
            MainActor.assumeIsolated { [weak self] in
                guard let self, controlsAppearance == appearance else { return }
                controlsAppearance = nil
                readyControls()
            }
        }
        hostingView?.layer?.fade(from: 1, to: 1)
        CATransaction.commit()
    }

    private func readyControls() {
        guard let interaction, interaction.controlsReadyAt == .infinity, controlsAppearance == nil, !placement.isMoving
        else { return }
        interaction.controlsReadyAt = ProcessInfo.processInfo.systemUptime
        controlsGate.isReady = true
    }

    private func scheduleRefit() {
        guard !refitPending else { return }
        refitPending = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            refitPending = false
            guard let hostingView, hostingView.fittingSize.ceiled != placement.fittedSize else { return }
            layoutPanel(from: placement.isMoving ? displayedShape : nil)
        }
    }

    private func grab(at point: NSPoint) {
        let shape = displayedShape
        placement.grab(shape, at: point)
        layoutPanel(from: shape)
    }

    private func drop() {
        let shape = displayedShape
        placement.drop(targetShape)
        layoutPanel(from: shape)
        retryRebuild()
    }

    private var isRebuildSafe: Bool {
        Self.shouldRetryRebuild(
            pending: true, captureIdle: isCaptureIdle,
            drawerVisible: activeCard.map { !$0.kind.isStatus } ?? false, status: appState?.status)
    }

    static func shouldRetryRebuild(
        pending: Bool, captureIdle: Bool, drawerVisible: Bool, status: AppState.Status?
    ) -> Bool {
        pending && captureIdle && !drawerVisible && status == .idle
    }

    private func retryRebuild() {
        if rebuildPending, isRebuildSafe { rebuildPanelIfIdle() }
    }

    func rebuildPanelIfIdle() {
        guard isRebuildSafe, !placement.isDragging else {
            rebuildPending = true
            layoutPanel(from: nil)
            return
        }
        rebuildPending = false
        guard let old = panel, let interaction else { return }
        let new = WidgetPanel(frame: old.frame, collectionBehavior: collectionBehavior)
        new.contentView = interaction
        panel = new
        placement.panel = new
        fullScreenVisibility = nil
        layoutPanel(from: nil)
        interaction.layoutSubtreeIfNeeded()
        refreshFullScreenBehavior()
        old.orderOut(nil)
        old.close()
        new.invalidateShadow()
        Log.event(.app, .notice, "widget.panel.rebuilt reason=lifecycle")
    }
}

extension StatusWidgetController {
    private func updatePressAction(
        card: WidgetCard?, state: WidgetVisualState, badge: WidgetBadge?, feedback: String?
    ) {
        guard let interaction else { return }
        let command = primaryCommand
        let message = card.flatMap { $0.message.isEmpty ? nil : $0.message }
        let title = [
            feedback ?? message ?? state.accessibilityTitle,
            card?.warnings.isEmpty == false ? card?.warnings.joined(separator: " · ") : nil,
            card?.kind.isStatus == true ? card?.detail : nil, badge?.summary,
        ]
        .compactMap(\.self).joined(separator: " · ")
        let tip = [title, command?.title].compactMap(\.self).joined(separator: " · ")
        guard interaction.toolTip != tip || accessibilityCommand != command else { return }
        accessibilityCommand = command
        interaction.toolTip = tip
        interaction.setAccessibilityLabel(title)
        interaction.setAccessibilityCustomActions(
            command.map { command in
                [
                    NSAccessibilityCustomAction(name: command.title) { [weak self] in
                        guard let self, self.primaryCommand == command else { return false }
                        self.performCommand(command)
                        return true
                    }
                ]
            })
    }

    private var primaryCommand: WidgetCommand? {
        guard let appState, testVisualState == nil, testCard == nil else { return nil }
        if let card = activeCard {
            if card.kind == .error, !card.isExpanded { return .expandError(card.identitySuffix) }
            if card.hasActions && card.kind != .timedTake && card.kind != .transcript { return nil }
        }
        if showingStopTransient || showingNoSpeechTransient { return .dismiss }
        return WidgetCommand.primary(in: appState)
    }

    private func performCommand(_ command: WidgetCommand) {
        guard let appState else { return }
        switch command {
        case .expandError: activeCard?.setExpanded?(true)
        case .start: appState.startRecording()
        case .startMeeting: WindowManager.shared.startMeetingRecording(appState.meetingCoordinator)
        case .pauseMeeting(let id), .resumeMeeting(let id):
            guard let meeting = appState.widgetMeeting, meeting.activeEntry?.id == id else { return }
            meeting.toggleRecordingPause()
        case .muteMeeting(let id, _):
            guard let meeting = appState.widgetMeeting, meeting.activeEntry?.id == id else { return }
            meeting.toggleMicrophoneMute()
        case .stopMeeting(let id):
            Task { [weak coordinator = appState.meetingCoordinator] in await coordinator?.stopRecording(id) }
        case .cancelMeeting(let id):
            guard let meeting = appState.widgetMeeting, meeting.activeEntry?.id == id else { return }
            RecordingShortcuts.confirmDiscard(meeting, id: id)
        case .pauseViky, .resumeViky: appState.togglePause()
        case .pause(let id): appState.pauseTake(id)
        case .resume(let id): appState.resumeTake(id)
        case .mute: appState.toggleRecordingMicMute()
        case .stop(let id): appState.stopTake(id)
        case .cancel(let id): appState.cancelTake(id)
        case .cancelProcessing(let id): appState.cancelProcessingTake(id)
        case .stopSpeaking: appState.speech.stop()
        case .dismiss:
            stopTransientTask?.cancel()
            showingStopTransient = false
            noSpeechTransientTask?.cancel()
            showingNoSpeechTransient = false
            render()
        }
    }

    private func showCancelled() {
        noSpeechTransientTask?.cancel()
        showingNoSpeechTransient = false
        stopTransientTask?.cancel()
        showingStopTransient = true
        stopTransientTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1250))
            guard !Task.isCancelled else { return }
            self?.showingStopTransient = false
            self?.render()
        }
    }

    private func showNoSpeech() {
        noSpeechTransientTask?.cancel()
        showingNoSpeechTransient = true
        noSpeechTransientTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1250))
            guard !Task.isCancelled else { return }
            self?.showingNoSpeechTransient = false
            self?.render()
        }
    }

    @objc private func runCommand(_ sender: NSMenuItem) {
        guard let command = sender.representedObject as? WidgetCommand else { return }
        performAvailable(command)
    }

    private func performAvailable(_ command: WidgetCommand) {
        guard let appState, WidgetCommand.available(in: appState).contains(command) else { return }
        performCommand(command)
    }

    @objc private func toggleDetailedView() {
        SettingsPreferences.defaults.set(!widgetDetailedView, forKey: SettingsKeys.widgetDetailedView)
        render()
    }

    @objc private func showSettings() { WindowManager.shared.show() }
    @objc private func stopRouting() { dictationRouter.release(reason: .released) }
    @objc private func showLiveTranscript() { meetingLiveWindow?.show() }
    @objc private func quit() { NSApplication.shared.terminate(nil) }
    @objc private func openDebugLogs() { NSWorkspace.shared.open(DebugFileSink.logsDirectory) }
}

extension StatusWidgetController: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let commands = appState.map(WidgetCommand.available(in:)) ?? []
        for command in commands where !command.isVikyPause { add(command, to: menu) }
        if let holder = dictationRouter.holder {
            add("Stop routing to \(holder.clientLabel.truncated(to: 40))", #selector(stopRouting), to: menu)
        }
        if appState?.widgetMeeting?.canStop == false, meetingLiveWindow?.hasTranscript == true {
            add("Show Live Transcript", #selector(showLiveTranscript), to: menu)
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        let detailedView = add("Detailed View", #selector(toggleDetailedView), to: menu)
        detailedView.state = widgetDetailedView ? .on : .off
        StatusMenuSelectors.shared.append(to: menu)
        menu.addItem(.separator())
        for command in commands where command.isVikyPause { add(command, to: menu) }
        if DebugSink.isEnabled {
            menu.addItem(makeTestStatesItem())
            add("Open Debug Logs", #selector(openDebugLogs), to: menu)
        }
        add("Settings…", #selector(showSettings), to: menu)
        add("Quit", #selector(quit), to: menu, key: "q")
    }

    func menuWillOpen(_ menu: NSMenu) {
        let shortcuts = Set(
            menu.items.compactMap { item in
                (item.representedObject as? WidgetCommand)?.shortcut.flatMap(RecordingShortcuts.shortcut)
            })
        let suspended = KeyboardShortcuts.Name.vikyActions.filter { name in
            guard KeyboardShortcuts.isEnabled(for: name), let shortcut = KeyboardShortcuts.Shortcut(name: name)
            else { return false }
            return shortcuts.contains(shortcut)
        }
        RecordingShortcuts.suspendForMenu(suspended)
    }

    func menuDidClose(_ menu: NSMenu) {
        RecordingShortcuts.resumeAfterMenu()
    }

    private func add(_ command: WidgetCommand, to menu: NSMenu) {
        let item = add(command.title, #selector(runCommand(_:)), to: menu)
        item.representedObject = command
        if let action = command.shortcut { item.setShortcut(RecordingShortcuts.shortcut(action)) }
    }

    @discardableResult
    private func add(_ title: String, _ action: Selector, to menu: NSMenu, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        menu.addItem(item)
        return item
    }
}

extension CGSize {
    fileprivate var ceiled: CGSize { CGSize(width: width.rounded(.up), height: height.rounded(.up)) }
}

extension WidgetVisualState {
    var accessibilityTitle: String {
        switch self {
        case .listening: "Listening"
        case .starting, .startingSlowly: "Starting microphone"
        case .recording: "Recording"
        case .processing: "Processing"
        case .processingStalled: "Still processing"
        case .speaking: "Speaking"
        case .paused: "Paused"
        case .cancelled: "Cancelled"
        default: "Viky Voice"
        }
    }
}

import AppKit
import Observation
import SwiftUI

@MainActor
@Observable
final class HostedPageThemeState {
    var theme: Theme
    var colorScheme: ColorScheme

    init(theme: Theme, colorScheme: ColorScheme) {
        self.theme = theme
        self.colorScheme = colorScheme
    }
}

@MainActor
final class HostedPageActions {
    var onSelectPane: @MainActor (Pane) -> Void

    init(onSelectPane: @escaping @MainActor (Pane) -> Void) {
        self.onSelectPane = onSelectPane
    }
}

struct HostedPageSlot<Page: MainWindowPage>: View {
    let page: Page

    var body: some View {
        page
    }
}

struct HostedPageRoot: View {
    let pane: Pane
    let themeState: HostedPageThemeState
    let visibility: PageVisibility
    let store: Store
    let appState: AppState
    let permissions: PermissionsMonitor
    let updates: UpdateChecker
    let toasts: ToastCenter
    let windowManager: WindowManager
    let keychainBackend: (any KeychainBackend)?
    let defaults: UserDefaults
    let hooks: MainWindowPageHooks
    let actions: HostedPageActions

    var body: some View {
        let customHooks = hooks === MainWindowPageHooks.live ? nil : hooks
        let _ = hooks.onHostedPageBodyEvaluated?(pane)
        ScrollViewReader { proxy in
            ShrinkingHeaderScroll {
                HostedPageHeader(
                    pane: pane,
                    title: pane.title,
                    permissions: permissions,
                    updates: updates,
                    windowManager: windowManager,
                    actions: actions
                )
            } content: {
                pageContent(hooks: customHooks)
                    .padding(themeState.theme.metrics.panePadding)
                    .environment(\.panePadding, themeState.theme.metrics.panePadding)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .modifier(
                PageDeepLinkScrollModifier(
                    proxy: proxy,
                    windowManager: windowManager,
                    visibility: visibility
                )
            )
        }
        .themed(themeState.theme, colorScheme: themeState.colorScheme)
        .defaultAppStorage(defaults)
        .environment(\.windowManager, windowManager)
        .environment(\.pageVisibility, visibility)
    }

    @ViewBuilder
    private func pageContent(hooks customHooks: MainWindowPageHooks?) -> some View {
        switch pane {
        case .recordings:
            HostedPageSlot(
                page: RecordingsListView(
                    store: store,
                    appState: appState,
                    externalPlayback: hooks.recordingsPlayback,
                    hooks: customHooks,
                    initialSearchText: windowManager.savedSearchText(for: .recordings),
                    initialExpandedPartsIDs: windowManager.savedExpandedRecordingPartIDs
                )
            )
        case .meetings:
            HostedPageSlot(
                page: MeetingsPane(
                    appState: appState,
                    externalPlayback: hooks.meetingsPlayback,
                    reviewPlayback: hooks.meetingReviewPlayback,
                    hooks: customHooks,
                    initialSearchText: windowManager.savedSearchText(for: .meetings)
                )
            )
        case .transformations:
            HostedPageSlot(
                page: TransformationsListView(
                    store: store,
                    keychainBackend: keychainBackend,
                    hooks: customHooks,
                    initialSearchText: windowManager.savedSearchText(for: .transformations)
                )
            )
        case .snippets:
            HostedPageSlot(
                page: SnippetsListView(
                    store: store,
                    hooks: customHooks,
                    initialSearchText: windowManager.savedSearchText(for: .snippets)
                )
            )
        case .general:
            HostedPageSlot(page: GeneralSettingsView(appState: appState, hooks: customHooks))
        case .appearance:
            HostedPageSlot(page: AppearanceSettingsView())
        case .recording:
            HostedPageSlot(page: RecordingSettingsView(appState: appState, hooks: customHooks))
        case .meetingSettings:
            HostedPageSlot(
                page: MeetingsSettingsView(
                    appState: appState,
                    keychainBackend: keychainBackend,
                    hooks: customHooks
                )
            )
        case .transcription:
            HostedPageSlot(
                page: TranscriptionSettingsView(
                    appState: appState,
                    keychainBackend: keychainBackend,
                    localModels: hooks.transcriptionLocalModels ?? .shared,
                    hooks: customHooks
                )
            )
        case .personalization:
            HostedPageSlot(page: PersonalizationSettingsView())
        case .voice:
            HostedPageSlot(
                page: VoiceSettingsView(
                    appState: appState,
                    keychainBackend: keychainBackend,
                    hooks: customHooks
                )
            )
        case .apiKeys:
            HostedPageSlot(
                page: APIKeysSettingsView(
                    keychainBackend: keychainBackend,
                    draftStore: hooks.apiKeyDraftStore ?? .shared,
                    toastCenter: toasts
                )
            )
        case .mcp:
            HostedPageSlot(page: MCPSettingsView(keychainBackend: keychainBackend))
        case .shortcuts:
            HostedPageSlot(page: ShortcutsSettingsView())
        case .about:
            HostedPageSlot(page: AboutView(updates: updates))
        }
    }
}

private struct PageDeepLinkScrollModifier: ViewModifier {
    let proxy: ScrollViewProxy
    let windowManager: WindowManager
    let visibility: PageVisibility
    @State private var holder = PageDataFeedHolder<SettingFocus?>()
    @State private var scrollTask = PageTaskRunner()

    func body(content: Content) -> some View {
        let feed = holder.resolve(
            visibility: visibility,
            read: { windowManager.highlightedSetting }
        )
        content
            .onChange(of: feed.value, initial: true) { _, setting in
                scheduleScroll(to: setting)
            }
            .onPageShown {
                scheduleScroll(to: windowManager.highlightedSetting)
            }
            .onDisappear {
                scrollTask.cancelAll()
                holder.stop()
            }
    }

    private func scheduleScroll(to setting: SettingFocus?) {
        scrollTask.cancelAll()
        guard visibility.isShown, let setting else { return }
        scrollTask.start {
            try? await Task.sleep(for: .milliseconds(50))
            guard !Task.isCancelled, visibility.isShown else { return }
            proxy.scrollTo(setting, anchor: .center)
        }
    }
}

private struct HeaderStatus: Equatable {
    let permissionsGranted: Bool
    let updateAvailable: Bool
}

private struct HostedPageHeader: View {
    @Environment(\.theme) private var theme
    @Environment(\.pageVisibility) private var pageVisibility
    let pane: Pane
    let title: String
    let permissions: PermissionsMonitor
    let updates: UpdateChecker
    let windowManager: WindowManager
    let actions: HostedPageActions
    @State private var holder = PageDataFeedHolder<HeaderStatus>()

    var body: some View {
        let feed = holder.resolve(
            visibility: pageVisibility,
            read: {
                HeaderStatus(permissionsGranted: permissions.allGranted, updateAvailable: updates.updateAvailable)
            }
        )
        let status = feed.value
        HStack(spacing: 10) {
            ShrinkingTitle(text: title)
            if !status.permissionsGranted {
                IconButton(
                    systemName: "exclamationmark.triangle.fill",
                    accessibilityLabel: "Permissions missing — open General",
                    size: 28,
                    iconSize: 13,
                    tint: .danger
                ) {
                    actions.onSelectPane(.general)
                }
                .help("Permissions missing — click to review in General")
                .centeredOnTitle()
            }
            Spacer(minLength: 8)
            if status.updateAvailable {
                ActionButton("Update Ready", systemImage: "arrow.down.circle", role: .primary) {
                    windowManager.show(pane: .about, focus: .softwareUpdate)
                }
            }
            IconButton(
                systemName: "xmark",
                accessibilityLabel: "Close window",
                filled: true,
                size: theme.metrics.closeButtonSize,
                iconSize: theme.id == .folio ? 13 : 12,
                hoverTint: .danger
            ) {
                windowManager.close()
            }
            .help("Close")
        }
        .padding(.horizontal, theme.metrics.paneHorizontalPadding)
        .frame(maxHeight: .infinity)
        .background(WindowDragHandle())
        .onDisappear { holder.stop() }
    }
}

final class HostedPagesContainerView: NSView {
    var onAttachToWindow: (() -> Void)?
    var onDetachFromWindow: (() -> Void)?
    var onDidLayout: (() -> Void)?

    override func layout() {
        super.layout()
        for subview in subviews where subview.frame != bounds {
            subview.frame = bounds
        }
        onDidLayout?()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            onDetachFromWindow?()
        } else {
            onAttachToWindow?()
        }
    }

    override func accessibilityChildren() -> [Any]? {
        subviews.filter { !$0.isHidden && $0.alphaValue > 0 }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        for subview in subviews.reversed() where !subview.isHidden && subview.alphaValue > 0 {
            let local = convert(point, to: subview)
            if let hit = subview.hitTest(local) {
                return hit
            }
        }
        return nil
    }
}

struct HostedPagesView: NSViewRepresentable {
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    let selection: Pane
    let store: Store
    let appState: AppState
    let permissions: PermissionsMonitor
    let updates: UpdateChecker
    let toasts: ToastCenter
    let windowManager: WindowManager
    let keychainBackend: (any KeychainBackend)?
    let defaults: UserDefaults
    let hooks: MainWindowPageHooks
    let onSelectPane: @MainActor (Pane) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> HostedPagesContainerView {
        let view = HostedPagesContainerView()
        let coordinator = context.coordinator
        coordinator.container = view
        view.onAttachToWindow = { [weak coordinator] in
            coordinator?.handleAttachToWindow()
        }
        view.onDetachFromWindow = { [weak coordinator] in
            coordinator?.dropAll()
        }
        view.onDidLayout = { [weak coordinator] in
            coordinator?.handleContainerDidLayout()
        }
        return view
    }

    func updateNSView(_ container: HostedPagesContainerView, context: Context) {
        let coordinator = context.coordinator
        coordinator.container = container
        coordinator.actions.onSelectPane = onSelectPane
        let env = Coordinator.EnvironmentSnapshot(
            theme: theme,
            colorScheme: colorScheme,
            store: store,
            appState: appState,
            permissions: permissions,
            updates: updates,
            toasts: toasts,
            windowManager: windowManager,
            keychainBackend: keychainBackend,
            defaults: defaults,
            hooks: hooks
        )
        coordinator.snapshot = env

        let lookChanged =
            coordinator.theme != nil && (coordinator.theme != theme || coordinator.colorScheme != colorScheme)
        if lookChanged {
            coordinator.movePreparedToStale()
            if let current = coordinator.activeEntry?.entry {
                current.host.appearance = Coordinator.nsAppearance(for: colorScheme)
                current.themeState.theme = theme
                current.themeState.colorScheme = colorScheme
            }
            coordinator.theme = theme
            coordinator.colorScheme = colorScheme
            coordinator.enqueueAllUnpreparedPanes()
            coordinator.noteActivity()
        } else if coordinator.theme == nil {
            coordinator.theme = theme
            coordinator.colorScheme = colorScheme
        }

        if coordinator.shown != selection {
            let hadPrevious = coordinator.activeEntry != nil
            if let previous = coordinator.activeEntry {
                coordinator.clearLiveScroll()
                Coordinator.resignFocusIfInside(previous.entry.host)
                windowManager.clearLeaveState(for: previous.pane)
                let previousMeetingWasLive =
                    previous.pane == .meetings && appState.meetingCoordinator?.isActive == true
                let hasOverlay =
                    (container.window?.sheets.isEmpty == false)
                    || (container.window?.childWindows?.isEmpty == false)
                if previousMeetingWasLive || hasOverlay {
                    previous.entry.visibility.setShown(false)
                    previous.entry.host.isHidden = true
                    previous.entry.host.removeFromSuperview()
                    if !previousMeetingWasLive {
                        coordinator.enqueuePrepare(previous.pane)
                    }
                } else {
                    coordinator.parkLeftEntry(previous.entry, pane: previous.pane, in: container)
                }
                coordinator.activeEntry = nil
            }

            let nextEntry: Coordinator.Entry
            let meetingIsLive = selection == .meetings && appState.meetingCoordinator?.isActive == true
            if let prepared = coordinator.preparedEntries.removeValue(forKey: selection) {
                if meetingIsLive {
                    prepared.host.removeFromSuperview()
                    nextEntry = buildFreshEntry(for: selection, env: env, coordinator: coordinator)
                } else {
                    prepared.visibility.setShown(true)
                    if prepared.visibility.consumeDirty() || prepared.host.needsLayout {
                        prepared.host.layoutSubtreeIfNeeded()
                    }
                    prepared.host.isHidden = false
                    hooks.onHostedPagePromoted?(selection)
                    nextEntry = prepared
                }
            } else {
                nextEntry = buildFreshEntry(for: selection, env: env, coordinator: coordinator)
            }

            coordinator.activeEntry = (selection, nextEntry)
            if nextEntry.host.superview == nil {
                if container.bounds.size != .zero {
                    nextEntry.host.frame = container.bounds
                }
                container.addSubview(nextEntry.host)
                container.needsLayout = true
            } else if container.bounds.size != .zero, nextEntry.host.frame != container.bounds {
                nextEntry.host.frame = container.bounds
            }
            if hadPrevious {
                coordinator.noteActivity()
            }
        }

        if container.window != nil {
            coordinator.handleAttachToWindow()
        }
    }

    private func buildFreshEntry(
        for pane: Pane,
        env: Coordinator.EnvironmentSnapshot,
        coordinator: Coordinator
    ) -> Coordinator.Entry {
        let entry = coordinator.makeEntry(pane: pane, isShown: true, env: env)
        hooks.onHostedPageBuilt?(pane)
        if let savedOffset = windowManager.consumeSavedScrollOffsetY(), savedOffset > 0.5 {
            coordinator.pendingScrollRestore = (pane: pane, offsetY: savedOffset, attempts: 0)
            RunLoop.main.perform { [weak coordinator] in
                MainActor.assumeIsolated {
                    coordinator?.applyPendingScrollRestore()
                }
            }
        }
        return entry
    }

    static func dismantleNSView(_ nsView: HostedPagesContainerView, coordinator: Coordinator) {
        nsView.onAttachToWindow = nil
        nsView.onDetachFromWindow = nil
        nsView.onDidLayout = nil
        coordinator.pendingScrollRestore = nil
        coordinator.dropAll()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: HostedPagesContainerView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}

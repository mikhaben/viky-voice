import AppKit
import SwiftUI
import VikyEngineAppleTTS

@MainActor
final class MainWindowPageHooks {
    var recordingsPlayback: LibraryPlaybackController?
    var meetingsPlayback: LibraryPlaybackController?
    var meetingReviewPlayback: LibraryPlaybackController?
    var copyToClipboard: (@MainActor (String) -> Void)?
    var transformRunner: TransformationEditorView.TransformRunner?
    var generalPollInterval: Duration = .milliseconds(1500)
    var onGeneralPermissionPoll: (@MainActor () -> Void)?
    var generalLoginStateProvider: (@MainActor () -> LoginItem.RegistrationState)?
    var recordingDeviceLoader: (@Sendable () -> [MicrophoneDevice])?
    var voiceSystemVoiceLoader: (@Sendable () -> [STTModelOption])?
    var voiceGoogleVoiceLoader: (@Sendable (String) async throws -> [GoogleVoice])?
    var transcriptionLocalModels: LocalModelStore?
    var onTranscriptionModelRefresh: (@MainActor () -> Void)?
    var onTranscriptionBodyEvaluated: (@MainActor () -> Void)?
    var onMeetingModelRefresh: (@MainActor () -> Void)?
    var onVoiceModelRefresh: (@MainActor () -> Void)?
    var apiKeyDraftStore: APIKeyDraftStore?
    var onHostedPageBuilt: (@MainActor (Pane) -> Void)?
    var onHostedPagePrepared: (@MainActor (Pane) -> Void)?
    var onHostedPagePromoted: (@MainActor (Pane) -> Void)?
    var onHostedPageBodyEvaluated: (@MainActor (Pane) -> Void)?
    var onPageDataEvaluated: (@MainActor (Pane) -> Void)?
    var onQuietLoopWake: (@MainActor () -> Void)?
    var initialWarmDelay: Duration = .milliseconds(50)
    var initialWarmStepDelay: Duration = .milliseconds(16)
    var quietPrepareDelay: Duration = .milliseconds(1200)
    var typingQuietDelay: Duration = .milliseconds(1200)
    var pressedMouseButtons: @MainActor () -> Int = { NSEvent.pressedMouseButtons }

    static let live = MainWindowPageHooks()

    init() {}
}

struct MainWindowView: View {
    @Bindable var store: Store
    let appState: AppState
    @State private var selection: Pane
    private let permissions = PermissionsMonitor.shared
    private let updates = UpdateChecker.shared
    private let toasts = ToastCenter.shared
    private let windowManager: WindowManager
    private let keychainBackend: (any KeychainBackend)?
    private let defaults: UserDefaults

    init(
        appState: AppState,
        initialPane: Pane = .recordings,
        windowManager: WindowManager = .shared,
        keychainBackend: (any KeychainBackend)? = nil,
        defaults: UserDefaults = SettingsPreferences.defaults
    ) {
        self.store = appState.store
        self.appState = appState
        self._selection = State(initialValue: initialPane)
        self.windowManager = windowManager
        self.keychainBackend = keychainBackend
        self.defaults = defaults
    }

    var body: some View {
        MainWindowShell(
            store: store,
            appState: appState,
            selection: $selection,
            permissions: permissions,
            updates: updates,
            toasts: toasts,
            windowManager: windowManager,
            keychainBackend: keychainBackend,
            defaults: defaults
        )
        .themed()
        .defaultAppStorage(defaults)
    }
}

struct MainWindowShell: View {
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var store: Store
    let appState: AppState
    @Binding var selection: Pane
    let permissions: PermissionsMonitor
    let updates: UpdateChecker
    let toasts: ToastCenter
    var windowManager: WindowManager = .shared
    var keychainBackend: (any KeychainBackend)? = nil
    var defaults: UserDefaults = SettingsPreferences.defaults
    var hooks: MainWindowPageHooks = .live
    @State private var sidebarOverflows = false

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            if theme.id == .prism {
                Rectangle()
                    .fill(.fill(.divider))
                    .frame(width: 1)
            }
            contentColumn
        }
        .frame(minWidth: 720, minHeight: 610)
        .background { Surface(kind: .window) }
        .overlay {
            if theme.id == .folio {
                PaperGrainOverlay()
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: theme.metrics.windowRadius, style: .continuous))
        .environment(\.windowManager, windowManager)
        .task {
            PermissionsMonitor.shared.refresh()
            LoginItemStore.shared.refresh()
            KeyPresenceStore.store(for: keychainBackend).refreshAllKnown()
            SystemSounds.warm()
            AppDataLocationsStore.shared.warm()
            RecordingMicrophoneCache.warm()
            if let pane = windowManager.consumeRequestedPane() { selection = pane }
            windowManager.recordSelectedPane(selection)
        }
        .task(id: theme.id) {
            await WidgetStylePreviewCache.shared.warm(theme.id.widgetFinish)
        }
        .onChange(of: selection) { _, pane in
            windowManager.recordSelectedPane(pane)
        }
        .onChange(of: windowManager.requestedPane) {
            if let pane = windowManager.consumeRequestedPane() { selection = pane }
        }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            WindowDragHandle()
                .frame(height: theme.id == .folio ? 16 : 10)
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: theme.id == .folio ? 12 : 13) {
                        sidebarSection("Library", panes: Pane.library)
                        sidebarSection("Settings", panes: Pane.settings)
                    }
                    .padding(.horizontal, theme.id == .folio ? 14 : 11)
                    .padding(.top, theme.id == .folio ? 4 : 2)
                    .padding(.bottom, 2)
                }
                .clipped()
                .scrollIndicators(.automatic)
                .onScrollGeometryChange(for: Bool.self) { geometry in
                    geometry.contentSize.height > geometry.containerSize.height + 1
                } action: { _, overflows in
                    if sidebarOverflows != overflows { sidebarOverflows = overflows }
                }
                .onChange(of: selection) { _, pane in
                    guard sidebarOverflows, Pane.library.contains(pane) || Pane.settings.contains(pane) else { return }
                    proxy.scrollTo(pane)
                }
                .task {
                    guard sidebarOverflows, Pane.library.contains(selection) || Pane.settings.contains(selection) else {
                        return
                    }
                    await Task.yield()
                    proxy.scrollTo(selection)
                }
            }
            RowDivider()
                .opacity(theme.id == .prism ? 0.6 : 0.35)
                .padding(.horizontal, theme.id == .folio ? 16 : 11)
            footerAccountCard
                .padding(.horizontal, theme.id == .folio ? 14 : 11)
                .padding(.top, 8)
                .padding(.bottom, theme.id == .folio ? 12 : 11)
        }
        .frame(width: theme.metrics.sidebarWidth)
        .frame(maxHeight: .infinity)
    }

    private func sidebarSection(_ title: String, panes: [Pane]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .textRole(.sidebarSection)
                .foregroundStyle(theme.id == .folio ? .ink(.sidebarLabel) : .ink(.faint))
                .padding(.horizontal, theme.id == .folio ? 14 : 10)
                .padding(.bottom, theme.id == .folio ? 3 : 2)
            ForEach(panes) { pane in
                SidebarRow(
                    pane: pane,
                    isSelected: pane == selection
                ) {
                    selection = pane
                }
                .equatable()
                .padding(.bottom, pane == Pane.settings.last ? 12 : 0)
                .id(pane)
            }
        }
    }

    private var footerAccountCard: some View {
        SidebarAccountCard(
            isSelected: selection == .about,
            status: UpdateStatus(state: updates.checkState)
        ) {
            selection = .about
        }
        .equatable()
    }

    private var contentColumn: some View {
        let inset = theme.metrics.pageInset
        return ZStack(alignment: .bottom) {
            HostedPagesView(
                selection: selection,
                store: store,
                appState: appState,
                permissions: permissions,
                updates: updates,
                toasts: toasts,
                windowManager: windowManager,
                keychainBackend: keychainBackend,
                defaults: defaults,
                hooks: hooks,
                onSelectPane: { selection = $0 }
            )
            ToastOverlay(center: toasts)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { Surface(kind: .page) }
        .clipShape(RoundedRectangle(cornerRadius: theme.metrics.pageRadius, style: .continuous))
        .padding(.top, inset)
        .padding(.trailing, inset)
        .padding(.bottom, inset)
    }
}

private struct SidebarRow: View, Equatable {
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let pane: Pane
    let isSelected: Bool
    let action: () -> Void
    @State private var hovering = false

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.pane == rhs.pane && lhs.isSelected == rhs.isSelected
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.metrics.sidebarItemRadius, style: .continuous)
        Button(action: action) {
            HStack(spacing: theme.id == .folio ? 10 : 11) {
                Image(systemName: pane.icon)
                    .iconRole(.sidebar)
                    .foregroundStyle(iconColor)
                    .frame(width: 22, height: 22, alignment: .center)
                    .clipped()
                Text(pane.title)
                    .textRole(.sidebarItem)
                    .fontWeight(isSelected ? .semibold : (theme.id == .folio ? .semibold : .medium))
                    .foregroundStyle(labelColor)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, theme.id == .folio ? 14 : 10)
            .frame(height: theme.metrics.sidebarRowHeight - 3)
            .background { rowBackground(shape: shape) }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .pointerOnHover { hovering = $0 }
        .animation(theme.motion.animation(.quick, reduceMotion: reduceMotion), value: hovering)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var iconColor: Color {
        switch theme.id {
        case .folio:
            if isSelected { return theme.color(.onSidebarSelected, for: colorScheme) }
            return hovering
                ? theme.color(.sidebarBrand, for: colorScheme)
                : theme.color(.sidebarLabel, for: colorScheme)
        case .prism:
            if isSelected { return theme.color(.accent, for: colorScheme) }
            return hovering
                ? theme.color(.title, for: colorScheme)
                : theme.color(.sidebarLabel, for: colorScheme)
        }
    }

    private var labelColor: Color {
        switch theme.id {
        case .folio:
            if isSelected { return theme.color(.onSidebarSelected, for: colorScheme) }
            return hovering
                ? theme.color(.sidebarBrand, for: colorScheme)
                : theme.color(.sidebarLabel, for: colorScheme)
        case .prism:
            if isSelected || hovering { return theme.color(.onSidebarSelected, for: colorScheme) }
            return theme.color(.sidebarLabel, for: colorScheme)
        }
    }

    @ViewBuilder
    private func rowBackground(shape: RoundedRectangle) -> some View {
        if isSelected {
            switch theme.id {
            case .folio:
                shape
                    .fill(.fill(.sidebarSelected))
                    .shadow(color: theme.color(.shadow, for: colorScheme), radius: 7, x: 0, y: 3)
                    .overlay {
                        shape.strokeBorder(
                            LinearGradient(
                                colors: [
                                    theme.color(.topHighlight, for: colorScheme),
                                    theme.color(.bottomEdge, for: colorScheme),
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 1
                        )
                    }
            case .prism:
                shape
                    .fill(.fill(.sidebarSelected))
                    .overlay {
                        shape.strokeBorder(.fill(.selectedRim), lineWidth: 1)
                    }
            }
        } else if hovering {
            shape.fill(.fill(.sidebarHover))
        } else {
            Color.clear
        }
    }
}

private struct SidebarAccountCard: View, Equatable {
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isSelected: Bool
    let status: UpdateStatus
    let action: () -> Void
    @State private var hovering = false

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.isSelected == rhs.isSelected
            && lhs.status == rhs.status
    }

    var body: some View {
        let radius: CGFloat = theme.id == .folio ? 18 : 15
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let iconSize: CGFloat = theme.id == .folio ? 38 : 34
        let iconRadius: CGFloat = theme.id == .folio ? 11 : 9

        Button(action: action) {
            HStack(spacing: theme.id == .folio ? 10 : 11) {
                Image(nsImage: BrandAssets.sidebarIcon(for: theme, scheme: colorScheme))
                    .resizable()
                    .frame(width: iconSize, height: iconSize)
                    .clipShape(.rect(cornerRadius: iconRadius, style: .continuous))
                    .shadow(
                        color: theme.color(.shadow, for: colorScheme).opacity(0.45),
                        radius: 4,
                        x: 0,
                        y: 2
                    )
                VStack(alignment: .leading, spacing: 2) {
                    Text("Viky Voice")
                        .textRole(.brandTitle)
                        .foregroundStyle(.ink(.sidebarBrand))
                    HStack(spacing: 5) {
                        if status != .unknown, theme.id == .prism || status != .upToDate {
                            Circle()
                                .fill(.ink(status.inkRole))
                                .frame(width: 6, height: 6)
                        }
                        Text(status.label)
                            .textRole(.caption)
                            .foregroundStyle(statusTextInk)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 8)
            .background {
                if isSelected || hovering {
                    shape.fill(.fill(.sidebarHover))
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .pointerOnHover { hovering = $0 }
        .animation(theme.motion.animation(.quick, reduceMotion: reduceMotion), value: hovering)
        .accessibilityLabel("Viky Voice, \(status.label)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var statusTextInk: ThemeInk {
        switch status {
        case .failed: theme.id == .folio ? .ink(.sidebarDanger) : .ink(.danger)
        case .updateAvailable: theme.id == .folio ? .ink(.sidebarBrand) : .ink(.accent)
        case .unknown, .checking: theme.id == .folio ? .ink(.sidebarLabel) : .ink(.faint)
        case .upToDate: .ink(.sidebarLabel)
        }
    }
}

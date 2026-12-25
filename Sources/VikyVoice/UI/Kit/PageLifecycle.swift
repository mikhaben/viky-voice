import Observation
import SwiftUI

@MainActor
final class PageVisibility {
    private(set) var isShown: Bool
    private(set) var wasEverShown: Bool
    private var dirty = false
    private var handlers: [UUID: @MainActor (Bool) -> Void] = [:]

    init(isShown: Bool = true) {
        self.isShown = isShown
        self.wasEverShown = isShown
    }

    func markDirty() {
        dirty = true
    }

    func consumeDirty() -> Bool {
        defer { dirty = false }
        return dirty
    }

    func setShown(_ shown: Bool) {
        guard isShown != shown else { return }
        isShown = shown
        if shown { wasEverShown = true }
        let snapshot = Array(handlers.values)
        for handler in snapshot {
            handler(shown)
        }
    }

    @discardableResult
    func observe(_ handler: @escaping @MainActor (Bool) -> Void) -> UUID {
        let id = UUID()
        handlers[id] = handler
        return id
    }

    func removeObserver(_ id: UUID) {
        handlers.removeValue(forKey: id)
    }
}

extension EnvironmentValues {
    @Entry var pageVisibility: PageVisibility? = nil
}

@MainActor
final class PageTaskRunner {
    private var tasks: [Task<Void, Never>] = []

    func start(_ operation: @escaping @MainActor () async -> Void) {
        tasks.append(Task { await operation() })
    }

    func cancelAll() {
        for task in tasks {
            task.cancel()
        }
        tasks.removeAll()
    }
}

@MainActor
private final class PageShownSubscription {
    private weak var visibility: PageVisibility?
    private var token: UUID?
    private var handler: (@MainActor () -> Void)?

    deinit {
        if let visibility, let token {
            MainActor.assumeIsolated {
                visibility.removeObserver(token)
            }
        }
    }

    func attach(to visibility: PageVisibility?, handler: @escaping @MainActor () -> Void) {
        self.handler = handler
        guard let visibility else {
            detach()
            return
        }
        if self.visibility === visibility, token != nil { return }
        detach()
        self.visibility = visibility
        token = visibility.observe { [weak self] shown in
            if shown { self?.handler?() }
        }
    }

    func detach() {
        if let visibility, let token {
            visibility.removeObserver(token)
        }
        token = nil
        visibility = nil
    }
}

private struct PageShownObserverModifier: ViewModifier {
    @Environment(\.pageVisibility) private var pageVisibility
    let handler: @MainActor () -> Void
    @State private var subscription = PageShownSubscription()

    func body(content: Content) -> some View {
        subscription.attach(to: pageVisibility, handler: handler)
        return
            content
            .onAppear {
                subscription.attach(to: pageVisibility, handler: handler)
            }
            .onDisappear {
                subscription.detach()
            }
    }
}

@MainActor
private final class PageHiddenSubscription {
    private weak var visibility: PageVisibility?
    private var token: UUID?
    private var handler: (@MainActor () -> Void)?

    deinit {
        if let visibility, let token {
            MainActor.assumeIsolated {
                visibility.removeObserver(token)
            }
        }
    }

    func attach(to visibility: PageVisibility?, handler: @escaping @MainActor () -> Void) {
        self.handler = handler
        guard let visibility else {
            detach()
            return
        }
        if self.visibility === visibility, token != nil { return }
        detach()
        self.visibility = visibility
        token = visibility.observe { [weak self] shown in
            if !shown { self?.handler?() }
        }
    }

    func detach() {
        if let visibility, let token {
            visibility.removeObserver(token)
        }
        token = nil
        visibility = nil
    }
}

private struct PageHiddenObserverModifier: ViewModifier {
    @Environment(\.pageVisibility) private var pageVisibility
    let handler: @MainActor () -> Void
    @State private var subscription = PageHiddenSubscription()

    func body(content: Content) -> some View {
        subscription.attach(to: pageVisibility, handler: handler)
        return
            content
            .onAppear {
                subscription.attach(to: pageVisibility, handler: handler)
            }
            .onDisappear {
                subscription.detach()
            }
    }
}

@MainActor
private final class PageAppearGate {
    private weak var visibility: PageVisibility?
    private var token: UUID?
    private var mounted = false
    private var action: (@MainActor () -> Void)?

    deinit {
        if let visibility, let token {
            MainActor.assumeIsolated {
                visibility.removeObserver(token)
            }
        }
    }

    func updateAction(_ action: @escaping @MainActor () -> Void) {
        self.action = action
    }

    func handleAppear(visibility: PageVisibility?, action: @escaping @MainActor () -> Void) {
        self.action = action
        mounted = true
        attach(to: visibility)
        if visibility?.isShown ?? true {
            action()
        }
    }

    func handleDisappear() {
        mounted = false
        detach()
    }

    private func attach(to visibility: PageVisibility?) {
        guard let visibility else {
            detach()
            return
        }
        if self.visibility === visibility, token != nil { return }
        detach()
        self.visibility = visibility
        token = visibility.observe { [weak self] shown in
            guard let self, shown, self.mounted else { return }
            self.action?()
        }
    }

    private func detach() {
        if let visibility, let token {
            visibility.removeObserver(token)
        }
        token = nil
        visibility = nil
    }
}

private struct PageAppearModifier: ViewModifier {
    @Environment(\.pageVisibility) private var pageVisibility
    let action: @MainActor () -> Void
    @State private var gate = PageAppearGate()

    func body(content: Content) -> some View {
        gate.updateAction(action)
        return
            content
            .onAppear {
                gate.handleAppear(visibility: pageVisibility, action: action)
            }
            .onDisappear {
                gate.handleDisappear()
            }
    }
}

@MainActor
private final class PageTaskGate {
    private weak var visibility: PageVisibility?
    private var token: UUID?
    private var mounted = false
    private var task: Task<Void, Never>?
    private var priority: TaskPriority = .userInitiated
    private var action: (@MainActor () async -> Void)?

    deinit {
        MainActor.assumeIsolated {
            task?.cancel()
            if let visibility, let token {
                visibility.removeObserver(token)
            }
        }
    }

    func update(priority: TaskPriority, action: @escaping @MainActor () async -> Void) {
        self.priority = priority
        self.action = action
    }

    func handleAppear(
        visibility: PageVisibility?,
        priority: TaskPriority,
        action: @escaping @MainActor () async -> Void
    ) {
        self.priority = priority
        self.action = action
        mounted = true
        attach(to: visibility)
        if visibility?.isShown ?? true {
            restart()
        }
    }

    func handleIDChange(visibility: PageVisibility?) {
        guard mounted, visibility?.isShown ?? true else { return }
        restart()
    }

    func handleDisappear() {
        mounted = false
        task?.cancel()
        task = nil
        detach()
    }

    private func restart() {
        task?.cancel()
        guard let action else {
            task = nil
            return
        }
        task = Task(priority: priority) { @MainActor in
            await action()
        }
    }

    private func attach(to visibility: PageVisibility?) {
        guard let visibility else {
            detach()
            return
        }
        if self.visibility === visibility, token != nil { return }
        detach()
        self.visibility = visibility
        token = visibility.observe { [weak self] shown in
            guard let self else { return }
            if shown, self.mounted {
                self.restart()
            } else if !shown {
                self.task?.cancel()
                self.task = nil
            }
        }
    }

    private func detach() {
        if let visibility, let token {
            visibility.removeObserver(token)
        }
        token = nil
        visibility = nil
    }
}

private struct PageTaskModifier<ID: Equatable>: ViewModifier {
    @Environment(\.pageVisibility) private var pageVisibility
    let id: ID
    let priority: TaskPriority
    let action: @MainActor () async -> Void
    @State private var gate = PageTaskGate()

    func body(content: Content) -> some View {
        gate.update(priority: priority, action: action)
        return
            content
            .onAppear {
                gate.handleAppear(visibility: pageVisibility, priority: priority, action: action)
            }
            .onChange(of: id) { _, _ in
                gate.handleIDChange(visibility: pageVisibility)
            }
            .onDisappear {
                gate.handleDisappear()
            }
    }
}

extension View {
    func onPageShown(_ handler: @escaping @MainActor () -> Void) -> some View {
        modifier(PageShownObserverModifier(handler: handler))
    }

    func onPageHidden(_ handler: @escaping @MainActor () -> Void) -> some View {
        modifier(PageHiddenObserverModifier(handler: handler))
    }

    func onPageAppear(_ action: @escaping @MainActor () -> Void) -> some View {
        modifier(PageAppearModifier(action: action))
    }

    func pageTask(
        priority: TaskPriority = .userInitiated,
        _ action: @escaping @MainActor () async -> Void
    ) -> some View {
        modifier(PageTaskModifier(id: 0, priority: priority, action: action))
    }

    func pageTask<ID: Equatable>(
        id: ID,
        priority: TaskPriority = .userInitiated,
        _ action: @escaping @MainActor () async -> Void
    ) -> some View {
        modifier(PageTaskModifier(id: id, priority: priority, action: action))
    }
}

@MainActor
protocol MainWindowPage: View {
    associatedtype PageContent: View
    static var pane: Pane { get }
    var pageVisibility: PageVisibility? { get }
    @ViewBuilder var pageContent: PageContent { get }
    func handlePageShown()
}

extension MainWindowPage {
    var body: some View {
        pageContent
            .onPageShown(handlePageShown)
    }
}

@MainActor
private protocol PageObservationTarget: AnyObject, Sendable {
    func handleObservationChange(generation: Int)
}

@MainActor
@Observable
final class PageDataFeed<Value: Equatable>: PageObservationTarget {
    private(set) var value: Value
    @ObservationIgnored private var isShown: Bool
    @ObservationIgnored private let read: @MainActor () -> Value
    @ObservationIgnored private let onEvaluated: (@MainActor () -> Void)?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private weak var visibility: PageVisibility?
    @ObservationIgnored private var visibilityToken: UUID?

    init(
        visibility: PageVisibility?,
        initialRead: (@MainActor () -> Value)? = nil,
        read: @escaping @MainActor () -> Value,
        onEvaluated: (@MainActor () -> Void)? = nil
    ) {
        self.visibility = visibility
        self.isShown = visibility?.isShown ?? true
        self.read = read
        self.onEvaluated = onEvaluated
        let seedRead = initialRead ?? read
        self.value = withObservationTracking {
            seedRead()
        } onChange: {
        }
        self.visibilityToken = visibility?.observe { [weak self] shown in
            self?.setShown(shown)
        }
        if isShown {
            Task { @MainActor [weak self] in
                guard let self, self.isShown else { return }
                self.refreshAndTrack()
            }
        }
    }

    func stop() {
        generation += 1
        isShown = false
        if let visibility, let visibilityToken {
            visibility.removeObserver(visibilityToken)
        }
        visibilityToken = nil
        visibility = nil
    }

    fileprivate func handleObservationChange(generation activeGeneration: Int) {
        guard isShown, generation == activeGeneration else { return }
        refreshAndTrack()
    }

    private func setShown(_ shown: Bool) {
        guard isShown != shown else { return }
        isShown = shown
        if shown {
            refreshAndTrack()
        } else {
            generation += 1
        }
    }

    private func refreshAndTrack() {
        generation += 1
        let activeGeneration = generation
        let target: any PageObservationTarget = self
        let latest = withObservationTracking {
            read()
        } onChange: { [weak target] in
            Task { @MainActor [weak target] in
                target?.handleObservationChange(generation: activeGeneration)
            }
        }
        if value != latest {
            value = latest
            visibility?.markDirty()
            onEvaluated?()
        }
    }
}

@MainActor
final class PageDataFeedHolder<Value: Equatable> {
    var feed: PageDataFeed<Value>?

    func resolve(
        visibility: PageVisibility?,
        pane: Pane? = nil,
        hooks: MainWindowPageHooks? = nil,
        initialRead: (@MainActor () -> Value)? = nil,
        read: @escaping @MainActor () -> Value
    ) -> PageDataFeed<Value> {
        if let feed { return feed }
        let onEvaluated: (@MainActor () -> Void)? =
            if let pane, let hooks {
                { hooks.onPageDataEvaluated?(pane) }
            } else {
                nil
            }
        let created = PageDataFeed(
            visibility: visibility,
            initialRead: initialRead,
            read: read,
            onEvaluated: onEvaluated
        )
        feed = created
        return created
    }

    func stop() {
        feed?.stop()
        feed = nil
    }
}

@MainActor
enum MainWindowPageRegistry {
    static func pageType(for pane: Pane) -> any MainWindowPage.Type {
        switch pane {
        case .recordings: RecordingsListView.self
        case .meetings: MeetingsPane.self
        case .transformations: TransformationsListView.self
        case .snippets: SnippetsListView.self
        case .general: GeneralSettingsView.self
        case .appearance: AppearanceSettingsView.self
        case .recording: RecordingSettingsView.self
        case .meetingSettings: MeetingsSettingsView.self
        case .transcription: TranscriptionSettingsView.self
        case .personalization: PersonalizationSettingsView.self
        case .voice: VoiceSettingsView.self
        case .apiKeys: APIKeysSettingsView.self
        case .mcp: MCPSettingsView.self
        case .shortcuts: ShortcutsSettingsView.self
        case .about: AboutView.self
        }
    }
}

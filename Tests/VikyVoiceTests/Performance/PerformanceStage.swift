import AppKit
import Observation
import SwiftUI
import VikyEngineCore

@testable import VikyVoice

struct PerformanceEmptyKeychain: KeychainBackend {
    func copyMatching(_ query: [String: Any]) -> (OSStatus, AnyObject?) { (errSecItemNotFound, nil) }
    func add(_ attributes: [String: Any]) -> OSStatus { errSecSuccess }
    func update(_ query: [String: Any], _ changes: [String: Any]) -> OSStatus { errSecSuccess }
    func delete(_ query: [String: Any]) -> OSStatus { errSecSuccess }
}

struct PerformanceLook: CaseIterable, Sendable {
    let theme: AppTheme
    let mode: AppearanceMode

    var name: String { "\(theme.rawValue)-\(mode.rawValue)" }

    static let allCases: [PerformanceLook] = AppTheme.allCases.flatMap { theme in
        [AppearanceMode.light, .dark].map { PerformanceLook(theme: theme, mode: $0) }
    }
}

@MainActor
enum PerformanceEventLoop {
    struct NotRunning: Error {}

    static func start() async throws {
        guard !NSApp.isRunning else { return }
        RunLoop.main.perform { MainActor.assumeIsolated { NSApp.run() } }
        for _ in 0..<200 where !NSApp.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        guard NSApp.isRunning else { throw NotRunning() }
    }
}

@MainActor
@Observable
final class PerformanceSelection {
    var pane: Pane = .recordings
}

struct PerformanceRoot: View {
    let store: Store
    let appState: AppState
    let keychainBackend: any KeychainBackend
    let defaults: UserDefaults
    @Bindable var selection: PerformanceSelection

    var body: some View {
        MainWindowShell(
            store: store, appState: appState, selection: $selection.pane, permissions: .shared, updates: .shared,
            toasts: .shared, keychainBackend: keychainBackend, defaults: defaults
        )
        .themed()
        .defaultAppStorage(defaults)
    }
}

@MainActor
final class PerformanceStage {
    let window: GlassWindow
    let host: NSView
    let selection = PerformanceSelection()
    let store: Store
    let appState: AppState
    let coordinator: MeetingCoordinator
    let longMeeting: UUID
    let recorder = RunLoopRecorder()
    let defaults: UserDefaults
    let keychainBackend: any KeychainBackend = PerformanceEmptyKeychain()
    private let root: URL
    private var settledAt: Double?

    init(recordings: Int, look: PerformanceLook, meetings: Int = 20, mounted: Bool = true) async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        try await PerformanceEventLoop.start()
        TestDataRoot.activate()
        defaults = SettingsPreferences.defaults
        defaults.set(look.theme.rawValue, forKey: SettingsKeys.appTheme)
        defaults.set(look.mode.rawValue, forKey: SettingsKeys.appearanceMode)
        root = TestDataRoot.url.appending(path: "performance-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let history = PerformanceData.recordings(count: recordings)
        let presets = PerformanceData.presets()
        let snippets = PerformanceData.snippets()
        store = Store(load: { Store.LoadedData(recordings: history, transformations: presets, snippets: snippets) })
        store.recordingsFileOverride = root.appending(path: "recordings.json")
        store.transformationsFileOverride = root.appending(path: "transformations.json")
        store.snippetsFileOverride = root.appending(path: "snippets.json")
        await store.whenLoaded()
        appState = AppState(store: store)
        let meetingStore = MeetingStore(rootURL: root.appending(path: "Meetings"))
        coordinator = makeTestMeetingCoordinator(
            root: root.appending(path: "Meetings"), appState: appState, store: meetingStore
        ) { _, _, _ in ScriptedMeetingSession() }
        appState.configureMeetingCoordinator(coordinator)
        longMeeting = try await PerformanceData.seedMeetings(count: meetings, in: meetingStore)
        let hosting = WindowManager.makeHostingView(
            rootView: PerformanceRoot(
                store: store, appState: appState, keychainBackend: keychainBackend, defaults: defaults,
                selection: selection
            ))
        host = hosting
        window = WindowManager.makeWindow()
        window.ignoresMouseEvents = true
        if mounted {
            window.contentView = host
            window.center()
            window.orderFrontImperceptibly()
            await settle()
        }
    }

    func tearDown() {
        recorder.invalidate()
        window.contentView = nil
        window.close()
        try? FileManager.default.removeItem(at: root)
    }

    func settle(afterChange: Bool = false, quiet: Double = 160, limit: Double = 2500) async {
        let started = PerformanceMeters.now()
        if !afterChange, let settledAt, recorder.passes.last?.end ?? 0 <= settledAt, started - settledAt < 40 { return }
        defer { settledAt = PerformanceMeters.now() }
        var lastActivity = started
        var seen = recorder.passes.count
        while PerformanceMeters.now() - started < limit {
            try? await Task.sleep(for: .milliseconds(12))
            if recorder.passes.count != seen {
                seen = recorder.passes.count
                lastActivity = PerformanceMeters.now()
            } else if PerformanceMeters.now() - lastActivity > quiet {
                return
            }
        }
    }

    func measure(_ change: () -> Void) async -> PerformanceSample {
        await settle()
        recorder.reset()
        let instructions = PerformanceMeters.instructions()
        let counts = PerformanceMeters.mainThreadCounts()
        let cpu = PerformanceMeters.mainThreadMilliseconds()
        let started = PerformanceMeters.now()
        change()
        recorder.recordNextCommit()
        await settle(afterChange: true)
        let passes = recorder.passes
        let first = recorder.firstFrame?.counts ?? counts
        let last = PerformanceMeters.mainThreadCounts()
        return PerformanceSample(
            firstFrame: (recorder.firstFrame?.end ?? started) - started,
            settled: (passes.last?.end ?? started) - started,
            mainCPU: PerformanceMeters.mainThreadMilliseconds() - cpu,
            longest: passes.map(\.cpu).max() ?? 0,
            frames: Double(passes.count),
            megaInstructions: Double(PerformanceMeters.instructions() - instructions) / 1e6,
            mainInstructions: Double(last.instructions - counts.instructions) / 1e6,
            mainCycles: Double(last.cycles - counts.cycles) / 1e6,
            firstInstructions: Double(first.instructions - counts.instructions) / 1e6)
    }

    func writePicture(_ name: String) throws {
        guard let folder = PerformanceRun.value("VIKY_UI_PERF_PICTURES"),
            let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)
        else { return }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])?
            .write(to: URL(fileURLWithPath: folder).appending(path: "\(name).png"))
    }

    var scrollViews: [NSScrollView] {
        var found: [NSScrollView] = []
        var stack: [NSView] = [host]
        while let view = stack.popLast() {
            guard !view.isHidden else { continue }
            if let scroll = view as? NSScrollView { found.append(scroll) }
            stack.append(contentsOf: view.subviews)
        }
        return found
    }

    func moveMouse(to point: NSPoint) {
        guard
            let event = NSEvent.mouseEvent(
                with: .mouseMoved, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)
        else { return }
        window.sendEvent(event)
    }

    var textField: NSTextField? {
        var stack: [NSView] = [host]
        while let view = stack.popLast() {
            guard !view.isHidden else { continue }
            if let field = view as? NSTextField, field.isEditable { return field }
            stack.append(contentsOf: view.subviews)
        }
        return nil
    }

    var pageScroll: NSScrollView? {
        scrollViews
            .filter { $0.frame.width > 300 && travel($0) > 1 }
            .max { travel($0) < travel($1) }
    }

    func travel(_ scroll: NSScrollView) -> CGFloat {
        (scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.height
    }

    func scroll(_ scroll: NSScrollView, to offset: CGFloat) {
        scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX, y: offset))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    func scrollThrough(step: CGFloat, frames: Int) async -> [String: Double]? {
        guard let scroll = pageScroll else { return nil }
        await settle()
        let restGPU = PerformanceMeters.windowServerGPU()
        let restStart = PerformanceMeters.now()
        try? await Task.sleep(for: .milliseconds(700))
        let restRate = (PerformanceMeters.windowServerGPU() - restGPU) / (PerformanceMeters.now() - restStart)
        recorder.reset()
        let driver = FrameDriver(view: host)
        let serverGPU = PerformanceMeters.windowServerGPU()
        let instructions = PerformanceMeters.instructions()
        let counts = PerformanceMeters.mainThreadCounts()
        let cpu = PerformanceMeters.mainThreadMilliseconds()
        var offset = scroll.contentView.bounds.minY
        var direction: CGFloat = 1
        var perFrame: [Double] = []
        var lastCPU = cpu
        let started = PerformanceMeters.now()
        await driver.run(frames: frames) { [self] in
            let current = PerformanceMeters.mainThreadMilliseconds()
            perFrame.append(current - lastCPU)
            lastCPU = current
            if offset + step * direction > travel(scroll) || offset + step * direction < 0 { direction *= -1 }
            offset += step * direction
            self.scroll(scroll, to: offset)
        }
        let elapsed = PerformanceMeters.now() - started
        let last = PerformanceMeters.mainThreadCounts()
        let addedGPU = PerformanceMeters.windowServerGPU() - serverGPU - restRate * elapsed
        let sorted = perFrame.dropFirst().sorted()
        let count = Double(frames)
        return [
            "cpuPerFrame": (PerformanceMeters.mainThreadMilliseconds() - cpu) / count,
            "cpuP50": sorted[sorted.count / 2],
            "cpuP95": sorted[Int(Double(sorted.count) * 0.95)],
            "cpuMax": sorted.last ?? 0,
            "mainInstructionsPerFrame": Double(last.instructions - counts.instructions) / 1e6 / count,
            "mainCyclesPerFrame": Double(last.cycles - counts.cycles) / 1e6 / count,
            "megaInstructionsPerFrame": Double(PerformanceMeters.instructions() - instructions) / 1e6 / count,
            "passesPerFrame": Double(recorder.passes.count) / count,
            "ticksPerSecond": count / elapsed * 1000,
            "windowServerGPUPerFrame": addedGPU / count,
            "over8ms": Double(perFrame.count { $0 > 8.33 }),
        ]
    }
}

struct PerformanceSample: Encodable {
    let firstFrame: Double
    let settled: Double
    let mainCPU: Double
    let longest: Double
    let frames: Double
    let megaInstructions: Double
    let mainInstructions: Double
    let mainCycles: Double
    let firstInstructions: Double

    private static let fields: [(String, @Sendable (PerformanceSample) -> Double)] = [
        ("firstFrame", { $0.firstFrame }), ("settled", { $0.settled }), ("mainCPU", { $0.mainCPU }),
        ("longest", { $0.longest }), ("frames", { $0.frames }),
        ("megaInstructions", { $0.megaInstructions }), ("mainInstructions", { $0.mainInstructions }),
        ("mainCycles", { $0.mainCycles }), ("firstInstructions", { $0.firstInstructions }),
    ]

    static func medians(_ samples: [PerformanceSample]) -> [String: Double] {
        var result: [String: Double] = ["runs": Double(samples.count)]
        for (name, read) in fields {
            let values = samples.map(read).sorted()
            guard !values.isEmpty else { continue }
            result[name] = values[values.count / 2]
            if name == "mainCPU" {
                result["mainCPUMin"] = values.first
                result["mainCPUMax"] = values.last
            }
        }
        return result
    }
}

@MainActor
final class FrameDriver: NSObject {
    private let view: NSView
    private var link: CADisplayLink?
    private var remaining = 0
    private var action: (() -> Void)?
    private var finished: CheckedContinuation<Void, Never>?

    init(view: NSView) { self.view = view }

    func run(frames: Int, _ action: @escaping () -> Void) async {
        remaining = frames
        self.action = action
        let link = view.displayLink(target: self, selector: #selector(tick))
        self.link = link
        await withCheckedContinuation { continuation in
            finished = continuation
            link.add(to: .main, forMode: .common)
        }
    }

    @objc private func tick() {
        guard remaining > 0 else { return }
        remaining -= 1
        action?()
        guard remaining == 0 else { return }
        link?.invalidate()
        link = nil
        action = nil
        finished?.resume()
        finished = nil
    }
}

enum PerformanceData {
    private static let words = """
        we should ship the folio theme first and then look at every library screen because the header shrinks while \
        scrolling and the list keeps its place after a search so nobody loses the recording they were reading when \
        the meeting ended early on friday and the notes were still open in another window
        """.split(separator: " ").map(String.init)

    static func text(words count: Int, seed: Int) -> String {
        var parts: [String] = []
        parts.reserveCapacity(count)
        for index in 0..<count { parts.append(words[(seed &* 31 &+ index &* 7 &+ index / 5) % words.count]) }
        return parts.joined(separator: " ").capitalized(with: nil) + "."
    }

    static func recordings(count: Int) -> [RecordingEntry] {
        let now = Date(timeIntervalSince1970: 1_724_500_000)
        return (0..<count).map { index in
            RecordingEntry(
                id: UUID(), date: now.addingTimeInterval(Double(-index) * 1_900), duration: Double(6 + index % 90),
                transcript: index % 23 == 7 ? "" : text(words: 14 + index * 13 % 120, seed: index),
                transformedText: index % 3 == 0 ? text(words: 12 + index * 11 % 90, seed: index + 3) : nil,
                provider: index % 2 == 0 ? "Parakeet" : "Groq",
                model: index % 2 == 0 ? "Parakeet TDT v3" : "whisper-large-v3-turbo",
                errorMessage: index % 23 == 7 ? "Groq rejected the API key." : nil, fileName: "take-\(index).m4a")
        }
    }

    static func presets() -> [TransformationPreset] {
        (0..<8).map {
            TransformationPreset(
                id: UUID(), name: "Preset \($0)", provider: .groq,
                model: TranscriptionCatalog.defaultTransformModel(for: .groq), systemPrompt: text(words: 30, seed: $0))
        }
    }

    static func snippets() -> [Snippet] {
        (0..<20).map { Snippet(triggers: ["snippet \($0)"], expansion: text(words: 20, seed: $0)) }
    }

    static func segments(count: Int) -> [MeetingTranscriptSegment] {
        (0..<count).compactMap { index in
            MeetingTranscriptSegment(
                source: index % 3 == 0 ? .microphone : .system, startSeconds: Double(index) * 5,
                endSeconds: Double(index) * 5 + 4.5, text: text(words: 8 + index * 7 % 34, seed: index),
                speakerID: index % 3 == 0 ? nil : "speaker-\(index % 4)")
        }
    }

    @MainActor
    static func seedMeetings(count: Int, in store: MeetingStore) async throws -> UUID {
        var longest = UUID()
        for index in 0..<count {
            let isLong = index == count - 1
            var entry = try await store.begin(
                provider: MeetingProviderSnapshot(provider: .localParakeet),
                startedAt: Date(timeIntervalSince1970: 1_724_500_000 + Double(index) * 86_400),
                processing: MeetingProcessingSnapshot(
                    speakerLabels: true, cleanupEnabled: false, cleanupProvider: .groq, cleanupModel: "llama",
                    summaryModelID: LocalTextModelCatalog.qwen3Instruct.id))
            entry.state = .completed
            entry.enhancement = .done
            entry.primaryTranscriptionComplete = true
            entry.segments = segments(count: isLong ? 1_440 : 240)
            entry.durationSeconds = Double(entry.segments.count) * 5
            try await store.persist(entry)
            if isLong { longest = entry.id }
        }
        return longest
    }
}

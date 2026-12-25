import AppKit
import SwiftUI
import Testing

@testable import VikyVoice

@Suite("Welcome renders", .serialized, .timeLimit(.minutes(5)), IsolatedSettings())
@MainActor
struct WelcomeRenderTests {
    private struct Look {
        let colors: ThemeColors
        let isDark: Bool
        var slug: String { "\(colors.rawValue)-\(isDark ? "dark" : "light")" }
    }

    private static let first = Look(colors: .lilac, isDark: false)
    private static let inspected = [
        first, Look(colors: .carbon, isDark: true), Look(colors: .dusk, isDark: true),
        Look(colors: .flare, isDark: false),
    ]

    private let isolated = IsolatedStore()

    @Test("renders every step and state of the tour when VIKY_WELCOME_RENDERS is set")
    func renderIfRequested() async throws {
        guard let path = ProcessInfo.processInfo.environment["VIKY_WELCOME_RENDERS"], !path.isEmpty else { return }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        _ = NSApplication.shared
        LoginItemStore.setProbeForTesting(status: { (true, .notRegistered) }, update: { $0 ? .enabled : .disabled })
        LoginItemStore.shared.refresh()
        #expect(await waitForObserved(within: .seconds(1)) { LoginItemStore.shared.isInstalled == true })
        defer {
            PermissionsMonitor.setProbeForTesting(nil)
            LoginItemStore.setProbeForTesting(status: nil)
        }
        try await renderSteps(to: folder)
        try await renderStates(to: folder)
        try await renderSizes(to: folder)
    }

    private var appState: AppState { AppState(store: isolated.store) }

    private func renderSteps(to folder: URL) async throws {
        await WelcomeFixtures.allow(microphone: .authorized, typing: true)
        for look in Self.inspected {
            for step in WelcomeStep.allCases {
                let model = WelcomeFixtures.model(appState, at: step)
                try await render(model, look: look, name: "step\(step.index)-\(step.rawValue)", to: folder)
            }
        }
        for colors in ThemeColors.allCases {
            for isDark in [false, true] {
                let model = WelcomeFixtures.model(appState, at: .look)
                try await render(model, look: Look(colors: colors, isDark: isDark), name: "look", to: folder)
            }
        }
    }

    private func renderStates(to folder: URL) async throws {
        let state = self.appState
        await WelcomeFixtures.allow(microphone: .authorized, typing: true)
        let speech: [(String, WelcomeModel.SpeechReadiness)] = [
            ("downloading", .downloading(0.62)), ("checking", .checking),
            ("failed", .failed("The download stopped because the internet connection was lost.")),
        ]
        for (name, readiness) in speech {
            let model = WelcomeFixtures.model(state, at: .firstWords, speech: readiness)
            try await render(model, name: "words-\(name)", to: folder)
        }
        let heard = WelcomeFixtures.model(state, at: .firstWords)
        heard.meetCaptureNeed()
        heard.receive(.typed(text: "Hi Viky, I’m Sam and I write far too many emails.", seconds: 3.6))
        try await render(heard, name: "words-heard", to: folder)
        let long = WelcomeFixtures.model(state, at: .firstWords)
        long.meetCaptureNeed()
        long.receive(
            .typed(
                text: Array(repeating: "I kept talking because it was fun and nobody stopped me.", count: 7)
                    .joined(separator: " "), seconds: 31))
        try await render(long, name: "words-long", to: folder)
        let silent = WelcomeFixtures.model(state, at: .firstWords)
        silent.meetCaptureNeed()
        silent.receive(.nothingHeard)
        try await render(silent, name: "words-silent", to: folder)
        let typed = WelcomeFixtures.model(state, at: .typing)
        typed.meetCaptureNeed()
        typed.receive(.typed(text: "Running ten minutes late, grab us a table by the window.", seconds: 3))
        try await render(typed, name: "typing-typed", to: folder)
        for sheet in [WelcomeModel.Sheet.shortcut, .cloud] {
            let model = WelcomeFixtures.model(state, at: .firstWords)
            model.sheet = sheet
            try await render(model, name: "sheet-\(sheet)", to: folder)
        }
        for rewrite in WelcomeRewrite.allCases {
            let model = WelcomeFixtures.model(state, at: .rewrite)
            model.rewrite = rewrite
            try await render(model, name: "rewrite-\(rewrite)", to: folder)
        }
        for scene in WelcomeScene.allCases {
            let model = WelcomeFixtures.model(state, at: .more)
            model.scene = scene
            try await render(model, name: "more-\(scene)", to: folder)
        }
        state.togglePause()
        try await render(WelcomeFixtures.model(state, at: .firstWords), name: "words-paused", to: folder)
        state.togglePause()
        await WelcomeFixtures.allow(microphone: .notDetermined, typing: false)
        try await render(WelcomeFixtures.model(state, at: .microphone), name: "mic-ask", to: folder)
        try await render(WelcomeFixtures.model(state, at: .typing), name: "typing-ask", to: folder)
        await WelcomeFixtures.allow(microphone: .denied, typing: true)
        try await render(WelcomeFixtures.model(state, at: .microphone), name: "mic-blocked", to: folder)
        try await render(WelcomeFixtures.model(state, at: .typing), name: "typing-no-mic", to: folder)
    }

    private func renderSizes(to folder: URL) async throws {
        await WelcomeFixtures.allow(microphone: .authorized, typing: true)
        for size in [
            CGSize(width: WindowManager.minimumSize.width, height: WindowManager.minimumSize.height),
            CGSize(width: 1280, height: 800), CGSize(width: 2560, height: 1440),
        ] {
            for step in WelcomeStep.allCases {
                try await render(
                    WelcomeFixtures.model(appState, at: step), size: size,
                    name: "size\(Int(size.width))-\(step.index)", to: folder)
            }
        }
    }

    private func render(
        _ model: WelcomeModel, look: Look = first, size: CGSize = WindowManager.defaultSize, name: String,
        to folder: URL
    ) async throws {
        let defaults = SettingsPreferences.defaults
        defaults.set(look.colors.theme.rawValue, forKey: SettingsKeys.appTheme)
        let colorsKey = look.colors.theme == .folio ? SettingsKeys.folioColors : SettingsKeys.prismColors
        defaults.set(look.colors.rawValue, forKey: colorsKey)
        defaults.set(
            (look.isDark ? AppearanceMode.dark : .light).rawValue, forKey: SettingsKeys.appearanceMode)
        let stage = WelcomeStageState()
        let host = NSHostingView(
            rootView: WelcomeView(model: model, stageState: stage, animates: false, defaults: defaults))
        host.sizingOptions = []
        host.appearance = NSAppearance(named: look.isDark ? .darkAqua : .aqua)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontImperceptibly()
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(60))
        host.layoutSubtreeIfNeeded()
        CATransaction.flush()
        let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: image)
        let data = try #require(image.representation(using: .png, properties: [:]))
        try data.write(to: folder.appending(path: "\(name)-\(look.slug).png"))
    }
}

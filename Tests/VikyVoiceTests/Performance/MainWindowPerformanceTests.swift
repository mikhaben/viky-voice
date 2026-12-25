import AppKit
import SwiftUI
import Testing

@testable import VikyVoice

@MainActor
@Suite("Main window performance", .serialized, .enabled(if: PerformanceRun.isRequested), IsolatedSettings())
struct MainWindowPerformanceTests {
    @Test("opening, closing and reopening the window", .enabled(if: PerformanceRun.includes("open")))
    func open() async throws {
        for look in PerformanceRun.looks {
            let stage = try await PerformanceStage(recordings: 500, look: look, mounted: false)
            defer { stage.tearDown() }
            let manager = WindowManager(
                defaults: stage.defaults,
                keychainBackend: stage.keychainBackend,
                presentWindow: { window in
                    window.ignoresMouseEvents = true
                    window.orderFrontImperceptibly()
                },
                onCloseWindow: {}
            )
            manager.configure(appState: stage.appState)
            defer { manager.close() }
            let first = await stage.measure { manager.show() }
            PerformanceRun.report("open.first", look, PerformanceSample.medians([first]))
            var reopened: [PerformanceSample] = []
            for _ in 0..<PerformanceRun.repeats {
                manager.close()
                await stage.settle()
                reopened.append(await stage.measure { manager.show() })
            }
            PerformanceRun.report("open.again", look, PerformanceSample.medians(reopened))
            for pane in [Pane.general, .appearance, .meetings] {
                _ = await stage.measure { manager.show(pane: pane) }
            }
            try? await Task.sleep(for: .milliseconds(300))
            let openFootprint = PerformanceMeters.footprintMegabytes()
            manager.close()
            await stage.settle()
            try? await Task.sleep(for: .milliseconds(800))
            let closedFootprint = PerformanceMeters.footprintMegabytes()
            PerformanceRun.report(
                "memory.windowLifecycle", look,
                [
                    "openMegabytes": openFootprint,
                    "closedMegabytes": closedFootprint,
                    "reclaimedMegabytes": openFootprint - closedFootprint,
                ])
        }
    }

    @Test("switching pages", .enabled(if: PerformanceRun.includes("switch")))
    func switchPages() async throws {
        for look in PerformanceRun.looks {
            let stage = try await PerformanceStage(recordings: 500, look: look)
            defer { stage.tearDown() }
            let order = Pane.allCases.filter { $0 != .recordings } + [.recordings]
            for pane in order {
                let sample = await stage.measure { stage.selection.pane = pane }
                PerformanceRun.report("switch.first.\(pane.rawValue)", look, PerformanceSample.medians([sample]))
            }
            var samples: [Pane: [PerformanceSample]] = [:]
            for _ in 0..<PerformanceRun.repeats {
                for pane in order {
                    samples[pane, default: []].append(await stage.measure { stage.selection.pane = pane })
                }
            }
            if PerformanceRun.value("VIKY_UI_PERF_PICTURES") != nil {
                for pane in order {
                    _ = await stage.measure { stage.selection.pane = pane }
                    try stage.writePicture("switch-\(look.name)-\(pane.rawValue)")
                }
            }
            PerformanceRun.report(
                "memory.switched", look, ["footprintMegabytes": PerformanceMeters.footprintMegabytes()])
            for pane in order {
                PerformanceRun.report(
                    "switch.again.\(pane.rawValue)", look, PerformanceSample.medians(samples[pane] ?? []))
            }
        }
    }

    @Test("what each page puts on screen", .enabled(if: PerformanceRun.includes("layers")))
    func layers() async throws {
        for look in PerformanceRun.looks {
            let stage = try await PerformanceStage(recordings: 500, look: look)
            defer { stage.tearDown() }
            for pane in Pane.allCases {
                _ = await stage.measure { stage.selection.pane = pane }
                PerformanceRun.report("layers.\(pane.rawValue)", look, LayerCensus(stage.window.contentView))
            }
        }
    }

    @Test("GPU time to draw each page once", .enabled(if: PerformanceRun.includes("gpu")))
    func drawing() async throws {
        for look in PerformanceRun.looks {
            for pane in [Pane.recordings, .general, .appearance] {
                let stage = try await PerformanceStage(recordings: 500, look: look)
                defer { stage.tearDown() }
                _ = await stage.measure { stage.selection.pane = pane }
                stage.window.contentView = nil
                guard let layer = stage.host.layer, let meter = LayerRenderMeter(layer: layer, scale: 2) else {
                    Issue.record("No layer to draw for \(pane.rawValue)")
                    continue
                }
                var runs: [Double] = []
                for _ in 0..<PerformanceRun.repeats {
                    runs.append(await meter.gpuMillisecondsPerFrame(frames: 60))
                }
                runs.sort()
                PerformanceRun.report(
                    "gpu.\(pane.rawValue)", look,
                    ["median": runs[runs.count / 2], "min": runs[0], "max": runs[runs.count - 1]])
                if let folder = PerformanceRun.value("VIKY_UI_PERF_PICTURES") {
                    try meter.writePicture(
                        to: URL(fileURLWithPath: folder).appending(path: "\(look.name)-\(pane.rawValue).png"))
                }
            }
        }
    }

    @Test("scrolling pages", .enabled(if: PerformanceRun.includes("scroll")))
    func scrollPages() async throws {
        for look in PerformanceRun.looks {
            for count in PerformanceRun.recordingCounts {
                let stage = try await PerformanceStage(recordings: count, look: look)
                defer { stage.tearDown() }
                let panes: [Pane] =
                    count == PerformanceRun.recordingCounts.first
                    ? [.recordings, .general, .appearance, .voice, .transcription, .meetings] : [.recordings]
                for pane in panes {
                    _ = await stage.measure { stage.selection.pane = pane }
                    await scroll(stage, "scroll.\(pane.rawValue).\(count)", look)
                }
                guard count == PerformanceRun.recordingCounts.first else { continue }
                _ = await stage.measure { stage.coordinator.openMeetingID = stage.longMeeting }
                await scroll(stage, "scroll.meeting.1440", look)
            }
        }
    }

    private func scroll(_ stage: PerformanceStage, _ name: String, _ look: PerformanceLook) async {
        if let header = await stage.scrollThrough(step: 1, frames: 48) {
            PerformanceRun.report("\(name).header", look, header)
        }
        if let page = await stage.scrollThrough(step: 24, frames: 240) {
            PerformanceRun.report(name, look, page)
        } else {
            PerformanceRun.report("\(name).fits", look, ["runs": 0])
        }
    }

    @Test("hovering, pressing, typing and opening a meeting", .enabled(if: PerformanceRun.includes("controls")))
    func controls() async throws {
        for look in PerformanceRun.looks {
            let stage = try await PerformanceStage(recordings: PerformanceRun.recordingCounts.last ?? 500, look: look)
            defer { stage.tearDown() }
            stage.selection.pane = .general
            await stage.settle(afterChange: true)
            var hovers: [PerformanceSample] = []
            for step in 0..<12 {
                let point = NSPoint(x: 90, y: 660 - CGFloat(step) * 40)
                hovers.append(await stage.measure { stage.moveMouse(to: point) })
            }
            PerformanceRun.report("hover.sidebar", look, PerformanceSample.medians(hovers))
            hovers.removeAll()
            for step in 0..<12 {
                let point = NSPoint(x: 850, y: 600 - CGFloat(step) * 44)
                hovers.append(await stage.measure { stage.moveMouse(to: point) })
            }
            PerformanceRun.report("hover.page", look, PerformanceSample.medians(hovers))
            var presses: [PerformanceSample] = []
            for index in 0..<6 {
                presses.append(
                    await stage.measure {
                        stage.defaults.set(index.isMultiple(of: 2), forKey: SettingsKeys.pressEnterAfterPaste)
                    })
            }
            PerformanceRun.report("toggle.general", look, PerformanceSample.medians(presses))

            stage.selection.pane = .recordings
            await stage.settle(afterChange: true)
            if let field = stage.textField, stage.window.makeFirstResponder(field) {
                await stage.settle(afterChange: true)
                var keys: [PerformanceSample] = []
                for letter in "header" {
                    keys.append(
                        await stage.measure {
                            (field.currentEditor() as? NSTextView)?.insertText(
                                String(letter), replacementRange: NSRange(location: NSNotFound, length: 0))
                        })
                }
                PerformanceRun.report("type.recordings", look, PerformanceSample.medians(keys))
                PerformanceRun.report("type.recordings.first", look, PerformanceSample.medians([keys[0]]))
            }

            stage.selection.pane = .meetings
            await stage.settle(afterChange: true)
            var opened: [PerformanceSample] = []
            var closed: [PerformanceSample] = []
            for _ in 0..<PerformanceRun.repeats {
                opened.append(await stage.measure { stage.coordinator.openMeetingID = stage.longMeeting })
                closed.append(await stage.measure { stage.coordinator.openMeetingID = nil })
            }
            PerformanceRun.report("meeting.open.1440", look, PerformanceSample.medians(opened))
            PerformanceRun.report("meeting.close", look, PerformanceSample.medians(closed))
        }
    }

    @Test("an open window left alone", .enabled(if: PerformanceRun.includes("idle")))
    func idle() async throws {
        for look in PerformanceRun.looks {
            let stage = try await PerformanceStage(recordings: 500, look: look)
            defer { stage.tearDown() }
            for pane in Pane.allCases {
                _ = await stage.measure { stage.selection.pane = pane }
                try await Task.sleep(for: .milliseconds(600))
                stage.recorder.reset()
                let cpu = PerformanceMeters.processMilliseconds()
                let instructions = PerformanceMeters.instructions()
                try await Task.sleep(for: .seconds(3))
                PerformanceRun.report(
                    "idle.\(pane.rawValue)", look,
                    [
                        "cpuMillisecondsPerSecond": (PerformanceMeters.processMilliseconds() - cpu) / 3,
                        "megaInstructionsPerSecond": Double(PerformanceMeters.instructions() - instructions) / 3e6,
                        "passes": Double(stage.recorder.passes.count),
                    ])
            }
        }
    }

    @Test("widget style previews", .enabled(if: PerformanceRun.includes("preview")))
    func previews() async throws {
        _ = NSApplication.shared
        for (finish, colors) in [(WidgetFinish.ink, ThemeColors.lilac), (.glow, .dusk)] {
            for style in WidgetStyle.allCases {
                _ = try? await WidgetRendererCache.shared.renderer(
                    for: previewShader(style), finish: finish)
            }
            let cache = WidgetStylePreviewCache()
            for style in WidgetStyle.allCases {
                let started = PerformanceMeters.now()
                _ = cache.image(for: style, colors: colors, isDark: finish == .glow)
                PerformanceRun.report(
                    "preview.\(finish).\(style.rawValue)", nil,
                    ["wall": PerformanceMeters.now() - started])
            }
        }
    }

    private func previewShader(_ style: WidgetStyle) -> WidgetShader {
        switch style {
        case .fluid: .fluid
        case .matrix: .matrix
        case .voiceBars: .bars
        case .voiceWave: .wave
        case .ember: .ember
        }
    }

    @Test("theme, color set and mode changes", .enabled(if: PerformanceRun.includes("theme")))
    func themeChanges() async throws {
        let stage = try await PerformanceStage(recordings: 500, look: PerformanceLook(theme: .folio, mode: .light))
        defer { stage.tearDown() }
        if PerformanceRun.value("VIKY_UI_PERF_VISITED") != nil {
            for pane in Pane.allCases { _ = await stage.measure { stage.selection.pane = pane } }
        }
        for pane in [Pane.appearance, .recordings] {
            _ = await stage.measure { stage.selection.pane = pane }
            let changes: [(String, String, String)] = [
                ("mode.dark", SettingsKeys.appearanceMode, AppearanceMode.dark.rawValue),
                ("mode.light", SettingsKeys.appearanceMode, AppearanceMode.light.rawValue),
                ("colors.quince", SettingsKeys.folioColors, ThemeColors.quince.rawValue),
                ("colors.lilac", SettingsKeys.folioColors, ThemeColors.lilac.rawValue),
                ("theme.prism", SettingsKeys.appTheme, AppTheme.prism.rawValue),
                ("theme.folio", SettingsKeys.appTheme, AppTheme.folio.rawValue),
            ]
            for (name, key, value) in changes {
                let sample = await stage.measure { stage.defaults.set(value, forKey: key) }
                PerformanceRun.report("first.\(name).\(pane.rawValue)", nil, PerformanceSample.medians([sample]))
                try stage.writePicture("\(name).\(pane.rawValue)")
            }
            var samples: [String: [PerformanceSample]] = [:]
            for _ in 0..<PerformanceRun.repeats {
                for (name, key, value) in changes {
                    samples[name, default: []].append(
                        await stage.measure { stage.defaults.set(value, forKey: key) })
                }
            }
            for (name, _, _) in changes {
                PerformanceRun.report("\(name).\(pane.rawValue)", nil, PerformanceSample.medians(samples[name] ?? []))
            }
        }
    }

    @Test("repeats one journey for an outside profiler", .enabled(if: PerformanceRun.includes("soak")))
    func soak() async throws {
        let look = PerformanceRun.looks[0]
        let stage = try await PerformanceStage(
            recordings: PerformanceRun.recordingCounts.last ?? 500, look: look)
        defer { stage.tearDown() }
        let journey = PerformanceRun.value("VIKY_UI_PERF_SOAK") ?? "switch"
        let seconds = Double(PerformanceRun.value("VIKY_UI_PERF_SECONDS") ?? "10") ?? 10
        PerformanceRun.announce("soaking \(journey) in pid \(getpid())")
        let end = PerformanceMeters.now() + seconds * 1000
        let parts = journey.split(separator: ":").map(String.init)
        if parts[0] == "theme" {
            stage.selection.pane = parts.count > 1 ? Pane(rawValue: parts[1]) ?? .appearance : .appearance
            while PerformanceMeters.now() < end {
                for colors in [ThemeColors.quince, .lilac] {
                    stage.defaults.set(colors.rawValue, forKey: SettingsKeys.folioColors)
                    try await Task.sleep(for: .milliseconds(250))
                }
            }
        } else if parts[0] == "scroll" {
            stage.selection.pane = parts.count > 1 ? Pane(rawValue: parts[1]) ?? .recordings : .recordings
            if parts.last == "long" { stage.coordinator.openMeetingID = stage.longMeeting }
            while PerformanceMeters.now() < end { _ = await stage.scrollThrough(step: 24, frames: 120) }
        } else {
            let panes = parts.count > 1 ? parts.dropFirst().compactMap(Pane.init(rawValue:)) : Pane.allCases
            while PerformanceMeters.now() < end {
                for pane in panes {
                    stage.selection.pane = pane
                    try await Task.sleep(for: .milliseconds(40))
                }
            }
        }
    }
}

enum PerformanceRun {
    static func value(_ name: String) -> String? {
        ProcessInfo.processInfo.environment[name].flatMap { $0.isEmpty ? nil : $0 }
    }

    static var isRequested: Bool { value("VIKY_UI_PERF") != nil }

    static func includes(_ journey: String) -> Bool {
        value("VIKY_UI_PERF")?.split(separator: ",").contains { $0 == journey } ?? false
    }

    static var repeats: Int { value("VIKY_UI_PERF_RUNS").flatMap(Int.init) ?? 7 }

    static var recordingCounts: [Int] {
        value("VIKY_UI_PERF_RECORDINGS")?.split(separator: ",").compactMap { Int($0) } ?? [20, 500, 5_000]
    }

    static var looks: [PerformanceLook] {
        guard let names = value("VIKY_UI_PERF_LOOKS")?.split(separator: ",").map(String.init) else {
            return PerformanceLook.allCases
        }
        return PerformanceLook.allCases.filter { names.contains($0.name) }
    }

    static func report(_ name: String, _ look: PerformanceLook?, _ values: some Encodable) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.nonConformingFloatEncodingStrategy = .convertToString(
            positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        guard let data = try? encoder.encode(values) else { return }
        announce("\(name)\t\(look?.name ?? "-")\t\(String(decoding: data, as: UTF8.self))")
    }

    static func announce(_ line: String) {
        let text = "PERF\t\(line)\n"
        guard let path = value("VIKY_UI_PERF_OUT") else {
            print(text, terminator: "")
            return
        }
        if !FileManager.default.fileExists(atPath: path) { FileManager.default.createFile(atPath: path, contents: nil) }
        guard let handle = FileHandle(forWritingAtPath: path) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data(text.utf8))
    }
}

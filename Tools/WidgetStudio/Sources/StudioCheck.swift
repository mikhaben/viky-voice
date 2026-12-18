import AppKit

@MainActor
enum StudioCheck {
    private nonisolated static let deadline = Duration.seconds(90)

    nonisolated static var requestedFolder: URL? {
        let arguments = CommandLine.arguments
        guard let flag = arguments.firstIndex(of: "--check"), arguments.indices.contains(flag + 1) else { return nil }
        return URL(filePath: arguments[flag + 1], directoryHint: .isDirectory)
    }

    static func run(savingTo folder: URL) async {
        NSApplication.shared.setActivationPolicy(.prohibited)
        var report = CheckReport()
        Task.detached {
            try? await Task.sleep(for: deadline)
            print("FAIL checks did not finish within \(deadline)")
            exit(1)
        }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try await checkRenderers(&report, folder: folder)
            await checkFaces(&report)
            await checkZoom(&report)
            checkChooser(&report)
            checkPresses(&report)
            await checkMicrophone(&report)
            try await IconArt.save(to: folder.appending(path: "icon.png"))
        } catch {
            report.expect(false, "check stopped: \(error)")
        }
        print(report.summary)
        exit(report.failures.isEmpty ? 0 : 1)
    }

    private static func checkRenderers(_ report: inout CheckReport, folder: URL) async throws {
        var sheet = ContactSheet(columns: WidgetVisualState.allCases.count, rows: WidgetStyle.allCases.count)
        for (row, style) in WidgetStyle.allCases.enumerated() {
            for (column, state) in WidgetVisualState.allCases.enumerated() {
                let stage = try await RenderStage(style: style, scale: 3)
                let quiet = try stage.play(state, decibels: SampleVoice.silence, seconds: 1)
                let loud = try stage.play(state, decibels: -14, seconds: 0.5)
                let name = "\(style.label) \(state)"
                report.expect(loud.litShare > 0.01, "\(name) draws nothing")
                let reacts = loud.brightness / max(quiet.brightness, 1)
                if state.isVoiceReactive {
                    report.expect(reacts > 1.1, "\(name) ignores a loud voice, brightness ratio \(reacts)")
                }
                if style == .ember, state == .recording || state == .listening {
                    report.expect(
                        loud.red > 2 * max(loud.green, loud.blue),
                        "\(name) is not red: \(loud.red) \(loud.green) \(loud.blue)")
                }
                sheet.place(loud.image, column: column, row: row)
            }
        }
        try sheet.save(to: folder.appending(path: "states.png"))
    }

    private static func checkFaces(_ report: inout CheckReport) async {
        let model = StudioModel(voice: VoiceInput(capture: ScriptedCapture()))
        for scene in WidgetScene.allCases {
            model.select(scene)
            for style in WidgetStyle.allCases {
                let face = WidgetFace(
                    look: WidgetFace.Look(style: style, scene: scene, card: model.card), voice: model.voice)
                let look = WidgetFace.Look(style: style, scene: scene, card: model.card)
                face.signal(look)
                _ = face.apply(look)
                let size = face.surfaceSize
                let least = look.opensCaption ? EmberCaptionView.surfaceSize(isTimed: false) : style.widgetSize
                report.expect(
                    size.width >= min(least.width, 100) && size.height >= 40,
                    "\(style.label) \(scene.title) collapsed to \(size)")
                report.expect(
                    look.showsAnimation == (face.motionView != nil), "\(style.label) \(scene.title) animation mismatch")
            }
        }
        model.select(.idle)
    }

    private static func checkZoom(_ report: inout CheckReport) async {
        let model = StudioModel(voice: VoiceInput(capture: ScriptedCapture()))
        for zoom: CGFloat in [1, 2, 4, 8] {
            let mount = WidgetMount(
                look: WidgetFace.Look(style: .ember, scene: .recording, card: nil), zoom: zoom, voice: model.voice)
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 860, height: 620), styleMask: .borderless, backing: .buffered,
                defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = mount
            mount.layoutSubtreeIfNeeded()
            let width = mount.face.motionView?.bounds.width ?? 0
            report.expect(
                width == WidgetStyle.ember.widgetSize.width * zoom, "zoom \(zoom) draws at \(width) points")
            window.close()
            let writes = NSPasteboard.general.writes
            let copied = await click(2, on: .serverError, zoom: zoom)
            report.expect(
                NSPasteboard.general.writes == writes + 1 && copied.scene == .serverError,
                "Copy error at zoom \(zoom) missed its simulated action")
            let clicks: [(WidgetScene, Int, WidgetScene)] = [
                (.longTake, 0, .processing), (.approval, 1, .idle), (.serverError, 1, .idle),
                (.serverError, 0, .serverError), (.microphoneUnavailable, 0, .idle),
            ]
            for (scene, control, expected) in clicks {
                let model = await click(control, on: scene, zoom: zoom)
                report.expect(
                    model.scene == expected && (expected != scene || model.card?.isExpanded == false),
                    "clicking control \(control) of \(scene.title) at zoom \(zoom) gave \(model.scene.title)")
            }
        }
    }

    private static func click(_ index: Int, on scene: WidgetScene, zoom: CGFloat) async -> StudioModel {
        let model = StudioModel(voice: VoiceInput(capture: ScriptedCapture()))
        model.select(scene)
        let mount = WidgetMount(
            look: WidgetFace.Look(style: .voiceBars, scene: scene, card: model.card), zoom: zoom, voice: model.voice)
        let window = NSWindow(
            contentRect: NSRect(x: -9000, y: -9000, width: 2900, height: 1400), styleMask: .borderless,
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.alphaValue = 0
        window.contentView = mount
        window.orderBack(nil)
        mount.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .milliseconds(250))
        let controls = mount.face.controls
        guard controls.indices.contains(index) else { return model }
        let center = controls[index].convert(
            NSPoint(x: controls[index].bounds.midX, y: controls[index].bounds.midY), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            NSEvent.mouseEvent(
                with: type, location: center, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ).map(window.sendEvent)
        }
        if scene != .serverError || index != 2 {
            await settle { model.scene != scene || model.card?.isExpanded == false }
        }
        return model
    }

    private static func checkChooser(_ report: inout CheckReport) {
        let model = StudioModel(voice: VoiceInput(capture: ScriptedCapture()))
        model.select(.timedTranscript)
        model.isComparing = true
        model.isActualSize = true
        report.expect(!model.isComparing && model.isActualSize, "Actual size kept the scaled comparison grid")
        model.isComparing = true
        report.expect(model.isComparing && !model.isActualSize, "Compare still claims actual size")
        model.select(.idle)
        let grouped = WidgetScene.groups.flatMap(\.scenes)
        report.expect(grouped == WidgetScene.allCases, "the chooser and Next visit different states")
        for scene in WidgetScene.allCases {
            report.expect(scene.neighbor(1).neighbor(-1) == scene, "Previous does not undo Next at \(scene.title)")
        }
    }

    private static func checkPresses(_ report: inout CheckReport) {
        let model = StudioModel(voice: VoiceInput(capture: ScriptedCapture()))
        let presses: [(WidgetScene, WidgetScene)] = [
            (.idle, .recording), (.recording, .paused), (.paused, .recording), (.processing, .cancelled),
            (.cancelled, .idle), (.speaking, .idle), (.starting, .starting), (.approval, .approval),
        ]
        for (start, end) in presses {
            model.select(start)
            model.press()
            report.expect(model.scene == end, "pressing \(start) gave \(model.scene), wanted \(end)")
        }
        model.select(.missingKey)
        model.press()
        report.expect(model.card?.isExpanded == true, "pressing a compact error leaves it compact")
        model.select(.meetingRecording)
        model.card?.stop?.handler()
        report.expect(model.scene == .meetingProcessing, "stopping a meeting gave \(model.scene)")
    }

    private static func checkMicrophone(_ report: inout CheckReport) async {
        let capture = ScriptedCapture()
        let model = StudioModel(voice: VoiceInput(capture: capture))
        for scene in WidgetScene.allCases { model.select(scene) }
        report.expect(capture.starts == 0, "browsing states opened the microphone")
        model.select(.idle)
        model.useMicrophone()
        await settle { model.voice.microphone == .live("Scripted") }
        report.expect(model.voice.microphone == .live("Scripted"), "microphone did not go live")
        report.expect(model.scene == .recording, "microphone left \(model.scene) on stage")
        report.expect(model.voice.decibels == ScriptedCapture.level, "microphone level does not reach the widget")
        await model.voice.stopMicrophone()
        report.expect(!capture.isOpen, "Stop left the microphone open")

        await model.voice.play(.quiet)
        report.expect(model.voice.decibels == SampleVoice.silence, "a stopped microphone still reports level")
        capture.delay = .milliseconds(60)
        model.useMicrophone()
        await settle { capture.starts == 2 }
        await model.shutDown()
        try? await Task.sleep(for: .milliseconds(120))
        report.expect(!capture.isOpen && !model.voice.microphone.isOpen, "quitting mid-start left the microphone open")

        capture.allows = false
        await model.voice.startMicrophone()
        report.expect(model.voice.microphone == .denied, "a refused permission is not shown")
        report.expect(capture.starts == 2, "a refused permission still opened the microphone")
    }

    private static func settle(until condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
    }
}

struct CheckReport {
    private(set) var failures: [String] = []
    private var count = 0

    mutating func expect(_ holds: Bool, _ failure: String) {
        count += 1
        if !holds { failures.append(failure) }
    }

    var summary: String {
        (failures.map { "FAIL \($0)" } + ["\(count - failures.count) of \(count) checks passed"])
            .joined(separator: "\n")
    }
}

@MainActor
private final class ScriptedCapture: LevelCapture {
    nonisolated static let level: Float = -20

    var allows = true
    var delay = Duration.zero
    private(set) var starts = 0
    private(set) var isOpen = false

    func requestAccess() async -> Bool { allows }

    func start(onFailure: @escaping @Sendable (String) -> Void) async throws -> String {
        starts += 1
        isOpen = true
        let wait = delay
        try await Task.sleep(for: wait)
        return "Scripted"
    }

    func stop() async { isOpen = false }

    nonisolated var decibels: Float { Self.level }
}

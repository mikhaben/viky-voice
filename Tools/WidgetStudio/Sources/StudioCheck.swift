import AppKit
import SwiftUI

@MainActor
enum StudioCheck {
    private nonisolated static let deadline = Duration.seconds(240)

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
            checkThemeTables(&report)
            try await checkPrismRenderers(&report, folder: folder)
            try await checkFolioRenderers(&report, folder: folder)
            try await renderComposedFaces(&report, folder: folder)
            await checkFaces(&report)
            await checkZoom(&report)
            checkChooser(&report)
            checkPresses(&report)
            await checkMicrophone(&report)
        } catch {
            report.expect(false, "check stopped: \(error)")
        }
        print(report.summary)
        exit(report.failures.isEmpty ? 0 : 1)
    }

    private static func checkThemeTables(_ report: inout CheckReport) {
        let distinctRoles: [(String, (WidgetTheme.MotionColors) -> StateColor)] = [
            ("recording", \.recording),
            ("emberCapture", \.emberCapture),
            ("speaking", \.speaking),
            ("processing", \.processing),
            ("startingSlowly", \.startingSlowly),
            ("paused", \.paused),
            ("cancelled", \.cancellation),
        ]
        for colors in ThemeColors.allCases {
            for isDark in [false, true] {
                let theme = WidgetTheme.resolved(colors: colors, isDark: isDark)
                let label = "\(colors.rawValue).\(isDark ? "dark" : "light")"
                for first in distinctRoles.indices {
                    for second in (first + 1)..<distinctRoles.count {
                        let a = distinctRoles[first].1(theme.motionColors)
                        let b = distinctRoles[second].1(theme.motionColors)
                        let dist = rgbDistance(a, b)
                        report.expect(
                            dist >= 0.12,
                            "\(label) \(distinctRoles[first].0) and \(distinctRoles[second].0) share color: \(dist)")
                    }
                }
                for role in distinctRoles where role.0 != "paused" {
                    let dist = rgbDistance(theme.motionColors.idle, role.1(theme.motionColors))
                    report.expect(dist >= 0.12, "\(label) idle and \(role.0) too close: \(dist)")
                }
                let idleSat = saturation(theme.motionColors.idle)
                let recSat = saturation(theme.motionColors.recording)
                report.expect(
                    recSat - idleSat >= 0.25,
                    "\(label) recording saturation \(String(format: "%.2f", recSat)) not clearly above idle \(String(format: "%.2f", idleSat))"
                )
                checkTextContrasts(theme: theme, label: label, report: &report)
            }
        }
    }

    private static func checkTextContrasts(theme: WidgetTheme, label: String, report: inout CheckReport) {
        let chrome = theme.chrome
        let restingBg = simulatedSurface(theme: theme)
        let captionBg = theme.usesVibrancy ? chrome.emberSurface : chrome.paperFill
        let ghostBg = composite(chrome.ghostFill, over: restingBg)
        let roundControlBg = composite(chrome.roundControlFill, over: restingBg)
        let badgeSuccessBg = composite(chrome.badgeSuccessFill, over: ThemePalette.srgb(0x000000, alpha: 1))
        let badgeFailureBg = composite(chrome.badgeFailureFill, over: ThemePalette.srgb(0x000000, alpha: 1))

        let pairs: [(String, Color.Resolved, Color.Resolved)] = [
            ("title/resting", chrome.title, restingBg),
            ("label/resting", chrome.label, restingBg),
            ("accent/resting", chrome.accent, restingBg),
            ("alert/resting", chrome.alert, restingBg),
            ("paused/resting", chrome.pausedLabel, restingBg),
            ("cancelled/resting", chrome.cancelledLabel, restingBg),
            ("noSpeech/resting", chrome.noSpeechLabel, restingBg),
            ("onPrimary/primary", chrome.onPrimary, chrome.primaryFill),
            ("onDestructive/destructive", chrome.onDestructive, chrome.destructiveFill),
            ("onStop/stop", chrome.onStop, chrome.stopFill),
            ("ghost/ghostFill", chrome.ghostForeground, ghostBg),
            ("roundControl", chrome.roundControlForeground, roundControlBg),
            ("routeTag", chrome.routeTagForeground, chrome.routeTagBackground),
            ("badgeSuccess", chrome.badgeForeground, theme.usesVibrancy ? badgeSuccessBg : chrome.badgeSuccessFill),
            ("badgeFailure", chrome.badgeForeground, theme.usesVibrancy ? badgeFailureBg : chrome.badgeFailureFill),
            ("transcriptPast/resting", chrome.transcriptPast, restingBg),
            ("transcriptFresh/resting", chrome.transcriptFresh, restingBg),
            ("captionPast/caption", chrome.captionPast, captionBg),
            ("captionFresh/caption", chrome.captionFresh, captionBg),
            ("captionLabel/caption", chrome.captionLabel, captionBg),
            ("captionTitle/caption", chrome.captionTitle, captionBg),
        ]
        for (name, fg, bg) in pairs {
            let ratio = contrastRatio(fg, bg)
            report.expect(ratio >= 4.5, "\(label) \(name) contrast \(String(format: "%.2f", ratio)) < 4.5")
        }
    }

    private static func checkPrismRenderers(_ report: inout CheckReport, folder: URL) async throws {
        var duskSheet = ContactSheet(columns: WidgetVisualState.allCases.count, rows: WidgetStyle.allCases.count)
        for (row, style) in WidgetStyle.allCases.enumerated() {
            for (column, state) in WidgetVisualState.allCases.enumerated() {
                let stage = try await RenderStage(
                    style: style, scale: 3, theme: WidgetTheme.resolved(colors: .dusk, isDark: true))
                let quiet = try stage.play(state, decibels: SampleVoice.silence, seconds: 1)
                let loud = try stage.play(state, decibels: -14, seconds: 0.5)
                let name = "Dusk \(style.label) \(state)"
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
                duskSheet.place(loud.image, column: column, row: row)
            }
        }
        try duskSheet.save(to: folder.appending(path: "states.png"))

        let prismSets = AppTheme.prism.colorOptions
        for colors in prismSets {
            for isDark in [false, true] {
                let theme = WidgetTheme.resolved(colors: colors, isDark: isDark)
                let modeName = isDark ? "dark" : "light"
                let backdrop = simulatedSurface(theme: theme)
                let emberBackdrop = theme.chrome.emberSurface
                var sheet = ContactSheet(
                    columns: WidgetVisualState.allCases.count, rows: WidgetStyle.allCases.count,
                    background: WidgetTheme.nsColor(backdrop).cgColor)
                for (row, style) in WidgetStyle.allCases.enumerated() {
                    let capsuleBg = style == .ember ? emberBackdrop : backdrop
                    var idleSat: Double?
                    var recordingSat: Double?
                    for (column, state) in WidgetVisualState.allCases.enumerated() {
                        let stage = try await RenderStage(style: style, scale: 2, theme: theme)
                        let quiet = try stage.play(state, decibels: SampleVoice.silence, seconds: 1)
                        let loud = try stage.play(state, decibels: -14, seconds: 0.5)
                        let name = "Prism \(colors.rawValue).\(modeName) \(style.label) \(state)"
                        report.expect(loud.litShare > 0.01, "\(name) draws nothing")
                        if state == .idle { idleSat = loud.meanSaturation }
                        if state == .recording { recordingSat = loud.meanSaturation }
                        if state == .recording || state == .listening {
                            let minContrast = (colors == .dusk && !isDark) ? 1.5 : 2.1
                            let ratio = loud.contrast(against: capsuleBg)
                            report.expect(
                                ratio >= minContrast,
                                "\(name) voice shape too faint against capsule: \(String(format: "%.2f", ratio))")
                        }
                        if state.isVoiceReactive {
                            let coverageQuiet = quiet.inkCoverage(against: capsuleBg)
                            let coverageLoud = loud.inkCoverage(against: capsuleBg)
                            report.expect(
                                coverageLoud > coverageQuiet * 1.08,
                                "\(name) ignores loud voice: \(coverageQuiet) -> \(coverageLoud)")
                        }
                        if style == .ember, state == .recording || state == .listening {
                            report.expect(
                                loud.red > 2 * max(loud.green, loud.blue),
                                "\(name) is not red: \(loud.red) \(loud.green) \(loud.blue)")
                        }
                        sheet.place(loud.image, column: column, row: row)
                    }
                    if let idleSat, let recordingSat {
                        report.expect(
                            recordingSat - idleSat >= 0.16,
                            "Prism \(colors.rawValue).\(modeName) \(style.label) recording saturation \(String(format: "%.2f", recordingSat)) not clearly above idle \(String(format: "%.2f", idleSat))"
                        )
                    }
                }
                try sheet.save(to: folder.appending(path: "prism-\(colors.rawValue)-\(modeName)-states.png"))
            }
        }
    }

    private static func checkFolioRenderers(_ report: inout CheckReport, folder: URL) async throws {
        let distinctStates: [WidgetVisualState] = [.recording, .speaking, .processing, .startingSlowly, .cancelled]
        for colors in AppTheme.folio.colorOptions {
            for isDark in [false, true] {
                let theme = WidgetTheme.resolved(colors: colors, isDark: isDark)
                let modeName = isDark ? "dark" : "light"
                let resting = theme.chrome.paperFill
                let scale = colors == .lilac && !isDark ? 3 : 2
                var restingSheet = ContactSheet(
                    columns: WidgetVisualState.allCases.count, rows: WidgetStyle.allCases.count,
                    background: WidgetTheme.nsColor(resting).cgColor)
                for (row, style) in WidgetStyle.allCases.enumerated() {
                    var stateMeans: [WidgetVisualState: SIMD3<Double>] = [:]
                    var idleSat: Double?
                    var recordingSat: Double?
                    for (column, state) in WidgetVisualState.allCases.enumerated() {
                        let stage = try await RenderStage(style: style, scale: scale, theme: theme)
                        let quiet = try stage.play(state, decibels: SampleVoice.silence, seconds: 1)
                        let loud = try stage.play(state, decibels: -14, seconds: 0.5)
                        let name = "Folio \(colors.rawValue).\(modeName) \(style.label) \(state)"
                        let restingContrast = loud.contrast(against: resting)
                        report.expect(restingContrast > 2.2, "\(name) low contrast on paper: \(restingContrast)")
                        if state == .idle { idleSat = loud.meanSaturation }
                        if state == .recording { recordingSat = loud.meanSaturation }
                        let expectedTone = theme.inkPalette.tone(for: state, style: style)
                        let paletteDist = loud.paletteDistance(to: expectedTone)
                        report.expect(paletteDist < 0.06, "\(name) drifted from its ink palette row by \(paletteDist)")
                        if let mean = loud.meanInkRGB {
                            stateMeans[state] = mean
                            let body = SIMD3(expectedTone.body.red, expectedTone.body.green, expectedTone.body.blue)
                            let deep = SIMD3(expectedTone.deep.red, expectedTone.deep.green, expectedTone.deep.blue)
                            let pale = SIMD3(expectedTone.pale.red, expectedTone.pale.green, expectedTone.pale.blue)
                            let minBound = pointwiseMin(pointwiseMin(deep, body), pale) - SIMD3(repeating: 0.06)
                            let maxBound = pointwiseMax(pointwiseMax(deep, body), pale) + SIMD3(repeating: 0.06)
                            let inside =
                                mean.x >= minBound.x && mean.x <= maxBound.x && mean.y >= minBound.y
                                && mean.y <= maxBound.y && mean.z >= minBound.z && mean.z <= maxBound.z
                            report.expect(inside, "\(name) mean RGB \(mean) outside palette bounds")
                        } else {
                            report.expect(false, "\(name) has no opaque ink pixels")
                        }
                        if state.isVoiceReactive {
                            let restingQuiet = quiet.inkCoverage(against: resting)
                            let restingLoud = loud.inkCoverage(against: resting)
                            let coverageFactor = style == .voiceWave ? 1.02 : 1.12
                            report.expect(
                                restingLoud > restingQuiet * coverageFactor,
                                "\(name) ignores loud voice on paper: \(restingQuiet) -> \(restingLoud)")
                            if style == .voiceWave {
                                report.expect(
                                    loud.verticalSpan > quiet.verticalSpan * 1.15,
                                    "\(name) wave swing did not widen: \(quiet.verticalSpan) -> \(loud.verticalSpan)")
                            }
                        }
                        if style == .ember, state == .recording || state == .listening {
                            report.expect(
                                loud.red > 1.8 * max(loud.green, loud.blue),
                                "\(name) is not crimson: \(loud.red) \(loud.green) \(loud.blue)")
                        }
                        restingSheet.place(loud.image, column: column, row: row)
                    }
                    if let idleSat, let recordingSat {
                        report.expect(
                            recordingSat - idleSat >= 0.25,
                            "Folio \(colors.rawValue).\(modeName) \(style.label) recording saturation \(String(format: "%.2f", recordingSat)) not clearly above idle \(String(format: "%.2f", idleSat))"
                        )
                    }
                    for firstIndex in distinctStates.indices {
                        for secondIndex in (firstIndex + 1)..<distinctStates.count {
                            let first = distinctStates[firstIndex]
                            let second = distinctStates[secondIndex]
                            guard let firstMean = stateMeans[first], let secondMean = stateMeans[second] else {
                                continue
                            }
                            let delta = firstMean - secondMean
                            let distance = (delta * delta).sum().squareRoot()
                            let minimum = style == .ember && first == .recording && second == .cancelled ? 0.08 : 0.16
                            report.expect(
                                distance >= minimum,
                                "Folio \(colors.rawValue).\(modeName) \(style.label) \(first) vs \(second) too close: \(distance)"
                            )
                        }
                    }
                }
                if colors == .lilac, !isDark {
                    try restingSheet.save(to: folder.appending(path: "folio-states-cream.png"))
                }
                try restingSheet.save(to: folder.appending(path: "folio-\(colors.rawValue)-\(modeName)-sheet.png"))
            }
        }
    }

    private static func renderComposedFaces(_ report: inout CheckReport, folder: URL) async throws {
        let voice = VoiceInput(capture: ScriptedCapture())
        let stateScenes: [WidgetScene] = [
            .idle, .warming, .starting, .slowStart, .listening, .recording, .paused, .cancelled, .noSpeech,
            .processing, .stalled, .speaking,
        ]
        let cardEntries: [(WidgetStyle, WidgetScene)] = [
            (.ember, .transcript), (.ember, .timedTranscript), (.voiceBars, .transcript),
            (.voiceBars, .longTake), (.voiceBars, .takeCountdown), (.voiceBars, .queued),
            (.voiceBars, .queueFailed), (.voiceBars, .routed), (.voiceBars, .approval),
            (.voiceBars, .destructiveApproval), (.voiceBars, .missingKey), (.voiceBars, .serverError),
            (.voiceBars, .microphoneUnavailable), (.voiceBars, .preparingModel), (.voiceBars, .downloadingModel),
            (.voiceBars, .downloadFailed), (.voiceBars, .meetingPreparing), (.voiceBars, .meetingRecording),
            (.voiceBars, .meetingSourceLost), (.voiceBars, .meetingProcessing),
        ]
        for colors in ThemeColors.allCases {
            for isDark in [false, true] {
                let theme = WidgetTheme.resolved(colors: colors, isDark: isDark)
                let modeName = isDark ? "dark" : "light"
                let bg = deskBackground(for: colors, isDark: isDark)
                var stateSheet = ContactSheet(
                    columns: stateScenes.count, rows: WidgetStyle.allCases.count,
                    cell: CGSize(width: 360, height: 140), background: bg)
                var restingCapsuleRGB: (r: Int, g: Int, b: Int)?
                for (row, style) in WidgetStyle.allCases.enumerated() {
                    let entries = stateScenes.map { (style, $0) }
                    let shots = await snapshotBatch(entries: entries, widgetTheme: theme, voice: voice)
                    if style == .voiceBars, let idleShot = shots.first.flatMap({ $0 }) {
                        restingCapsuleRGB = capsuleBackgroundRGB(in: idleShot)
                        if let baseline = restingCapsuleRGB {
                            for (column, scene) in stateScenes.enumerated() where column > 0 {
                                guard let shot = shots[column], let sample = capsuleBackgroundRGB(in: shot) else {
                                    report.expect(
                                        false, "\(colors.rawValue).\(modeName) \(scene.title) missing background sample"
                                    )
                                    continue
                                }
                                let drift = max(
                                    abs(sample.r - baseline.r), abs(sample.g - baseline.g), abs(sample.b - baseline.b))
                                report.expect(
                                    drift <= 5,
                                    "\(colors.rawValue).\(modeName) \(scene.title) background \(sample) differed from resting \(baseline) by \(drift)"
                                )
                            }
                        }
                    }
                    for (column, shot) in shots.enumerated() {
                        if let shot { stateSheet.place(shot, column: column, row: row) }
                    }
                }
                let stateName = "composed-\(colors.rawValue)-\(modeName)-states.png"
                try stateSheet.save(to: folder.appending(path: stateName))
                if colors == .lilac, !isDark {
                    try stateSheet.save(to: folder.appending(path: "composed-folio-states.png"))
                } else if colors == .dusk {
                    try stateSheet.save(to: folder.appending(path: "composed-prism-\(modeName)-states.png"))
                }

                let columns = 4
                let rows = (cardEntries.count + columns - 1) / columns
                var cardSheet = ContactSheet(
                    columns: columns, rows: rows, cell: CGSize(width: 780, height: 320), background: bg)
                let cardShots = await snapshotBatch(entries: cardEntries, widgetTheme: theme, voice: voice)
                let steadyCardScenes: Set<WidgetScene> = [.transcript, .longTake, .meetingRecording, .serverError]
                for (index, entry) in cardEntries.enumerated() {
                    if let shot = cardShots[index] {
                        if entry.0 == .voiceBars, steadyCardScenes.contains(entry.1), let baseline = restingCapsuleRGB,
                            let sample = capsuleBackgroundRGB(in: shot)
                        {
                            let drift = max(
                                abs(sample.r - baseline.r), abs(sample.g - baseline.g), abs(sample.b - baseline.b))
                            report.expect(
                                drift <= 6,
                                "\(colors.rawValue).\(modeName) \(entry.1.title) card background \(sample) differed from resting \(baseline) by \(drift)"
                            )
                        }
                        if entry.1 == .approval {
                            let target = targetRGB(theme.chrome.primaryFill)
                            let dist = closestColorDistance(in: shot, to: target)
                            report.expect(
                                dist <= 18,
                                "\(colors.rawValue).\(modeName) Approve fill missed target by \(dist)")
                        }
                        if entry.1 == .serverError {
                            let target = targetRGB(theme.chrome.title)
                            let dist = closestColorDistance(in: shot, to: target)
                            report.expect(
                                dist <= 24,
                                "\(colors.rawValue).\(modeName) error title missed target by \(dist)")
                        }
                        cardSheet.place(shot, column: index % columns, row: index / columns)
                    }
                }
                let cardName = "composed-\(colors.rawValue)-\(modeName)-cards.png"
                try cardSheet.save(to: folder.appending(path: cardName))
                if colors == .lilac, !isDark {
                    try cardSheet.save(to: folder.appending(path: "composed-folio-cards.png"))
                } else if colors == .dusk {
                    try cardSheet.save(to: folder.appending(path: "composed-prism-\(modeName)-cards.png"))
                }
            }
        }
    }

    private static func deskBackground(for colors: ThemeColors, isDark: Bool) -> CGColor {
        let resolved: Color.Resolved =
            switch (colors, isDark) {
            case (.lilac, false): ThemePalette.srgb(0xE4DFE2)
            case (.lilac, true): ThemePalette.srgb(0x25212C)
            case (.herbarium, false): ThemePalette.srgb(0xC9D0C0)
            case (.herbarium, true): ThemePalette.srgb(0x14221C)
            case (.carbon, false): ThemePalette.srgb(0xC1CEE0)
            case (.carbon, true): ThemePalette.srgb(0x080F23)
            case (.quince, false): ThemePalette.srgb(0xE2BA95)
            case (.quince, true): ThemePalette.srgb(0x36141D)
            case (.dusk, false): ThemePalette.srgb(0xDBE0EB)
            case (.dusk, true): ThemePalette.srgb(0x1C1F2E)
            case (.lagoon, false): ThemePalette.srgb(0xB8F8F2)
            case (.lagoon, true): ThemePalette.srgb(0x021227)
            case (.flare, false): ThemePalette.srgb(0xFFC18A)
            case (.flare, true): ThemePalette.srgb(0x220E2C)
            case (.laser, false): ThemePalette.srgb(0xF1FFCB)
            case (.laser, true): ThemePalette.srgb(0x090A0D)
            }
        return WidgetTheme.nsColor(resolved).cgColor
    }

    private static func snapshotBatch(
        entries: [(WidgetStyle, WidgetScene)], widgetTheme: WidgetTheme, voice: VoiceInput
    ) async -> [CGImage?] {
        LiveTranscriptCenter.shared.endTakeNow()
        LocalModelStore.shared.downloadProgress = [:]
        if entries.contains(where: { $0.1.streamsTranscript }) {
            LiveTranscriptCenter.shared.beginTake()
            LiveTranscriptCenter.shared.ingest(
                partialText: "Move the design review to Thursday afternoon.", state: .preview)
        }
        if entries.contains(where: { $0.1 == .downloadingModel }) {
            LocalModelStore.shared.downloadProgress[WidgetScene.downloadID] = 0.62
        }
        let appearance = NSAppearance(named: widgetTheme.isDark ? .darkAqua : .aqua)
        var windows: [(NSWindow, WidgetMount)] = []
        windows.reserveCapacity(entries.count)
        for (style, scene) in entries {
            let look = WidgetFace.Look(widgetTheme: widgetTheme, style: style, scene: scene, card: scene.makeCard())
            let mount = WidgetMount(look: look, zoom: 1.5, voice: voice)
            let window = NSWindow(
                contentRect: NSRect(x: -9000, y: -9000, width: 720, height: 300), styleMask: .borderless,
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = appearance
            window.backgroundColor = .clear
            window.isOpaque = false
            window.alphaValue = 0
            window.contentView = mount
            window.orderBack(nil)
            mount.layoutSubtreeIfNeeded()
            windows.append((window, mount))
        }
        defer {
            for (window, _) in windows { window.close() }
            LiveTranscriptCenter.shared.endTakeNow()
            LocalModelStore.shared.downloadProgress = [:]
        }
        for (_, mount) in windows {
            if let motionView = mount.face.motionView {
                await motionView.preparation?.value
            }
        }
        try? await Task.sleep(for: .milliseconds(380))
        var shots: [CGImage?] = []
        shots.reserveCapacity(windows.count)
        for (_, mount) in windows {
            mount.layoutSubtreeIfNeeded()
            CATransaction.flush()
            let bounds = mount.face.interaction.bounds
            guard bounds.width >= 1, bounds.height >= 1,
                let bitmap = mount.face.interaction.bitmapImageRepForCachingDisplay(in: bounds)
            else {
                shots.append(nil)
                continue
            }
            mount.face.interaction.cacheDisplay(in: bounds, to: bitmap)
            shots.append(bitmap.cgImage)
        }
        return shots
    }

    private static func simulatedSurface(theme: WidgetTheme) -> Color.Resolved {
        guard theme.usesVibrancy else { return theme.chrome.paperFill }
        let hudBase = theme.isDark ? ThemePalette.srgb(0x1E1F26, alpha: 1) : ThemePalette.srgb(0xECEEF4, alpha: 1)
        return composite(theme.chrome.glassTint, over: hudBase)
    }

    private static func saturation(_ color: StateColor) -> Double {
        let top = max(color.red, max(color.green, color.blue))
        let low = min(color.red, min(color.green, color.blue))
        return top > 0 ? (top - low) / top : 0
    }

    private static func capsuleBackgroundRGB(in image: CGImage) -> (r: Int, g: Int, b: Int)? {
        let width = image.width
        let height = image.height
        guard width >= 80, height >= 60 else { return nil }
        var pixels = [SIMD4<UInt8>](repeating: .zero, count: width * height)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        pixels.withUnsafeMutableBytes { bytes in
            guard
                let base = bytes.baseAddress,
                let ctx = CGContext(
                    data: base, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: width * 4, space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        let xStart = min(width - 1, max(0, Int(Double(min(width, 228)) * 0.24)))
        let xEnd = min(width, max(xStart + 1, Int(Double(min(width, 228)) * 0.76)))
        var reds: [Int] = []
        var greens: [Int] = []
        var blues: [Int] = []
        let rows = Array(9..<min(14, height)) + Array(max(0, height - 14)..<max(0, height - 9))
        for y in rows {
            for x in xStart..<xEnd {
                let px = pixels[y * width + x]
                guard px.w >= 140 else { continue }
                let a = Double(px.w) / 255
                reds.append(min(255, Int((Double(px.x) / a).rounded())))
                greens.append(min(255, Int((Double(px.y) / a).rounded())))
                blues.append(min(255, Int((Double(px.z) / a).rounded())))
            }
        }
        guard !reds.isEmpty else { return nil }
        reds.sort()
        greens.sort()
        blues.sort()
        let mid = reds.count / 2
        return (reds[mid], greens[mid], blues[mid])
    }

    private static func composite(_ top: Color.Resolved, over bottom: Color.Resolved) -> Color.Resolved {
        let a = top.opacity
        return Color.Resolved(
            colorSpace: .sRGB,
            red: top.red * a + bottom.red * (1 - a),
            green: top.green * a + bottom.green * (1 - a),
            blue: top.blue * a + bottom.blue * (1 - a),
            opacity: 1)
    }

    private static func contrastRatio(_ first: Color.Resolved, _ second: Color.Resolved) -> Double {
        let l1 = relativeLuminance(first)
        let l2 = relativeLuminance(second)
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }

    private static func relativeLuminance(_ color: Color.Resolved) -> Double {
        func linear(_ value: Double) -> Double {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(Double(color.red)) + 0.7152 * linear(Double(color.green))
            + 0.0722 * linear(Double(color.blue))
    }

    private static func rgbDistance(_ a: StateColor, _ b: StateColor) -> Double {
        let dr = a.red - b.red
        let dg = a.green - b.green
        let db = a.blue - b.blue
        return (dr * dr + dg * dg + db * db).squareRoot()
    }

    private static func targetRGB(_ color: Color.Resolved) -> (r: Int, g: Int, b: Int) {
        (Int((color.red * 255).rounded()), Int((color.green * 255).rounded()), Int((color.blue * 255).rounded()))
    }

    private static func closestColorDistance(in image: CGImage, to target: (r: Int, g: Int, b: Int)) -> Int {
        var pixels = [SIMD4<UInt8>](repeating: .zero, count: image.width * image.height)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return 255 }
        pixels.withUnsafeMutableBytes { bytes in
            guard
                let base = bytes.baseAddress,
                let ctx = CGContext(
                    data: base, width: image.width, height: image.height, bitsPerComponent: 8,
                    bytesPerRow: image.width * 4, space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return pixels.filter { $0.w > 200 }.map { px in
            max(abs(Int(px.x) - target.r), abs(Int(px.y) - target.g), abs(Int(px.z) - target.b))
        }.min() ?? 255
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

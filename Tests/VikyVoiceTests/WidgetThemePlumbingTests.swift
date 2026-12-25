import AppKit
import IOSurface
import SwiftUI
import Testing

@testable import VikyVoice

@MainActor
@Suite("Widget theme plumbing", .serialized, IsolatedSettings())
struct WidgetThemePlumbingTests {
    @Test("switching finish while paused presents one new picture and stays still", arguments: WidgetStyle.allCases)
    func switchWhilePausedPresentsOnce(style: WidgetStyle) async throws {
        let panel = ScreenedPanel(size: style.widgetSize)
        defer { panel.close() }
        let view = style.makeView()
        view.reduceMotion(false)
        panel.contentView?.addSubview(view)
        await view.preparation?.value
        view.update(WidgetAnimationInput(state: .paused))
        #expect(await view.comesTo { view.frameRate == 0 && view.picture != nil })
        let before = view.picture

        view.setFinish(.ink)
        await view.preparation?.value
        #expect(await view.comesTo { view.picture != nil && view.picture !== before })
        #expect(view.finish == .ink)
        #expect(view.frameRate == 0)
        #expect(view.currentTint == WidgetTheme.folio.motionColors.color(for: .paused, style: style))
        let painted = view.picture
        try? await Task.sleep(for: .milliseconds(150))
        #expect(view.picture === painted)
    }

    @Test("rapid finish toggling A to B to A lands on the final finish")
    func rapidFinishToggleLandsOnFinalFinish() async throws {
        let panel = ScreenedPanel(size: WidgetStyle.fluid.widgetSize)
        defer { panel.close() }
        let view = FluidWidgetView(frame: NSRect(origin: .zero, size: WidgetStyle.fluid.widgetSize), finish: .glow)
        view.reduceMotion(false)
        panel.contentView?.addSubview(view)
        await view.preparation?.value
        view.update(WidgetAnimationInput(state: .recording, levelProvider: { -18 }))
        #expect(await view.comesToShow(WidgetTheme.prism.motionColors.recording))

        view.setFinish(.ink)
        view.setFinish(.glow)
        await view.preparation?.value
        #expect(view.finish == .glow)
        #expect(view.currentTint == WidgetTheme.prism.motionColors.recording)
        #expect(await view.comesToShow(WidgetTheme.prism.motionColors.recording))
    }

    @Test("without a GPU switching finish repaints the silhouette immediately even while paused")
    func fallbackRepaintsOnFinishSwitch() async throws {
        let panel = ScreenedPanel(size: WidgetStyle.matrix.widgetSize)
        defer { panel.close() }
        let view = MatrixDotView(
            frame: NSRect(origin: .zero, size: WidgetStyle.matrix.widgetSize),
            renderers: WidgetRendererCache(makeDevice: { nil }),
            finish: .glow)
        panel.contentView?.addSubview(view)
        await view.preparation?.value
        view.update(WidgetAnimationInput(state: .recording, levelProvider: { -20 }))
        #expect(await view.comesTo { view.shownColor == WidgetTheme.prism.motionColors.recording })
        view.update(WidgetAnimationInput(state: .paused))
        #expect(await view.comesTo { view.frameRate == 0 })

        view.setFinish(.ink)
        #expect(view.shownColor == WidgetTheme.folio.motionColors.paused)
        #expect(view.frameRate == 0)
        view.setFinish(.glow)
        #expect(view.shownColor == WidgetTheme.prism.motionColors.paused)
    }

    @Test("a late finish switch drops any earlier GPU frame in flight")
    func lateFrameFromEarlierFinishIsDropped() async throws {
        let panel = ScreenedPanel(size: WidgetStyle.voiceBars.widgetSize)
        defer { panel.close() }
        let view = VoiceBarsWidgetView(
            frame: NSRect(origin: .zero, size: WidgetStyle.voiceBars.widgetSize), finish: .glow)
        panel.contentView?.addSubview(view)
        await view.preparation?.value
        view.update(WidgetAnimationInput(state: .recording, levelProvider: { -16 }))
        #expect(await view.comesTo { view.picture != nil })

        view.setFinish(.ink)
        await view.preparation?.value
        #expect(await view.comesTo { view.picture != nil })
        let expected = WidgetTheme.folio.motionColors.recording
        #expect(view.currentTint == expected)
        let color = try #require(view.glimpse().color)
        #expect(color.distance(to: WidgetTheme.prism.motionColors.recording) > 0.1)
    }

    @Test("paint-only refreshTheme switches themes without moving, locking controls, or spawning ghosts")
    func refreshThemeIsPaintOnly() async throws {
        let widget = try MountedWidget(style: .voiceBars, theme: .prism)
        defer { widget.tearDown() }
        let frameBefore = widget.panel.frame
        let host = try #require(widget.views(of: FirstMouseHostingView<StatusWidgetContent>.self).first)
        #expect(host.rootView.theme == .prism)
        #expect(widget.views(of: VoiceBarsWidgetView.self).first?.finish == .glow)

        widget.settings.set(AppTheme.folio.rawValue, for: SettingsKeys.appTheme)
        widget.controller.refreshTheme()

        #expect(host.rootView.theme == .folio)
        #expect(widget.views(of: VoiceBarsWidgetView.self).first?.finish == .ink)
        #expect(widget.panel.frame == frameBefore)
        #expect(widget.controller.isPanelMoving == false)
        #expect(widget.interaction.controlsReadyAt != .infinity)
        #expect(widget.views(of: WidgetPanelGhost.self).isEmpty)

        widget.settings.set(AppTheme.prism.rawValue, for: SettingsKeys.appTheme)
        widget.controller.refreshTheme()
        #expect(host.rootView.theme == .prism)
        #expect(widget.views(of: VoiceBarsWidgetView.self).first?.finish == .glow)
        #expect(widget.panel.frame == frameBefore)
        #expect(widget.views(of: WidgetPanelGhost.self).isEmpty)
    }

    @Test("idle to listening repaints the capsule rim without moving or locking, recording returns to resting rim")
    func idleToListeningUpdatesRimPaintOnly() async throws {
        let widget = try MountedWidget(style: .fluid, theme: .folio)
        defer { widget.tearDown() }
        let host = try #require(widget.views(of: FirstMouseHostingView<StatusWidgetContent>.self).first)
        #expect(host.rootView.rim == .resting)
        let frameBefore = widget.panel.frame

        widget.controller.testVisualState = .listening
        widget.controller.render()

        #expect(host.rootView.rim == .listening)
        #expect(widget.panel.frame == frameBefore)
        #expect(widget.controller.isPanelMoving == false)
        #expect(widget.views(of: WidgetPanelGhost.self).isEmpty)

        widget.controller.testVisualState = .recording
        widget.controller.render()

        #expect(host.rootView.rim == .resting)
        #expect(widget.panel.frame == frameBefore)
        #expect(widget.views(of: WidgetPanelGhost.self).isEmpty)
    }

    @Test("switching theme during an Ember caption handoff resets tint instead of blending across themes")
    func themeSwitchDuringEmberCaptionHandoffResetsTint() async throws {
        let widget = try MountedWidget(style: .ember, theme: .prism)
        defer { widget.tearDown() }
        let center = LiveTranscriptCenter.shared
        center.beginTake()
        center.ingest(partialText: "hello world", state: .preview)
        widget.controller.testVisualState = .recording
        widget.controller.render()
        await widget.settle()
        let caption = try #require(widget.views(of: EmberCaptionView.self).first)
        #expect(caption.theme == .prism)

        widget.settings.set(AppTheme.folio.rawValue, for: SettingsKeys.appTheme)
        widget.controller.refreshTheme()
        #expect(caption.theme == .folio)

        center.endTakeNow()
        widget.controller.testVisualState = .processing
        widget.controller.render()
        await widget.settle()
        let ember = try #require(widget.views(of: EmberWidgetView.self).first)
        let expectedFolio = WidgetTheme.resolved(
            colors: .lilac, mode: SettingsPreferences.appearanceMode, appearance: widget.panel.effectiveAppearance)
        #expect(ember.finish == .ink)
        #expect(ember.currentTint == expectedFolio.motionColors.processing)
    }

    @Test("TranscriptScroller repaints stored text and running fades without moving a scrolled-back reader")
    func transcriptScrollerRepaintsWithoutMovingScroll() throws {
        let center = LiveTranscriptCenter()
        center.beginTake()
        let words = (0..<120).map { "word\($0)" }.joined(separator: " ")
        let prismStyle = TranscriptScroller.Style(
            axis: .vertical, font: .systemFont(ofSize: 14), lineHeight: 20, past: .lightGray, fresh: .white,
            correction: .systemPurple, fadeLength: 18)
        let folioStyle = TranscriptScroller.Style(
            axis: .vertical, font: .systemFont(ofSize: 14), lineHeight: 20,
            past: WidgetTheme.nsColor(WidgetTheme.folio.chrome.label),
            fresh: WidgetTheme.nsColor(WidgetTheme.folio.chrome.title),
            correction: WidgetTheme.nsColor(WidgetTheme.folio.chrome.voice),
            fadeLength: 18)
        let scroller = TranscriptScroller(style: prismStyle, center: center)
        scroller.frame = NSRect(x: 0, y: 0, width: 240, height: 80)
        scroller.layoutSubtreeIfNeeded()
        center.ingest(partialText: words, state: .preview)
        scroller.refresh()
        scroller.layoutSubtreeIfNeeded()

        scroller.scrollManually(by: -60)
        #expect(scroller.follows == false)
        let heldOffset = scroller.offset
        let corrected = words.replacingOccurrences(of: "word50", with: "edited50")
        center.ingest(partialText: corrected, state: .preview)
        scroller.refresh()
        let offsetAfterEdit = scroller.offset

        scroller.update(style: folioStyle)

        #expect(scroller.offset == offsetAfterEdit)
        #expect(scroller.offset <= heldOffset + 20)
        #expect(scroller.follows == false)
        #expect(scroller.displayedText == corrected)
    }

    @Test("settled approval and error cards paint full-strength button fill and title in Folio and Prism")
    func settledCardsReachThemeColors() async throws {
        func capturePixels(of view: NSView) throws -> [SIMD4<UInt8>] {
            view.layoutSubtreeIfNeeded()
            CATransaction.flush()
            let bounds = view.bounds
            let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: bounds))
            view.cacheDisplay(in: bounds, to: bitmap)
            let image = try #require(bitmap.cgImage)
            var pixels = [SIMD4<UInt8>](repeating: .zero, count: image.width * image.height)
            let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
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
            return pixels
        }

        func closestDistance(in pixels: [SIMD4<UInt8>], to target: (r: Int, g: Int, b: Int)) -> Int {
            pixels.filter { $0.w > 200 }.map { px in
                max(abs(Int(px.x) - target.r), abs(Int(px.y) - target.g), abs(Int(px.z) - target.b))
            }.min() ?? 255
        }

        let approval = StatusWidgetController.approvalCard(
            MCPApprovalRequest(
                id: UUID(), clientLabel: "Claude Code", summary: "set the provider to Groq", isDestructive: false))
        let center = WidgetCardCenter()
        center.postError(HTTPError.server(500, "boom"), phase: .transcription)
        let errorCard = StatusWidgetController.errorCard(try #require(center.errorCard))

        let folioWidget = try MountedWidget(style: .voiceBars, theme: .folio)
        defer { folioWidget.tearDown() }
        folioWidget.settings.set(AppearanceMode.light.rawValue, for: SettingsKeys.appearanceMode)
        folioWidget.controller.refreshTheme()
        await folioWidget.show(approval, state: .idle)
        try? await Task.sleep(for: .milliseconds(200))
        let folioApprovalPixels = try capturePixels(of: folioWidget.interaction)
        let folioButtonDist = closestDistance(in: folioApprovalPixels, to: (0x51, 0x07, 0x75))
        #expect(folioButtonDist <= 12, "Folio Approve button missed #510775 by \(folioButtonDist)")

        await folioWidget.show(errorCard, state: .idle)
        try? await Task.sleep(for: .milliseconds(200))
        let folioErrorPixels = try capturePixels(of: folioWidget.interaction)
        let folioTitleDist = closestDistance(in: folioErrorPixels, to: (0x32, 0x18, 0x42))
        #expect(folioTitleDist <= 18, "Folio error title missed #321842 by \(folioTitleDist)")

        let prismWidget = try MountedWidget(style: .voiceBars, theme: .prism)
        defer { prismWidget.tearDown() }
        prismWidget.settings.set(AppearanceMode.system.rawValue, for: SettingsKeys.appearanceMode)
        prismWidget.panel.appearance = NSAppearance(named: .darkAqua)
        prismWidget.controller.refreshTheme()
        await prismWidget.show(approval, state: .idle)
        try? await Task.sleep(for: .milliseconds(200))
        let prismApprovalPixels = try capturePixels(of: prismWidget.interaction)
        let prismButtonDist = closestDistance(in: prismApprovalPixels, to: (0x70, 0x41, 0xE9))
        #expect(prismButtonDist <= 12, "Prism Approve button missed #7041E9 by \(prismButtonDist)")

        await prismWidget.show(errorCard, state: .idle)
        try? await Task.sleep(for: .milliseconds(200))
        let prismErrorPixels = try capturePixels(of: prismWidget.interaction)
        let prismTitleDist = closestDistance(in: prismErrorPixels, to: (0xF2, 0xF2, 0xF5))
        #expect(prismTitleDist <= 18, "Prism dark error title missed #F2F2F5 by \(prismTitleDist)")
    }

    @Test("switching between two prepared finishes at the same size reuses surface buffers")
    func warmFinishSwitchesReuseSurfaceBuffers() async throws {
        let panel = ScreenedPanel(size: WidgetStyle.voiceBars.widgetSize)
        defer { panel.close() }
        let view = VoiceBarsWidgetView(
            frame: NSRect(origin: .zero, size: WidgetStyle.voiceBars.widgetSize), finish: .glow)
        view.reduceMotion(false)
        panel.contentView?.addSubview(view)
        await view.preparation?.value
        view.update(WidgetAnimationInput(state: .recording, levelProvider: { -16 }))
        #expect(await view.comesTo { view.picture != nil })

        var keptSurfaces: [IOSurface] = []
        if let initial = view.picture { keptSurfaces.append(initial) }

        for target in [WidgetFinish.ink, .glow, .ink, .glow, .ink, .glow] {
            let previous = view.picture
            view.setFinish(target)
            await view.preparation?.value
            #expect(await view.comesTo { view.picture != nil && view.picture !== previous })
            if let surface = view.picture { keptSurfaces.append(surface) }
        }
        let distinctSurfaces = Set(keptSurfaces.map(ObjectIdentifier.init))
        #expect(view.surfaceAllocationCount == 1, "Expected 1 surface allocation, saw \(view.surfaceAllocationCount)")
        #expect(distinctSurfaces.count <= 3, "Expected buffer reuse (<= 3 IOSurfaces), saw \(distinctSurfaces.count)")
    }

    @Test("no two distinct states share a color and all widget text meets 4.5:1 across every set and mode")
    func distinctStateColorsAndTextContrastAcrossAllSetsAndModes() {
        func linear(_ value: Double) -> Double {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        func luminance(_ color: Color.Resolved) -> Double {
            0.2126 * linear(Double(color.red)) + 0.7152 * linear(Double(color.green))
                + 0.0722 * linear(Double(color.blue))
        }
        func contrast(_ first: Color.Resolved, _ second: Color.Resolved) -> Double {
            let l1 = luminance(first)
            let l2 = luminance(second)
            return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
        }
        func composite(_ top: Color.Resolved, over bottom: Color.Resolved) -> Color.Resolved {
            let a = top.opacity
            return Color.Resolved(
                colorSpace: .sRGB,
                red: top.red * a + bottom.red * (1 - a),
                green: top.green * a + bottom.green * (1 - a),
                blue: top.blue * a + bottom.blue * (1 - a),
                opacity: 1)
        }
        func rgbDistance(_ a: StateColor, _ b: StateColor) -> Double {
            let dr = a.red - b.red
            let dg = a.green - b.green
            let db = a.blue - b.blue
            return (dr * dr + dg * dg + db * db).squareRoot()
        }
        func saturation(_ color: StateColor) -> Double {
            let top = max(color.red, max(color.green, color.blue))
            let low = min(color.red, min(color.green, color.blue))
            return top > 0 ? (top - low) / top : 0
        }

        let roles: [(String, (WidgetTheme.MotionColors) -> StateColor)] = [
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
                for i in roles.indices {
                    for j in (i + 1)..<roles.count {
                        let a = roles[i].1(theme.motionColors)
                        let b = roles[j].1(theme.motionColors)
                        #expect(
                            rgbDistance(a, b) >= 0.12,
                            "\(label) \(roles[i].0) and \(roles[j].0) share color")
                    }
                }
                let idleSat = saturation(theme.motionColors.idle)
                let recSat = saturation(theme.motionColors.recording)
                #expect(
                    recSat - idleSat >= 0.25,
                    "\(label) recording saturation \(recSat) not clearly above idle \(idleSat)")
                let hudBase = isDark ? ThemePalette.srgb(0x1E1F26, alpha: 1) : ThemePalette.srgb(0xECEEF4, alpha: 1)
                let restingBg =
                    theme.usesVibrancy
                    ? composite(theme.chrome.glassTint, over: hudBase)
                    : theme.chrome.paperFill
                let captionBg = theme.usesVibrancy ? theme.chrome.emberSurface : restingBg
                let ghostBg = composite(theme.chrome.ghostFill, over: restingBg)
                let roundBg = composite(theme.chrome.roundControlFill, over: restingBg)
                let checks: [(String, Color.Resolved, Color.Resolved)] = [
                    ("title/resting", theme.chrome.title, restingBg),
                    ("label/resting", theme.chrome.label, restingBg),
                    ("accent/resting", theme.chrome.accent, restingBg),
                    ("alert/resting", theme.chrome.alert, restingBg),
                    ("paused/resting", theme.chrome.pausedLabel, restingBg),
                    ("cancelled/resting", theme.chrome.cancelledLabel, restingBg),
                    ("noSpeech/resting", theme.chrome.noSpeechLabel, restingBg),
                    ("onPrimary/primary", theme.chrome.onPrimary, theme.chrome.primaryFill),
                    ("onDestructive/destructive", theme.chrome.onDestructive, theme.chrome.destructiveFill),
                    ("onStop/stop", theme.chrome.onStop, theme.chrome.stopFill),
                    ("ghost/ghostFill", theme.chrome.ghostForeground, ghostBg),
                    ("roundControl", theme.chrome.roundControlForeground, roundBg),
                    ("routeTag", theme.chrome.routeTagForeground, theme.chrome.routeTagBackground),
                    ("captionFresh/caption", theme.chrome.captionFresh, captionBg),
                    ("captionPast/caption", theme.chrome.captionPast, captionBg),
                ]
                for (name, fg, bg) in checks {
                    #expect(contrast(fg, bg) >= 4.5, "\(label) \(name) dropped below 4.5:1")
                }
            }
        }
    }

    @Test(
        "live color set, appearance mode, and macOS appearance changes reach idle, paused, recording, and card widgets")
    func liveSetModeAndAppearanceChangesReachWidget() async throws {
        let widget = try MountedWidget(style: .voiceBars, theme: .folio)
        defer { widget.tearDown() }
        widget.settings.set(AppearanceMode.light.rawValue, for: SettingsKeys.appearanceMode)
        widget.settings.set(ThemeColors.lilac.rawValue, for: SettingsKeys.folioColors)
        widget.controller.refreshTheme()

        let host = try #require(widget.views(of: FirstMouseHostingView<StatusWidgetContent>.self).first)
        let bars = try #require(widget.views(of: VoiceBarsWidgetView.self).first)
        await bars.preparation?.value
        #expect(host.rootView.widgetTheme == WidgetTheme.resolved(colors: .lilac, isDark: false))

        widget.controller.testVisualState = .paused
        widget.controller.render()
        #expect(await bars.comesTo { bars.frameRate == 0 && bars.picture != nil })
        let pausedPicture = bars.picture

        widget.settings.set(ThemeColors.carbon.rawValue, for: SettingsKeys.folioColors)
        widget.controller.refreshTheme()
        #expect(host.rootView.widgetTheme == WidgetTheme.resolved(colors: .carbon, isDark: false))
        #expect(bars.theme == WidgetTheme.resolved(colors: .carbon, isDark: false))
        #expect(await bars.comesTo { bars.picture != nil && bars.picture !== pausedPicture })
        #expect(bars.frameRate == 0)

        widget.settings.set(AppearanceMode.dark.rawValue, for: SettingsKeys.appearanceMode)
        widget.controller.refreshTheme()
        #expect(host.rootView.widgetTheme == WidgetTheme.resolved(colors: .carbon, isDark: true))
        #expect(bars.theme == WidgetTheme.resolved(colors: .carbon, isDark: true))
        #expect(bars.frameRate == 0)

        widget.controller.testVisualState = .recording
        widget.controller.render()
        widget.settings.set(AppearanceMode.system.rawValue, for: SettingsKeys.appearanceMode)
        widget.panel.appearance = NSAppearance(named: .aqua)
        widget.controller.refreshTheme()
        #expect(host.rootView.widgetTheme == WidgetTheme.resolved(colors: .carbon, isDark: false))

        widget.panel.appearance = NSAppearance(named: .darkAqua)
        #expect(
            await waitForObserved(within: .seconds(1)) {
                host.rootView.widgetTheme == WidgetTheme.resolved(colors: .carbon, isDark: true)
                    && bars.theme == WidgetTheme.resolved(colors: .carbon, isDark: true)
            })

        let approval = StatusWidgetController.approvalCard(
            MCPApprovalRequest(
                id: UUID(), clientLabel: "Claude Code", summary: "switch color set", isDestructive: false))
        await widget.show(approval, state: .recording)
        widget.settings.set(AppTheme.prism.rawValue, for: SettingsKeys.appTheme)
        widget.settings.set(ThemeColors.lagoon.rawValue, for: SettingsKeys.prismColors)
        widget.controller.refreshTheme()
        #expect(host.rootView.widgetTheme == WidgetTheme.resolved(colors: .lagoon, isDark: true))
        #expect(bars.theme == WidgetTheme.resolved(colors: .lagoon, isDark: true))

        widget.panel.appearance = NSAppearance(named: .aqua)
        #expect(
            await waitForObserved(within: .seconds(1)) {
                host.rootView.widgetTheme == WidgetTheme.resolved(colors: .lagoon, isDark: false)
                    && bars.theme == WidgetTheme.resolved(colors: .lagoon, isDark: false)
            })
    }

    @Test("same-finish color set or mode switch preserves an in-flight tint transition without restarting")
    func sameFinishThemeSwitchPreservesTintTransition() {
        let lightLilac = WidgetTheme.resolved(colors: .lilac, isDark: false)
        let darkCarbon = WidgetTheme.resolved(colors: .carbon, isDark: true)
        var pace = WidgetMotionPace(style: .fluid, theme: lightLilac)
        _ = pace.frame(WidgetAnimationInput(state: .idle), after: 0, at: 1, reduced: false)
        pace.enter(.recording, at: 1)
        _ = pace.frame(WidgetAnimationInput(state: .recording), after: 0.17, at: 1.17, reduced: false)
        #expect(pace.isTintMoving)

        pace.setTheme(darkCarbon, for: .recording)
        #expect(pace.isTintMoving)
        let expectedMid = darkCarbon.inkPalette.idle.mixed(toward: darkCarbon.inkPalette.recording, fraction: 0.5)
        #expect(pace.inkTone.body.distance(to: expectedMid.body) < 0.03)

        _ = pace.frame(WidgetAnimationInput(state: .recording), after: 0.17, at: 1.34, reduced: false)
        #expect(pace.inkTone == darkCarbon.inkPalette.recording)
        #expect(pace.isTintMoving == false)
    }

    @Test("WidgetStylePreviewCache caches per style, color set, and light or dark mode")
    func widgetStylePreviewCacheSeparatesSetsAndModes() throws {
        let lilacLight = WidgetStylePreviewCache.shared.image(for: .fluid, colors: .lilac, isDark: false)
        let lilacLightAgain = WidgetStylePreviewCache.shared.image(for: .fluid, colors: .lilac, isDark: false)
        let lilacDark = WidgetStylePreviewCache.shared.image(for: .fluid, colors: .lilac, isDark: true)
        let carbonDark = WidgetStylePreviewCache.shared.image(for: .fluid, colors: .carbon, isDark: true)
        let lagoonLight = WidgetStylePreviewCache.shared.image(for: .fluid, colors: .lagoon, isDark: false)
        let lagoonDark = WidgetStylePreviewCache.shared.image(for: .fluid, colors: .lagoon, isDark: true)

        #expect(lilacLight === lilacLightAgain)
        #expect(try #require(lilacLight.tiffRepresentation) != #require(lilacDark.tiffRepresentation))
        #expect(try #require(lilacDark.tiffRepresentation) != #require(carbonDark.tiffRepresentation))
        #expect(try #require(lagoonLight.tiffRepresentation) != #require(lagoonDark.tiffRepresentation))
    }

    @Test("rendered widget background matches resting paper or glass across states in every set and mode")
    func renderedCapsuleBackgroundStaysSteadyAcrossStates() async throws {
        func medianBackgroundRGB(in view: NSView) throws -> (r: Int, g: Int, b: Int) {
            view.layoutSubtreeIfNeeded()
            CATransaction.flush()
            let bounds = view.bounds
            let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: bounds))
            view.cacheDisplay(in: bounds, to: bitmap)
            let image = try #require(bitmap.cgImage)
            var pixels = [SIMD4<UInt8>](repeating: .zero, count: image.width * image.height)
            let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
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
            let scale = max(1, image.height / max(1, Int(bounds.height.rounded())))
            let capW = min(image.width, Int(WidgetStyle.voiceBars.widgetSize.width) * scale)
            let xStart = Int(Double(capW) * 0.24)
            let xEnd = Int(Double(capW) * 0.76)
            let topRows = (3 * scale)..<min(5 * scale, image.height)
            let bottomRows = max(0, image.height - 5 * scale)..<max(0, image.height - 3 * scale)
            var reds: [Int] = []
            var greens: [Int] = []
            var blues: [Int] = []
            for y in Array(topRows) + Array(bottomRows) {
                for x in xStart..<xEnd {
                    let px = pixels[y * image.width + x]
                    guard px.w >= 140 else { continue }
                    let a = Double(px.w) / 255
                    reds.append(min(255, Int((Double(px.x) / a).rounded())))
                    greens.append(min(255, Int((Double(px.y) / a).rounded())))
                    blues.append(min(255, Int((Double(px.z) / a).rounded())))
                }
            }
            reds.sort()
            greens.sort()
            blues.sort()
            let mid = try #require(reds.isEmpty ? nil : reds.count / 2)
            return (reds[mid], greens[mid], blues[mid])
        }

        let widget = try MountedWidget(style: .voiceBars, theme: .folio)
        defer { widget.tearDown() }
        let warmingCard = StatusWidgetController.resolveActiveCard(status: .warming)
        let checks: [(String, WidgetVisualState, WidgetCard?)] = [
            ("starting", .starting, nil),
            ("listening", .listening, nil),
            ("recording", .recording, nil),
            ("warming", .starting, warmingCard),
            ("processing", .processing, nil),
            ("speaking", .speaking, nil),
            ("paused", .paused, nil),
            ("cancelled", .cancelled, nil),
        ]

        for colors in ThemeColors.allCases {
            for mode in [AppearanceMode.light, .dark] {
                widget.settings.set(colors.theme.rawValue, for: SettingsKeys.appTheme)
                widget.settings.set(
                    colors.rawValue, for: colors.theme == .folio ? SettingsKeys.folioColors : SettingsKeys.prismColors)
                widget.settings.set(mode.rawValue, for: SettingsKeys.appearanceMode)
                widget.controller.testVisualState = .idle
                widget.controller.testCard = nil
                widget.controller.refreshTheme()
                await widget.settle()
                let resting = try medianBackgroundRGB(in: widget.interaction)
                for (name, state, card) in checks {
                    widget.controller.testVisualState = state
                    widget.controller.testCard = card
                    widget.controller.render()
                    await widget.settle()
                    let sample = try medianBackgroundRGB(in: widget.interaction)
                    let drift = max(abs(sample.r - resting.r), abs(sample.g - resting.g), abs(sample.b - resting.b))
                    #expect(
                        drift <= 5,
                        "\(colors.rawValue).\(mode.rawValue) \(name) background \(sample) drifted from resting \(resting) by \(drift)"
                    )
                }
            }
        }
    }
}

import AppKit
import IOSurface
import Testing

@testable import VikyVoice

@MainActor
@Suite("Widget motion", .serialized)
struct WidgetMotionTests {
    private static let settling: Duration = .milliseconds(900)

    private func mount(
        _ style: WidgetStyle, renderers: WidgetRendererCache = .shared
    ) async -> (panel: ScreenedPanel, view: WidgetMotionView) {
        let panel = ScreenedPanel(size: style.widgetSize)
        let view = style.makeView(renderers: renderers)
        view.reduceMotion(false)
        panel.contentView?.addSubview(view)
        await view.preparation?.value
        return (panel, view)
    }

    private func input(_ state: WidgetVisualState, loudness: Float = 0.7) -> WidgetAnimationInput {
        WidgetAnimationInput(
            state: state,
            levelProvider: state.isVoiceReactive ? { state == .speaking ? loudness : -50 + 42 * loudness } : nil)
    }

    private func frame(
        level: Double, tint: StateColor, facing: Double = 1, starts: Bool = false
    ) -> WidgetMotionFrame {
        WidgetMotionFrame(
            elapsed: starts ? 0 : 1 / 60, tempo: 1, level: level,
            bands: (0..<WidgetVoiceSignal.bandCount).map { level * (0.5 + 0.5 * sin(Double($0))) },
            work: 0, ambient: 0, shudder: .none, facing: facing, tint: tint, restarts: starts, reduced: false)
    }

    @Test("every style paints every state in its own color", arguments: WidgetStyle.allCases)
    func stateColors(style: WidgetStyle) async {
        let (panel, view) = await mount(style)
        defer { panel.close() }
        for state in WidgetVisualState.allCases {
            view.update(input(state))
            let expected = WidgetAnimationPalette.color(for: state, style: style)
            #expect(
                await view.comesToShow(expected),
                "\(state) wanted \(expected), shows \(String(describing: view.shownColor))")
        }
    }

    @Test("capture is violet except in Ember, agents are cyan and work is green")
    func paletteRoles() {
        for style in WidgetStyle.allCases {
            let capture = WidgetAnimationPalette.color(for: .recording, style: style)
            #expect(
                capture == (style == .ember ? WidgetAnimationPalette.emberCapture : WidgetAnimationPalette.recording))
            #expect(WidgetAnimationPalette.color(for: .listening, style: style) == capture)
            #expect(WidgetAnimationPalette.color(for: .speaking, style: style) == WidgetAnimationPalette.speaking)
            for state in [WidgetVisualState.processing, .processingStalled] {
                #expect(WidgetAnimationPalette.color(for: state, style: style) == WidgetAnimationPalette.processing)
            }
        }
    }

    @Test("a louder voice lights more of the mounted widget", arguments: [WidgetStyle.matrix, .voiceBars, .voiceWave])
    func loudnessReachesThePicture(style: WidgetStyle) async {
        let (panel, view) = await mount(style)
        defer { panel.close() }
        var loudness: Float = 0
        view.update(WidgetAnimationInput(state: .recording, levelProvider: { -50 + 42 * loudness }))
        try? await Task.sleep(for: Self.settling)
        let quiet = view.brightness
        loudness = 0.9
        #expect(await view.comesTo { view.brightness > quiet * 1.3 }, "quiet \(quiet), loud \(view.brightness)")
    }

    @Test("a louder voice changes the outline", arguments: WidgetStyle.allCases)
    func loudnessChangesTheOutline(style: WidgetStyle) {
        func outline(_ level: Double) -> CGPath {
            let motion = style.makeView().motion
            motion.advance(frame(level: 0, tint: WidgetAnimationPalette.recording, starts: true))
            for _ in 0..<30 { motion.advance(frame(level: level, tint: WidgetAnimationPalette.recording)) }
            return motion.silhouette
        }
        #expect(outline(0.1) == outline(0.1))
        #expect(outline(0.1) != outline(0.8))
    }

    @Test("Folio Fluid swells calmer than Prism, starts on the same frame and still opens wide")
    func folioFluidIsCalmer() {
        func radii(_ finish: WidgetFinish) -> [Double] {
            var pace = WidgetMotionPace(style: .fluid, finish: finish)
            let motion = FluidMotion()
            var decibels: Float = -50
            let input = WidgetAnimationInput(state: .recording, levelProvider: { decibels })
            return (0..<90).map { frame in
                if frame == 30 { decibels = -12 }
                let step = WidgetMotionPace.firstStep
                motion.advance(pace.frame(input, after: step, at: Double(frame) * step, reduced: false))
                return 12.35 + 5.3 * Double(motion.uniforms.motion.y)
            }
        }
        func largestStep(_ radii: [Double]) -> Double { zip(radii.dropFirst(), radii).map { $0 - $1 }.max() ?? 0 }
        let prism = radii(.glow)
        let folio = radii(.ink)
        #expect(largestStep(folio) < 0.6 * largestStep(prism))
        #expect(folio[30] > folio[29] + 0.1)
        #expect(folio[45] - folio[29] > 0.9 * (prism[45] - prism[29]))
    }

    @Test("Fluid opens smoothly on speech, including after a missed frame", arguments: [false, true])
    func fluidSpeechOnset(playback: Bool) {
        let decibels: Float = -20
        let voice = WidgetAnimationInput(state: playback ? .speaking : .recording) {
            playback ? AudioLevelMath.normalizeLevel(decibels) : decibels
        }
        let step = WidgetMotionPace.firstStep
        func outlines(opening: [Double]) -> [[Double]] {
            var pace = WidgetMotionPace(style: .fluid)
            let motion = FluidMotion()
            var clock = 0.0
            func advance(_ input: WidgetAnimationInput, by elapsed: Double) {
                clock += elapsed
                motion.advance(pace.frame(input, after: elapsed, at: clock, reduced: false))
            }
            func outline() -> [Double] {
                (0..<64).map { motion.radius(at: Double($0) * 2 * .pi / 64) }
            }
            for _ in 0..<60 { advance(WidgetAnimationInput(state: .idle), by: step) }
            pace.enter(voice.state, at: clock)
            let idle = outline()
            let onset = opening.map { elapsed in
                advance(voice, by: elapsed)
                return outline()
            }
            for _ in 0..<60 { advance(voice, by: step) }
            return [idle] + onset + [outline()]
        }
        func meanRadius(_ outline: [Double]) -> Double { outline.reduce(0, +) / Double(outline.count) }
        func largestStep(_ outlines: [[Double]]) -> Double {
            zip(outlines, outlines.dropFirst()).map { previous, next in
                let squares = zip(previous, next).map { before, after in (after - before) * (after - before) }
                return (squares.reduce(0, +) / Double(squares.count)).squareRoot()
            }.max() ?? 0
        }

        let regular = outlines(opening: Array(repeating: step, count: 6))
        let delayed = outlines(opening: [step, 0.1] + Array(repeating: step, count: 6))
        let idle = meanRadius(regular[0])
        let settled = meanRadius(regular[7])
        #expect(meanRadius(regular[1]) > idle)
        #expect(meanRadius(regular[3]) > (idle + settled) / 2)
        #expect(largestStep(Array(regular.dropLast())) < 0.85)
        #expect(largestStep(Array(delayed.dropLast())) < 1.7)
        #expect(abs(meanRadius(delayed[9]) - settled) < 0.01)
    }

    @Test(
        "half of a voice's light arrives and leaves in time",
        arguments: [
            (WidgetStyle.fluid, 0.048, 0.052), (.matrix, 0.1, 0.35), (.voiceBars, 0.08, 0.087),
            (.voiceWave, 0.136, 0.207), (.ember, 0.034, 0.058),
        ])
    func voiceLag(style: WidgetStyle, firstSyllable: Double, release: Double) async throws {
        var opening = [Double](repeating: 0, count: 49)
        var closing = opening
        for take in 0..<8 {
            for (loudness, sign) in [(Float(0.8), 1.0), (0.1, -1.0)] {
                let stage = try await WidgetStage(style: style)
                let before = try stage.play(input(.starting), frames: 60 + 9 * take, drawsAll: false)
                let spoken = try stage.play(input(.recording, loudness: loudness), frames: 48)
                let quiet = try stage.play(input(.recording, loudness: 0.1), frames: 48)
                for (index, picture) in (before + spoken).enumerated() { opening[index] += sign * picture.light }
                for (index, picture) in (spoken.suffix(1) + quiet).enumerated() {
                    closing[index] += sign * picture.light
                }
            }
        }
        let arrival = opening.time(reaching: 0.5)
        let departure = closing.time(reaching: 0.5)
        #expect(arrival < firstSyllable, "the first syllable took \(arrival) s")
        #expect(departure < release, "the voice lingered for \(departure) s")
    }

    @Test("Matrix moves the same way for the user and the agent")
    func matrixTreatsBothVoicesAlike() {
        let user = MatrixMotion()
        let agent = MatrixMotion()
        for step in 0..<120 {
            let level = step == 0 ? 0 : 0.5 + 0.4 * sin(Double(step) / 7)
            user.advance(frame(level: level, tint: WidgetAnimationPalette.recording, starts: step == 0))
            agent.advance(
                frame(level: level, tint: WidgetAnimationPalette.speaking, facing: -1, starts: step == 0))
            #expect(user.instances == agent.instances)
        }
        #expect(user.uniforms.tint != agent.uniforms.tint)
    }

    @Test("Matrix dots fade toward the capsule edge and stay inside it")
    func matrixEdgeFade() {
        let motion = MatrixMotion()
        motion.advance(frame(level: 1, tint: WidgetAnimationPalette.recording, starts: true))
        let capsule = CGPath(
            roundedRect: CGRect(x: -33, y: -20, width: 66, height: 40), cornerWidth: 20, cornerHeight: 20,
            transform: nil)
        #expect(motion.instances.allSatisfy { capsule.contains(CGPoint(x: CGFloat($0.x), y: CGFloat($0.y))) })
        let middle = motion.instances.filter { $0.y == 0 }.sorted { $0.x < $1.x }
        let fades = middle.map(\.w)
        #expect(fades == fades.reversed())
        #expect(fades.prefix(3) == fades.prefix(3).sorted().prefix(3) && fades[0] < 0.3)
        #expect(fades[fades.count / 2] == 1)
    }

    @Test("a loud voice and its cancellation never paint past the glass", arguments: WidgetStyle.allCases)
    func staysInsideTheGlass(style: WidgetStyle) async {
        let (panel, view) = await mount(style)
        defer { panel.close() }
        view.update(input(.recording, loudness: 1))
        let glass = CGPath(
            roundedRect: view.bounds, cornerWidth: style.cornerRadius, cornerHeight: style.cornerRadius,
            transform: nil)
        for step in 0..<40 {
            if step == 20 { view.update(input(.cancelled)) }
            try? await Task.sleep(for: .milliseconds(step < 20 ? 40 : 17))
            guard let picture = view.picture, let layer = view.layer?.sublayers?.first else { continue }
            let width = picture.width
            let outside = view.pixels.enumerated().filter { index, pixel in
                let point = CGPoint(
                    x: layer.frame.minX + (CGFloat(index % width) + 0.5) / layer.contentsScale,
                    y: layer.frame.minY + (CGFloat(index / width) + 0.5) / layer.contentsScale)
                return !glass.contains(point) && pixel.w > 25
            }
            #expect(outside.isEmpty, "\(outside.count) pixels outside")
        }
    }

    @Test("Ember's ring stays hollow while it speaks and shudders")
    func emberStaysHollow() async throws {
        let stage = try await WidgetStage(style: .ember)
        let seen =
            try stage.play(input(.recording, loudness: 1), frames: 60)
            + stage.play(input(.cancelled), frames: 42)
        for picture in seen {
            let middle = Double(picture.width - 1) / 2
            let center = picture.pixels.enumerated().filter { index, _ in
                hypot(Double(index % picture.width) - middle, Double(index / picture.width) - middle) < 4
            }
            #expect(center.allSatisfy { $0.element.w <= 2 }, "\(center.map(\.element.w)) at \(picture.time)")
        }
    }

    @Test("an idle widget keeps moving in gray without any voice", arguments: WidgetStyle.allCases)
    func idleMovesInGray(style: WidgetStyle) async throws {
        let (panel, view) = await mount(style)
        defer { panel.close() }
        view.update(input(.recording))
        view.update(input(.idle))
        try await Task.sleep(for: Self.settling)
        #expect(view.shows(WidgetAnimationPalette.idle))
        #expect(view.frameRate > 0 && view.frameRate <= 12)
        let seen = await view.pictures(for: .seconds(2))
        let first = try #require(seen.first)
        let moved = seen.map { $0.share(changedFrom: first) }.max() ?? 0
        #expect(moved > 0.1, "\(moved) of the picture changed")
        #expect(seen.count <= 28, "\(seen.count) pictures in two seconds")
        #expect(view.shows(WidgetAnimationPalette.idle))
    }

    @Test("cancelling shudders in red and then calms down", arguments: WidgetStyle.allCases)
    func cancellationShudders(style: WidgetStyle) async {
        let (panel, view) = await mount(style)
        defer { panel.close() }
        view.update(input(.processing))
        try? await Task.sleep(for: Self.settling)
        let working = await view.pictures(for: .milliseconds(300)).unrest(in: 0...0.3)
        view.update(input(.cancelled))
        #expect(await view.comesTo(within: .milliseconds(200)) { view.shows(WidgetAnimationPalette.cancellation) })
        let seen = await view.pictures(for: .milliseconds(1_300))
        let shudder = seen.unrest(in: 0...0.35)
        let after = seen.unrest(in: 0.95...1.3)
        #expect(shudder > 2.5 * after, "shudder \(shudder), after \(after)")
        #expect(shudder > 1.5 * working, "shudder \(shudder), work \(working)")
        #expect(view.shows(WidgetAnimationPalette.cancellation))
        view.update(input(.idle))
        #expect(await view.comesToShow(WidgetAnimationPalette.idle))
        #expect(view.frameRate > 0)
    }

    private static let changes: [(from: WidgetVisualState, to: WidgetVisualState)] = [
        (.idle, .recording), (.startingSlowly, .recording), (.recording, .processing), (.processing, .speaking),
        (.speaking, .recording), (.recording, .paused), (.paused, .recording), (.recording, .cancelled),
        (.processing, .cancelled), (.cancelled, .idle), (.cancelled, .recording),
    ]

    @Test("every change of state morphs out of the picture on screen", arguments: WidgetStyle.allCases)
    func changesMorph(style: WidgetStyle) async throws {
        let stage = try await WidgetStage(style: style)
        for (from, to) in Self.changes {
            let before = try stage.play(input(from), frames: from == .cancelled ? 18 : 60, drawsAll: false)
            let seen = try before + stage.play(input(to), frames: 27)
            let whole = try #require(seen.last).reshaped(from: seen[0])
            let steps = zip(seen.dropFirst(), seen).map { $0.reshaped(from: $1) }
            #expect(try #require(steps.max()) < 0.5 * whole, "\(from) to \(to) changed \(steps) of \(whole)")
        }
    }

    @Test("without a GPU the color still travels from the shown tint to the new one", arguments: WidgetStyle.allCases)
    func fallbackColorTravels(style: WidgetStyle) async throws {
        let (panel, view) = await mount(style, renderers: WidgetRendererCache(makeDevice: { nil }))
        defer { panel.close() }
        for (from, to) in Self.changes {
            view.update(input(from))
            try await Task.sleep(for: .milliseconds(from == .cancelled ? 300 : 700))
            let start = try #require(view.shownColor)
            let goal = WidgetAnimationPalette.color(for: to, style: style)
            let whole = start.distance(to: goal)
            view.update(input(to))
            var left = [whole, try #require(view.shownColor).distance(to: goal)]
            #expect(left[1] < whole && left[1] > whole / 2, "\(from) to \(to) first left \(left[1]) of \(whole)")
            let fill = try #require(view.layer?.sublayers?.compactMap { $0 as? CAShapeLayer }.first { $0.path != nil })
            let recordTint: @MainActor @Sendable () -> Void = {
                if let shown = view.shownColor?.distance(to: goal), shown != left.last { left.append(shown) }
            }
            let observation = fill.observe(\.fillColor) { _, _ in
                MainActor.assumeIsolated { recordTint() }
            }
            defer { observation.invalidate() }
            #expect(await view.comesTo(within: .milliseconds(500)) { view.shownColor == goal })
            #expect(left == left.sorted(by: >) && left.count > 6, "\(from) to \(to) passed \(left)")
        }
    }

    @Test("moving the widget into a card in the middle of a change does not cut the change short")
    func remountingKeepsTheMorph() async throws {
        let (panel, view) = await mount(.matrix, renderers: WidgetRendererCache(makeDevice: { nil }))
        defer { panel.close() }
        view.update(input(.recording))
        #expect(await view.comesTo { view.shownColor == WidgetAnimationPalette.recording })
        view.update(input(.processing))
        view.removeFromSuperview()
        panel.contentView?.addSubview(view)
        let shown = try #require(view.shownColor)
        #expect(shown != WidgetAnimationPalette.recording && shown != WidgetAnimationPalette.processing)
        #expect(await view.comesTo { view.shownColor == WidgetAnimationPalette.processing })
    }

    @Test("pausing drains the color over several pictures and then holds still", arguments: WidgetStyle.allCases)
    func pausingSettlesToAStill(style: WidgetStyle) async {
        let (panel, view) = await mount(style)
        defer { panel.close() }
        view.update(input(.recording))
        #expect(view.frameRate == 60)
        try? await Task.sleep(for: Self.settling)
        let vivid = view.shownColor?.nsColor.saturationComponent ?? 0
        view.update(input(.paused))
        var saturations: [CGFloat] = []
        _ = await view.comesTo {
            if let shown = view.shownColor?.nsColor.saturationComponent, saturations.last != shown {
                saturations.append(shown)
            }
            return view.frameRate == 0
        }
        let drained = saturations.last ?? 0
        let between = saturations.count { abs($0 - (vivid + drained) / 2) < 0.4 * (vivid - drained) }
        #expect(between >= 2, "from \(vivid) through \(saturations)")
        #expect(view.frameRate == 0)
        #expect(view.shows(WidgetAnimationPalette.paused))
        try? await Task.sleep(for: .milliseconds(100))
        let rest = view.picture
        try? await Task.sleep(for: .milliseconds(200))
        #expect(view.picture === rest)
    }

    @Test("opening the microphone keeps the idle look until a voice arrives", arguments: WidgetStyle.allCases)
    func armingDoesNotFlash(style: WidgetStyle) async {
        let (panel, view) = await mount(style)
        defer { panel.close() }
        try? await Task.sleep(for: Self.settling)
        var idle: [Double] = []
        for _ in 0..<40 {
            idle.append(view.brightness)
            try? await Task.sleep(for: .milliseconds(25))
        }
        view.update(input(.starting))
        var arming: [Double] = []
        for _ in 0..<15 {
            arming.append(view.brightness)
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect((arming.max() ?? 0) < (idle.max() ?? 0) * 1.1, "\(arming) after \(idle)")
        #expect(view.shows(WidgetAnimationPalette.idle))
        #expect(view.frameRate > 0)
        view.update(input(.recording))
        #expect(await view.comesToShow(WidgetAnimationPalette.color(for: .recording, style: style)))
    }

    @Test("a widget parked behind a card stops on the picture it had")
    func parkingKeepsThePicture() async {
        let (panel, view) = await mount(.fluid)
        defer { panel.close() }
        view.update(input(.recording))
        #expect(await view.comesToShow(WidgetAnimationPalette.recording))
        let held = view.picture
        let fill = view.fallbackFill
        view.update(.parked)
        #expect(view.frameRate == 0)
        panel.isOnScreen = false
        panel.isOnScreen = true
        try? await Task.sleep(for: .milliseconds(100))
        #expect(view.picture === held)
        #expect(view.fallbackFill == fill)
        #expect(view.shows(WidgetAnimationPalette.recording))
        view.update(input(.paused))
        #expect(await view.comesToShow(WidgetAnimationPalette.paused))
        #expect(await view.comesTo { view.frameRate == 0 })
    }

    @Test("work and a steady voice run at half rate and a rising voice at full rate")
    func frameRates() async {
        let (panel, view) = await mount(.matrix)
        defer { panel.close() }
        view.update(input(.processing))
        #expect(view.frameRate == 60)
        #expect(await view.comesTo { view.frameRate == 30 })
        var loudness: Float = 0
        view.update(WidgetAnimationInput(state: .recording, levelProvider: { -50 + 42 * loudness }))
        #expect(await view.comesTo { view.frameRate == 30 })
        loudness = 0.8
        #expect(await view.comesTo { view.frameRate == 60 })
        #expect(await view.comesTo { view.frameRate == 30 })
    }

    @Test("a covered, hidden or unmounted widget stops and returns in the current state")
    func hiddenWidgetsStop() async {
        let (panel, view) = await mount(.fluid)
        defer { panel.close() }
        view.update(input(.recording))
        #expect(await view.comesToShow(WidgetAnimationPalette.recording))

        panel.isOnScreen = false
        #expect(view.frameRate == 0)
        view.update(input(.speaking))
        #expect(view.frameRate == 0)
        #expect(await view.comesToShow(WidgetAnimationPalette.speaking))
        panel.isOnScreen = true
        #expect(view.frameRate > 0)

        view.isHidden = true
        #expect(view.frameRate == 0)
        view.isHidden = false
        #expect(view.frameRate > 0)

        view.removeFromSuperview()
        #expect(view.frameRate == 0)
        #expect(view.picture == nil)
        view.update(input(.processing))
        panel.contentView?.addSubview(view)
        #expect(view.frameRate > 0)
        #expect(await view.comesToShow(WidgetAnimationPalette.processing))

        view.update(input(.idle))
        panel.isOnScreen = false
        #expect(view.frameRate == 0)
        panel.isOnScreen = true
        #expect(view.frameRate > 0)
    }

    @Test("a widget that rests before its panel appears is already painted")
    func restsPaintedBeforeFirstAppearance() async {
        let panel = ScreenedPanel(size: WidgetStyle.ember.widgetSize)
        panel.isOnScreen = false
        defer { panel.close() }
        let view = WidgetStyle.ember.makeView()
        view.update(input(.paused))
        panel.contentView?.addSubview(view)
        #expect(await view.comesToShow(WidgetAnimationPalette.paused))
        panel.isOnScreen = true
        #expect(await view.comesTo { view.frameRate == 0 })
        #expect(view.shows(WidgetAnimationPalette.paused))
    }

    @Test("a new take can replace a held frame even before the panel becomes visible")
    func heldFramesDoNotFreezeCaptureFeedback() async throws {
        let panel = ScreenedPanel(size: WidgetStyle.matrix.widgetSize)
        panel.isOnScreen = false
        defer { panel.close() }
        let view = WidgetStyle.matrix.makeView()
        panel.contentView?.addSubview(view)
        await view.preparation?.value
        var held: [IOSurface] = []
        defer { for surface in held { surface.decrementUseCount() } }
        for state in [WidgetVisualState.idle, .speaking, .starting] {
            view.update(input(state))
            let color = WidgetAnimationPalette.color(for: state)
            #expect(await view.comesTo { view.picture != nil && view.shows(color) }, "\(state)")
            let frame = try #require(view.picture)
            frame.incrementUseCount()
            held.append(frame)
        }
        view.update(input(.recording))
        #expect(await view.comesTo { view.picture != nil && view.shows(WidgetAnimationPalette.recording) })
        #expect(view.frameRate == 0)
        panel.isOnScreen = true
        #expect(await view.comesTo { view.picture != nil && view.shows(WidgetAnimationPalette.recording) })
        #expect(view.frameRate > 0)
    }

    @Test("changing style stops the old widget and paints the new one")
    func styleChange() async {
        let panel = ScreenedPanel(size: CGSize(width: 82, height: 40))
        defer { panel.close() }
        let host = WidgetAnimationHostView(frame: NSRect(x: 0, y: 0, width: 82, height: 40))
        panel.contentView?.addSubview(host)
        var previous: WidgetMotionView?
        for style in WidgetStyle.allCases {
            let view = style.makeView()
            host.mount(view)
            host.mount(view)
            view.update(input(.speaking))
            #expect(host.mountedComponent === view)
            #expect(host.subviews == [view])
            #expect(await view.comesToShow(WidgetAnimationPalette.speaking))
            #expect(view.frameRate > 0)
            #expect(previous?.superview == nil)
            #expect(previous?.frameRate ?? 0 == 0)
            #expect(previous?.picture == nil)
            previous = view
        }
    }

    @Test("reduced motion holds still but keeps color and loudness", arguments: WidgetStyle.allCases)
    func reducedMotion(style: WidgetStyle) async throws {
        let (panel, view) = await mount(style)
        defer { panel.close() }
        view.reduceMotion(true)
        for state in [WidgetVisualState.processing, .idle, .cancelled] {
            view.update(input(state))
            #expect(await view.comesTo { view.frameRate == 0 })
            #expect(view.shows(WidgetAnimationPalette.color(for: state)))
            let still = view.picture
            try? await Task.sleep(for: .milliseconds(200))
            #expect(view.picture === still)
        }

        var loudness: Float = 0.2
        view.update(WidgetAnimationInput(state: .recording, levelProvider: { -50 + 42 * loudness }))
        try? await Task.sleep(for: Self.settling)
        let steady = view.picture
        try? await Task.sleep(for: .milliseconds(200))
        #expect(view.picture === steady)
        let surface = try #require(view.layer?.sublayers?.first { $0.contents is IOSurface })
        var repainted = false
        let recordPicture: @MainActor @Sendable () -> Void = {
            if let picture = view.picture, picture !== steady { repainted = true }
        }
        let observation = surface.observe(\.contents) { _, _ in
            MainActor.assumeIsolated { recordPicture() }
        }
        defer { observation.invalidate() }
        loudness = 0.9
        #expect(await view.comesTo { repainted })
    }

    @Test("without a GPU every style still shows its state", arguments: WidgetStyle.allCases)
    func fallsBackWithoutGPU(style: WidgetStyle) async {
        let (panel, view) = await mount(style, renderers: WidgetRendererCache(makeDevice: { nil }))
        defer { panel.close() }
        for state in [WidgetVisualState.idle, .recording, .processing, .speaking] {
            view.update(input(state))
            #expect(await view.comesToShow(WidgetAnimationPalette.color(for: state, style: style)))
        }
        #expect(view.picture == nil)
        #expect(view.fallbackFill != nil)
    }

    @Test("the widget preview speaks at a believable level in each state's own unit")
    func previewLevels() {
        let moments = stride(from: 0.0, to: 4, by: 0.05)
        func heard(_ state: WidgetVisualState) -> [Float] {
            moments.map { WidgetPreview.Coordinator.synthLevel(for: state, at: $0) }
        }
        for levels in [heard(.recording).map(WidgetVoiceSignal.normalizedMicrophone), heard(.speaking)] {
            #expect(levels.allSatisfy { $0 > 0.2 && $0 <= 1 })
            #expect(levels.count { $0 == 1 } < levels.count / 4)
            #expect((levels.max() ?? 0) - (levels.min() ?? 0) > 0.2)
        }
    }
}

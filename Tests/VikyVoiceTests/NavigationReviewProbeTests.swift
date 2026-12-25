import AppKit
import Darwin
import Foundation
import KeyboardShortcuts
import SwiftUI
import Synchronization
import Testing
import VikyEngineCore

@testable import VikyVoice

@MainActor
@Suite("Navigation review probes", .serialized, IsolatedSettings())
struct NavigationReviewProbeTests {
    private static func visibleViews(in root: NSView) -> [NSView] {
        var found: [NSView] = []
        var stack: [NSView] = [root]
        while let view = stack.popLast() {
            guard !view.isHidden else { continue }
            found.append(view)
            stack.append(contentsOf: view.subviews)
        }
        return found
    }

    private static func processCPUMilliseconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) * 1000
            + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1000
    }

    private static func settle(_ fixture: NavigationPinFixture, milliseconds: Int) async {
        let deadline = Date().addingTimeInterval(Double(milliseconds) / 1000)
        repeat {
            fixture.pump(milliseconds: 10)
            try? await Task.sleep(for: .milliseconds(10))
        } while Date() < deadline
    }

    private struct PixelShot {
        let width: Int
        let height: Int
        let bytes: [UInt8]

        @MainActor
        static func capture(_ view: NSView) -> PixelShot? {
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
            view.cacheDisplay(in: view.bounds, to: rep)
            let width = rep.pixelsWide
            let height = rep.pixelsHigh
            guard let cgImage = rep.cgImage,
                let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)
            else { return nil }
            var output = [UInt8](repeating: 0, count: width * height * 4)
            output.withUnsafeMutableBytes { buffer in
                guard
                    let context = CGContext(
                        data: buffer.baseAddress,
                        width: width,
                        height: height,
                        bitsPerComponent: 8,
                        bytesPerRow: width * 4,
                        space: colorSpace,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                    )
                else { return }
                context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            }
            return PixelShot(width: width, height: height, bytes: output)
        }

        func diffPixels(against other: PixelShot, minX: Int = 470, threshold: Int = 12) -> Int {
            guard width == other.width, height == other.height else { return -1 }
            var changed = 0
            for y in 0..<height {
                for x in minX..<width {
                    let index = (y * width + x) * 4
                    if abs(Int(bytes[index]) - Int(other.bytes[index])) > threshold
                        || abs(Int(bytes[index + 1]) - Int(other.bytes[index + 1])) > threshold
                        || abs(Int(bytes[index + 2]) - Int(other.bytes[index + 2])) > threshold
                    {
                        changed += 1
                    }
                }
            }
            return changed
        }
    }

    private static func movePointer(to point: NSPoint, in fixture: NavigationPinFixture) {
        guard
            let event = NSEvent.mouseEvent(
                with: .mouseMoved,
                location: point,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: fixture.window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 0,
                pressure: 0
            )
        else { return }
        fixture.window.sendEvent(event)
        var stack: [NSView] = [fixture.host]
        while let view = stack.popLast() {
            guard !view.isHidden else { continue }
            if String(describing: Swift.type(of: view)).contains("HostingView") {
                for area in view.trackingAreas {
                    let inside = view.convert(view.bounds, to: nil).contains(point)
                    if let enterExit = NSEvent.enterExitEvent(
                        with: inside ? .mouseEntered : .mouseExited,
                        location: point,
                        modifierFlags: [],
                        timestamp: event.timestamp,
                        windowNumber: fixture.window.windowNumber,
                        context: nil,
                        eventNumber: 0,
                        trackingNumber: unsafeBitCast(area, to: Int.self),
                        userData: nil
                    ) {
                        if enterExit.type == .mouseEntered {
                            view.mouseEntered(with: enterExit)
                        } else {
                            view.mouseExited(with: enterExit)
                        }
                    }
                }
                view.mouseMoved(with: event)
            }
            stack.append(contentsOf: view.subviews)
        }
    }

    @Test("Probe A: transformations clear missing-key rows after adding key and returning")
    func transformationsMissingKeyClearsAfterAddingKeyAndReturning() async throws {
        let fixture = try await NavigationPinFixture()
        defer { fixture.tearDown() }

        func missingKeyCount() -> Int {
            Self.visibleViews(in: fixture.host).filter {
                $0.identifier?.rawValue.hasPrefix("transformation-missing-key-") == true
            }.count
        }

        await fixture.select(.transformations)
        let sawMissing = await fixture.waitUntil(seconds: 2) { missingKeyCount() > 0 }
        #expect(sawMissing)

        await fixture.select(.apiKeys)
        await Self.settle(fixture, milliseconds: 260)
        let groqAccount = try #require(TransformProviderKind.groq.keychainAccount)
        fixture.keychain.seed("gsk_new_key", account: groqAccount)

        await fixture.select(.transformations)
        let cleared = await fixture.waitUntil(seconds: 2) { missingKeyCount() == 0 }
        #expect(cleared)
    }

    @Test("Probe B: revealed API key masks again after leaving and returning")
    func revealedAPIKeyMasksAgainAfterLeavingAndReturning() async throws {
        let fixture = try await NavigationPinFixture()
        defer { fixture.tearDown() }

        let groqAccount = try #require(TransformProviderKind.groq.keychainAccount)
        fixture.keychain.seed("gsk_secret_value", account: groqAccount)

        await fixture.select(.apiKeys)
        await Self.settle(fixture, milliseconds: 150)
        #expect(fixture.clickControl(label: "Show value"))
        let revealed = await fixture.waitUntil(seconds: 2) { fixture.probe(label: "Hide value") != nil }
        #expect(revealed)

        await fixture.select(.general)
        await Self.settle(fixture, milliseconds: 260)
        await fixture.select(.apiKeys)
        await Self.settle(fixture, milliseconds: 200)

        #expect(fixture.probe(label: "Hide value") == nil)
        let revealedPlainValues = fixture.editableTextFields()
            .filter { !($0 is NSSecureTextField) && !$0.stringValue.isEmpty }
            .map(\.stringValue)
        #expect(!revealedPlainValues.contains("gsk_secret_value"))
    }

    @Test("Probe C: Find in transcript resets on leaving meetings and returning")
    func transcriptSearchResetsOnLeavingMeetings() async throws {
        let fixture = try await NavigationPinFixture()
        defer { fixture.tearDown() }

        fixture.coordinator.openMeetingID = fixture.meetingID
        await fixture.select(.meetings)
        await Self.settle(fixture, milliseconds: 250)

        func transcriptField() -> NSTextField? {
            fixture.editableTextFields().first {
                ($0.placeholderString ?? $0.placeholderAttributedString?.string ?? "").contains("transcript")
            } ?? fixture.editableTextFields().first
        }

        let field = try #require(transcriptField())
        fixture.type("segment 7", into: field)
        await Self.settle(fixture, milliseconds: 150)
        #expect(transcriptField()?.stringValue == "segment 7")

        await fixture.select(.general)
        await Self.settle(fixture, milliseconds: 260)
        await fixture.select(.meetings)
        await Self.settle(fixture, milliseconds: 250)

        #expect(transcriptField()?.stringValue == "")
    }

    @Test("Probe C2: Find in transcript survives closing and reopening the window")
    func transcriptSearchSurvivesClosingAndReopeningWindow() async throws {
        let fixture = try await NavigationPinFixture()
        defer { fixture.tearDown() }

        fixture.coordinator.openMeetingID = fixture.meetingID
        fixture.windowManager.show(pane: .meetings)
        await Self.settle(fixture, milliseconds: 400)

        func transcriptField() -> NSTextField? {
            guard let root = fixture.windowManager.activeWindowForTesting?.contentView else { return nil }
            let fields = Self.visibleViews(in: root).compactMap { $0 as? NSTextField }.filter(\.isEditable)
            return fields.first {
                ($0.placeholderString ?? $0.placeholderAttributedString?.string ?? "").contains("transcript")
            } ?? fields.first
        }

        let field = try #require(transcriptField())
        fixture.type("segment 7", into: field)
        await Self.settle(fixture, milliseconds: 200)
        #expect(transcriptField()?.stringValue == "segment 7")

        fixture.windowManager.close()
        await Self.settle(fixture, milliseconds: 150)
        fixture.windowManager.show()
        await Self.settle(fixture, milliseconds: 450)

        #expect(transcriptField()?.stringValue == "segment 7")
    }

    @Test("Probe D: meeting consent sheet closes when switching away from outside")
    func meetingConsentSheetClosesWhenSwitchingAwayFromOutside() async throws {
        let fixture = try await NavigationPinFixture()
        defer {
            for sheet in fixture.window.sheets {
                fixture.window.endSheet(sheet)
            }
            fixture.tearDown()
        }

        await fixture.select(.meetings)
        await Self.settle(fixture, milliseconds: 150)
        _ = fixture.coordinator.start()
        let presented = await fixture.waitUntil(seconds: 2) { !fixture.window.sheets.isEmpty }
        #expect(presented)
        #expect(fixture.coordinator.pendingStart != nil)

        await fixture.select(.general)
        let dismissed = await fixture.waitUntil(seconds: 2) {
            fixture.window.sheets.isEmpty && fixture.coordinator.pendingStart == nil
        }
        #expect(dismissed)
    }

    @Test("Probe E: leaving shortcuts with an armed recorder re-enables global hotkeys")
    func leavingShortcutsWithArmedRecorderReenablesGlobalHotkeys() async throws {
        let fixture = try await NavigationPinFixture()
        defer {
            KeyboardShortcuts.isEnabled = true
            fixture.tearDown()
        }

        let name = KeyboardShortcuts.Name.togglePause
        let saved = KeyboardShortcuts.getShortcut(for: name)
        defer { KeyboardShortcuts.setShortcut(saved, for: name) }
        KeyboardShortcuts.setShortcut(.init(.f19, modifiers: [.control, .option]), for: name)

        await fixture.select(.shortcuts)
        await Self.settle(fixture, milliseconds: 200)

        let probes = AccessibilityTestSupport.allProbes(in: fixture.host).filter {
            !$0.isHiddenOrHasHiddenAncestor && ($0.probeLabel == "Reset shortcut" || $0.probeLabel == "Clear shortcut")
        }
        let target = try #require(probes.last)
        _ = target.scrollToVisible(target.bounds.insetBy(dx: -10, dy: -60))
        await Self.settle(fixture, milliseconds: 150)
        let rect = target.convert(target.bounds, to: nil)
        for eventType in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            if let event = NSEvent.mouseEvent(
                with: eventType,
                location: NSPoint(x: rect.minX - 50, y: rect.midY),
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: fixture.window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1
            ) {
                fixture.window.sendEvent(event)
            }
        }
        let armed = await fixture.waitUntil(seconds: 2) { !KeyboardShortcuts.isEnabled }
        #expect(armed)

        await fixture.select(.general)
        let reenabled = await fixture.waitUntil(seconds: 2) { KeyboardShortcuts.isEnabled }
        #expect(reenabled)
    }

    @Test("Probe F: live meeting transcript returns at bottom, follows new words, and idles when hidden")
    func liveMeetingTranscriptReturnsAtBottomFollowsNewWordsAndIdlesWhenHidden() async throws {
        let fixture = try await NavigationPinFixture()
        defer { fixture.tearDown() }

        await fixture.coordinator.startWithConsentForTesting()
        let recording = await fixture.waitUntil(seconds: 2) { fixture.coordinator.state == .recording }
        #expect(recording)

        func addSegment(_ index: Int) {
            if let segment = MeetingTranscriptSegment(
                source: index.isMultiple(of: 2) ? .microphone : .system,
                startSeconds: Double(index) * 4,
                endSeconds: Double(index) * 4 + 3,
                text: "Live words number \(index) that fill a line of the transcript view",
                speakerID: nil
            ) {
                fixture.coordinator.handleForTesting(.transcriptSegment(segment))
            }
        }

        for index in 0..<80 { addSegment(index) }

        func feedLevels() async -> Double {
            let started = Self.processCPUMilliseconds()
            for index in 0..<40 {
                fixture.coordinator.handleForTesting(
                    .sourceLevel(index.isMultiple(of: 2) ? .microphone : .system, dbFS: Float(-20 - index % 9))
                )
                await Self.settle(fixture, milliseconds: 25)
            }
            return Self.processCPUMilliseconds() - started
        }

        await fixture.select(.general)
        await Self.settle(fixture, milliseconds: 250)
        let neverVisitedCPU = await feedLevels()

        await fixture.select(.meetings)
        await Self.settle(fixture, milliseconds: 450)

        func liveScroll() -> NSScrollView? {
            fixture.contentScrollViews().max { fixture.travel($0) < fixture.travel($1) }
        }

        func distanceFromBottom(_ scroll: NSScrollView) -> CGFloat {
            let maxOffset = max(0, fixture.travel(scroll))
            return max(0, maxOffset - scroll.contentView.bounds.minY)
        }

        let initialScroll = try #require(liveScroll())
        #expect(fixture.travel(initialScroll) > 100)
        #expect(distanceFromBottom(initialScroll) < 80)

        await fixture.select(.general)
        await Self.settle(fixture, milliseconds: 300)
        let hiddenMeetingsCPU = await feedLevels()
        #expect(hiddenMeetingsCPU < max(180, neverVisitedCPU * 4))

        for index in 80..<84 { addSegment(index) }
        await fixture.select(.meetings)
        await Self.settle(fixture, milliseconds: 500)

        let returnedScroll = try #require(liveScroll())
        #expect(distanceFromBottom(returnedScroll) < 80)
        let resumeShown = Self.visibleViews(in: fixture.host).contains {
            $0.identifier?.rawValue == "meeting-resume-live"
        }
        #expect(!resumeShown)

        let travelBeforeNewWord = fixture.travel(returnedScroll)
        addSegment(84)
        await Self.settle(fixture, milliseconds: 350)
        let followedScroll = try #require(liveScroll())
        #expect(fixture.travel(followedScroll) >= travelBeforeNewWord)
        #expect(distanceFromBottom(followedScroll) < 80)

        await fixture.coordinator.stop()
    }

    @Test("Probe G: open select menu closes when switching away from outside")
    func openSelectMenuClosesWhenSwitchingAwayFromOutside() async throws {
        let fixture = try await NavigationPinFixture()
        defer { fixture.tearDown() }

        await fixture.select(.recording)
        await Self.settle(fixture, milliseconds: 250)
        let popup = try #require(
            AccessibilityTestSupport.allProbes(in: fixture.host).first {
                !$0.isHiddenOrHasHiddenAncestor && $0.probeRole == .popUpButton
            }
        )
        #expect(AccessibilityTestSupport.press(popup, in: fixture.window))
        let opened = await fixture.waitUntil(seconds: 2) { (fixture.window.childWindows?.count ?? 0) > 0 }
        #expect(opened)

        await fixture.select(.general)
        let closed = await fixture.waitUntil(seconds: 2) { (fixture.window.childWindows?.count ?? 0) == 0 }
        #expect(closed)
    }

    @Test("Probe H: failed key save followed by a look change never writes an old key over a newer one")
    func failedKeySaveFollowedByLookChangeNeverWritesOverNewerKey() async throws {
        let keychain = InMemoryKeychain(dropsWrites: true)
        let fixture = try await NavigationPinFixture(keychain: keychain)
        defer {
            APIKeyDraftStore.shared.clearAll()
            fixture.tearDown()
        }

        await fixture.select(.apiKeys)
        await Self.settle(fixture, milliseconds: 150)
        let field = try #require(fixture.editableTextFields().first)
        fixture.type("sk-old-draft", into: field)

        await fixture.select(.general)
        await Self.settle(fixture, milliseconds: 300)

        let writesOnLeave = keychain.calls.filter { !$0.hasPrefix("read") }
        let account = try #require(writesOnLeave.last?.split(separator: " ").last.map(String.init))
        keychain.seed("sk-newer", account: account)
        APIKeyDraftStore.shared.clearFailedDraft(for: account)
        await Self.settle(fixture, milliseconds: 80)

        fixture.defaults.set(AppearanceMode.dark.rawValue, forKey: SettingsKeys.appearanceMode)
        await Self.settle(fixture, milliseconds: 400)

        let laterWrites = keychain.calls.filter { !$0.hasPrefix("read") }
        #expect(Array(laterWrites.dropFirst(writesOnLeave.count)).isEmpty)
        let stored = Keychain.$backend.withValue(keychain) { Keychain.get(account: account) }
        #expect(stored == "sk-newer")
    }

    @Test("N1: meetings list and tiles show hover state and actions after scrolling stops under a still pointer")
    func meetingsHoverRestoresAfterScrollStops() async throws {
        try await TestCursorVisibility.withVisibleCursor {
            let fixture = try await NavigationPinFixture(origin: NSPoint(x: 9_000, y: 9_000))
            defer { fixture.tearDown() }

            for mode in [LibraryViewMode.list, .grid] {
                fixture.defaults.set(mode.rawValue, forKey: SettingsKeys.meetingsViewMode)
                await fixture.select(.about)
                await Self.settle(fixture, milliseconds: 150)
                await fixture.select(.meetings)
                await Self.settle(fixture, milliseconds: 350)

                let away = NSPoint(x: 5, y: 5)
                let target = NSPoint(x: 600, y: 250)
                Self.movePointer(to: away, in: fixture)
                await Self.settle(fixture, milliseconds: 250)
                let plain = try #require(PixelShot.capture(fixture.host))

                Self.movePointer(to: target, in: fixture)
                await Self.settle(fixture, milliseconds: 250)
                let hoveredBeforeScroll = try #require(PixelShot.capture(fixture.host))
                #expect(hoveredBeforeScroll.diffPixels(against: plain) > 50, "mode \(mode.rawValue) initial hover")

                let scroll = try #require(fixture.scrollableContentScroll())
                for step in 1...10 {
                    scroll.contentView.scroll(to: NSPoint(x: 0, y: Double(step) * 16))
                    scroll.reflectScrolledClipView(scroll.contentView)
                    await Self.settle(fixture, milliseconds: 16)
                    Self.movePointer(to: target, in: fixture)
                }
                await Self.settle(fixture, milliseconds: 450)
                let atRestAfterScroll = try #require(PixelShot.capture(fixture.host))

                Self.movePointer(to: NSPoint(x: target.x + 3, y: target.y + 1), in: fixture)
                await Self.settle(fixture, milliseconds: 300)
                let afterNudge = try #require(PixelShot.capture(fixture.host))

                Self.movePointer(to: away, in: fixture)
                await Self.settle(fixture, milliseconds: 300)
                let unhoveredAfterScroll = try #require(PixelShot.capture(fixture.host))

                #expect(
                    atRestAfterScroll.diffPixels(against: unhoveredAfterScroll) > 50,
                    "mode \(mode.rawValue) hover did not appear after scroll stopped"
                )
                #expect(
                    afterNudge.diffPixels(against: unhoveredAfterScroll) > 50,
                    "mode \(mode.rawValue) hover did not appear after moving inside row"
                )
            }
        }
    }

    @Test("N2: shortcut changed while hidden copy waits shows the new shortcut on return")
    func shortcutChangedWhileHiddenShowsNewShortcutOnReturn() async throws {
        let fixture = try await NavigationPinFixture()
        defer { fixture.tearDown() }

        let name = KeyboardShortcuts.Name.togglePause
        let saved = KeyboardShortcuts.getShortcut(for: name)
        defer { KeyboardShortcuts.setShortcut(saved, for: name) }

        KeyboardShortcuts.setShortcut(.init(.f18, modifiers: [.control, .option]), for: name)

        func scrollToBottom() async {
            for _ in 0..<2 {
                if let scroll = fixture.scrollableContentScroll() {
                    fixture.scroll(scroll, to: fixture.travel(scroll) * 0.75)
                }
                await Self.settle(fixture, milliseconds: 150)
            }
        }

        await fixture.select(.shortcuts)
        await Self.settle(fixture, milliseconds: 300)
        await scrollToBottom()
        let before = try #require(PixelShot.capture(fixture.host))

        await fixture.select(.general)
        await Self.settle(fixture, milliseconds: 450)
        KeyboardShortcuts.setShortcut(.init(.f17, modifiers: [.command, .control, .option]), for: name)
        await Self.settle(fixture, milliseconds: 80)

        await fixture.select(.shortcuts)
        await Self.settle(fixture, milliseconds: 350)
        await scrollToBottom()
        let after = try #require(PixelShot.capture(fixture.host))

        #expect(after.diffPixels(against: before) > 200)
    }

    private static func captureFirstFrame(
        switchingTo pane: Pane,
        in fixture: NavigationPinFixture
    ) async -> PixelShot? {
        var shot: PixelShot?
        var armed = false
        let host = fixture.host
        let observer = CFRunLoopObserverCreateWithHandler(
            nil,
            CFRunLoopActivity.beforeWaiting.rawValue,
            true,
            3_000_000
        ) { _, _ in
            MainActor.assumeIsolated {
                guard armed, shot == nil else { return }
                shot = PixelShot.capture(host)
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        let selection = fixture.selection
        DispatchQueue.main.async {
            selection.pane = pane
            armed = true
        }
        await settle(fixture, milliseconds: 150)
        CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
        return shot
    }

    @Test("N3: transcription and voice show missing on-device model warning on first frame without jump")
    func transcriptionAndVoiceFirstFrameShowMissingModelWarningWithoutJump() async throws {
        let hooks = MainWindowPageHooks()
        hooks.voiceSystemVoiceLoader = {
            [STTModelOption(id: "com.apple.voice.compact.en-US.Samantha", displayName: "Samantha")]
        }
        let fixture = try await NavigationPinFixture(hooks: hooks)
        defer { fixture.tearDown() }

        fixture.defaults.set(STTProviderKind.local.rawValue, forKey: SettingsKeys.sttProvider)
        fixture.defaults.set(TTSProviderKind.local.rawValue, forKey: SettingsKeys.ttsProvider)
        fixture.defaults.set(TTSCatalog.defaultModel(for: .local), forKey: SettingsKeys.ttsModel)
        fixture.defaults.set(TTSCatalog.defaultVoice(for: .local), forKey: SettingsKeys.ttsVoice)

        for pane in [Pane.transcription, .voice] {
            await fixture.select(.about)
            await Self.settle(fixture, milliseconds: 200)

            let firstVisitFirst = try #require(await Self.captureFirstFrame(switchingTo: pane, in: fixture))
            await Self.settle(fixture, milliseconds: 400)
            let firstVisitSettled = try #require(PixelShot.capture(fixture.host))

            await fixture.select(.about)
            await Self.settle(fixture, milliseconds: 450)

            let returnFirst = try #require(await Self.captureFirstFrame(switchingTo: pane, in: fixture))
            await Self.settle(fixture, milliseconds: 400)
            let returnSettled = try #require(PixelShot.capture(fixture.host))

            #expect(
                firstVisitFirst.diffPixels(against: firstVisitSettled) == 0,
                "pane \(pane.rawValue) first visit jumped after first frame"
            )
            #expect(
                returnFirst.diffPixels(against: returnSettled) == 0,
                "pane \(pane.rawValue) return jumped after first frame"
            )
            #expect(
                returnFirst.diffPixels(against: firstVisitSettled) == 0,
                "pane \(pane.rawValue) return first frame differed from first visit settled"
            )
        }
    }

    @Test("N5: Copied state clears even when the row scrolls off screen before its timer finishes")
    func copiedMarkClearsAfterScrollingRowOutOfView() async throws {
        let fixture = try await NavigationPinFixture()
        defer { fixture.tearDown() }

        await fixture.select(.recordings)
        await Self.settle(fixture, milliseconds: 200)

        let copyButton = try #require(
            AccessibilityTestSupport.allProbes(in: fixture.host).first {
                !$0.isHiddenOrHasHiddenAncestor && $0.probeLabel == "Copy transcript"
            }
        )
        #expect(AccessibilityTestSupport.press(copyButton, in: fixture.window))
        await Self.settle(fixture, milliseconds: 80)

        let showedCopied = AccessibilityTestSupport.allProbes(in: fixture.host).contains {
            !$0.isHiddenOrHasHiddenAncestor && $0.probeLabel == "Copied"
        }
        #expect(showedCopied)

        let scroll = try #require(fixture.scrollableContentScroll())
        fixture.scroll(scroll, to: fixture.travel(scroll))
        await Self.settle(fixture, milliseconds: 150)

        fixture.scroll(scroll, to: 0)
        await Self.settle(fixture, milliseconds: 1500)

        let stillCopied = AccessibilityTestSupport.allProbes(in: fixture.host).contains {
            !$0.isHiddenOrHasHiddenAncestor && $0.probeLabel == "Copied"
        }
        #expect(!stillCopied)
    }

    @Test("every page returns in initial state matching a first visit after mutation and leave")
    func everyPageLeavesAndReturnsMatchingFirstVisit() async throws {
        let hooks = MainWindowPageHooks()
        var prepared: Set<Pane> = []
        var promoted: [Pane] = []
        let micDevices = Mutex([
            MicrophoneDevice(id: "walk-mic-1", name: "Studio Mic", modelID: "walk-mic-1")
        ])
        hooks.recordingDeviceLoader = { micDevices.withLock { $0 } }
        hooks.onHostedPagePrepared = { prepared.insert($0) }
        hooks.onHostedPagePromoted = { promoted.append($0) }
        let fixture = try await NavigationPinFixture(size: NSSize(width: 940, height: 610), hooks: hooks)
        let savedShortcut = KeyboardShortcuts.getShortcut(for: .togglePause)
        defer {
            KeyboardShortcuts.setShortcut(savedShortcut, for: .togglePause)
            for sheet in fixture.window.sheets { fixture.window.endSheet(sheet) }
            fixture.tearDown()
        }

        func snapshot() -> (scrollOffsets: [Int], editableValues: [String], sheets: Int, childWindows: Int) {
            let offsets = fixture.contentScrollViews().map { Int($0.contentView.bounds.minY.rounded()) }
            let values = fixture.editableTextFields().map(\.stringValue)
            return (offsets, values, fixture.window.sheets.count, fixture.window.childWindows?.count ?? 0)
        }

        for pane in Pane.allCases {
            await fixture.select(pane)
            await Self.settle(fixture, milliseconds: 150)
            let baseline = snapshot()

            if let scroll = fixture.scrollableContentScroll() {
                let target = min(140, fixture.travel(scroll))
                if target > 15 {
                    fixture.scroll(scroll, to: target)
                }
            }
            switch pane {
            case .recordings, .meetings, .transformations, .snippets:
                if let search = fixture.editableTextFields().first {
                    fixture.type("transient-query", into: search)
                }
            case .apiKeys:
                _ = fixture.clickControl(label: "Show value")
            case .recording:
                if let popup = AccessibilityTestSupport.allProbes(in: fixture.host).first(where: {
                    !$0.isHiddenOrHasHiddenAncestor && $0.probeRole == .popUpButton
                }) {
                    _ = AccessibilityTestSupport.press(popup, in: fixture.window)
                }
            case .meetingSettings:
                _ = fixture.clickControl(label: "1 voice")
            case .transcription:
                _ = fixture.clickControl(label: "Add from Hugging Face…")
            default:
                break
            }

            let away: Pane = pane == .about ? .general : .about
            await fixture.select(away)

            switch pane {
            case .recordings:
                fixture.store.addRecording(
                    RecordingEntry(
                        id: UUID(),
                        date: Date(timeIntervalSince1970: 1_724_599_000),
                        duration: 4,
                        transcript: "Walk outside mutation recording",
                        provider: "Parakeet",
                        model: "Parakeet TDT v3",
                        fileName: "walk-new.m4a"
                    )
                )
            case .meetings:
                try await fixture.coordinator.speakerStore.rename(id: "speaker-1", to: "Grace Hopper")
            case .transformations:
                fixture.keychain.seed("gsk-walk-added", account: TransformProviderKind.groq.keychainAccount ?? "")
            case .snippets:
                fixture.store.addSnippet(Snippet(triggers: ["walk-key"], expansion: "Walk outside snippet"))
            case .general:
                fixture.defaults.set(true, forKey: SettingsKeys.pressEnterAfterPaste)
            case .appearance:
                fixture.defaults.set(true, forKey: SettingsKeys.widgetDetailedView)
            case .recording:
                micDevices.withLock {
                    $0 = [
                        MicrophoneDevice(id: "walk-mic-1", name: "Studio Mic", modelID: "walk-mic-1"),
                        MicrophoneDevice(id: "walk-mic-2", name: "USB Condenser", modelID: "walk-mic-2"),
                    ]
                }
                fixture.defaults.set(true, forKey: SettingsKeys.keepBluetoothMicWarm)
            case .meetingSettings:
                fixture.defaults.set(true, forKey: SettingsKeys.meetingStartMuted)
            case .transcription:
                _ = fixture.appState.commitTranscriptionSelection(provider: .elevenLabs, model: "scribe_v3")
            case .personalization:
                fixture.defaults.set("Walk outside context", forKey: SettingsKeys.sttContextPrompt)
            case .voice:
                fixture.defaults.set(TTSProviderKind.system.rawValue, forKey: SettingsKeys.ttsProvider)
            case .apiKeys:
                fixture.keychain.seed("sk-walk-updated", account: STTProviderKind.openai.keychainAccount)
            case .mcp:
                fixture.defaults.set(45_678, forKey: SettingsKeys.mcpServerPort)
            case .shortcuts:
                KeyboardShortcuts.setShortcut(.init(.f17, modifiers: [.command, .control, .option]), for: .togglePause)
            case .about:
                break
            }
            await Self.settle(fixture, milliseconds: 80)

            let promotedBefore = promoted.count
            await fixture.select(pane)
            await Self.settle(fixture, milliseconds: 220)
            if pane != .appearance {
                #expect(promoted.count > promotedBefore, "pane \(pane.rawValue) did not promote prepared copy")
            }

            let returned = snapshot()
            #expect(returned.sheets == 0, "pane \(pane.rawValue) left an open sheet")
            #expect(returned.childWindows == 0, "pane \(pane.rawValue) left a floating child window")
            for offset in returned.scrollOffsets {
                #expect(offset <= 2, "pane \(pane.rawValue) scroll did not reset: \(offset)")
            }
            if [.recordings, .meetings, .transformations, .snippets].contains(pane) {
                #expect(
                    returned.editableValues == baseline.editableValues,
                    "pane \(pane.rawValue) search field did not reset"
                )
            }
            if pane == .apiKeys {
                #expect(fixture.probe(label: "Hide value") == nil)
            }

            if pane == .shortcuts, let scroll = fixture.scrollableContentScroll() {
                fixture.scroll(scroll, to: fixture.travel(scroll) * 0.75)
                await Self.settle(fixture, milliseconds: 150)
            }
            let promotedShot = try #require(PixelShot.capture(fixture.host))

            await fixture.select(away)
            await fixture.select(pane)
            await Self.settle(fixture, milliseconds: 220)
            if pane == .shortcuts, let scroll = fixture.scrollableContentScroll() {
                fixture.scroll(scroll, to: fixture.travel(scroll) * 0.75)
                await Self.settle(fixture, milliseconds: 150)
            }
            let freshShot = try #require(PixelShot.capture(fixture.host))

            #expect(
                promotedShot.diffPixels(against: freshShot) == 0,
                "pane \(pane.rawValue) promoted copy differed from fresh first visit after outside state change"
            )
        }
    }
}

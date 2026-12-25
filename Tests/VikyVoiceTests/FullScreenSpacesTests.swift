import AppKit
import Testing

@testable import VikyVoice

@Suite("Full-screen display extraction")
struct FullScreenSpacesTests {
    @Test("A borderless game on a desktop hides only its own display")
    func borderlessGame() {
        let windows: [[String: Any]] = [
            [
                kCGWindowOwnerPID as String: 42,
                kCGWindowLayer as String: 0,
                kCGWindowNumber as String: 101,
                kCGWindowBounds as String: CGRect(x: 1440, y: -900, width: 1920, height: 1080)
                    .dictionaryRepresentation,
            ],
            [
                kCGWindowOwnerPID as String: 42,
                kCGWindowLayer as String: 0,
                kCGWindowBounds as String: CGRect(x: 0, y: 0, width: 1440, height: 900)
                    .dictionaryRepresentation,
            ],
        ]
        let displays: [[String: Any]] = [
            ["Display Identifier": "GAME", "Current Space": ["type": 0]],
            ["Display Identifier": "DESKTOP", "Current Space": ["type": 0]],
        ]
        let bounds = [
            "GAME": CGRect(x: 1440, y: -900, width: 1920, height: 1080),
            "DESKTOP": CGRect(x: 0, y: 0, width: 1440, height: 900),
        ]
        let spaceIDs = FullScreenSpaces.fullscreenIDs(from: displays)
        let pid42Boxes = FullScreenSpaces.frontmostWindows(from: windows, frontmostPID: 42)
        #expect(pid42Boxes.map(\.id) == [101])
        #expect(
            spaceIDs.union(FullScreenSpaces.borderlessDisplayIDs(for: pid42Boxes, displayBounds: bounds))
                == ["GAME"])
        let pid99Boxes = FullScreenSpaces.frontmostWindows(from: windows, frontmostPID: 99)
        #expect(
            spaceIDs.union(FullScreenSpaces.borderlessDisplayIDs(for: pid99Boxes, displayBounds: bounds))
                .isEmpty)
    }

    @Test("Maximized windows and desktop or overlay layers are not games")
    func ordinaryWindows() {
        let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        for (frame, layer) in [
            (CGRect(x: 0, y: 25, width: 1920, height: 1055), 0),
            (screen, Int(CGWindowLevelForKey(.desktopWindow))),
            (screen, Int(CGWindowLevelForKey(.screenSaverWindow))),
        ] {
            let windows: [[String: Any]] = [
                [
                    kCGWindowOwnerPID as String: 42,
                    kCGWindowLayer as String: layer,
                    kCGWindowNumber as String: 7,
                    kCGWindowBounds as String: frame.dictionaryRepresentation,
                ]
            ]
            let boxes = FullScreenSpaces.frontmostWindows(from: windows, frontmostPID: 42)
            #expect(FullScreenSpaces.borderlessDisplayIDs(for: boxes, displayBounds: ["DISPLAY": screen]).isEmpty)
        }
    }

    @Test("type-4 current spaces count, desktops do not")
    func fullscreenCountedDesktopNot() {
        let displays: [[String: Any]] = [
            ["Display Identifier": "AAA", "Current Space": ["type": 0]],
            ["Display Identifier": "BBB", "Current Space": ["type": 4]],
            ["Display Identifier": "CCC", "Current Space": ["type": 4]],
        ]
        #expect(FullScreenSpaces.fullscreenIDs(from: displays) == ["BBB", "CCC"])
    }

    @Test("empty input yields empty, as does an all-desktop set")
    func emptyAndAllDesktopYieldEmpty() {
        #expect(FullScreenSpaces.fullscreenIDs(from: []) == [])
        #expect(
            FullScreenSpaces.fullscreenIDs(from: [
                ["Display Identifier": "AAA", "Current Space": ["type": 0]]
            ]) == [])
    }

    @Test("malformed entries are skipped")
    func malformedEntriesSkipped() {
        let displays: [[String: Any]] = [
            ["Display Identifier": "GOOD", "Current Space": ["type": 4]],
            ["Current Space": ["type": 4]],
            ["Display Identifier": "NOCURRENT"],
            ["Display Identifier": "WRONGTYPE", "Current Space": ["type": "4"]],
            ["Display Identifier": "NOTADICT", "Current Space": "space"],
        ]
        #expect(FullScreenSpaces.fullscreenIDs(from: displays) == ["GOOD"])
    }

    @Test("multi-connection mismatch pins the frontmost app to complete checks until another app activates")
    func multiConnectionMismatchPinsUntilFrontmostChanges() {
        let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let bounds = ["MAIN": screen]
        let primaryWindow = FullScreenWindowBox(id: 1, bounds: CGRect(x: 100, y: 100, width: 800, height: 600))
        let secondConnFS = FullScreenWindowBox(id: 2, bounds: screen)

        var policy = FullScreenCheckPolicy()
        var completeCalls = 0
        var cheapCalls = 0

        let onActivate = policy.resolve(
            frontmostPID: 42,
            reason: .notification,
            displayBounds: bounds,
            spaceIDs: [],
            fetchCheap: { _ in
                cheapCalls += 1
                return .available([primaryWindow])
            },
            fetchComplete: { _ in
                completeCalls += 1
                return [primaryWindow, secondConnFS]
            })
        #expect(onActivate == ["MAIN"])
        #expect(policy.pinnedCompletePID == 42)
        #expect(completeCalls == 1)

        for _ in 0..<5 {
            let tick = policy.resolve(
                frontmostPID: 42,
                reason: .timer,
                displayBounds: bounds,
                spaceIDs: [],
                fetchCheap: { _ in
                    cheapCalls += 1
                    return .available([primaryWindow])
                },
                fetchComplete: { _ in
                    completeCalls += 1
                    return [primaryWindow, secondConnFS]
                })
            #expect(tick == ["MAIN"])
        }
        #expect(completeCalls == 6)
        #expect(cheapCalls == 1)

        let otherApp = policy.resolve(
            frontmostPID: 99,
            reason: .notification,
            displayBounds: bounds,
            spaceIDs: [],
            fetchCheap: { _ in .available([primaryWindow]) },
            fetchComplete: { _ in [primaryWindow] })
        #expect(otherApp.isEmpty)
        #expect(policy.pinnedCompletePID == nil)
    }

    @Test("failed private CGS call means unknown and falls back to complete check rather than empty")
    func failedPrivateCallFallsBackToComplete() {
        let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let bounds = ["MAIN": screen]
        let fsWindow = FullScreenWindowBox(id: 7, bounds: screen)
        var policy = FullScreenCheckPolicy()

        _ = policy.resolve(
            frontmostPID: 55,
            reason: .notification,
            displayBounds: bounds,
            spaceIDs: [],
            fetchCheap: { _ in .available([]) },
            fetchComplete: { _ in [] })
        #expect(policy.pinnedCompletePID == nil)

        var completeRan = false
        let result = policy.resolve(
            frontmostPID: 55,
            reason: .timer,
            displayBounds: bounds,
            spaceIDs: [],
            fetchCheap: { _ in .unavailable },
            fetchComplete: { _ in
                completeRan = true
                return [fsWindow]
            })
        #expect(completeRan)
        #expect(result == ["MAIN"])
        #expect(policy.pinnedCompletePID == 55)
    }

    @Test("steady 500 ms polling runs at most 6 complete checks per minute and always honors native full-screen spaces")
    func steadyPollingSafetyNetCadence() {
        let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let bounds = ["MAIN": screen]
        let window = FullScreenWindowBox(id: 3, bounds: CGRect(x: 0, y: 25, width: 800, height: 600))
        var policy = FullScreenCheckPolicy()

        var completeCalls = 0
        var cheapCalls = 0

        _ = policy.resolve(
            frontmostPID: 77,
            reason: .notification,
            displayBounds: bounds,
            spaceIDs: [],
            fetchCheap: { _ in .available([window]) },
            fetchComplete: { _ in [window] })

        for tick in 0..<120 {
            let ids = policy.resolve(
                frontmostPID: 77,
                reason: .timer,
                displayBounds: bounds,
                spaceIDs: tick == 5 ? ["MAIN"] : [],
                fetchCheap: { _ in
                    cheapCalls += 1
                    return .available([window])
                },
                fetchComplete: { _ in
                    completeCalls += 1
                    return [window]
                })
            #expect(ids == (tick == 5 ? ["MAIN"] : []))
        }
        #expect(completeCalls == 6)
        #expect(cheapCalls == 120)
    }

    @MainActor
    @Test("full-screen visibility stops polling while screens sleep and resumes with an immediate check on wake")
    func sleepStopsPollingAndWakeResumes() {
        let panel = ScreenedPanel(size: CGSize(width: 40, height: 40))
        defer { panel.close() }
        let visibility = WidgetFullScreenVisibility(panel: panel)
        visibility.refresh(overFullScreen: false)
        #expect(visibility.isPolling)

        visibility.handleScreensDidSleep()
        #expect(visibility.isPolling == false)

        panel.orderOut(nil)
        #expect(panel.isVisible == false)
        visibility.handleScreensDidWake()
        #expect(visibility.isPolling)
        #expect(panel.isVisible)
    }

    @MainActor
    @Test("full-screen polling stays accurate across any order of setting changes, screen sleep, and wake")
    func pollingAcrossSettingChangesSleepAndWakeOrders() async {
        let panel = ScreenedPanel(size: CGSize(width: 40, height: 40))
        defer { panel.close() }
        let visibility = WidgetFullScreenVisibility(panel: panel)
        let center = NSWorkspace.shared.notificationCenter

        func post(_ name: Notification.Name) async {
            center.post(name: name, object: nil)
            try? await Task.sleep(for: .milliseconds(20))
        }

        visibility.refresh(overFullScreen: false)
        #expect(visibility.isPolling)
        await post(NSWorkspace.screensDidSleepNotification)
        #expect(visibility.isPolling == false)
        visibility.refresh(overFullScreen: true)
        #expect(visibility.isPolling == false)
        await post(NSWorkspace.screensDidWakeNotification)
        visibility.refresh(overFullScreen: false)
        #expect(visibility.isPolling)

        await post(NSWorkspace.screensDidSleepNotification)
        #expect(visibility.isPolling == false)
        visibility.refresh(overFullScreen: true)
        visibility.refresh(overFullScreen: false)
        #expect(visibility.isPolling == false)
        await post(NSWorkspace.screensDidWakeNotification)
        #expect(visibility.isPolling)

        visibility.refresh(overFullScreen: true)
        await post(NSWorkspace.screensDidSleepNotification)
        visibility.refresh(overFullScreen: false)
        #expect(visibility.isPolling == false)
        await post(NSWorkspace.screensDidWakeNotification)
        #expect(visibility.isPolling)

        visibility.refresh(overFullScreen: true)
        await post(NSWorkspace.screensDidSleepNotification)
        await post(NSWorkspace.screensDidWakeNotification)
        visibility.refresh(overFullScreen: false)
        #expect(visibility.isPolling)
    }
}

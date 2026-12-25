import Testing

@testable import VikyVoice

@Suite("Meeting app detector")
struct MeetingAppDetectorTests {
    @Test("only processes that are both a known call app and producing output are offered")
    func detectionRequiresOutputAndAKnownBundle() {
        let processes: [(bundleID: String, isRunningOutput: Bool)] = [
            ("us.zoom.xos", true),
            ("us.zoom.xos", false),
            ("com.example.unknown", true),
            ("com.apple.FaceTime", true),
        ]

        let detected = MeetingAppDetector.matchingApps(processes)

        #expect(detected == [MeetingAppDetector.App(bundleID: "us.zoom.xos", name: "Zoom")])
        #expect(MeetingAppDetector.builtInBundleIDs.contains("com.apple.FaceTime") == false)
    }

    @Test("a confirmed Teams audio helper is offered once as its parent app")
    func teamsHelperIsOfferedAsTeams() {
        let teams = [MeetingAppDetector.App(bundleID: "com.microsoft.teams2", name: "Microsoft Teams")]
        let helper = (bundleID: "com.microsoft.teams2.modulehost", isRunningOutput: true)
        let host = (bundleID: "com.microsoft.teams2", isRunningOutput: true)
        let silentHost = (bundleID: "com.microsoft.teams2", isRunningOutput: false)

        #expect(MeetingAppDetector.matchingApps([helper]) == teams)
        #expect(MeetingAppDetector.matchingApps([silentHost, helper]) == teams)
        #expect(MeetingAppDetector.matchingApps([host, helper]) == teams)
        #expect(MeetingAppDetector.matchingApps([helper, host]) == teams)
    }

    @Test(
        "silent, unconfirmed and lookalike processes are not offered",
        arguments: [
            (bundleID: "com.microsoft.teams2.modulehost", isRunningOutput: false),
            (bundleID: "com.microsoft.teams2.notificationcenter", isRunningOutput: true),
            (bundleID: "com.microsoft.teams2.modulehost.extra", isRunningOutput: true),
            (bundleID: "com.microsoft.teams2modulehost", isRunningOutput: true),
            (bundleID: "com.example.modulehost", isRunningOutput: true),
            (bundleID: "us.zoom.xos", isRunningOutput: false),
            (bundleID: "us.zoom.xosfoo", isRunningOutput: true),
        ])
    func unconfirmedProcessesAreNotOffered(process: (bundleID: String, isRunningOutput: Bool)) {
        #expect(MeetingAppDetector.matchingApps([process]).isEmpty)
    }

    @Test("classic Teams keeps its own identity beside new Teams and Zoom")
    func distinctCallAppsAreEachOffered() {
        let detected = MeetingAppDetector.matchingApps([
            ("com.microsoft.teams", true),
            ("com.microsoft.teams2.modulehost", true),
            ("us.zoom.xos", true),
        ])

        #expect(
            detected == [
                MeetingAppDetector.App(bundleID: "com.microsoft.teams", name: "Microsoft Teams"),
                MeetingAppDetector.App(bundleID: "com.microsoft.teams2", name: "Microsoft Teams"),
                MeetingAppDetector.App(bundleID: "us.zoom.xos", name: "Zoom"),
            ])
    }

    @Test("running-app pre-filter skips Core Audio when no call app is open, and opens for Teams parent or helper")
    func preFilterRecognizesCallAppsAndHelpers() {
        #expect(MeetingAppDetector.hasCandidateCallApp(in: ["com.apple.Safari", "com.apple.Terminal"]) == false)
        #expect(MeetingAppDetector.hasCandidateCallApp(in: ["com.apple.Safari", "com.microsoft.teams2"]))
        #expect(MeetingAppDetector.hasCandidateCallApp(in: ["com.microsoft.teams2.modulehost"]))
        #expect(MeetingAppDetector.hasCandidateCallApp(in: ["us.zoom.xos"]))
    }
}

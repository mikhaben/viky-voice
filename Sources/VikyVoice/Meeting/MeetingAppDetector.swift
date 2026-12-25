import AppKit
import CoreAudio
import Foundation

/// Finds known call applications that are actively producing audio. An application being open is
/// not evidence of a call, so detection requires both a built-in bundle id and Core Audio output.
enum MeetingAppDetector {
    struct App: Equatable, Identifiable, Sendable {
        let bundleID: String
        let name: String

        var id: String { bundleID }
    }

    /// Conservative call-app list. FaceTime is deliberately absent: missing a niche call is safer
    /// than prompting someone to record a personal FaceTime conversation.
    static let builtInBundleIDs: Set<String> = [
        "us.zoom.xos",
        "com.microsoft.teams2",
        "com.microsoft.teams",
        "com.webex.meetingmanager",
        "com.cisco.webexmeetingsapp",
        "com.logmein.GoToMeeting",
        "com.bluejeansnet.BlueJeans",
        "com.skype.skype",
        "ru.keepcoder.Telegram",
        "org.telegram.desktop",
        "com.hnc.Discord",
    ]

    private static let parentBundleIDByAudioHelper = [
        "com.microsoft.teams2.modulehost": "com.microsoft.teams2"
    ]

    static func hasCandidateCallApp(in runningBundleIDs: some Sequence<String>) -> Bool {
        runningBundleIDs.contains { bundleID in
            builtInBundleIDs.contains(bundleID) || parentBundleIDByAudioHelper[bundleID] != nil
        }
    }

    static func runningCallApps() -> [App] {
        let runningBundleIDs = NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)
        guard hasCandidateCallApp(in: runningBundleIDs) else { return [] }
        let snapshots = processObjects().compactMap { objectID -> (bundleID: String, isRunningOutput: Bool)? in
            guard let pid = processID(for: objectID),
                let bundleID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
            else { return nil }
            return (
                bundleID: bundleID,
                isRunningOutput: isRunningOutput(for: objectID) ?? false
            )
        }
        return matchingApps(snapshots)
    }

    /// Test seam for the decision that matters: a known bundle id alone is not enough to prompt.
    static func matchingApps(
        _ processes: [(bundleID: String, isRunningOutput: Bool)]
    ) -> [App] {
        var seen: Set<String> = []
        return processes.compactMap { process in
            let appBundleID = parentBundleIDByAudioHelper[process.bundleID] ?? process.bundleID
            guard process.isRunningOutput,
                builtInBundleIDs.contains(appBundleID),
                seen.insert(appBundleID).inserted
            else { return nil }
            return App(bundleID: appBundleID, name: displayName(for: appBundleID))
        }
    }

    private static func processObjects() -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var dataSize: UInt32 = 0
        let systemObject = AudioObjectID(kAudioObjectSystemObject)
        guard
            AudioObjectGetPropertyDataSize(
                systemObject, &address, 0, nil, &dataSize) == noErr,
            dataSize > 0
        else { return [] }

        let count = Int(dataSize) / MemoryLayout<AudioObjectID>.stride
        guard count > 0 else { return [] }
        var objects = Array(repeating: AudioObjectID(kAudioObjectUnknown), count: count)
        var resultSize = dataSize
        let status: OSStatus? = objects.withUnsafeMutableBytes { buffer in
            guard let baseAddress = buffer.baseAddress else { return nil }
            return AudioObjectGetPropertyData(
                systemObject, &address, 0, nil, &resultSize, baseAddress)
        }
        guard status == noErr else { return [] }
        return objects
    }

    private static func processID(for objectID: AudioObjectID) -> pid_t? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyPID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var result: pid_t = 0
        var dataSize = UInt32(MemoryLayout<pid_t>.size)
        let status = AudioObjectGetPropertyData(
            objectID, &address, 0, nil, &dataSize, &result)
        return status == noErr ? result : nil
    }

    private static func isRunningOutput(for objectID: AudioObjectID) -> Bool? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyIsRunningOutput,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var result: UInt32 = 0
        var dataSize = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(
            objectID, &address, 0, nil, &dataSize, &result)
        return status == noErr ? result != 0 : nil
    }

    private static func displayName(for bundleID: String) -> String {
        switch bundleID {
        case "us.zoom.xos": "Zoom"
        case "com.microsoft.teams2", "com.microsoft.teams": "Microsoft Teams"
        case "com.webex.meetingmanager", "com.cisco.webexmeetingsapp": "Webex"
        case "com.logmein.GoToMeeting": "GoToMeeting"
        case "com.bluejeansnet.BlueJeans": "BlueJeans"
        case "com.skype.skype": "Skype"
        case "ru.keepcoder.Telegram", "org.telegram.desktop": "Telegram"
        case "com.hnc.Discord": "Discord"
        default: bundleID
        }
    }
}

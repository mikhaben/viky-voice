import Foundation
import Testing

@testable import VikyVoice

/// The Sparkle-backed `UpdateChecker`'s state seams — the delegate methods drive `updateAvailable`/
/// `lastChecked` through `note*()`, which is what these tests exercise directly, without ever
/// constructing a Sparkle object. Each test runs on an ephemeral `UserDefaults` suite so nothing
/// shares on-disk state across parallel runs. `Bundle.main.bundleIdentifier` is `nil` under `swift
/// test` (verified empirically), so `start()` stays inert here the same way it does in the bare
/// `make run` binary.
@MainActor
@Suite("Update checker")
struct UpdateCheckerTests {
    @Test("noteUpdateFound sets updateAvailable")
    func noteUpdateFoundSetsAvailable() throws {
        let suite = "UpdateCheckerTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let checker = UpdateChecker(defaults: defaults)
        #expect(checker.updateAvailable == false)

        checker.noteUpdateFound()
        #expect(checker.updateAvailable == true)
    }

    @Test("noteNoUpdate clears updateAvailable")
    func noteNoUpdateClearsAvailable() throws {
        let suite = "UpdateCheckerTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let checker = UpdateChecker(defaults: defaults)
        checker.noteUpdateFound()
        #expect(checker.updateAvailable == true)

        checker.noteNoUpdate()
        #expect(checker.updateAvailable == false)
    }

    @Test("noteSessionFinished clears updateAvailable")
    func noteSessionFinishedClearsAvailable() throws {
        let suite = "UpdateCheckerTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let checker = UpdateChecker(defaults: defaults)
        checker.noteUpdateFound()
        #expect(checker.updateAvailable == true)

        checker.noteSessionFinished()
        #expect(checker.updateAvailable == false)
    }

    @Test("noteCheckCompleted stamps lastChecked")
    func noteCheckCompletedStampsDate() throws {
        let suite = "UpdateCheckerTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let checker = UpdateChecker(defaults: defaults)
        #expect(checker.lastChecked == nil)

        let before = Date()
        checker.noteCheckCompleted()
        let stamped = try #require(checker.lastChecked)
        #expect(stamped >= before)
    }

    @Test("start() without a bundle identifier leaves the checker inert")
    func startWithoutBundleIdentifierIsInert() throws {
        let suite = "UpdateCheckerTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        // The test host has no bundle identifier (unlike the shipped app bundle), the same
        // condition `start()` guards against for the bare `make run` binary.
        #expect(Bundle.main.bundleIdentifier == nil)

        let checker = UpdateChecker(defaults: defaults)
        checker.start()
        checker.checkNow()  // no controller was created, so this must not crash or change state

        #expect(checker.updateAvailable == false)
        #expect(checker.lastChecked == nil)
    }

    #if DEBUG
        @Test("the DEBUG override re-asserts updateAvailable after noteNoUpdate")
        func debugOverrideWinsOverNoUpdate() throws {
            let suite = "UpdateCheckerTests.\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            defaults.set(true, forKey: "updateDebugAvailable")

            let checker = UpdateChecker(defaults: defaults)
            #expect(checker.updateAvailable == true)  // seeded from the override at init

            checker.noteNoUpdate()
            #expect(checker.updateAvailable == true)  // override re-applied, wins over Sparkle's signal

            checker.noteSessionFinished()
            #expect(checker.updateAvailable == true)  // same re-assertion on session-finished
        }
    #endif

    @Test("the Viky Voice tile status follows the checker's update state")
    func aboutTileStatusFollowsChecker() throws {
        let suite = "UpdateCheckerTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let checker = UpdateChecker(defaults: defaults)
        #expect(UpdateStatus(updateAvailable: checker.updateAvailable).label == "Up to date")

        checker.noteUpdateFound()
        #expect(UpdateStatus(updateAvailable: checker.updateAvailable).label == "Update available")

        checker.noteSessionFinished()
        #expect(UpdateStatus(updateAvailable: checker.updateAvailable) == .upToDate)
    }
}

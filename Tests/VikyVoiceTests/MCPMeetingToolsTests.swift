import Foundation
import MCP
import Synchronization
import Testing
import VikyEngineCore

@testable import VikyVoice

private struct RemoveOnlyMeetingDisposer: MeetingFileDisposing {
    func dispose(_ url: URL, toTrash: Bool) async throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.removeItem(at: url)
    }
}

@MainActor
private final class MeetingApprovalRecorder {
    var summaries: [(summary: String, destructive: Bool)] = []
    var outcome: MCPApprovalOutcome = .approved
    var onRequest: (@MainActor (_ summary: String, _ destructive: Bool) async -> MCPApprovalOutcome)?

    func request(_ summary: String, destructive: Bool) async -> MCPApprovalOutcome {
        summaries.append((summary, destructive))
        if let onRequest {
            return await onRequest(summary, destructive)
        }
        return outcome
    }
}

private final class LockedBox<Value: Sendable>: Sendable {
    let mutex: Mutex<Value>

    init(_ initial: Value) {
        mutex = Mutex(initial)
    }
}

@MainActor
private final class MCPMeetingFixture {
    let isolated: IsolatedStore
    let meetingsDir: URL
    let meetingStore: MeetingStore
    let speakerStore: MeetingSpeakerStore
    let appState: AppState
    let coordinator: MeetingCoordinator
    let sessionBox: LockedBox<ScriptedMeetingSession?>
    let summaryCallCount: LockedBox<Int>

    init(
        session: ScriptedMeetingSession? = nil,
        summaryText: String = "Summary: Regenerated summary."
    ) {
        isolated = IsolatedStore()
        meetingsDir = isolated.directory.appending(path: "Meetings")
        try? FileManager.default.createDirectory(at: meetingsDir, withIntermediateDirectories: true)
        meetingStore = MeetingStore(
            rootURL: meetingsDir,
            disposer: RemoveOnlyMeetingDisposer(),
            playbackEncoder: { _, _ in })
        speakerStore = MeetingSpeakerStore(fileURL: meetingsDir.appending(path: "speakers.json"))

        appState = AppState(store: isolated.store)
        let boxedSession = LockedBox(session)
        let summaryCount = LockedBox(0)
        sessionBox = boxedSession
        summaryCallCount = summaryCount
        let assembly = MeetingAssembly(
            makeControlledSession: { _, _, _, _ in
                if let existing = boxedSession.mutex.withLock({ $0 }) { return existing }
                let created = ScriptedMeetingSession()
                boxedSession.mutex.withLock { $0 = created }
                return created
            },
            makeDecoder: { _ in nil },
            transcripts: .swift,
            speakerPasses: MeetingSpeakerPasses(
                diarizerInstalled: { false },
                label: { _, _, _ in throw CancellationError() },
                repairSeams: { segments, _, _, _ in segments }),
            lifecycle: .production)
        let speakersRef = speakerStore
        let summaryRunner = MeetingSummaryRunner(
            isInstalled: { _ in true },
            waitUntilInstalled: { _ in },
            generate: { _, _, _ in
                summaryCount.mutex.withLock { $0 += 1 }
                return summaryText
            },
            names: { [weak speakersRef] in
                MeetingUIProjection.speakerNames(speakersRef?.speakers ?? [])
            })
        coordinator = MeetingCoordinator(
            appState: appState,
            store: meetingStore,
            speakerStore: speakerStore,
            assembly: assembly,
            resolveLabelling: { _ in nil },
            summaryRunner: summaryRunner)
        appState.configureMeetingCoordinator(coordinator)
    }

    func removeFiles() {
        coordinator.stopMeetingMonitor()
        isolated.removeFiles()
    }

    func seedMeeting(
        id: UUID = UUID(),
        startedAt: Date,
        duration: Double = 120,
        state: MeetingState = .completed,
        segments: [MeetingTranscriptSegment],
        summaryModelID: String? = LocalTextModelCatalog.defaultModel.id,
        summaryText: String? = nil,
        errorMessage: String? = nil
    ) async throws -> MeetingEntry {
        var processing = MeetingProcessingSnapshot(
            speakerLabels: true,
            cleanupEnabled: false,
            cleanupProvider: .groq,
            cleanupModel: TranscriptionCatalog.defaultTransformModel(for: .groq),
            summaryModelID: summaryModelID,
            summaryProviderID: TransformProviderKind.local.rawValue,
            summaryKeychainAccount: nil,
            speakerMemory: true)
        if summaryModelID == nil {
            processing.summaryProviderID = nil
        }
        var entry = try await meetingStore.begin(
            provider: MeetingProviderSnapshot(provider: .localParakeet),
            id: id,
            startedAt: startedAt,
            processing: processing)
        entry.state = state
        entry.durationSeconds = duration
        entry.segments = segments
        entry.primaryTranscriptionComplete = (state == .completed)
        entry.errorMessage = errorMessage
        try await meetingStore.persist(entry)
        let marker = meetingStore.directory(for: id).appending(path: ".recording")
        try? FileManager.default.removeItem(at: marker)
        if let summaryText, let modelID = summaryModelID {
            let names = MeetingUIProjection.speakerNames(speakerStore.speakers)
            let source = MeetingSummarySource(segments: segments, names: names)
            let record = MeetingSummaryRecord(
                modelID: modelID,
                sourceHash: source.hash,
                phase: .ready(text: summaryText, generatedAt: startedAt.addingTimeInterval(duration)),
                summaryProvider: .local)
            try await meetingStore.writeSummary(record, for: id)
        }
        return entry
    }
}

private func textPayload(_ result: CallTool.Result) -> String {
    for item in result.content {
        if case .text(let text, _, _) = item { return text }
    }
    return ""
}

private func decodeResult<T: Decodable>(_ type: T.Type, from result: CallTool.Result) throws -> T {
    let data = Data(textPayload(result).utf8)
    return try JSONDecoder().decode(type, from: data)
}

@MainActor
@Suite("MCP meeting tools", .serialized, .timeLimit(.minutes(2)), IsolatedSettings())
struct MCPMeetingToolsTests {
    private static let allMeetingTools = [
        "list_meetings",
        "get_meeting",
        "get_current_meeting",
        "start_meeting",
        "stop_meeting",
        "pause_meeting",
        "summarize_meeting",
        "rename_speaker",
        "delete_meetings",
    ]

    private func freshDefaults(meetingsEnabled: Bool = true) throws -> UserDefaults {
        let suite = "mcp-meetings-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        if meetingsEnabled {
            defaults.set(true, forKey: SettingsKeys.mcpToolsMeetings)
        }
        return defaults
    }

    private func makeRegistry(
        fixture: MCPMeetingFixture,
        defaults: UserDefaults,
        approvals: MeetingApprovalRecorder = MeetingApprovalRecorder(),
        onConsentRequired: @escaping @MainActor () -> Void = {}
    ) -> MCPToolRegistry {
        MCPToolRegistry.live(
            appState: fixture.appState,
            requestApproval: { await approvals.request($0, destructive: false) },
            defaults: defaults,
            requestDestructiveApproval: { await approvals.request($0, destructive: true) },
            onMeetingConsentRequired: onConsentRequired)
    }

    @Test("meetings group off hides all 9 meeting tools and refuses every call")
    func groupOffHidesAndRefusesAllMeetingTools() async throws {
        let fixture = MCPMeetingFixture()
        defer { fixture.removeFiles() }
        let defaults = try freshDefaults(meetingsEnabled: false)
        let registry = makeRegistry(fixture: fixture, defaults: defaults)

        let listed = Set(registry.listing(instructions: "").map(\.name))
        for name in Self.allMeetingTools {
            #expect(listed.contains(name) == false)
            await #expect(throws: MCPError.self) {
                _ = try await registry.call(name: name, args: [:])
            }
        }
    }

    @Test("list_meetings orders newest first and filters by limit, query over transcript and summary, and date bounds")
    func listMeetingsFilteringAndValidation() async throws {
        let fixture = MCPMeetingFixture()
        defer { fixture.removeFiles() }
        let defaults = try freshDefaults()
        let registry = makeRegistry(fixture: fixture, defaults: defaults)

        let day1 = Date(timeIntervalSince1970: 1_780_000_000)
        let day2 = day1.addingTimeInterval(86_400)
        let day3 = day2.addingTimeInterval(86_400)

        let seg1 = try #require(
            MeetingTranscriptSegment(
                source: .microphone, startSeconds: 1, endSeconds: 5, text: "Quarterly budget review"))
        let seg2 = try #require(
            MeetingTranscriptSegment(
                source: .system, startSeconds: 6, endSeconds: 10, text: "Let us ship the release", speakerID: "spk-a"))
        let seg3 = try #require(
            MeetingTranscriptSegment(
                source: .system, startSeconds: 2, endSeconds: 4, text: "Design sync notes", speakerID: "spk-b"))

        let first = try await fixture.seedMeeting(
            startedAt: day1, duration: 90, segments: [seg1], summaryText: nil)
        let second = try await fixture.seedMeeting(
            startedAt: day2, duration: 180, segments: [seg1, seg2], summaryText: "Agreed on Apollo launch milestone.")
        let third = try await fixture.seedMeeting(
            startedAt: day3, duration: 60, segments: [seg3], summaryText: nil)
        try await fixture.speakerStore.rename(id: "spk-a", to: "Alice")

        let allRes = try await registry.call(name: "list_meetings", args: [:])
        #expect(allRes.isError != true)
        let allItems = try decodeResult([MeetingListItem].self, from: allRes)
        #expect(allItems.map(\.id) == [third.id.uuidString, second.id.uuidString, first.id.uuidString])
        #expect(allItems[1].hasSummary == true)
        #expect(allItems[1].speakers == ["You", "Alice"])
        #expect(allItems[0].hasSummary == false)

        let limitedRes = try await registry.call(name: "list_meetings", args: ["limit": 2])
        let limited = try decodeResult([MeetingListItem].self, from: limitedRes)
        #expect(limited.count == 2)
        #expect(limited.map(\.id) == [third.id.uuidString, second.id.uuidString])

        let summaryQueryRes = try await registry.call(name: "list_meetings", args: ["query": "apollo"])
        let summaryMatches = try decodeResult([MeetingListItem].self, from: summaryQueryRes)
        #expect(summaryMatches.map(\.id) == [second.id.uuidString])

        let rangeRes = try await registry.call(
            name: "list_meetings",
            args: [
                "from": .string(day1.addingTimeInterval(3_600).ISO8601Format()),
                "to": .string(day2.addingTimeInterval(3_600).ISO8601Format()),
            ])
        let ranged = try decodeResult([MeetingListItem].self, from: rangeRes)
        #expect(ranged.map(\.id) == [second.id.uuidString])

        let badLimit = try await registry.call(name: "list_meetings", args: ["limit": -1])
        #expect(badLimit.isError == true)
        let badDate = try await registry.call(name: "list_meetings", args: ["from": "not-a-date"])
        #expect(badDate.isError == true)
        let invertedRange = try await registry.call(
            name: "list_meetings",
            args: ["from": .string(day3.ISO8601Format()), "to": .string(day1.ISO8601Format())])
        #expect(invertedRange.isError == true)
    }

    @Test("get_meeting pages a very long transcript cleanly to the end with stable speaker labels")
    func getMeetingPagesVeryLongTranscriptToEnd() async throws {
        let fixture = MCPMeetingFixture()
        defer { fixture.removeFiles() }
        let defaults = try freshDefaults()
        let registry = makeRegistry(fixture: fixture, defaults: defaults)

        var segments: [MeetingTranscriptSegment] = []
        for idx in 0..<240 {
            let source: MeetingAudioSource = idx % 3 == 0 ? .microphone : .system
            let speakerID: String? =
                switch idx % 3 {
                case 0: MeetingSpeakerProfile.selfID
                case 1: "spk-1"
                default: "spk-2"
                }
            let start = Double(idx * 5)
            let body =
                "Segment number \(idx) discussing quarterly roadmap milestones and detailed architecture notes for verification."
            let segment = try #require(
                MeetingTranscriptSegment(
                    source: source, startSeconds: start, endSeconds: start + 4, text: body, speakerID: speakerID))
            segments.append(segment)
        }
        try await fixture.speakerStore.rename(id: "spk-1", to: "Elena")
        let entry = try await fixture.seedMeeting(
            startedAt: Date(timeIntervalSince1970: 1_781_000_000),
            duration: 1_200,
            segments: segments,
            summaryText: "Summary: Roadmap finalized.")

        var offset = 0
        var pages: [String] = []
        var pageCount = 0
        var totalSeen = 0
        while true {
            let res = try await registry.call(
                name: "get_meeting", args: ["id": .string(entry.id.uuidString), "offset": .int(offset)])
            #expect(res.isError != true)
            let detail = try decodeResult(MeetingDetailResult.self, from: res)
            #expect(detail.transcriptTotal == 240)
            #expect(detail.summary?.status == "ready")
            #expect(detail.summary?.text == "Summary: Roadmap finalized.")
            #expect(detail.speakers.contains { $0.id == "spk-1" && $0.label == "Elena" && $0.canRename })
            #expect(detail.speakers.contains { $0.id == "spk-2" && $0.label == "Person 2" && $0.canRename })
            pages.append(detail.transcript)
            totalSeen += detail.transcriptCount
            pageCount += 1
            if let next = detail.nextOffset {
                #expect(detail.hasMoreTranscript == true)
                #expect(next > offset)
                offset = next
            } else {
                #expect(detail.hasMoreTranscript == false)
                break
            }
        }

        #expect(pageCount >= 3)
        #expect(totalSeen == 240)
        let names = MeetingUIProjection.speakerNames(fixture.speakerStore.speakers)
        let expectedFull = MeetingTranscriptFormatter.markdown(entry.segments, names: names)
        #expect(pages.joined(separator: "\n") == expectedFull)

        let badID = try await registry.call(name: "get_meeting", args: ["id": "not-a-uuid"])
        #expect(badID.isError == true)
        let badOffset = try await registry.call(
            name: "get_meeting", args: ["id": .string(entry.id.uuidString), "offset": 999])
        #expect(badOffset.isError == true)
    }

    @Test("start_meeting without earlier consent opens consent sheet and never bypasses or remembers consent")
    func startMeetingWithoutEarlierConsentNeverBypasses() async throws {
        let session = ScriptedMeetingSession()
        let fixture = MCPMeetingFixture(session: session)
        defer { fixture.removeFiles() }
        let defaults = SettingsPreferences.defaults
        defaults.set(true, forKey: SettingsKeys.mcpToolsMeetings)
        defaults.set(MeetingProviderKind.openAIRealtime.rawValue, forKey: SettingsKeys.meetingProvider)
        let approvals = MeetingApprovalRecorder()
        var consentOpened = 0
        let registry = makeRegistry(
            fixture: fixture,
            defaults: defaults,
            approvals: approvals,
            onConsentRequired: { consentOpened += 1 })

        try await Keychain.$backend.withValue(InMemoryKeychain()) {
            #expect(Keychain.set("fixture-openai-value", account: KeychainAccounts.openai))
            let result = try await registry.call(name: "start_meeting", args: [:])
            #expect(result.isError != true)
            let payload = try decodeResult(MeetingStartResult.self, from: result)
            #expect(payload.status == "consent_required")
            #expect(payload.id == nil)
            #expect(approvals.summaries.count == 1)
            #expect(consentOpened == 1)
            #expect(fixture.coordinator.pendingStart != nil)
            #expect(fixture.coordinator.isActive == false)
            #expect(session.captureStarted == false)
            #expect(defaults.object(forKey: SettingsKeys.meetingConfirmedDisclosure) == nil)
        }
    }

    @Test("start_meeting, pause_meeting, get_current_meeting across meeting end, and stop_meeting work end to end")
    func liveMeetingLifecycleAndEndDuringLiveRead() async throws {
        let session = ScriptedMeetingSession()
        let fixture = MCPMeetingFixture(session: session)
        defer { fixture.removeFiles() }
        let defaults = SettingsPreferences.defaults
        defaults.set(true, forKey: SettingsKeys.mcpToolsMeetings)
        defaults.set(MeetingProviderKind.openAIRealtime.rawValue, forKey: SettingsKeys.meetingProvider)
        let approvals = MeetingApprovalRecorder()
        let registry = makeRegistry(fixture: fixture, defaults: defaults, approvals: approvals)

        try await Keychain.$backend.withValue(InMemoryKeychain()) {
            #expect(Keychain.set("fixture-openai-value", account: KeychainAccounts.openai))
            let config = MeetingStartConfiguration.current(speakerMemory: fixture.speakerStore.memoryEnabled)
            MeetingStartConsent.remember(config, defaults: defaults)

            approvals.outcome = .denied
            let deniedStart = try await registry.call(name: "start_meeting", args: [:])
            #expect(deniedStart.isError == true)
            #expect(fixture.coordinator.isActive == false)

            approvals.outcome = .approved
            let startedRes = try await registry.call(name: "start_meeting", args: [:])
            #expect(startedRes.isError != true)
            let started = try decodeResult(MeetingStartResult.self, from: startedRes)
            #expect(started.status == "started")
            let meetingID = try #require(started.id)
            #expect(await waitForObserved(within: .seconds(5)) { fixture.coordinator.state == .recording })

            let firstSeg = try #require(
                MeetingTranscriptSegment(source: .microphone, startSeconds: 1, endSeconds: 3, text: "Hello everyone"))
            let secondSeg = try #require(
                MeetingTranscriptSegment(source: .system, startSeconds: 4, endSeconds: 6, text: "Good morning"))
            session.emit(.transcriptSegment(firstSeg))
            session.emit(.transcriptSegment(secondSeg))
            session.emit(.transcriptPreview(.system, text: "typing live"))
            #expect(
                await waitForObserved(within: .seconds(5)) {
                    fixture.coordinator.liveTranscript.committedRows.count == 2
                        && !fixture.coordinator.liveTranscript.previewRows.isEmpty
                })

            let badAfter = try await registry.call(name: "get_current_meeting", args: ["after": -5])
            #expect(badAfter.isError == true)

            let live1Res = try await registry.call(name: "get_current_meeting", args: ["after": 0])
            let live1 = try decodeResult(CurrentMeetingResult.self, from: live1Res)
            #expect(live1.isRecording == true)
            #expect(live1.isActive == true)
            #expect(live1.meetingId == meetingID)
            #expect(live1.isPaused == false)
            #expect(live1.nextPosition == 2)
            #expect(live1.transcript.contains("Hello everyone"))
            #expect(live1.transcript.contains("Good morning"))
            #expect(live1.preview?.contains("typing live") == true)

            let badPause = try await registry.call(name: "pause_meeting", args: ["paused": "yes"])
            #expect(badPause.isError == true)
            #expect(fixture.coordinator.isRecordingPaused == false)

            approvals.outcome = .denied
            let deniedPause = try await registry.call(name: "pause_meeting", args: ["paused": true])
            #expect(deniedPause.isError == true)
            #expect(fixture.coordinator.isRecordingPaused == false)

            approvals.outcome = .approved
            let pausedRes = try await registry.call(name: "pause_meeting", args: ["paused": true])
            let paused = try decodeResult(MeetingPauseResult.self, from: pausedRes)
            #expect(paused.isPaused == true)
            #expect(fixture.coordinator.isRecordingPaused == true)

            let resumedRes = try await registry.call(name: "pause_meeting", args: [:])
            let resumed = try decodeResult(MeetingPauseResult.self, from: resumedRes)
            #expect(resumed.isPaused == false)
            #expect(fixture.coordinator.isRecordingPaused == false)

            approvals.outcome = .denied
            let deniedStop = try await registry.call(name: "stop_meeting", args: [:])
            #expect(deniedStop.isError == true)
            #expect(fixture.coordinator.isActive == true)

            let finalSeg = try #require(
                MeetingTranscriptSegment(source: .system, startSeconds: 7, endSeconds: 9, text: "Wrap up action items"))
            session.end(
                with: MeetingResult(
                    state: .completed,
                    durationSeconds: 12,
                    segments: [firstSeg, secondSeg, finalSeg]))
            #expect(await waitForObserved(within: .seconds(5)) { fixture.coordinator.canStartMeeting })

            let afterEndRes = try await registry.call(
                name: "get_current_meeting", args: ["after": .int(live1.nextPosition)])
            let afterEnd = try decodeResult(CurrentMeetingResult.self, from: afterEndRes)
            #expect(afterEnd.isRecording == false)
            #expect(afterEnd.isActive == false)
            #expect(afterEnd.meetingId == meetingID)
            #expect(afterEnd.transcript.contains("Wrap up action items"))
            #expect(afterEnd.nextPosition == 3)
            #expect(afterEnd.transcriptReindexed == false)

            let reindexedRes = try await registry.call(name: "get_current_meeting", args: ["after": 99])
            let reindexed = try decodeResult(CurrentMeetingResult.self, from: reindexedRes)
            #expect(reindexed.transcript == "")
            #expect(reindexed.nextPosition == 3)
            #expect(reindexed.transcriptReindexed == true)

            let stopWhenIdle = try await registry.call(name: "stop_meeting", args: [:])
            #expect(stopWhenIdle.isError == true)
        }
    }

    @Test("stop_meeting stops an active meeting cleanly when approved")
    func stopMeetingStopsAndSavesActiveMeeting() async throws {
        let session = ScriptedMeetingSession()
        let fixture = MCPMeetingFixture(session: session)
        defer { fixture.removeFiles() }
        let defaults = SettingsPreferences.defaults
        defaults.set(true, forKey: SettingsKeys.mcpToolsMeetings)
        defaults.set(MeetingProviderKind.openAIRealtime.rawValue, forKey: SettingsKeys.meetingProvider)
        let approvals = MeetingApprovalRecorder()
        let registry = makeRegistry(fixture: fixture, defaults: defaults, approvals: approvals)

        try await Keychain.$backend.withValue(InMemoryKeychain()) {
            #expect(Keychain.set("fixture-openai-value", account: KeychainAccounts.openai))
            MeetingStartConsent.remember(
                MeetingStartConfiguration.current(speakerMemory: fixture.speakerStore.memoryEnabled),
                defaults: defaults)
            let startRes = try await registry.call(name: "start_meeting", args: [:])
            let started = try decodeResult(MeetingStartResult.self, from: startRes)
            #expect(await waitForObserved(within: .seconds(5)) { fixture.coordinator.state == .recording })

            let stopRes = try await registry.call(name: "stop_meeting", args: [:])
            #expect(stopRes.isError != true)
            let stopped = try decodeResult(MeetingStopResult.self, from: stopRes)
            #expect(stopped.status == "stopped")
            #expect(stopped.id == started.id)
            #expect(fixture.coordinator.isActive == false)
        }
    }

    @Test("summarize_meeting regenerates a summary and validates prerequisites and approvals")
    func summarizeMeetingRegeneratesAndValidates() async throws {
        let fixture = MCPMeetingFixture(summaryText: "Summary: Freshly regenerated notes.")
        defer { fixture.removeFiles() }
        let defaults = try freshDefaults()
        let approvals = MeetingApprovalRecorder()
        let registry = makeRegistry(fixture: fixture, defaults: defaults, approvals: approvals)

        let seg = try #require(
            MeetingTranscriptSegment(source: .system, startSeconds: 0, endSeconds: 5, text: "Agreed to ship Friday."))
        let withSummary = try await fixture.seedMeeting(
            startedAt: Date(timeIntervalSince1970: 1_782_000_000),
            segments: [seg],
            summaryModelID: LocalTextModelCatalog.defaultModel.id,
            summaryText: "Summary: Old notes.")
        let withoutSummary = try await fixture.seedMeeting(
            startedAt: Date(timeIntervalSince1970: 1_782_100_000),
            segments: [seg],
            summaryModelID: nil,
            summaryText: nil)

        let badID = try await registry.call(name: "summarize_meeting", args: ["id": "nope"])
        #expect(badID.isError == true)

        let disabledSummary = try await registry.call(
            name: "summarize_meeting", args: ["id": .string(withoutSummary.id.uuidString)])
        #expect(disabledSummary.isError == true)
        #expect(fixture.summaryCallCount.mutex.withLock { $0 } == 0)

        approvals.outcome = .denied
        let denied = try await registry.call(
            name: "summarize_meeting", args: ["id": .string(withSummary.id.uuidString)])
        #expect(denied.isError == true)
        #expect(fixture.summaryCallCount.mutex.withLock { $0 } == 0)

        approvals.outcome = .approved
        let started = try await registry.call(
            name: "summarize_meeting", args: ["id": .string(withSummary.id.uuidString)])
        #expect(started.isError != true)
        await fixture.coordinator.summaries.waitForIdleForTesting()
        #expect(fixture.summaryCallCount.mutex.withLock { $0 } == 1)

        let detailRes = try await registry.call(
            name: "get_meeting", args: ["id": .string(withSummary.id.uuidString)])
        let detail = try decodeResult(MeetingDetailResult.self, from: detailRes)
        #expect(detail.summary?.status == "ready")
        #expect(detail.summary?.text == "Summary: Freshly regenerated notes.")
    }

    @Test("rename_speaker renames speakers, enforces conflicts, and rejects invalid ids")
    func renameSpeakerWorksAndValidates() async throws {
        let fixture = MCPMeetingFixture()
        defer { fixture.removeFiles() }
        let defaults = try freshDefaults()
        let approvals = MeetingApprovalRecorder()
        let registry = makeRegistry(fixture: fixture, defaults: defaults, approvals: approvals)

        let seg1 = try #require(
            MeetingTranscriptSegment(
                source: .system, startSeconds: 1, endSeconds: 3, text: "First speaker", speakerID: "spk-1"))
        let seg2 = try #require(
            MeetingTranscriptSegment(
                source: .system, startSeconds: 4, endSeconds: 6, text: "Second speaker", speakerID: "spk-2"))
        let entry = try await fixture.seedMeeting(
            startedAt: Date(timeIntervalSince1970: 1_783_000_000), segments: [seg1, seg2])

        let badSelf = try await registry.call(
            name: "rename_speaker", args: ["speaker_id": .string(MeetingSpeakerProfile.selfID), "name": "Me"])
        #expect(badSelf.isError == true)

        let badUnknown = try await registry.call(
            name: "rename_speaker", args: ["speaker_id": "nonexistent-speaker", "name": "Ghost"])
        #expect(badUnknown.isError == true)
        #expect(fixture.speakerStore.speakers.isEmpty)

        approvals.outcome = .denied
        let denied = try await registry.call(
            name: "rename_speaker", args: ["speaker_id": "spk-1", "name": "Maya"])
        #expect(denied.isError == true)
        #expect(fixture.speakerStore.name(for: "spk-1") == nil)

        approvals.outcome = .approved
        let renamedRes = try await registry.call(
            name: "rename_speaker", args: ["speaker_id": "spk-1", "name": "Maya"])
        #expect(renamedRes.isError != true)
        let renamed = try decodeResult(RenameSpeakerResult.self, from: renamedRes)
        #expect(renamed.speakerId == "spk-1")
        #expect(renamed.name == "Maya")

        let duplicate = try await registry.call(
            name: "rename_speaker", args: ["speaker_id": "spk-2", "name": "maya"])
        #expect(duplicate.isError == true)
        #expect(fixture.speakerStore.name(for: "spk-2") == nil)

        let detailRes = try await registry.call(name: "get_meeting", args: ["id": .string(entry.id.uuidString)])
        let detail = try decodeResult(MeetingDetailResult.self, from: detailRes)
        #expect(detail.transcript.contains("**Maya:** First speaker"))
    }

    @Test("delete_meetings freezes its approved batch so a meeting added during approval survives")
    func deleteMeetingsFrozenBatchProtectsNewMeetingAddedDuringApproval() async throws {
        let fixture = MCPMeetingFixture()
        defer { fixture.removeFiles() }
        let defaults = try freshDefaults()
        let approvals = MeetingApprovalRecorder()
        let registry = makeRegistry(fixture: fixture, defaults: defaults, approvals: approvals)

        let seg = try #require(
            MeetingTranscriptSegment(source: .system, startSeconds: 0, endSeconds: 2, text: "Older meeting"))
        let first = try await fixture.seedMeeting(
            startedAt: Date(timeIntervalSince1970: 1_784_000_000), segments: [seg])
        let second = try await fixture.seedMeeting(
            startedAt: Date(timeIntervalSince1970: 1_784_100_000), segments: [seg])

        let badFilter = try await registry.call(name: "delete_meetings", args: ["filter": "unknown"])
        #expect(badFilter.isError == true)
        #expect(fixture.meetingStore.entries.count == 2)

        let badUUID = try await registry.call(name: "delete_meetings", args: ["ids": ["not-a-uuid"]])
        #expect(badUUID.isError == true)
        #expect(fixture.meetingStore.entries.count == 2)

        approvals.outcome = .denied
        let denied = try await registry.call(name: "delete_meetings", args: ["filter": "all"])
        #expect(denied.isError == true)
        #expect(fixture.meetingStore.entries.count == 2)

        var addedDuringApproval: MeetingEntry?
        approvals.onRequest = { summary, isDestructive in
            #expect(isDestructive == true)
            #expect(summary.contains("2 meetings"))
            addedDuringApproval = try? await fixture.seedMeeting(
                startedAt: Date(timeIntervalSince1970: 1_784_200_000), segments: [seg])
            return .approved
        }

        let deletedRes = try await registry.call(name: "delete_meetings", args: ["filter": "all"])
        #expect(deletedRes.isError != true)
        let deleted = try decodeResult(DeleteBatchResult.self, from: deletedRes)
        #expect(deleted.count == 2)
        let survivor = try #require(addedDuringApproval)
        #expect(fixture.meetingStore.entries.map(\.id) == [survivor.id])
        #expect(fixture.meetingStore.entries.contains { $0.id == first.id } == false)
        #expect(fixture.meetingStore.entries.contains { $0.id == second.id } == false)
    }

    @Test("disabling the meetings group while an approval is pending refuses execution")
    func disablingMeetingsDuringApprovalRefusesExecution() async throws {
        let fixture = MCPMeetingFixture()
        defer { fixture.removeFiles() }
        let defaults = try freshDefaults()
        let seg = try #require(
            MeetingTranscriptSegment(
                source: .system, startSeconds: 1, endSeconds: 3, text: "Private meeting", speakerID: "spk-priv"))
        let entry = try await fixture.seedMeeting(
            startedAt: Date(timeIntervalSince1970: 1_786_000_000), segments: [seg])
        let registry = MCPToolRegistry.live(
            appState: fixture.appState,
            requestApproval: { _ in
                defaults.set(false, forKey: SettingsKeys.mcpToolsMeetings)
                return .approved
            },
            defaults: defaults)

        let res = try await registry.call(
            name: "rename_speaker", args: ["speaker_id": "spk-priv", "name": "ShouldNotApply"])
        #expect(res.isError == true)
        #expect(fixture.speakerStore.name(for: "spk-priv") == nil)
        #expect(fixture.meetingStore.entries.contains { $0.id == entry.id })
    }
}

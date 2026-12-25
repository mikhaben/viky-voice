import Foundation
import Testing
import VikyEngineCore

@testable import VikyVoice

@MainActor
@Suite("Widget cards")
struct WidgetCardTests {
    private let downloadFeed = (id: "org/model", label: "Downloading model")

    private func approval(
        _ id: UUID = UUID(), client: String = "Claude", summary: String = "delete the recording",
        isDestructive: Bool = false
    ) -> MCPApprovalRequest {
        MCPApprovalRequest(id: id, clientLabel: client, summary: summary, isDestructive: isDestructive)
    }

    private func errorState(_ error: any Error = HTTPError.server(500, "boom")) throws -> ErrorCardState {
        let center = WidgetCardCenter()
        center.postError(error)
        return try #require(center.errorCard)
    }

    private func take(stopsAt: Date? = nil) -> TimedTake {
        TimedTake(id: UUID(), startedAt: Date(timeIntervalSince1970: 0), stopsAt: stopsAt)
    }

    private func meeting(
        _ phase: MeetingWidgetPhase, canStop: Bool = true, lost: [MeetingAudioSource] = [],
        stop: @escaping @MainActor () -> Void = {}
    ) -> MeetingWidgetSnapshot {
        MeetingWidgetSnapshot(
            phase: phase, startedAt: Date(timeIntervalSince1970: 42), canStop: canStop, lostSources: lost, stop: stop)
    }

    @Test("preparing and recording a meeting offer Stop under their own names, and processing removes it")
    func meetingCardPhases() throws {
        var stops = 0
        let recording = try #require(
            StatusWidgetController.resolveActiveCard(
                meeting: meeting(.recording) { stops += 1 }, download: downloadFeed))
        #expect(recording.kind == .meeting)
        #expect(recording.message == "Meeting recording")
        #expect(recording.readout == .elapsed(since: Date(timeIntervalSince1970: 42)))
        recording.stop?.handler()
        #expect(stops == 1)

        let preparing = try #require(
            StatusWidgetController.resolveActiveCard(meeting: meeting(.preparing) { stops += 1 }))
        #expect(preparing.message == "Preparing meeting")
        #expect(preparing.readout == nil)
        preparing.stop?.handler()
        #expect(stops == 2)
        #expect(preparing.renderIdentity != recording.renderIdentity)

        let processing = try #require(StatusWidgetController.resolveActiveCard(meeting: meeting(.processing)))
        #expect(processing.message == "Processing meeting")
        #expect(processing.actions.isEmpty)
    }

    @Test("a meeting that can no longer be stopped drops its Stop button")
    func meetingStopFollowsCanStop() throws {
        let card = try #require(
            StatusWidgetController.resolveActiveCard(meeting: meeting(.recording, canStop: false)))
        #expect(card.actions.isEmpty)
    }

    @Test("either lost lane is named while recording and clears once it returns")
    func meetingSourceLoss() throws {
        let failure = EngineFailure(module: .audioInput, kind: .recoverable, code: "fixture", message: "gone")
        let states: [MeetingAudioSource: MeetingSourceState] = [.microphone: .failed(failure), .system: .active]
        let lost = MeetingWidgetSnapshot.lostSources(in: states)
        let warned = try #require(StatusWidgetController.resolveActiveCard(meeting: meeting(.recording, lost: lost)))
        #expect(warned.warnings == ["Mic disconnected"])
        #expect(
            MeetingWidgetSnapshot.lostSources(in: [.microphone: .active, .system: .failed(failure)]) == [.system])
        #expect(MeetingWidgetSnapshot.lostSources(in: [.microphone: .active, .system: .stopped]).isEmpty)
        let recovered = try #require(StatusWidgetController.resolveActiveCard(meeting: meeting(.recording)))
        #expect(recovered.warnings.isEmpty)
        #expect(recovered.renderIdentity != warned.renderIdentity)
    }

    @Test("a transcription error does not report a disconnected microphone or mute its input level")
    func speechFailureLeavesCaptureAlone() {
        let failure = EngineFailure(module: .stt, kind: .recoverable, code: "http-403", message: "Refused")
        let states: [MeetingAudioSource: MeetingSourceState] = [.microphone: .failed(failure)]
        #expect(MeetingWidgetSnapshot.lostSources(in: states).isEmpty)
        #expect(StatusWidgetController.meetingLevelDB(levels: [.microphone: -15], states: states) == -15)
    }

    @Test("meeting phases drive neutral preparation, the capture signal, then green processing")
    func meetingVisualState() {
        #expect(StatusWidgetController.meetingVisualState(for: .preparing) == .starting)
        #expect(StatusWidgetController.meetingVisualState(for: .recording) == .recording)
        #expect(StatusWidgetController.meetingVisualState(for: .stopping) == .processing)
        #expect(StatusWidgetController.meetingVisualState(for: .transcribing) == .processing)
        #expect(StatusWidgetController.meetingVisualState(for: .completed) == nil)
        #expect(StatusWidgetController.meetingVisualState(for: .failed) == nil)
    }

    @Test("the meeting meter reads the louder lane that is still connected, in decibels")
    func meetingMeterUsesTheLouderLiveLane() {
        let failure = EngineFailure(module: .audioInput, kind: .recoverable, code: "fixture", message: "gone")
        #expect(StatusWidgetController.meetingLevelDB(levels: [:], states: [:]) == AudioLevelMath.unmeteredPeakLevel)
        #expect(
            StatusWidgetController.meetingLevelDB(levels: [.microphone: -20, .system: -6], states: [:]) == -6)
        #expect(
            StatusWidgetController.meetingLevelDB(
                levels: [.microphone: -20, .system: -6], states: [.system: .failed(failure)]) == -20)
        #expect(
            StatusWidgetController.meetingLevelDB(
                levels: [.microphone: -12, .system: -6],
                states: [.microphone: .failed(failure), .system: .failed(failure)]) == AudioLevelMath.unmeteredPeakLevel
        )
    }

    @Test("lost meeting audio stays visible over errors and yields only to a pending approval")
    func sourceLossPrecedesErrors() throws {
        let error = try errorState()
        for source in [MeetingAudioSource.microphone, .system] {
            let interrupted = meeting(.recording, lost: [source])
            let urgent = try #require(
                StatusWidgetController.resolveActiveCard(error: error, meeting: interrupted))
            #expect(urgent.kind == .meeting)
            #expect(!urgent.warnings.isEmpty)
            #expect(urgent.stop != nil)
            #expect(
                StatusWidgetController.resolveActiveCard(
                    approval: approval(), error: error, meeting: interrupted)?.kind == .approval)
        }
        #expect(StatusWidgetController.resolveActiveCard(error: error, meeting: meeting(.recording))?.kind == .error)
    }

    @Test("an approval wins, then errors, a healthy meeting and the active take")
    func cardPriority() throws {
        let error = try errorState()
        func kind(_ approval: MCPApprovalRequest?, _ error: ErrorCardState?, _ meeting: MeetingWidgetSnapshot?)
            -> WidgetCard.Kind?
        {
            StatusWidgetController.resolveActiveCard(
                approval: approval, error: error, meeting: meeting, take: take(), preparingModel: true,
                download: downloadFeed, status: .stillProcessing)?.kind
        }
        #expect(kind(approval(), error, meeting(.recording)) == .approval)
        #expect(kind(nil, error, meeting(.recording)) == .error)
        #expect(kind(nil, nil, meeting(.recording)) == .meeting)
        #expect(kind(nil, nil, nil) == .timedTake)
        #expect(
            StatusWidgetController.resolveActiveCard(preparingModel: true, download: downloadFeed)?.kind
                == .preparingModel)
        #expect(StatusWidgetController.resolveActiveCard(download: downloadFeed, status: .warming)?.kind == .download)
        #expect(StatusWidgetController.resolveActiveCard()?.kind == nil)
    }

    @Test("an approval keeps the self-reported qualification and what the client asked for")
    func approvalKeepsTheClaim() throws {
        let card = try #require(
            StatusWidgetController.resolveActiveCard(
                approval: approval(
                    client: "A client identifying itself as Codex", summary: "clear all transformations")))
        #expect(card.claim == "A client identifying itself as")
        #expect(card.message == "Codex")
        #expect(card.detail == "Wants to clear all transformations.")
        let anonymous = try #require(
            StatusWidgetController.resolveActiveCard(approval: approval(client: "An MCP client")))
        #expect(anonymous.claim == nil)
        #expect(anonymous.message == "An MCP client")
    }

    @Test("only a destructive request paints Approve as dangerous")
    func destructiveApproveRole() throws {
        let plain = try #require(StatusWidgetController.resolveActiveCard(approval: approval()))
        let destructive = try #require(
            StatusWidgetController.resolveActiveCard(approval: approval(isDestructive: true)))
        #expect(plain.actions.map(\.role) == [.ghost, .accent])
        #expect(destructive.actions.map(\.role) == [.ghost, .destructive])
        #expect(destructive.actions.map(\.label) == ["Reject", "Approve"])
    }

    @Test("two approvals with an identical summary still differ by id")
    func approvalIdChangesIdentity() throws {
        let first = try #require(StatusWidgetController.resolveActiveCard(approval: approval()))
        let second = try #require(StatusWidgetController.resolveActiveCard(approval: approval()))
        #expect(first.renderIdentity != second.renderIdentity)
    }

    @Test("an error card carries the full text to copy and offers a fix only when Settings has one")
    func errorCardActions() throws {
        let state = try errorState(HTTPError.server(403, #"{"error": {"message": "Invalid API key provided"}}"#))
        let fixable = try #require(StatusWidgetController.resolveActiveCard(error: state))
        #expect(fixable.message == "Server error 403")
        #expect(fixable.detail == state.detail)
        #expect(fixable.copyText == state.raw)
        #expect(fixable.actions.map(\.label) == ["Fix in Settings"])
        #expect(fixable.dismiss != nil)

        let unfixable = try #require(StatusWidgetController.resolveActiveCard(error: try errorState()))
        #expect(unfixable.actions.isEmpty)
        #expect(unfixable.hasActions)
    }

    @Test("a long take counts up, then counts down, with a Stop bound to that take")
    func timedTakeCard() throws {
        var stopped: [UUID] = []
        let started = take()
        let resolved = StatusWidgetController.resolveActiveCard(take: started, stopTake: { stopped.append($0) })
        let elapsed = try #require(resolved)
        #expect(elapsed.message == "Recording for")
        #expect(elapsed.readout == .elapsed(since: started.startedAt))
        elapsed.stop?.handler()
        #expect(stopped == [started.id])

        let stops = Date(timeIntervalSince1970: 7_200)
        let countdown = try #require(StatusWidgetController.resolveActiveCard(take: take(stopsAt: stops)))
        #expect(countdown.message == "Recording stops in")
        #expect(countdown.readout == .countdown(to: stops))
        #expect(countdown.renderIdentity != elapsed.renderIdentity)
    }

    @Test("the transcript absorbs the long-take readout and its Stop")
    func transcriptCarriesTheTimer() throws {
        let plain = try #require(StatusWidgetController.resolveActiveCard(transcript: true))
        #expect(plain.kind == .transcript)
        #expect(plain.hasActions == false)
        let stops = Date(timeIntervalSince1970: 7_200)
        let timed = try #require(
            StatusWidgetController.resolveActiveCard(take: take(stopsAt: stops), transcript: true))
        #expect(timed.kind == .transcript)
        #expect(timed.message == "Recording stops in")
        #expect(timed.readout == .countdown(to: stops))
        #expect(timed.stop != nil)
        #expect(plain.renderIdentity != timed.renderIdentity)
    }

    @Test("readouts format minutes, hours and the final countdown")
    func readoutLabels() {
        let start = Date(timeIntervalSince1970: 0)
        #expect(WidgetReadoutText.label(for: .elapsed(since: start), at: start.addingTimeInterval(683)) == "11:23")
        #expect(WidgetReadoutText.label(for: .elapsed(since: start), at: start.addingTimeInterval(3_661)) == "1:01:01")
        #expect(WidgetReadoutText.label(for: .countdown(to: start), at: start.addingTimeInterval(-42.2)) == "0:43")
        #expect(WidgetReadoutText.label(for: .countdown(to: start), at: start.addingTimeInterval(5)) == "0:00")
        #expect(
            WidgetReadoutText.label(
                for: .elapsed(since: start, pausedAt: start + 80), at: start + 150) == "01:20")
        #expect(
            WidgetReadoutText.label(
                for: .countdown(to: start + 100, pausedAt: start + 80), at: start + 150) == "0:20")
    }

    @Test("the countdown ticks from its first second because its schedule starts in the past")
    func countdownScheduleStartsInThePast() {
        let stops = Date(timeIntervalSince1970: 7_200)
        let begins = stops.addingTimeInterval(-TimeInterval(AppState.maximumTakeWarningLead.components.seconds))
        let anchor = WidgetReadoutText.countdownStart(stopsAt: stops)
        #expect(anchor <= begins)
        #expect(stops.timeIntervalSince(anchor).truncatingRemainder(dividingBy: 1) == 0)
        #expect(WidgetReadoutText.label(for: .countdown(to: stops), at: begins) == "10:00")
    }

    @Test(
        "states worth explaining get words; routine work keeps only its animation",
        arguments: [
            (WidgetVisualState.startingSlowly, "Waiting for microphone"), (.processingStalled, "Still processing"),
            (.paused, "PAUSED"), (.cancelled, "Cancelled"),
        ])
    func statusCards(state: WidgetVisualState, message: String) throws {
        let status = try #require(WidgetStatus(state: state, isWarming: true))
        #expect(StatusWidgetController.resolveActiveCard(status: status)?.message == message)
        for routine in [WidgetVisualState.idle, .starting, .listening, .recording, .processing, .speaking] {
            #expect(WidgetStatus(state: routine, isWarming: false) == nil)
        }
        #expect(WidgetStatus(state: .idle, isWarming: true) == .warming)
    }

    @Test(
        "pausing or cancelling replaces the live transcript with the selected animation and its label",
        arguments: [WidgetStatus.paused, .cancelled])
    func takeFeedback(_ status: WidgetStatus) throws {
        let card = try #require(
            StatusWidgetController.resolveActiveCard(take: take(), transcript: true, status: status))
        #expect(card.kind == .status(status))
        #expect(card.keepsAnimation)
        #expect(card.icon == nil)
        #expect(card.message == (status == .paused ? "PAUSED" : "Cancelled"))
        #expect(card.readout == nil)
    }

    @Test("an unavailable microphone stays on screen with its reason and a way to fix it")
    func microphoneUnavailableIsActionable() throws {
        let state = StatusWidgetController.resolveWidgetVisualState(
            pipeline: .microphoneUnavailable, isSpeaking: false, showingStopTransient: false)
        #expect(state == .idle)
        let status = try #require(
            WidgetStatus(state: state, isWarming: false, microphoneFailure: "Microphone disconnected"))
        let card = try #require(StatusWidgetController.resolveActiveCard(status: status))
        #expect(card.message == "Microphone unavailable")
        #expect(card.detail == "Microphone disconnected")
        #expect(card.actions.map(\.label) == ["Fix in Settings"])
        #expect(StatusWidgetController.showsAnimation(card: card, state: state) == false)
        let denied = try #require(
            StatusWidgetController.resolveActiveCard(
                status: .microphoneUnavailable(EngineFailureMessages.micDeniedMessage)))
        #expect(denied.message == "Microphone access is off")
    }

    @Test("the persistent microphone status says permission timed out and offers a settings action")
    func microphoneTimeoutStatusIsActionable() throws {
        let card = try #require(
            StatusWidgetController.resolveActiveCard(
                status: .microphoneUnavailable(EngineFailureMessages.micPermissionTimeoutMessage)))
        #expect(card.message == "Microphone permission timed out")
        #expect(card.detail?.contains("Privacy & Security → Microphone") == true)
        #expect(card.actions.map(\.label) == ["Fix in Settings"])
    }

    @Test("approvals and errors keep a live take's animation on screen and hide it when idle")
    func animationVisibility() throws {
        let request = try #require(StatusWidgetController.resolveActiveCard(approval: approval()))
        let error = try #require(StatusWidgetController.resolveActiveCard(error: try errorState()))
        let download = try #require(StatusWidgetController.resolveActiveCard(download: downloadFeed))
        #expect(StatusWidgetController.showsAnimation(card: request, state: .recording))
        #expect(StatusWidgetController.showsAnimation(card: error, state: .recording))
        #expect(StatusWidgetController.showsAnimation(card: request, state: .idle) == false)
        #expect(StatusWidgetController.showsAnimation(card: error, state: .idle) == false)
        #expect(StatusWidgetController.showsAnimation(card: download, state: .recording))
        #expect(StatusWidgetController.showsAnimation(card: download, state: .idle) == false)
        #expect(StatusWidgetController.showsAnimation(card: nil, state: .idle))
    }

    @Test("a first, queue-less recording shows no badge")
    func queueBadgeHiddenOnFirstRecording() {
        #expect(
            StatusWidgetController.resolveQueueBadge(
                recording: true, queuedCount: 0, retranscribeCount: 0, failureFlash: false) == nil)
    }

    @Test("recording over one queued job shows the count, not failed")
    func queueBadgeShowsQueuedCount() throws {
        let badge = try #require(
            StatusWidgetController.resolveQueueBadge(
                recording: true, queuedCount: 1, retranscribeCount: 0, failureFlash: false))
        #expect(badge.count == 1)
        #expect(badge.failed == false)
    }

    @Test("jobs queued with nothing recording shows no badge — plain processing is the green state")
    func queueBadgeHiddenWhenNotRecording() {
        #expect(
            StatusWidgetController.resolveQueueBadge(
                recording: false, queuedCount: 3, retranscribeCount: 0, failureFlash: false) == nil)
    }

    @Test("one failure cannot announce the entire pending queue as failed")
    func failureWithOtherJobsPending() throws {
        let badge = try #require(
            StatusWidgetController.resolveQueueBadge(
                recording: true, queuedCount: 2, retranscribeCount: 0, failureFlash: true))
        #expect(badge.summary == "2 queued. A previous item failed.")
    }

    @Test("a failure flash with nothing left queued counts the failed item")
    func queueBadgeFailureFlashWithEmptyQueue() throws {
        let badge = try #require(
            StatusWidgetController.resolveQueueBadge(
                recording: true, queuedCount: 0, retranscribeCount: 0, failureFlash: true))
        #expect(badge.count == 1)
        #expect(badge.failed == true)
    }

    @Test("a failure flash while not recording shows no badge")
    func queueBadgeFailureFlashHiddenWhenNotRecording() {
        #expect(
            StatusWidgetController.resolveQueueBadge(
                recording: false, queuedCount: 0, retranscribeCount: 0, failureFlash: true) == nil)
    }

    @Test("retranscribes add into the badge count alongside queued jobs")
    func queueBadgeCountsRetranscribes() throws {
        let badge = try #require(
            StatusWidgetController.resolveQueueBadge(
                recording: true, queuedCount: 1, retranscribeCount: 2, failureFlash: false))
        #expect(badge.count == 3)
        #expect(badge.failed == false)
    }
}

@MainActor
@Suite("Widget panel rebuild retry")
struct WidgetRebuildRetryTests {
    @Test("a drawer that is still up blocks the retry")
    func drawerBlocksRetry() {
        #expect(
            !StatusWidgetController.shouldRetryRebuild(
                pending: true, captureIdle: true, drawerVisible: true, status: .idle))
    }

    @Test("the same evaluation once the drawer has closed runs the rebuild")
    func closedDrawerAllowsRetry() {
        #expect(
            StatusWidgetController.shouldRetryRebuild(
                pending: true, captureIdle: true, drawerVisible: false, status: .idle))
    }

    @Test("nothing is retried once the pending flag is cleared")
    func clearedPendingNeverRetries() {
        #expect(
            !StatusWidgetController.shouldRetryRebuild(
                pending: false, captureIdle: true, drawerVisible: false, status: .idle))
    }

    @Test("a live take is never torn out from under: capture, status, and a missing AppState all block")
    func busyPipelineBlocksRetry() {
        #expect(
            !StatusWidgetController.shouldRetryRebuild(
                pending: true, captureIdle: false, drawerVisible: false, status: .idle))
        #expect(
            !StatusWidgetController.shouldRetryRebuild(
                pending: true, captureIdle: true, drawerVisible: false, status: .transcribing))
        #expect(
            !StatusWidgetController.shouldRetryRebuild(
                pending: true, captureIdle: true, drawerVisible: false, status: nil))
    }
}

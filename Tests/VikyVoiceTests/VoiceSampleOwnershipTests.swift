import AVFoundation
import Synchronization
import Testing
import VikyEngineAppleAudio
import VikyEngineCore

@testable import VikyVoice

@Suite("Voice sample ownership", .serialized, IsolatedSettings())
@MainActor
struct VoiceSampleOwnershipTests {
    @Test(
        "a sample dismissed at any point keeps no audio, and the next one records at once",
        .timeLimit(.minutes(1)), arguments: CapturePoint.allCases)
    func dismissedSample(point: CapturePoint) async throws {
        let host = try await SampleHost()
        defer { host.tearDown() }
        let gate = SettlementLatch()
        defer { gate.settle() }
        host.hold(point, until: gate)
        let dismissed = VoiceSampleRecorder(appState: host.appState)
        dismissed.start()
        try await host.reach(point, with: dismissed)

        dismissed.dismiss()
        dismissed.dismiss()
        #expect(host.appState.captureState == .idle)
        #expect(dismissed.isRecording == false)
        let next = VoiceSampleRecorder(appState: host.appState)
        next.start()
        gate.settle()

        #expect(await pollUntil { next.isRecording })
        #expect(host.sessions.count == (point == .beforeOpening ? 1 : 2))
        for session in host.sessions.dropLast() {
            #expect(await pollUntil { session.isShutDown })
            #expect(session.cancellations <= 1)
        }
        #expect(dismissed.sample == nil)
        #expect(dismissed.isRecording == false)
        #expect(dismissed.errorMessage == nil)
        #expect(await pollUntil { host.filesOnDisk == 0 })

        await next.stop()
        let sample = try #require(next.sample)
        #expect(FileManager.default.fileExists(atPath: sample.url.path))
        #expect(host.filesOnDisk == 1)
        #expect(host.sessions.last?.cancellations == 0)
        #expect(host.appState.captureState == .idle)
        next.dismiss()
        #expect(await pollUntil { host.filesOnDisk == 0 })
        #expect(host.history.isEmpty)
    }

    @Test("a late cancel or stop for an earlier sample leaves the current one recording")
    func staleIdentity() async throws {
        let host = try await SampleHost()
        defer { host.tearDown() }
        let earlier = UUID()
        let current = UUID()
        #expect(await host.appState.startVoiceSample(earlier))
        host.appState.cancelVoiceSample(earlier)
        #expect(await host.appState.startVoiceSample(current))

        host.appState.cancelVoiceSample(earlier)
        #expect(await host.appState.finishVoiceSample(earlier) == nil)
        #expect(host.appState.captureState == .recording)
        #expect(host.sessions.last?.cancellations == 0)

        let url = try #require(await host.appState.finishVoiceSample(current))
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    @Test("dismissing a sample that is still opening leaves an earlier dictation to finish")
    func dismissalSparesTheTranscribingDictation() async throws {
        let host = try await SampleHost()
        defer { host.tearDown() }
        let dictation = try await host.handOffDictation()
        let gate = SettlementLatch()
        defer { gate.settle() }
        host.hold(.openingSession, until: gate)
        let recorder = VoiceSampleRecorder(appState: host.appState)
        recorder.start()
        #expect(await pollUntil { host.sessions.count == 2 })

        recorder.dismiss()
        gate.settle()
        #expect(await pollUntil { host.sessions[1].isShutDown })
        #expect(dictation.cancellations == 0)
        dictation.complete("still delivered")
        #expect(await pollUntil { host.history.count == 1 && host.appState.status == .idle })
        #expect(host.router.queued.map(\.text) == ["still delivered"])
    }

    @Test("a dictation that finishes while a sample is opening is delivered once and the sample still records")
    func dictationFinishesDuringTheOpening() async throws {
        let host = try await SampleHost()
        defer { host.tearDown() }
        let dictation = try await host.handOffDictation()
        let gate = SettlementLatch()
        defer { gate.settle() }
        host.hold(.openingSession, until: gate)
        let recorder = VoiceSampleRecorder(appState: host.appState)
        recorder.start()
        #expect(await pollUntil { host.sessions.count == 2 })

        dictation.complete("delivered once")
        #expect(await pollUntil { host.history.count == 1 && dictation.isShutDown })
        #expect(host.appState.captureState == .recording)
        gate.settle()
        #expect(await pollUntil { recorder.isRecording })
        await recorder.stop()

        #expect(recorder.sample != nil)
        #expect(host.history.count == 1)
        #expect(host.router.queued.map(\.text) == ["delivered once"])
        recorder.dismiss()
    }

    @Test("a meeting waits for a dismissed sample to let go, refuses new samples and gives listening back")
    func meetingAfterDismissal() async throws {
        let host = try await SampleHost(listening: true)
        defer { host.tearDown() }
        let gate = SettlementLatch()
        defer { gate.settle() }
        host.hold(.startingTurn, until: gate)
        let dismissed = VoiceSampleRecorder(appState: host.appState)
        dismissed.start()
        try await host.reach(.startingTurn, with: dismissed)
        dismissed.dismiss()

        let granted = SettlementLatch()
        let request = Task { @MainActor in
            let lease = try await host.appState.acquireMeetingCaptureLease()
            granted.settle()
            return lease
        }
        #expect(await pollUntil { host.appState.isMeetingCaptureLeased })
        let refused = VoiceSampleRecorder(appState: host.appState)
        refused.start()
        #expect(await pollUntil { refused.isBusy == false })
        #expect(refused.errorMessage != nil)
        #expect(granted.isSettled == false)
        gate.settle()
        let lease = try await request.value

        #expect(host.sessions.count == 1)
        #expect(host.appState.captureState == .idle)
        #expect(host.appState.isListening == false)
        await lease.release()
        #expect(await pollUntil { host.appState.isListening })
    }

    @Test("listening stays off until the sample that followed a dismissed one ends")
    func listeningReturnsAfterTheLastSample() async throws {
        let host = try await SampleHost(listening: true)
        defer { host.tearDown() }
        let gate = SettlementLatch()
        defer { gate.settle() }
        host.hold(.startingTurn, until: gate)
        let dismissed = VoiceSampleRecorder(appState: host.appState)
        dismissed.start()
        try await host.reach(.startingTurn, with: dismissed)
        dismissed.dismiss()
        let next = VoiceSampleRecorder(appState: host.appState)
        next.start()
        gate.settle()

        #expect(await pollUntil { next.isRecording })
        #expect(host.appState.isListening == false)
        #expect(host.appState.isStartingListening == false)
        next.dismiss()
        #expect(await pollUntil { host.appState.isListening })
    }

    @Test("quitting cancels a sample once and saves none of it", arguments: [false, true])
    func quit(dismissedFirst: Bool) async throws {
        let host = try await SampleHost()
        defer { host.tearDown() }
        let recorder = VoiceSampleRecorder(appState: host.appState)
        recorder.start()
        try #require(await pollUntil { recorder.isRecording })
        if dismissedFirst { recorder.dismiss() }

        await host.appState.salvageActiveRecordingForQuit()
        await host.appState.settleInFlightDelivery()

        #expect(await pollUntil { host.sessions[0].isShutDown })
        #expect(host.sessions[0].cancellations == 1)
        #expect(host.savedURLs.isEmpty)
        #expect(host.history.isEmpty)
        recorder.dismiss()
    }

    @Test("dismissal leaves a chosen file alone and keeps a recorded one until its clone ends")
    func dismissalRemovesOnlyItsOwnFile() async throws {
        let host = try await SampleHost()
        defer { host.tearDown() }
        let chosen = host.directory.appending(path: "chosen.wav")
        try Data([0x01]).write(to: chosen)
        let choosing = VoiceSampleRecorder(appState: host.appState)
        choosing.choose(chosen)
        choosing.dismiss()
        #expect(FileManager.default.fileExists(atPath: chosen.path))

        let cloning = VoiceSampleRecorder(appState: host.appState)
        cloning.start()
        try #require(await pollUntil { cloning.isRecording })
        await cloning.stop()
        cloning.dismiss(whileCloning: true)
        #expect(host.filesOnDisk == 1)
        cloning.cloningEnded(succeeded: false)
        #expect(await pollUntil { host.filesOnDisk == 0 })
    }

    @Test(
        "an earlier take losing the shared microphone late does not stop the current take",
        arguments: [false, true])
    func lateDeviceLoss(currentIsOpening: Bool) async throws {
        let host = try await SampleHost()
        defer { host.tearDown() }
        host.selectSharedMicrophone()
        let earlier = try await host.handOffDictation()
        let gate = SettlementLatch()
        defer { gate.settle() }
        if currentIsOpening { host.hold(.openingSession, until: gate) }
        let current = try #require(host.appState.startRecording())
        try #require(
            await pollUntil {
                host.sessions.count == 2 && (currentIsOpening || host.appState.microphoneState == .ready)
            })

        earlier.loseMicrophone()
        earlier.complete("earlier")
        #expect(await pollUntil { host.history.count == 1 })
        #expect(host.appState.activeTake?.id == current)
        gate.settle()
        #expect(await pollUntil { host.appState.microphoneState == .ready })
        #expect(host.appState.activeTake?.id == current)
        #expect(host.sessions[1].commands.contains(.stopTurn) == false)

        host.sessions[1].loseMicrophone()
        #expect(await pollUntil { host.sessions[1].commands.contains(.stopTurn) })
        host.sessions[1].complete("current")
        #expect(await pollUntil { host.history.count == 2 && host.appState.status == .idle })
        #expect(host.router.queued.map(\.text) == ["earlier", "current"])
    }

    @Test(
        "a disconnect reported during one take and looked up or delivered in the next leaves the next one recording",
        .timeLimit(.minutes(1)), arguments: [false, true])
    func disconnectDeliveredToTheNextTake(lookupStalls: Bool) async throws {
        let host = try await SampleHost(listening: true)
        defer { host.tearDown() }
        host.selectSharedMicrophone()
        let microphone = SampleSession.microphone.id
        let center = NotificationCenter()
        let lookup = ThreadGate()
        defer { lookup.open() }
        var losses: [CaptureDeviceLoss] = []
        let observer = CaptureDeviceObserver(
            center: center, owner: host.appState.captureOwner,
            deviceUID: {
                lookup.hold()
                return $0.object as? String
            },
            onLoss: { losses.append($0) }, onConnect: {})
        defer { withExtendedLifetime(observer) {} }
        let earlier = try #require(host.appState.startRecording())
        try #require(await pollUntil { host.sessions.count == 1 && host.appState.microphoneState == .ready })

        if lookupStalls {
            Thread.detachNewThread {
                center.post(name: AVCaptureDevice.wasDisconnectedNotification, object: microphone)
            }
            try #require(await pollUntil { lookup.isReached })
        } else {
            lookup.open()
            center.post(name: AVCaptureDevice.wasDisconnectedNotification, object: microphone)
        }
        #expect(host.appState.cancelTake(earlier))
        let current = try #require(host.appState.startRecording())
        try #require(await pollUntil { host.sessions.count == 2 && host.appState.microphoneState == .ready })
        #expect(losses.isEmpty == lookupStalls)
        lookup.open()
        try #require(await pollUntil { losses.count == 1 })
        let late = try #require(losses.first)
        host.appState.handleDeviceLoss(late)

        #expect(late.takeID == earlier)
        #expect(host.appState.activeTake?.id == current)
        #expect(host.appState.isListening)
        #expect(host.appState.microphoneState == .ready)

        center.post(name: AVCaptureDevice.wasDisconnectedNotification, object: microphone)
        try #require(await pollUntil { losses.count == 2 })
        host.appState.handleDeviceLoss(losses[1])
        #expect(await pollUntil { host.sessions[1].stops == 1 })
        #expect(host.appState.isListening == false)
        host.sessions[1].complete("current")
        #expect(await pollUntil { host.history.count == 1 && host.appState.status == .idle })
        #expect(host.sessions[1].stops == 1)
        #expect(host.router.queued.map(\.text) == ["current"])
    }

    @Test(
        "a pinned microphone reported missing while another one opens leaves the take recording on the other",
        .timeLimit(.minutes(1)), arguments: LossSource.allCases)
    func missingPinWhileOpening(source: LossSource) async throws {
        let host = try await SampleHost(listening: true)
        defer { host.tearDown() }
        host.selectSharedMicrophone()
        let fallback = AudioDevice(id: "fallback-microphone", name: "Fallback Microphone")
        host.boundMicrophone = fallback
        let gate = SettlementLatch()
        defer { gate.settle() }
        let take = try await host.startOpening(until: gate)

        await host.lose(SampleSession.microphone, through: source)
        gate.settle()

        #expect(await pollUntil { host.appState.microphoneState == .ready })
        #expect(host.appState.activeTake?.id == take)
        #expect(host.appState.isListening)
        #expect(host.sessions[0].stops == 0)

        await host.lose(fallback, through: source)
        #expect(await pollUntil { host.sessions[0].stops == 1 })
        host.sessions[0].complete("kept")
        #expect(await pollUntil { host.history.count == 1 && host.appState.status == .idle })
        #expect(host.router.queued.map(\.text) == ["kept"])
    }

    @Test(
        "losing the microphone a take is opening stops that take once",
        .timeLimit(.minutes(1)), arguments: LossSource.allCases, [false, true])
    func openedMicrophoneLostWhileOpening(source: LossSource, isPinned: Bool) async throws {
        let host = try await SampleHost(listening: true)
        defer { host.tearDown() }
        if isPinned { host.selectSharedMicrophone() }
        host.boundMicrophone = SampleSession.microphone
        let gate = SettlementLatch()
        defer { gate.settle() }
        _ = try await host.startOpening(until: gate)

        await host.lose(SampleSession.microphone, through: source)
        gate.settle()

        #expect(await pollUntil { host.sessions[0].stops == 1 })
        host.sessions[0].complete("kept")
        #expect(await pollUntil { host.history.count == 1 && host.appState.status == .idle })
        #expect(host.appState.microphoneState == .unavailable("Microphone disconnected"))
        #expect(host.appState.isListening == false)
        #expect(host.sessions[0].stops == 1)
        #expect(host.router.queued.map(\.text) == ["kept"])
    }

    @Test(
        "closing the lid keeps a take on another microphone until that one is lost too",
        .timeLimit(.minutes(1)), arguments: [true, false])
    func lidClosedDuringATake(hasAnotherMicrophone: Bool) async throws {
        let host = try await SampleHost(listening: true)
        defer { host.tearDown() }
        host.boundMicrophone = AudioDevice(id: BuiltInMicrophone.uid, name: "MacBook Microphone")
        let wired = AudioDevice(id: "wired-microphone", name: "Wired Microphone")
        let take = try #require(host.appState.startRecording())
        try #require(await pollUntil { host.appState.microphoneState == .ready })

        host.appState.handleDeviceLoss(
            CaptureDeviceLoss(
                deviceUID: BuiltInMicrophone.uid, takeID: take,
                workingMicrophoneUID: { hasAnotherMicrophone ? wired.id : nil }))
        #expect((host.appState.activeTake?.id == take) == hasAnotherMicrophone)
        #expect(host.appState.isListening == hasAnotherMicrophone)

        if hasAnotherMicrophone { await host.lose(wired, through: .engine) }
        #expect(await pollUntil { host.sessions[0].stops == 1 })
        host.sessions[0].complete("kept")
        #expect(await pollUntil { host.history.count == 1 && host.appState.status == .idle })
        #expect(host.router.queued.map(\.text) == ["kept"])
    }

    @Test(
        "a loss reported while an abandoned take was opening never reaches the next take",
        .timeLimit(.minutes(1)), arguments: AbandonedOpening.allCases)
    func abandonedOpeningKeepsItsLoss(abandoned: AbandonedOpening) async throws {
        let host = try await SampleHost(listening: true)
        defer { host.tearDown() }
        host.selectSharedMicrophone()
        host.boundMicrophone = SampleSession.microphone
        let gate = SettlementLatch()
        defer { gate.settle() }
        let earlier = try await host.startOpening(until: gate)
        await host.lose(SampleSession.microphone, through: .captureDevices)

        switch abandoned {
        case .cancelled:
            #expect(host.appState.cancelTake(earlier))
        case .failed:
            host.sessions[0].fail()
            #expect(await pollUntil { host.history.count == 1 && host.appState.captureState == .idle })
        }
        let current = try #require(host.appState.startRecording())
        gate.settle()

        #expect(await pollUntil { host.sessions.count == 2 && host.appState.microphoneState == .ready })
        host.appState.handleDeviceLoss(
            CaptureDeviceLoss(deviceUID: SampleSession.microphone.id, takeID: earlier))
        #expect(host.appState.activeTake?.id == current)
        #expect(host.appState.isListening)
        #expect(host.sessions[1].stops == 0)
    }

    @Test("speech that waits for a cancelled take to close keeps the provider and key it began with")
    func spokenSelectionOutlastsATeardown() async throws {
        let keychain = InMemoryKeychain()
        keychain.seed("spoken-key", account: STTProviderKind.custom.keychainAccount)
        keychain.seed("groq-key", account: STTProviderKind.groq.keychainAccount)
        let host = try await SampleHost(listening: true)
        defer { host.tearDown() }
        let gate = SettlementLatch()
        defer { gate.settle() }
        let cancelled = try await host.startOpening(until: gate)
        #expect(host.appState.cancelTake(cancelled))
        Keychain.$backend.withValue(keychain) { host.voiceMonitor.hearSpeech() }
        #expect(host.sessions.count == 1)

        host.selectGroq()
        gate.settle()
        #expect(await pollUntil { host.sessions.count == 2 && host.appState.microphoneState == .ready })
        #expect(host.sessions[1].config.provider == .custom)
        #expect(host.sessions[1].config.customBaseURL == "http://127.0.0.1:9000/v1")
        #expect(host.sessions[1].config.customModelID == "test-model")
        #expect(host.sessions[1].key == "spoken-key")
    }

    @Test("releasing the key stops a dictation once while a failed sample is still shutting down")
    func keyUpDuringAFailedSampleShutdown() async throws {
        let host = try await SampleHost()
        defer { host.tearDown() }
        let recorder = VoiceSampleRecorder(appState: host.appState)
        recorder.start()
        try #require(await pollUntil { recorder.isRecording })
        let closing = SettlementLatch()
        defer { closing.settle() }
        host.sessions[0].shutdownGate = closing
        host.sessions[0].fail()
        try #require(await pollUntil { host.sessions[0].isShutDown })
        #expect(host.appState.captureState == .idle)
        let opening = SettlementLatch()
        defer { opening.settle() }
        host.hold(.openingSession, until: opening)
        let key = host.holdToRecordKey()
        key.handleKeyDown()
        try #require(await pollUntil { host.sessions.count == 2 })

        key.handleKeyUp()
        opening.settle()

        #expect(await pollUntil { host.sessions[1].stops == 1 })
        host.sessions[1].complete("kept")
        #expect(await pollUntil { host.history.count == 1 && host.appState.status == .idle })
        closing.settle()
        recorder.dismiss()
        #expect(host.sessions[0].stops == 0)
        #expect(host.sessions[1].stops == 1)
        #expect(host.router.queued.map(\.text) == ["kept"])
        #expect(await pollUntil { FileManager.default.fileExists(atPath: host.savedURLs[0].path) == false })
    }

    @Test(
        "an accepted quit removes a recorded sample in preview or cloning and keeps a chosen file",
        arguments: [false, true])
    func acceptedQuit(whileCloning: Bool) async throws {
        let host = try await SampleHost()
        defer { host.tearDown() }
        let chosen = host.directory.appending(path: "chosen.wav")
        try Data([0x01]).write(to: chosen)
        let choosing = VoiceSampleRecorder(appState: host.appState)
        choosing.choose(chosen)
        let recorder = VoiceSampleRecorder(appState: host.appState)
        recorder.start()
        try #require(await pollUntil { recorder.isRecording })
        await recorder.stop()
        if whileCloning { recorder.dismiss(whileCloning: true) }
        #expect(host.filesOnDisk == 1)

        #expect(await host.quit())

        #expect(host.filesOnDisk == 0)
        #expect(FileManager.default.fileExists(atPath: chosen.path))
        #expect(await host.appState.startVoiceSample() == false)
        #expect(host.sessions.count == 1)
    }

    @Test("a declined quit keeps the recorded sample and listening, and the next quit removes the file")
    func declinedQuit() async throws {
        let host = try await SampleHost(listening: true)
        defer { host.tearDown() }
        let recorder = VoiceSampleRecorder(appState: host.appState)
        recorder.start()
        try #require(await pollUntil { recorder.isRecording })
        await recorder.stop()
        try #require(await pollUntil { host.appState.isListening })
        let unload = SettlementLatch()
        defer { unload.settle() }

        let declined = await host.quit(textModelDeadline: .milliseconds(50), unload: { await unload.wait() })

        #expect(declined == false)
        #expect(recorder.sample != nil)
        #expect(host.filesOnDisk == 1)
        #expect(host.appState.isListening)
        unload.settle()
        #expect(await host.quit())
        #expect(host.filesOnDisk == 0)
    }

    @Test("quitting waits for a sample that is still being saved, then removes it", .timeLimit(.minutes(1)))
    func quitDuringSave() async throws {
        let host = try await SampleHost()
        defer { host.tearDown() }
        let saving = SettlementLatch()
        defer { saving.settle() }
        host.hold(.saving, until: saving)
        let recorder = VoiceSampleRecorder(appState: host.appState)
        recorder.start()
        try await host.reach(.saving, with: recorder)
        let unloaded = SettlementLatch()
        let finished = SettlementLatch()
        let quitting = Task { @MainActor in
            let accepted = await host.quit(unload: { unloaded.settle() })
            finished.settle()
            return accepted
        }
        await unloaded.wait()

        #expect(await pollUntil(within: .milliseconds(100)) { finished.isSettled } == false)
        saving.settle()

        #expect(await quitting.value)
        #expect(host.filesOnDisk == 0)
        #expect(host.history.isEmpty)
    }

    @Test(
        "a deletion that hangs blocks neither the sheet nor quit, and the file goes once storage answers",
        .timeLimit(.minutes(1)), arguments: [false, true])
    func quitDuringAHungDeletion(dismissedFirst: Bool) async throws {
        let storage = ThreadGate()
        defer { storage.open() }
        let host = try await SampleHost(deletionGate: storage)
        defer { host.tearDown() }
        let recorder = VoiceSampleRecorder(appState: host.appState)
        recorder.start()
        try #require(await pollUntil { recorder.isRecording })
        await recorder.stop()
        if dismissedFirst { recorder.dismiss() }

        #expect(await host.quit(voiceSampleDeadline: .milliseconds(50)))

        #expect(await pollUntil { storage.isReached })
        #expect(host.filesOnDisk == 1)
        storage.open()
        #expect(await pollUntil { host.filesOnDisk == 0 })
    }

    @Test(
        "a sample left behind by quit is removed by the launch sweep once stale, and nothing else is",
        .timeLimit(.minutes(1)))
    func leftoverSampleIsSwept() async throws {
        let storage = ThreadGate()
        defer { storage.open() }
        let host = try await SampleHost(deletionGate: storage)
        defer { host.tearDown() }
        let folder = host.selectRecordingsFolder()
        let dictation = try await host.handOffDictation()
        dictation.complete("kept")
        try #require(await pollUntil { host.history.count == 1 && host.appState.status == .idle })
        let chosen = folder.appending(path: "interview.m4a")
        try Data([0x01]).write(to: chosen)
        let lookalikes = ["interview", "take-\(UUID().uuidString)"].map {
            folder.appending(path: "\($0)-inprogress.m4a")
        }
        for lookalike in lookalikes { try Data([0x01]).write(to: lookalike) }
        let project = folder.appending(path: "\(UUID().uuidString)-inprogress.m4a")
        let nested = project.appending(path: "notes.txt")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try Data([0x01]).write(to: nested)
        let link = folder.appending(path: "\(UUID().uuidString)-inprogress.m4a")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: chosen)
        let recorder = VoiceSampleRecorder(appState: host.appState)
        recorder.start()
        try #require(await pollUntil { recorder.isRecording })
        await recorder.stop()
        let leftover = try #require(recorder.sample?.url)
        #expect(await host.quit(voiceSampleDeadline: .milliseconds(50)))

        AppDelegate.removeInProgressRecordings(in: folder, modifiedBefore: Date().addingTimeInterval(-3600))
        #expect(FileManager.default.fileExists(atPath: leftover.path))
        AppDelegate.removeInProgressRecordings(in: folder, modifiedBefore: Date().addingTimeInterval(3600))

        #expect(FileManager.default.fileExists(atPath: leftover.path) == false)
        #expect(FileManager.default.fileExists(atPath: host.history[0].fileURL.path))
        for kept in lookalikes + [chosen, nested] {
            #expect(FileManager.default.fileExists(atPath: kept.path), "\(kept.lastPathComponent) was removed")
        }
        #expect(throws: Never.self) { try FileManager.default.destinationOfSymbolicLink(atPath: link.path) }
        #expect(host.history.count == 1)
    }

    @Test(
        "after quit a save that ends is removed while another save hangs, and no new save starts",
        .timeLimit(.minutes(1)))
    func saveEndingAfterQuit() async throws {
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let files = VoiceSampleFiles()
        let hung = SettlementLatch()
        let slow = SettlementLatch()
        defer {
            hung.settle()
            slow.settle()
        }
        let hungURL = fixture.directory.appending(path: "hung.m4a")
        let slowURL = fixture.directory.appending(path: "slow.m4a")
        let refusedURL = fixture.directory.appending(path: "refused.m4a")
        func save(to url: URL, until gate: SettlementLatch) async -> Task<Void, any Error> {
            let started = SettlementLatch()
            let saving = Task { @MainActor in
                started.settle()
                try await files.write([], to: url) { _, url in
                    await gate.wait()
                    try Data([0x01]).write(to: url)
                }
            }
            await started.wait()
            return saving
        }
        let hungSave = await save(to: hungURL, until: hung)
        let slowSave = await save(to: slowURL, until: slow)

        let discarded = await AppDelegate.bounded(.milliseconds(50), step: "test-samples") {
            await files.discardAll()
        }
        #expect(discarded == false)
        slow.settle()
        try await slowSave.value

        #expect(await pollUntil { FileManager.default.fileExists(atPath: slowURL.path) == false })
        await #expect(throws: CancellationError.self) {
            try await files.write([], to: refusedURL) { _, url in try Data([0x01]).write(to: url) }
        }
        #expect(FileManager.default.fileExists(atPath: refusedURL.path) == false)
        hung.settle()
        try await hungSave.value
        #expect(await pollUntil { FileManager.default.fileExists(atPath: hungURL.path) == false })
    }
}

private final class ThreadGate: Sendable {
    private let opened = DispatchSemaphore(value: 0)
    private let reached = Mutex(false)

    var isReached: Bool { reached.withLock { $0 } }

    func hold() {
        reached.withLock { $0 = true }
        if opened.wait(timeout: .now() + .seconds(10)) == .success { opened.signal() }
    }

    func open() {
        opened.signal()
    }
}

enum CapturePoint: CaseIterable {
    case beforeOpening, openingSession, startingTurn, recording, stopping, saving
}

enum LossSource: CaseIterable {
    case engine, captureDevices
}

enum AbandonedOpening: CaseIterable {
    case cancelled, failed
}

@MainActor
private final class SampleHost {
    let router = DictationRouter()
    private(set) var appState: AppState!
    private(set) var sessions: [SampleSession] = []
    private(set) var savedURLs: [URL] = []
    let voiceMonitor = QuietVoiceMonitor()
    var boundMicrophone: AudioDevice?
    private var reportedLosses = 0
    private let captureDevices = NotificationCenter()
    private lazy var deviceObserver = CaptureDeviceObserver(
        center: captureDevices, owner: appState.captureOwner, deviceUID: { $0.object as? String },
        onLoss: { [unowned self] in
            appState.handleDeviceLoss($0)
            reportedLosses += 1
        }, onConnect: {})
    private var gates: [CapturePoint: SettlementLatch] = [:]
    private let isolated = IsolatedStore()
    private let settings = SettingsScratch()

    var directory: URL { isolated.directory }
    var history: [RecordingEntry] { isolated.store.recordings }
    var filesOnDisk: Int { savedURLs.count { FileManager.default.fileExists(atPath: $0.path) } }

    init(listening: Bool = false, deletionGate: ThreadGate? = nil) async throws {
        settings.useStubTranscriptionProvider()
        settings.set(false, for: SettingsKeys.copyToClipboard)
        settings.set(false, for: SettingsKeys.pasteAtCursor)
        settings.set((listening ? HotkeyMode.voiceActivated : .toggle).rawValue, for: SettingsKeys.hotkeyMode)
        appState = AppState(
            makeDictationSession: { [unowned self] config in await open(config) },
            makeVoiceMonitor: { [voiceMonitor] in voiceMonitor },
            writeTakeAudio: { [unowned self] _, url in try await save(to: url) },
            playSystemSound: { _ in }, captureDeliveryOrigin: { nil },
            dictationRouter: router, store: isolated.store,
            speech: SpeechCoordinator(audioOutput: TestAudioOutput()),
            voiceSampleFiles: VoiceSampleFiles(remove: { url in
                deletionGate?.hold()
                try FileManager.default.removeItem(at: url)
            }))
        router.claim(clientLabel: "voice sample host", leaseSeconds: DictationRouter.leaseDefaultSeconds)
        await isolated.store.whenLoaded()
        guard listening else { return }
        appState.toggleListening()
        try #require(await pollUntil { self.appState.isListening })
    }

    func hold(_ point: CapturePoint, until gate: SettlementLatch) {
        gates[point] = gate
    }

    func reach(_ point: CapturePoint, with recorder: VoiceSampleRecorder) async throws {
        switch point {
        case .beforeOpening:
            return
        case .openingSession:
            try #require(await pollUntil { self.sessions.count == 1 })
        case .startingTurn:
            try #require(await pollUntil { self.sessions.first?.commands.isEmpty == false })
        case .recording:
            try #require(await pollUntil { recorder.isRecording })
        case .stopping, .saving:
            try #require(await pollUntil { recorder.isRecording })
            Task { await recorder.stop() }
            try #require(
                await pollUntil {
                    point == .saving
                        ? self.savedURLs.count == 1 : self.sessions.first?.commands.contains(.stopTurn) == true
                })
        }
    }

    func handOffDictation() async throws -> SampleSession {
        let take = try #require(appState.startRecording())
        try #require(await pollUntil { self.appState.microphoneState == .ready })
        #expect(appState.stopTake(take))
        try #require(await pollUntil { self.appState.captureState == .idle })
        return try #require(sessions.last)
    }

    func startOpening(until gate: SettlementLatch) async throws -> UUID {
        hold(.startingTurn, until: gate)
        let take = try #require(appState.startRecording())
        try #require(await pollUntil { self.sessions.first?.commands.isEmpty == false })
        return take
    }

    func lose(_ microphone: AudioDevice, through source: LossSource) async {
        switch source {
        case .engine:
            sessions.last?.loseMicrophone(microphone)
        case .captureDevices:
            withExtendedLifetime(deviceObserver) {
                captureDevices.post(name: AVCaptureDevice.wasDisconnectedNotification, object: microphone.id)
            }
            let expected = reportedLosses + 1
            #expect(await pollUntil { self.reportedLosses == expected })
        }
    }

    func selectSharedMicrophone() {
        settings.set(SampleSession.microphone.id, for: SettingsKeys.inputDeviceID)
    }

    func selectGroq() {
        settings.set(STTProviderKind.groq.rawValue, for: SettingsKeys.sttProvider)
        settings.set(TranscriptionCatalog.defaultModel(for: .groq), for: SettingsKeys.sttModel)
    }

    func selectRecordingsFolder() -> URL {
        let folder = directory.appending(path: "Recordings")
        settings.set(folder.path, for: SettingsKeys.recordingsPath)
        return folder
    }

    func holdToRecordKey() -> HotkeyController {
        HotkeyController(
            modeProvider: { .hold }, isRecording: { [unowned self] in appState.captureState == .recording },
            onStart: { [unowned self] in appState.startRecording() },
            onStop: { [unowned self] in appState.beginDeliveryForTesting() },
            onReleaseHold: { [unowned self] in appState.releaseHold(of: $0) },
            onToggleListening: {}, onCancel: {}, onTogglePause: {}, onOpenMainWindow: {},
            registersShortcuts: false)
    }

    func quit(
        textModelDeadline: Duration = AppDelegate.textModelQuitDeadline,
        voiceSampleDeadline: Duration = AppDelegate.voiceSampleQuitDeadline,
        unload: @escaping @MainActor () async -> Void = {}
    ) async -> Bool {
        await AppDelegate.prepareToQuit(
            appState: appState, textModelDeadline: textModelDeadline, voiceSampleDeadline: voiceSampleDeadline,
            reopenTextModel: {}, unloadTextModel: unload)
    }

    func tearDown() {
        appState.stopListening()
        router.release(reason: .released)
        settings.restore()
        isolated.removeFiles()
        for url in savedURLs { try? FileManager.default.removeItem(at: url) }
    }

    private func open(_ config: DictationConfig) async -> SampleSession {
        let session = SampleSession(
            config: config, boundUID: boundMicrophone?.id, startGate: gates.removeValue(forKey: .startingTurn),
            stopGate: gates.removeValue(forKey: .stopping))
        sessions.append(session)
        await gates.removeValue(forKey: .openingSession)?.wait()
        return session
    }

    private func save(to url: URL) async throws {
        savedURLs.append(url)
        await gates.removeValue(forKey: .saving)?.wait()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([0x01]).write(to: url)
    }
}

@MainActor
private final class SampleSession: DictationSessionProtocol {
    static let microphone = AudioDevice(id: "shared-microphone", name: "Shared Microphone")

    let events: AsyncStream<EngineEvent>
    private(set) var commands: [EngineCommand] = []
    private(set) var isShutDown = false
    private let continuation: AsyncStream<EngineEvent>.Continuation
    let config: DictationConfig
    let key = STTEngineFactory.takeKey?.value
    private let boundUID: String?
    private let startGate: SettlementLatch?
    private let stopGate: SettlementLatch?
    var shutdownGate: SettlementLatch?

    var cancellations: Int { commands.count { $0 == .cancelTurn(reason: .user) } }
    var stops: Int { commands.count { $0 == .stopTurn } }

    init(config: DictationConfig, boundUID: String?, startGate: SettlementLatch?, stopGate: SettlementLatch?) {
        let (events, continuation) = AsyncStream<EngineEvent>.makeStream()
        self.events = events
        self.continuation = continuation
        self.config = config
        self.boundUID = boundUID
        self.startGate = startGate
        self.stopGate = stopGate
    }

    func boundInputDeviceUID() async -> String? { boundUID }

    func send(_ command: EngineCommand) async {
        commands.append(command)
        switch command {
        case .startTurn:
            await startGate?.wait()
            continuation.yield(.turnStarted(turn: 1, origin: .human))
        case .stopTurn where config.intent.transcribes:
            continuation.yield(.sessionState(.transcribing))
        case .stopTurn:
            await stopGate?.wait()
            complete("")
        case .cancelTurn(let reason):
            continuation.yield(.turnCancelled(turn: 1, reason: reason, verdict: nil))
        default:
            break
        }
    }

    func complete(_ text: String) {
        continuation.yield(
            .turnCompleted(turn: 1, transcript: STTResult(text: text, state: .final), timing: TurnTiming()))
    }

    func fail() {
        continuation.yield(
            .turnFailed(
                turn: 1,
                failure: EngineFailure(
                    module: .audioInput, kind: .recoverable, code: "input-stopped", message: "The input stopped."),
                timing: TurnTiming()))
    }

    func loseMicrophone(_ microphone: AudioDevice = SampleSession.microphone) {
        continuation.yield(.inputDeviceEvent(.deviceLost(microphone)))
    }

    func takeAudio(for turn: TurnID) async -> [Float]? { Array(repeating: 0.25, count: 32_000) }

    func shutdown() async {
        isShutDown = true
        await shutdownGate?.wait()
        continuation.finish()
    }
}

@MainActor
private final class QuietVoiceMonitor: VoiceMonitor {
    let currentLevelDB = AudioLevelMath.unmeteredPeakLevel
    var onUnavailable: (@MainActor ((any Error)?) -> Void)?
    private var onSpeechStart: (() -> StartSpokenTake)?

    func hearSpeech() { onSpeechStart?()(nil) }

    func start(
        deviceID: String?, modelID: String?, isReady: @escaping () -> Bool,
        onSpeechStart: @escaping () -> StartSpokenTake, onSpeechEnd: @escaping () -> Void
    ) async throws { self.onSpeechStart = onSpeechStart }
    func finishUtteranceIfSpeaking() {}
    func holdUtterance() {}
    func continueUtterance() {}
    func dropHeldUtterance() {}
    func stop() {}
    func waitUntilClosed() async {}
}

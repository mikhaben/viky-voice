import Testing
import VikyEngineCore

@testable import VikyVoice

@Suite("AppState presentation state resolution")
struct AppStatePresentationStateTests {
    @MainActor
    @Test("recording status wins over pause, listening, mic failure, and the stall flag")
    func recordingTakesPriority() {
        #expect(
            AppState.resolvePresentationState(
                status: .recording, isPaused: true, isListening: true,
                microphoneState: .unavailable("gone"), processingStalled: true) == .recording)
        #expect(
            AppState.resolvePresentationState(
                status: .recording, isPaused: false, isListening: false,
                microphoneState: .ready, processingStalled: false) == .recording)
    }

    @MainActor
    @Test("transcribing, transforming, and delivering all read as processing (or its stalled variant)")
    func processingStatuses() {
        let busyStatuses: [AppState.Status] = [.transcribing, .transforming, .delivering]
        for status in busyStatuses {
            #expect(
                AppState.resolvePresentationState(
                    status: status, isPaused: false, isListening: false,
                    microphoneState: .ready, processingStalled: false) == .processing)
            #expect(
                AppState.resolvePresentationState(
                    status: status, isPaused: false, isListening: false,
                    microphoneState: .ready, processingStalled: true) == .processingStalled)
        }
    }

    @MainActor
    @Test("a busy pipeline stays visibly busy even if paused mid-flight")
    func processingOutranksPause() {
        let busyStatuses: [AppState.Status] = [.transcribing, .transforming, .delivering]
        for status in busyStatuses {
            #expect(
                AppState.resolvePresentationState(
                    status: status, isPaused: true, isListening: false,
                    microphoneState: .ready, processingStalled: false) == .processing)
        }
    }

    @MainActor
    @Test("pause outranks microphone acquisition, microphone failure, and listening")
    func pauseOutranksMicrophoneState() {
        #expect(
            AppState.resolvePresentationState(
                status: .idle, isPaused: true, isListening: false,
                microphoneState: .starting, processingStalled: false) == .paused)
        #expect(
            AppState.resolvePresentationState(
                status: .idle, isPaused: true, isListening: false,
                microphoneState: .unavailable("gone"), processingStalled: false) == .paused)
        #expect(
            AppState.resolvePresentationState(
                status: .idle, isPaused: true, isListening: true,
                microphoneState: .ready, processingStalled: false) == .paused)
    }

    @MainActor
    @Test("with nothing else in flight, microphone state and listening resolve directly")
    func idleMicrophoneStates() {
        #expect(
            AppState.resolvePresentationState(
                status: .idle, isPaused: false, isListening: false,
                microphoneState: .starting, processingStalled: false) == .starting)
        #expect(
            AppState.resolvePresentationState(
                status: .idle, isPaused: false, isListening: false,
                microphoneState: .unavailable("disconnected"), processingStalled: false) == .microphoneUnavailable)
        #expect(
            AppState.resolvePresentationState(
                status: .idle, isPaused: false, isListening: true,
                microphoneState: .ready, processingStalled: false) == .listening)
        #expect(
            AppState.resolvePresentationState(
                status: .idle, isPaused: false, isListening: false,
                microphoneState: .ready, processingStalled: false) == .idle)
    }
}

@Suite("AppState derived status")
struct AppStateDerivedStatusTests {
    @MainActor
    @Test("a live recording outranks any processing jobs")
    func recordingOutranksProcessing() {
        #expect(AppState.resolveStatus(capturing: true, oldestPhase: nil) == .recording)
        #expect(AppState.resolveStatus(capturing: true, oldestPhase: .transcribing) == .recording)
        #expect(AppState.resolveStatus(capturing: true, oldestPhase: .transforming) == .recording)
        #expect(AppState.resolveStatus(capturing: true, oldestPhase: .delivering) == .recording)
    }

    @MainActor
    @Test("with capture idle, the oldest in-flight job's phase is the status")
    func oldestJobPhaseWins() {
        #expect(AppState.resolveStatus(capturing: false, oldestPhase: .transcribing) == .transcribing)
        #expect(AppState.resolveStatus(capturing: false, oldestPhase: .transforming) == .transforming)
        #expect(AppState.resolveStatus(capturing: false, oldestPhase: .delivering) == .delivering)
    }

    @MainActor
    @Test("idle when neither capturing nor processing")
    func idleWhenEmpty() {
        #expect(AppState.resolveStatus(capturing: false, oldestPhase: nil) == .idle)
    }
}

@Suite("AppState capture ownership after stop-finalize")
struct AppStateCaptureOwnershipTests {
    @MainActor
    @Test("a take still owns capture only when its generation and capture flag hold")
    func stillOwnsWhenBothHold() {
        #expect(AppState.stillOwnsCapture(entryGeneration: 3, currentGeneration: 3, capturing: true))
        #expect(AppState.stillOwnsCapture(entryGeneration: 2, currentGeneration: 3, capturing: true) == false)
        #expect(AppState.stillOwnsCapture(entryGeneration: 2, currentGeneration: 2, capturing: false) == false)
    }

    @MainActor
    @Test("a cancel during stop-finalize marks the owning job (persists), not discards")
    func cancelDuringFinalizeMarksJob() {
        // The data-loss bug this pins: a cancel arriving while the recorder is mid-`stop()` finalizing —
        // a job owns the still-`.recording` capture — must mark THAT job cancelled so its finalized audio
        // persists with the cancelled wording, not free capture and let it be deleted as superseded.
        #expect(AppState.captureCancelAction(capturing: true, hasCapturingJob: true) == .cancelCapturingJob)
        // A genuine pre-hand-off recording (no job yet) is still discarded, exactly as before.
        #expect(AppState.captureCancelAction(capturing: true, hasCapturingJob: false) == .discardLiveTake)
    }

    @MainActor
    @Test("with capture idle a cancel targets the newest processing job")
    func cancelWhenIdleTargetsNewestJob() {
        #expect(AppState.captureCancelAction(capturing: false, hasCapturingJob: false) == .cancelNewestJob)
        // `hasCapturingJob` is only meaningful while capturing; idle always routes to the newest job.
        #expect(AppState.captureCancelAction(capturing: false, hasCapturingJob: true) == .cancelNewestJob)
    }

    @MainActor
    @Test("quit-salvage claims the live recording only when no job is already finalizing it")
    func salvageSkipsWhenJobFinalizing() {
        // Finalizing take (a job owns capture): salvage must no-op and let the job persist under the
        // settle deadline — racing its `capture teardown` gets nil and deletes the finalized file.
        #expect(AppState.shouldSalvageLiveRecording(capturing: true, hasCapturingJob: true) == false)
        // Genuine pre-hand-off recording: salvage claims and finalizes it.
        #expect(AppState.shouldSalvageLiveRecording(capturing: true, hasCapturingJob: false))
        // Nothing recording: nothing to salvage.
        #expect(AppState.shouldSalvageLiveRecording(capturing: false, hasCapturingJob: false) == false)
        #expect(AppState.shouldSalvageLiveRecording(capturing: false, hasCapturingJob: true) == false)
    }

    @MainActor
    @Test("beginDelivery may hand off only while capturing with no job already finalizing")
    func canBeginDeliveryTruthTable() {
        // The regression this pins: a second stop event inside the stop-finalize window (a job already
        // owns capture) must be rejected, not spawn a duplicate job that deletes the first take's
        // finalized audio as superseded. Only the "capturing, no capturing job" corner may hand off.
        #expect(AppState.canBeginDelivery(capturing: true, hasCapturingJob: false))
        #expect(AppState.canBeginDelivery(capturing: true, hasCapturingJob: true) == false)
        #expect(AppState.canBeginDelivery(capturing: false, hasCapturingJob: false) == false)
        #expect(AppState.canBeginDelivery(capturing: false, hasCapturingJob: true) == false)
    }

    @MainActor
    @Test("engine and AVCapture disconnect notifications share one hand-off")
    func deviceDisconnectDeduplicationGuard() {
        #expect(
            AppState.shouldHandleDeviceDisconnect(
                capturing: true, hasCapturingJob: false, deviceMatches: true))
        #expect(
            AppState.shouldHandleDeviceDisconnect(
                capturing: true, hasCapturingJob: true, deviceMatches: true) == false)
        #expect(
            AppState.shouldHandleDeviceDisconnect(
                capturing: true, hasCapturingJob: false, deviceMatches: false) == false)
    }

    /// The pre-bind window: a mic unplugged between `turn.start` and `turn.started` used to leave
    /// `liveTake.deviceUID` nil, so `deviceMatches` was false and the disconnect was dropped.
    /// Seeding the UID from the pinned selection makes the match available immediately.
    @MainActor
    @Test("a pinned device is matchable before the engine reports what it bound")
    func pinnedDeviceUIDIsSeededAtConstruction() {
        #expect(
            LiveTake.seededDeviceUID(for: .device(uid: "AppleUSBAudioEngine:Shure", modelID: "MV7"))
                == "AppleUSBAudioEngine:Shure")
        #expect(LiveTake.seededDeviceUID(for: .device(uid: "uid-only", modelID: nil)) == "uid-only")
        // Only the engine knows what the system default resolved to — no seed to guess.
        #expect(LiveTake.seededDeviceUID(for: .systemDefault) == nil)

        #expect(
            AppState.shouldHandleDeviceDisconnect(
                capturing: true, hasCapturingJob: false,
                deviceMatches: LiveTake.seededDeviceUID(
                    for: .device(uid: "shure", modelID: nil)) == "shure"))
    }
}

@Suite("AppState cancelled-take history wording")
struct AppStateCancelledMessageTests {
    @MainActor
    @Test("a cancel while the connection is stalled records the stalled wording for every phase")
    func stalledWinsOverPhase() {
        // The dead-wording bug this pins: `clearStall` reset `job.stalled` before the message was chosen,
        // so the stalled wording was unreachable. Cancelling a visibly-stalled upload must record it.
        for phase in [TakeJob.Phase.transcribing, .transforming, .delivering] {
            #expect(
                AppState.cancelledMessage(stalled: true, phase: phase)
                    == "Cancelled while the connection was stalled — audio saved")
        }
    }

    @MainActor
    @Test("an un-stalled cancel names the phase it landed in")
    func phaseWordingWhenNotStalled() {
        #expect(
            AppState.cancelledMessage(stalled: false, phase: .transcribing)
                == "Cancelled during transcription — audio saved")
        #expect(
            AppState.cancelledMessage(stalled: false, phase: .transforming)
                == "Cancelled during transformation")
        // `.delivering` isn't cancellable (the paste is committed); it maps to the transcription wording.
        #expect(
            AppState.cancelledMessage(stalled: false, phase: .delivering)
                == "Cancelled during transcription — audio saved")
    }
}

/// The app used to hand-code one exception (Mistral × Ukrainian) where the engine publishes a
/// per-provider `STTLanguageSupport`. These pin the app's answer to the engine's own set, so a
/// provider whose coverage changes upstream can never leave the pane, the MCP echo, and the wire
/// disagreeing again.
@Suite("STT effective language code")
struct STTEffectiveLanguageCodeTests {
    /// The model whose engine decides coverage for a provider, matching what the pipeline would
    /// actually run.
    private func defaultModel(for provider: STTProviderKind) -> String? {
        provider == .local ? LocalModelStore.defaultModelID : nil
    }

    @Test("every provider × hint answers exactly what the engine's own language set resolves to")
    func everyPairMatchesTheEngine() {
        for provider in STTProviderKind.allCases {
            for hint in LanguageHint.allCases {
                let model = defaultModel(for: provider)
                let support = STTEngineFactory.languageSupport(provider: provider, model: model)
                #expect(
                    provider.effectiveLanguageCode(for: hint, model: model)
                        == support.resolve(hint.iso639Code),
                    "\(provider) × \(hint) disagrees with the engine")
            }
        }
    }

    @Test("Voxtral drops every hint outside its thirteen, not just Ukrainian")
    func voxtralDropsEveryUncoveredHint() {
        for hint in [LanguageHint.uk, .pl, .sv, .tr] {
            #expect(
                STTProviderKind.mistral.effectiveLanguageCode(for: hint) == nil,
                "Voxtral has no \(hint.rawValue) code")
        }
    }

    @Test("Mistral passes through the ISO code for a language Voxtral does cover")
    func mistralCoveredLanguagesPassThrough() {
        #expect(STTProviderKind.mistral.effectiveLanguageCode(for: .en) == "en")
        #expect(STTProviderKind.mistral.effectiveLanguageCode(for: .ru) == "ru")
        #expect(STTProviderKind.mistral.effectiveLanguageCode(for: .nl) == "nl")
        #expect(STTProviderKind.mistral.effectiveLanguageCode(for: .ja) == "ja")
    }

    @Test("the local Parakeet default drops the languages it has no token filter for")
    func parakeetDropsUncoveredHints() {
        let parakeet = LocalModelStore.defaultModelID
        for hint in [LanguageHint.tr, .ar, .hi, .zh, .ja, .ko] {
            #expect(
                STTProviderKind.local.effectiveLanguageCode(for: hint, model: parakeet) == nil,
                "Parakeet has no \(hint.rawValue)")
        }
        for hint in [LanguageHint.uk, .ru, .pl] {
            #expect(
                STTProviderKind.local.effectiveLanguageCode(for: hint, model: parakeet)
                    == hint.rawValue)
        }
    }

    @Test("providers whose engines accept any code pass Ukrainian straight through")
    func openCoverageProvidersPassUkrainian() {
        #expect(STTProviderKind.groq.effectiveLanguageCode(for: .uk) == "uk")
        #expect(STTProviderKind.openai.effectiveLanguageCode(for: .uk) == "uk")
        #expect(STTProviderKind.elevenLabs.effectiveLanguageCode(for: .uk) == "uk")
        #expect(STTProviderKind.xai.effectiveLanguageCode(for: .uk) == "uk")
        #expect(STTProviderKind.custom.effectiveLanguageCode(for: .uk) == "uk")
        // An unknown local id is a custom WhisperKit variant, which accepts any code.
        #expect(STTProviderKind.local.effectiveLanguageCode(for: .uk, model: "who/knows") == "uk")
    }

    @Test("auto never resolves to a language code, regardless of provider")
    func autoAlwaysNil() {
        for provider in STTProviderKind.allCases {
            #expect(provider.effectiveLanguageCode(for: .auto) == nil)
        }
    }

    @Test("a dropped hint is reported once, in the words the pane and the MCP echo share")
    func droppedNoteNamesTheLanguage() throws {
        let note = try #require(STTProviderKind.mistral.droppedLanguageNote(for: .pl))
        #expect(note.contains("Polish"))
        #expect(note.contains("auto-detect"))
        // Honored hints and auto say nothing at all.
        #expect(STTProviderKind.mistral.droppedLanguageNote(for: .ru) == nil)
        #expect(STTProviderKind.mistral.droppedLanguageNote(for: .auto) == nil)
        #expect(STTProviderKind.groq.droppedLanguageNote(for: .uk) == nil)
    }

    @Test("Cohere's note says English, not auto-detect — it has no detection at all")
    func cohereNoteSaysEnglish() throws {
        let cohere = try #require(
            LocalModelStore.models.first { LocalModelStore.engine(for: $0.id) == .cohere }
        ).id
        let note = try #require(
            STTProviderKind.local.droppedLanguageNote(for: .uk, model: cohere))
        #expect(note.contains("English"))
        #expect(!note.contains("auto-detect"))
    }
}

/// The prewarm gate. A boolean "already warming" latch swallowed a model switch made while the
/// first model was still loading, and nothing re-armed afterwards — so the take that switch was
/// made for paid the full cold load.
@Suite("Local model prewarm gate")
struct PrewarmGateTests {
    @MainActor
    @Test("a switch to a different model re-arms while the previous one is still warming")
    func differentModelReArms() {
        #expect(
            AppState.shouldPrewarm(
                provider: .local, model: "B", downloaded: true, warmingModelID: "A"))
    }

    @MainActor
    @Test("a warm already in flight for that same model is not started twice")
    func sameModelIsSkipped() {
        let result = AppState.shouldPrewarm(
            provider: .local, model: "A",
            downloaded: {
                Issue.record("An in-flight warm already checked model presence")
                return true
            }(),
            warmingModelID: "A")
        #expect(result == false)
    }

    @MainActor
    @Test("nothing warms for a cloud provider or a model that isn't downloaded")
    func cloudAndUndownloadedAreNoOps() {
        let result = AppState.shouldPrewarm(
            provider: .openai, model: "A",
            downloaded: {
                Issue.record("Cloud transcription should skip local file checks")
                return true
            }(),
            warmingModelID: nil)
        #expect(result == false)
        #expect(
            !AppState.shouldPrewarm(
                provider: .local, model: "A", downloaded: false, warmingModelID: nil))
        // The ordinary case: local, downloaded, nothing in flight.
        #expect(
            AppState.shouldPrewarm(
                provider: .local, model: "A", downloaded: true, warmingModelID: nil))
    }
}

@Suite("STT model preflight configuration")
struct STTModelConfiguredTests {
    @MainActor
    @Test("a catalog provider accepts a model in its list and rejects a stale one")
    func catalogProviderChecksMembership() throws {
        let listed = try #require(TranscriptionCatalog.models(for: .groq).first).id
        #expect(AppState.sttModelConfigured(provider: .groq, model: listed, customModelID: ""))
        // A stale id (an app update dropped the model the user had picked) must fail preflight, not
        // record a full take that then 4xxes.
        #expect(
            AppState.sttModelConfigured(provider: .groq, model: "whisper-removed-by-an-update", customModelID: "")
                == false)
    }

    @MainActor
    @Test("custom requires a non-empty, whitespace-trimmed model id")
    func customNeedsModelID() {
        #expect(AppState.sttModelConfigured(provider: .custom, model: "", customModelID: "my-model"))
        #expect(AppState.sttModelConfigured(provider: .custom, model: "", customModelID: "") == false)
        #expect(AppState.sttModelConfigured(provider: .custom, model: "", customModelID: "  \n ") == false)
    }

    @MainActor
    @Test("OpenRouter accepts any model id while local selections use the model catalog")
    func escapeHatchProvidersAcceptAnything() {
        // OpenRouter's routed roster drifts, so any id is a deliberate custom entry, not a stale one.
        #expect(AppState.sttModelConfigured(provider: .openRouter, model: "any/unlisted-id", customModelID: ""))
        #expect(AppState.sttModelConfigured(provider: .local, model: "any-local-variant", customModelID: "") == false)
    }
}

@Suite("Delivery mode mapping")
struct DeliveryModeTests {
    @MainActor
    @Test("each mode round-trips through its stored boolean triple")
    func roundTrip() {
        for mode in DeliveryMode.allCases {
            let stored = mode.storage
            #expect(
                DeliveryMode.resolve(
                    copy: stored.copy, paste: stored.paste, restore: stored.restore) == mode)
        }
    }

    @MainActor
    @Test("legacy boolean combinations resolve to the mode matching their Paster behavior")
    func legacyCombinations() {
        // No paste → copy-only, regardless of the other flags.
        #expect(DeliveryMode.resolve(copy: true, paste: false, restore: true) == .copyOnly)
        #expect(DeliveryMode.resolve(copy: false, paste: false, restore: false) == .copyOnly)
        // Paste with copy on: restore was silently ignored (willRestore = restore && !copy).
        #expect(DeliveryMode.resolve(copy: true, paste: true, restore: true) == .pasteKeep)
        // Paste with restore off kept the transcript on the clipboard too.
        #expect(DeliveryMode.resolve(copy: false, paste: true, restore: false) == .pasteKeep)
        // The only combination that actually restored.
        #expect(DeliveryMode.resolve(copy: false, paste: true, restore: true) == .pasteRestore)
    }
}

@Suite("AppState discarded-take diagnostics")
struct AppStateDiscardLogTests {
    /// The line that was missing while a silent capture graph discarded every take: the engine's
    /// verdict carries the numbers, and `processTake` used to match only the case name.
    @MainActor
    @Test("a silence-gate discard logs the measured peak and the floor it missed")
    func tooQuietLine() {
        #expect(
            AppState.discardLogLine(for: .tooQuiet(peakDBFS: -140.0, floorDBFS: -45.0))
                == "take.discarded reason=tooQuiet peakDBFS=-140.0 floorDBFS=-45.0")
    }

    @MainActor
    @Test("a length-gate discard logs the duration and the minimum")
    func tooShortLine() {
        #expect(
            AppState.discardLogLine(for: .tooShort(seconds: 0.12, minimum: 0.3))
                == "take.discarded reason=tooShort seconds=0.12 minimum=0.3")
    }

    /// A user cancel carries no verdict and logs its own reason through `take.cancel` — this path
    /// must stay quiet rather than claim a policy discard.
    @MainActor
    @Test("a discard with no policy verdict logs nothing here")
    func noVerdictLogsNothing() {
        #expect(AppState.discardLogLine(for: nil) == nil)
    }
}

@Suite("AppState unpause listening resume")
struct AppStateUnpauseResumeTests {
    /// Pause in Voice Activated mode, switch to toggle while paused, unpause: the resume intent from
    /// the pause must not arm the microphone monitor in a mode that has no way to disarm it.
    @MainActor
    @Test("unpause resumes listening only in Voice Activated mode")
    func resumeOnlyInVoiceActivatedMode() {
        #expect(AppState.shouldResumeListening(resumeFlag: true, mode: .voiceActivated))
        #expect(AppState.shouldResumeListening(resumeFlag: true, mode: .toggle) == false)
        #expect(AppState.shouldResumeListening(resumeFlag: true, mode: .hold) == false)
        #expect(AppState.shouldResumeListening(resumeFlag: false, mode: .voiceActivated) == false)
    }
}

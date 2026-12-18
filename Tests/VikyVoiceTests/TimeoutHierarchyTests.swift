import Foundation
import Testing
import VikyEngineAppleSTT
import VikyEngineAppleSupport
import VikyEngineCore

@testable import VikyVoice

/// No layer may time out a take that is still legitimately working: the engine's STT watchdog has to
/// outlast the worst case of the HTTP deadlines and part retries under it, and the app's terminal
/// wait has to outlast the watchdog. Both are recomputed from the engine's published constants, so
/// lengthening a part, a deadline, or the retry budget without the watchdog turns this red.
@Suite("Timeout hierarchy", .serialized, IsolatedSettings())
@MainActor
struct TimeoutHierarchyTests {
    /// The watchdog policy the app actually configures for a cloud take.
    private func cloudPolicy() -> SessionPolicy {
        let settings = SettingsScratch()
        defer { settings.restore() }
        settings.useStubTranscriptionProvider()
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        return AppState(store: fixture.store).dictationConfigForTesting().policy
    }

    private func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    @Test("the STT watchdog outlasts the worst case of every take up to twelve parts")
    func watchdogCoversWorstCase() {
        let policy = cloudPolicy()
        /// Encoding a part before its upload — the derivation's ~10 s allowance.
        let encodeSeconds = 10.0
        let retryWaits = Double(2) * STTSegmentedRun.maxRetryAfterSeconds
        let partLengths = [STTSegmentation.defaultSegmentSeconds, STTSegmentation.longestSegmentSeconds]
        // 32 kbit/s AAC (compressed uploads) and 16-bit 16 kHz mono WAV (compression off).
        let byteRates = [4_000.0, 32_000.0]
        for partLength in partLengths {
            for byteRate in byteRates {
                // Every whole second of audio up to twelve parts, so both ends of each part count
                // are covered: the watchdog is smallest just past a part boundary.
                for audio in stride(from: 1.0, through: 12 * partLength, by: 1) {
                    let parts = Int((audio / partLength).rounded(.up))
                    let worst: Double
                    if parts == 1 {
                        worst = 2 * seconds(STTHTTP.timeout(forUploadBytes: Int(audio * byteRate)))
                    } else {
                        let waves = Double(
                            (parts + STTSegmentedRun.maxConcurrentSegments - 1)
                                / STTSegmentedRun.maxConcurrentSegments)
                        let part =
                            2 * seconds(STTHTTP.timeout(forUploadBytes: Int(partLength * byteRate)))
                            + retryWaits + encodeSeconds
                        worst = waves * part
                    }
                    let watchdog = policy.sttTimeoutSeconds(forAudioSeconds: audio)
                    guard watchdog >= worst else {
                        Issue.record(
                            "watchdog \(watchdog) s < worst case \(worst) s for \(audio) s of audio (\(parts) parts of \(partLength) s at \(byteRate) B/s)"
                        )
                        return
                    }
                }
            }
        }
    }

    @Test("a long cloud take's terminal deadline grows with it; a short one keeps 360 s")
    func terminalDeadlineScales() {
        let settings = SettingsScratch()
        defer { settings.restore() }
        settings.useStubTranscriptionProvider()
        let fixture = IsolatedStore()
        defer { fixture.removeFiles() }
        let config = AppState(store: fixture.store).dictationConfigForTesting()

        #expect(config.policy.sttTimeoutAudioSpanSeconds == AppState.sttTimeoutAudioSpan)
        #expect(AppState.terminalDeadline(for: config, audioSeconds: 3_000) == .seconds(3_330))
        #expect(AppState.terminalDeadline(for: config, audioSeconds: 20) == .seconds(360))
    }

    /// Built directly rather than by switching the shared provider setting, which suites running in
    /// parallel read: a local take's policy has no watchdog, and a span must not give it one.
    @Test("a take with no watchdog has no terminal deadline, however long")
    func localTakeHasNoDeadline() {
        var policy = SessionPolicy()
        policy.sttTimeoutSeconds = 0
        policy.sttTimeoutAudioSpanSeconds = AppState.sttTimeoutAudioSpan
        let config = DictationConfig(provider: .local, model: "local-test", policy: policy)

        #expect(AppState.terminalDeadline(for: config, audioSeconds: 3_000) == nil)
    }
}

import Foundation
import Testing

@testable import VikyVoice

/// The onboarding API-key verify gate: every forward navigation off the engine step (Continue *and*
/// the progress dots) must route through the async probe, block only on a definitive rejection, and
/// never fire a second probe while one is in flight. The verifier is injected, so nothing here hits
/// the network.
///
/// Persistence isolation: `OnboardingModel.commitEngine` (the sole path that writes the key to the
/// real login Keychain and `UserDefaults.standard`) short-circuits when `engineTouched == false`,
/// which every test here leaves untouched. So no test mutates real global state, and "the key was
/// (not) persisted" is proven structurally: `commitEngine` is reachable only through `proceed`, so a
/// step that did (not) advance is exactly a `proceed` that did (not) run.
@MainActor
@Suite("Onboarding verify gate")
struct OnboardingVerifyGateTests {

    // MARK: Helpers

    /// A model parked on the engine step in cloud mode with a non-empty draft key — the state that
    /// makes `requestForward` run the probe. `goTo(.engine)` is synchronous (it isn't *leaving* the
    /// engine step, so no probe fires) which lets us set the cloud draft before any forward move.
    private func cloudModelAtEngine(
        verify: @escaping (STTProviderKind, String) async -> KeyVerifyResult
    ) -> OnboardingModel {
        let model = OnboardingModel(onFinish: {}, verify: verify)
        model.requestForward(to: .engine)
        model.engineMode = .cloud
        model.cloudProvider = .groq
        model.apiKeyDraft = "sk-test-key"
        return model
    }

    /// Spins the cooperative executor until the fire-and-forget probe Task settles. Everything after
    /// the probe's `await` runs in one hop, so once `verifying` clears, `step`/`engineError` have too.
    private func waitUntilIdle(_ model: OnboardingModel) async {
        var spins = 0
        while model.verifying, spins < 1000 {
            await Task.yield()
            spins += 1
        }
    }

    private var rejectedMessage: String {
        "This key was rejected by \(STTProviderKind.groq.label). Check it and try again."
    }
    private let inconclusiveMessage = "Couldn't verify the key (offline?) — saved anyway."

    // MARK: Continue (advance)

    @Test("a rejected key blocks the step, sets the error, and never reaches persistence")
    func rejectedBlocks() async {
        let model = cloudModelAtEngine(verify: { _, _ in .rejected })
        model.requestForward(to: .widget)
        await waitUntilIdle(model)
        #expect(model.step == .engine)  // did not advance → proceed()/commitEngine never ran
        #expect(model.engineError == rejectedMessage)
    }

    @Test("a valid key advances with no error")
    func validAdvances() async {
        let model = cloudModelAtEngine(verify: { _, _ in .valid })
        model.requestForward(to: .widget)
        await waitUntilIdle(model)
        #expect(model.step == .widget)
        #expect(model.engineError == nil)
    }

    @Test("an inconclusive key advances and surfaces the saved-anyway note")
    func inconclusiveAdvancesWithNote() async {
        let model = cloudModelAtEngine(verify: { _, _ in .inconclusive })
        model.requestForward(to: .widget)
        await waitUntilIdle(model)
        #expect(model.step == .widget)
        #expect(model.engineError == inconclusiveMessage)
    }

    // MARK: Progress dots (goTo) — the bypass both validators flagged

    @Test("a progress-dot jump off the engine step is gated the same as Continue")
    func dotJumpOffEngineIsGated() async {
        let model = cloudModelAtEngine(verify: { _, _ in .rejected })
        model.requestForward(to: .paste)  // a dot click, not Continue — must still route through the probe
        await waitUntilIdle(model)
        #expect(model.step == .engine)  // no bypass: a rejected key blocks the jump too
        #expect(model.engineError == rejectedMessage)
    }

    // MARK: Re-entry guard

    @Test("a second forward request is a no-op while a probe is in flight")
    func secondProbeBlockedWhileVerifying() async {
        let gate = GateVerifier()
        let model = cloudModelAtEngine(verify: { await gate.verify($0, $1) })

        model.requestForward(to: .widget)  // probe 1 → parks inside the gate
        var spins = 0
        while gate.count == 0, spins < 1000 {
            await Task.yield()
            spins += 1
        }
        #expect(gate.count == 1)
        #expect(model.verifying)

        model.requestForward(to: .widget)  // blocked by `guard !verifying`
        for _ in 0..<20 { await Task.yield() }
        #expect(gate.count == 1)  // no second probe launched

        gate.release(.valid)  // let probe 1 finish so nothing dangles
        await waitUntilIdle(model)
        #expect(model.step == .widget)
    }

    // MARK: Non-engine navigation is untouched

    @Test("forward navigation off non-engine steps runs synchronously, never probing")
    func nonEngineNavigationRunsSynchronously() async {
        let counter = CountingVerifier(.valid)
        let model = OnboardingModel(onFinish: {}, verify: { await counter.verify($0, $1) })

        model.requestForward(to: model.step.next)  // welcome → mic
        #expect(model.step == .mic)
        model.requestForward(to: .hotkey)  // a dot jump, no engine step involved
        #expect(model.step == .hotkey)

        for _ in 0..<20 { await Task.yield() }
        #expect(counter.count == 0)  // the probe is never invoked away from the engine step
        #expect(model.verifying == false)
    }
}

/// An injected verifier that counts calls and answers immediately — proves the probe is (not)
/// invoked without any suspension bookkeeping.
@MainActor
private final class CountingVerifier {
    private(set) var count = 0
    private let result: KeyVerifyResult
    init(_ result: KeyVerifyResult) { self.result = result }
    func verify(_ provider: STTProviderKind, _ key: String) async -> KeyVerifyResult {
        count += 1
        return result
    }
}

/// An injected verifier that parks each call on a continuation until `release`, so a probe can be
/// held "in flight" while the test fires a second request at the gate.
@MainActor
private final class GateVerifier {
    private(set) var count = 0
    private var parked: [CheckedContinuation<KeyVerifyResult, Never>] = []
    func verify(_ provider: STTProviderKind, _ key: String) async -> KeyVerifyResult {
        count += 1
        return await withCheckedContinuation { parked.append($0) }
    }
    func release(_ result: KeyVerifyResult) {
        let continuations = parked
        parked.removeAll()
        for continuation in continuations { continuation.resume(returning: result) }
    }
}

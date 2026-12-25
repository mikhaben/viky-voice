import Foundation
import Testing

@testable import VikyVoice

@MainActor
@Suite("Cloud key setup", IsolatedSettings())
struct CloudKeySetupTests {
    private final class Recorder {
        var probes = 0
        var selected: [STTProviderKind] = []
    }

    private func setup(
        _ recorder: Recorder, verify: @escaping (STTProviderKind, String) async -> KeyVerifyResult
    ) -> CloudKeySetup {
        let setup = CloudKeySetup(
            verify: {
                recorder.probes += 1
                return await verify($0, $1)
            }, select: { recorder.selected.append($0) })
        setup.provider = .groq
        setup.key = "  sk-test-key  "
        return setup
    }

    @Test("a rejected key is not saved and the provider stays unchanged")
    func rejectedKeyStops() async {
        let backend = InMemoryKeychain()
        let recorder = Recorder()
        await Keychain.$backend.withValue(backend) {
            let setup = setup(recorder) { _, _ in .rejected }
            #expect(await setup.submit() == false)
            #expect(setup.problem == "This key was rejected by Groq. Check it and try again.")
            #expect(recorder.selected.isEmpty)
            setup.key = "sk-other"
            #expect(setup.problem == nil)
        }
    }

    @Test("a verified key is saved trimmed and switches the provider without a second probe")
    func validKeySwitchesProvider() async {
        let backend = InMemoryKeychain()
        let recorder = Recorder()
        await Keychain.$backend.withValue(backend) {
            let setup = setup(recorder) { _, key in key == "sk-test-key" ? .valid : .rejected }
            #expect(await setup.submit())
            #expect(recorder.selected == [.groq])
            #expect(recorder.probes == 1)
            #expect(setup.key.isEmpty)
            #expect(setup.notice == nil)
        }
    }

    @Test("a key that could not be checked offline is kept and says so")
    func inconclusiveKeyIsKept() async {
        let recorder = Recorder()
        await Keychain.$backend.withValue(InMemoryKeychain()) {
            let setup = setup(recorder) { _, _ in .inconclusive }
            #expect(await setup.submit())
            #expect(setup.notice == CloudKeySetup.unverifiedNotice)
            #expect(recorder.selected == [.groq])
        }
    }

    @Test("a Keychain that refuses the key keeps the person on the form")
    func failedSaveStops() async {
        let backend = FakeKeychainBackend()
        backend.shouldFailWrites = true
        let recorder = Recorder()
        await Keychain.$backend.withValue(backend) {
            let setup = setup(recorder) { _, _ in .valid }
            #expect(await setup.submit() == false)
            #expect(setup.problem?.contains("Keychain") == true)
            #expect(setup.key == "  sk-test-key  ")
            #expect(recorder.selected.isEmpty)
        }
    }

    @Test("an answer for a provider the person already left is ignored")
    func staleAnswerIsIgnored() async {
        let gate = SettlementLatch()
        let recorder = Recorder()
        await Keychain.$backend.withValue(InMemoryKeychain()) {
            let setup = setup(recorder) { _, _ in
                await gate.wait()
                return .valid
            }
            async let submitted = setup.submit()
            #expect(await waitForObserved(within: .seconds(2)) { setup.isVerifying })
            #expect(await setup.submit() == false)
            setup.provider = .openai
            gate.settle()
            #expect(await submitted == false)
            #expect(recorder.probes == 1)
            #expect(recorder.selected.isEmpty)
            #expect(!setup.isVerifying)
        }
    }
}

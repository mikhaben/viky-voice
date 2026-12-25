import Testing

@testable import VikyVoice

@MainActor
@Suite struct VoiceActivityMonitorTests {
    @Test("a Bluetooth input waits out the HFP switch before counting as silent")
    func bluetoothFirstSampleTimeout() {
        #expect(VoiceActivityMonitor.firstSampleTimeout(isBluetooth: true) == .seconds(3.5))
        #expect(VoiceActivityMonitor.firstSampleTimeout(isBluetooth: false) == .seconds(1.5))
    }

    @Test("a held utterance outlasts silence, then ends on silence only after speech returns")
    func heldUtterance() {
        let monitor = VoiceActivityMonitor()
        defer { monitor.stop() }
        let start = ContinuousClock.now
        monitor.evaluate(level: -20, at: start)
        monitor.evaluate(level: -20, at: start + VoiceActivityMonitor.attackDuration)
        #expect(monitor.isSpeaking)

        monitor.holdUtterance()
        monitor.evaluate(level: -90, at: start + .seconds(1))
        monitor.evaluate(level: -90, at: start + .seconds(60))
        #expect(monitor.isSpeaking)

        monitor.receive(level: -20)
        monitor.continueUtterance()
        monitor.evaluateLevel()
        monitor.evaluate(level: -90, at: start + .seconds(61))
        monitor.evaluate(level: -90, at: start + .seconds(70))
        #expect(monitor.isSpeaking)
        monitor.evaluate(level: -20, at: start + .seconds(71))
        monitor.evaluate(level: -90, at: start + .seconds(72))
        monitor.evaluate(level: -90, at: start + .seconds(72) + VoiceActivityMonitor.hangoverDuration)
        #expect(monitor.isSpeaking == false)
    }

    @Test("an utterance whose take ended while held does not block the next one")
    func droppedUtterance() {
        let monitor = VoiceActivityMonitor()
        defer { monitor.stop() }
        let start = ContinuousClock.now
        monitor.evaluate(level: -20, at: start)
        monitor.evaluate(level: -20, at: start + VoiceActivityMonitor.attackDuration)
        monitor.holdUtterance()
        monitor.dropHeldUtterance()
        #expect(monitor.isSpeaking == false)
        monitor.evaluate(level: -20, at: start + .seconds(5))
        monitor.evaluate(level: -20, at: start + .seconds(5) + VoiceActivityMonitor.attackDuration)
        #expect(monitor.isSpeaking)
    }
}

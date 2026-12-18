import Foundation
import Observation
import QuartzCore

@MainActor
@Observable
final class VoiceInput {
    enum Source: Hashable { case quiet, sample }

    enum Microphone: Equatable {
        case off, starting
        case live(String)
        case denied
        case failed(String)

        var isOpen: Bool {
            switch self {
            case .starting, .live: true
            case .off, .denied, .failed: false
            }
        }
    }

    private(set) var source = Source.sample
    private(set) var microphone = Microphone.off

    @ObservationIgnored private let capture: any LevelCapture
    @ObservationIgnored private var sample = SampleVoice()
    @ObservationIgnored private var attempt = 0

    init(capture: any LevelCapture = MicrophoneCapture()) { self.capture = capture }

    var decibels: Float {
        if microphone.isOpen { return capture.decibels }
        return source == .sample ? sample.decibels(at: CACurrentMediaTime()) : SampleVoice.silence
    }

    var isSounding: Bool { microphone.isOpen || source == .sample }

    func play(_ next: Source) async {
        source = next
        if microphone != .off { await stopMicrophone() }
    }

    func startMicrophone() async {
        guard !microphone.isOpen else { return }
        attempt += 1
        let current = attempt
        microphone = .starting
        guard await capture.requestAccess() else {
            if attempt == current { microphone = .denied }
            return
        }
        guard attempt == current else { return }
        do {
            let name = try await capture.start { [weak self] reason in
                Task { @MainActor in self?.fail(reason, attempt: current) }
            }
            if attempt == current { microphone = .live(name) }
        } catch {
            fail(error.localizedDescription, attempt: current)
        }
    }

    func stopMicrophone() async {
        attempt += 1
        microphone = .off
        await capture.stop()
    }

    private func fail(_ reason: String, attempt failed: Int) {
        guard attempt == failed else { return }
        microphone = .failed(reason)
    }
}

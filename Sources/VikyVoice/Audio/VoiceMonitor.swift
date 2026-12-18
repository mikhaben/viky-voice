typealias OpenDictationSession = @MainActor (DictationConfig) async throws -> any DictationSessionProtocol
typealias StartSpokenTake = @MainActor (OpenDictationSession?) -> Void

@MainActor
protocol VoiceMonitor: AnyObject {
    var currentLevelDB: Float { get }
    var onUnavailable: (@MainActor ((any Error)?) -> Void)? { get set }

    func start(
        deviceID: String?, modelID: String?, isReady: @escaping () -> Bool,
        onSpeechStart: @escaping () -> StartSpokenTake, onSpeechEnd: @escaping () -> Void
    ) async throws
    func finishUtteranceIfSpeaking()
    func holdUtterance()
    func continueUtterance()
    func dropHeldUtterance()
    func stop()
    func waitUntilClosed() async
}

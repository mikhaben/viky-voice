import Foundation

struct MeetingCaptureLease: Sendable {
    private let releaseBody: @Sendable () async -> Void
    init(release: @escaping @Sendable () async -> Void) { releaseBody = release }
    func release() async { await releaseBody() }
}

enum MeetingCaptureLeaseError: LocalizedError, Equatable {
    case alreadyHeld
    case dictationActive

    var errorDescription: String? {
        switch self {
        case .alreadyHeld: "Meeting capture is already active."
        case .dictationActive: "Stop the active dictation before starting a meeting."
        }
    }
}

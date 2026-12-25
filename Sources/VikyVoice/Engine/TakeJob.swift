import Foundation
import Observation

@Observable
@MainActor
final class TakeJob: Identifiable {
    enum Phase { case transcribing, transforming, delivering }

    let id = UUID()
    let trace: TakeTrace
    let liveTake: LiveTake?
    let snippets: [Snippet]
    let transformation: TransformationPreset?
    let removeFillerWords: Bool
    let deliveryOrigin: DeliveryOrigin?
    var phase: Phase = .transcribing
    var stalled = false
    var cancelled = false
    @ObservationIgnored var stallTask: Task<Void, Never>?
    @ObservationIgnored var task: Task<Void, Never>?
    @ObservationIgnored var contextCapture: Task<RecordStartContext, Never>?
    @ObservationIgnored var takeFileURL: URL?
    @ObservationIgnored var suppressNoSpeechNotice = false
    let latch = SettlementLatch()
    let predecessorLatch: SettlementLatch?

    init(
        liveTake: LiveTake? = nil,
        predecessorLatch: SettlementLatch?,
        trace: TakeTrace = TakeTrace(id: UUID(), generation: 0),
        snippets: [Snippet] = [],
        transformation: TransformationPreset? = nil,
        removeFillerWords: Bool = false,
        deliveryOrigin: DeliveryOrigin? = nil
    ) {
        self.liveTake = liveTake
        self.predecessorLatch = predecessorLatch
        self.trace = trace
        self.snippets = snippets
        self.transformation = transformation
        self.removeFillerWords = removeFillerWords
        self.deliveryOrigin = deliveryOrigin
    }
}

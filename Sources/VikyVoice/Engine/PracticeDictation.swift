import Foundation
import Observation

@MainActor
@Observable
final class PracticeDictation {
    enum Outcome: Equatable {
        case typed(text: String, seconds: Double)
        case nothingHeard
        case failed(String)
    }

    private(set) var isOpen = false
    private(set) var takeID: UUID?
    private(set) var outcome: Outcome?
    @ObservationIgnored private var ownedTakes: Set<UUID> = []

    var isWaiting: Bool { takeID != nil && outcome == nil }

    func open() {
        isOpen = true
        clear()
    }

    func close() {
        isOpen = false
        clear()
    }

    func clear() {
        takeID = nil
        outcome = nil
    }

    func admit(_ id: UUID) {
        guard isOpen else { return }
        ownedTakes.insert(id)
        takeID = id
        outcome = nil
    }

    func owns(_ id: UUID) -> Bool { ownedTakes.contains(id) }

    func absorb(_ error: any Error) -> Bool {
        guard isOpen, takeID != nil else { return false }
        outcome = .failed(ErrorPresenter.transcriptionMessage(for: error))
        return true
    }

    func didType(_ id: UUID) -> Bool {
        guard takeID == id, case .typed = outcome else { return false }
        return true
    }

    func settle(_ job: TakeJob, _ result: TakeOutcome) async -> TakeOutcome {
        let id = job.trace.id
        guard owns(id) else { return result }
        ownedTakes.remove(id)
        switch result {
        case .discard:
            finish(id, cancelled: job.cancelled, with: .nothingHeard)
        case .persist(let entry):
            await discardAudio(of: job)
            finish(id, cancelled: job.cancelled, with: .failed(entry.errorMessage ?? "Try again."))
        case .deliver(let entry):
            await discardAudio(of: job)
            finish(id, cancelled: job.cancelled, with: .typed(text: entry.transcript, seconds: entry.duration))
        }
        return .discard
    }

    private func finish(_ id: UUID, cancelled: Bool, with result: Outcome) {
        guard takeID == id else { return }
        if cancelled {
            clear()
        } else if case .failed = outcome {
            return
        } else {
            outcome = result
        }
    }

    private func discardAudio(of job: TakeJob) async {
        if let url = job.takeFileURL { await TakeFileIO.dispose(url, toTrash: false) }
    }
}

extension AppState {
    var isPracticeTakeProcessing: Bool {
        practice.takeID.map { processingTakeID == $0 } ?? false
    }

    func closePractice() {
        guard practice.isOpen else { return }
        let id = practice.takeID
        practice.close()
        if let id, !cancelTake(id) { cancelProcessingTake(id) }
    }
}

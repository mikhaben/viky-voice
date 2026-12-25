import AppKit
import Foundation
import Observation
import Synchronization

enum KeyPresenceState: Equatable, Sendable {
    case unknown
    case present
    case missing
}

enum KeySecretLoadResult: Equatable, Sendable {
    case loaded(value: String, revision: UInt64)
    case notFound(revision: UInt64)
    case failed(OSStatus)
    case stale
}

enum KeySecretTokenError: LocalizedError, Equatable, Sendable {
    case generationFailed
    case readFailed(OSStatus)
    case writeUnverified
    case supersededByRemoval

    var errorDescription: String? {
        switch self {
        case .generationFailed:
            return "Could not generate an authentication token."
        case .readFailed:
            return "Could not read the authentication token from the Keychain."
        case .writeUnverified:
            return "The authentication token could not be saved to the Keychain."
        case .supersededByRemoval:
            return "The authentication token was cleared during data removal."
        }
    }
}

@MainActor
@Observable
final class KeyAccountPresence {
    let account: String
    private(set) var state: KeyPresenceState = .unknown

    init(account: String) {
        self.account = account
    }

    var isMissing: Bool { state == .missing }
    var isPresent: Bool { state == .present }

    func update(_ newState: KeyPresenceState) {
        if state != newState {
            state = newState
        }
    }
}

@MainActor
final class KeyPresenceStore {
    static let shared = KeyPresenceStore(backend: nil)

    private struct WeakBox {
        weak var owner: AnyObject?
        let store: KeyPresenceStore
    }

    private static var objectStores: [ObjectIdentifier: WeakBox] = [:]
    private static var valueStores: [String: KeyPresenceStore] = [:]

    private let backend: (any KeychainBackend)?
    private var entries: [String: KeyAccountPresence] = [:]
    private var revisions: [String: UInt64] = [:]
    private var opSequences: [String: UInt64] = [:]
    private var publishedSequences: [String: UInt64] = [:]
    private var accountTails: [String: Task<Void, Never>] = [:]
    private var mutationHandlers: [UUID: @MainActor (_ account: String?) -> Void] = [:]
    nonisolated private let removalEpochState = Mutex<UInt64>(0)
    private var removalBarrier: Task<Void, Never>?
    private var activeObserver: (any NSObjectProtocol)?

    private init(backend: (any KeychainBackend)?) {
        self.backend = backend
        if backend == nil {
            activeObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { _ in
                MainActor.assumeIsolated {
                    KeyPresenceStore.shared.refreshTrackedAccounts()
                }
            }
        }
    }

    static func currentStore() -> KeyPresenceStore {
        let current = Keychain.backend
        if current is SystemKeychain {
            return shared
        }
        return store(for: current)
    }

    nonisolated static func withBackend<T: Sendable>(
        _ backend: (any KeychainBackend)?,
        operation: @Sendable () async throws -> T
    ) async rethrows -> T {
        if let backend {
            return try await Keychain.$backend.withValue(backend) {
                try await operation()
            }
        }
        return try await operation()
    }

    static func store(for backend: (any KeychainBackend)?) -> KeyPresenceStore {
        guard let backend else { return shared }
        if type(of: backend) is AnyClass {
            let object = backend as AnyObject
            let id = ObjectIdentifier(object)
            if let existing = objectStores[id], existing.owner != nil {
                return existing.store
            }
            pruneDeadObjectStores()
            let created = KeyPresenceStore(backend: backend)
            objectStores[id] = WeakBox(owner: object, store: created)
            return created
        }
        let typeKey = String(reflecting: type(of: backend))
        if let existing = valueStores[typeKey] {
            return existing
        }
        let created = KeyPresenceStore(backend: backend)
        valueStores[typeKey] = created
        return created
    }

    private static func pruneDeadObjectStores() {
        objectStores = objectStores.filter { $0.value.owner != nil }
    }

    private func resolvedBackend() -> any KeychainBackend {
        backend ?? Keychain.backend
    }

    nonisolated private func currentRemovalEpoch() -> UInt64 {
        removalEpochState.withLock { $0 }
    }

    private func advanceRemovalEpoch() -> UInt64 {
        removalEpochState.withLock { current in
            current &+= 1
            return current
        }
    }

    @discardableResult
    func observeMutations(_ handler: @escaping @MainActor (_ account: String?) -> Void) -> UUID {
        let id = UUID()
        mutationHandlers[id] = handler
        return id
    }

    func removeMutationObserver(_ id: UUID) {
        mutationHandlers.removeValue(forKey: id)
    }

    private func notifyMutation(account: String?) {
        if backend == nil {
            if let account {
                _ = APIKeyDraftStore.shared.clearFailedDraft(for: account)
            } else {
                APIKeyDraftStore.shared.clearAll()
            }
        }
        let snapshot = Array(mutationHandlers.values)
        for handler in snapshot {
            handler(account)
        }
    }

    private func applyConfirmedPresence(
        _ state: KeyPresenceState,
        for account: String,
        sequence: UInt64,
        epoch: UInt64
    ) {
        guard currentRemovalEpoch() == epoch else { return }
        let published = publishedSequences[account] ?? 0
        guard sequence >= published else { return }
        publishedSequences[account] = sequence
        presence(for: account).update(state)
    }

    private func enqueueOffMain<T: Sendable>(
        _ account: String,
        changesKey: Bool,
        work: @escaping @Sendable (_ revision: UInt64, _ epoch: UInt64) -> T
    ) -> (revision: UInt64, sequence: UInt64, epoch: UInt64, task: Task<T, Never>) {
        _ = presence(for: account)
        let nextRevision = (revisions[account] ?? 0) &+ (changesKey ? 1 : 0)
        revisions[account] = nextRevision
        let nextSequence = (opSequences[account] ?? 0) &+ 1
        opSequences[account] = nextSequence
        let epoch = currentRemovalEpoch()
        let barrier = removalBarrier
        let previous = accountTails[account]
        let task = Task.detached(priority: .userInitiated) {
            await barrier?.value
            await previous?.value
            return work(nextRevision, epoch)
        }
        accountTails[account] = Task.detached(priority: .userInitiated) {
            _ = await task.value
        }
        return (nextRevision, nextSequence, epoch, task)
    }

    func presence(for account: String) -> KeyAccountPresence {
        if let existing = entries[account] {
            return existing
        }
        let created = KeyAccountPresence(account: account)
        entries[account] = created
        return created
    }

    func refresh(account: String) {
        guard !account.isEmpty else { return }
        refresh(accounts: [account])
    }

    func refreshAllKnown() {
        refresh(accounts: APIKeyAccountInfo.all.map(\.account))
    }

    func refreshTrackedAccounts() {
        let tracked = Array(Set(entries.keys).union(APIKeyAccountInfo.all.map(\.account)))
        refresh(accounts: tracked)
    }

    func refresh(accounts list: [String]) {
        let unique = Array(Set(list.filter { !$0.isEmpty }))
        guard !unique.isEmpty else { return }
        let activeBackend = resolvedBackend()
        for account in unique {
            let queued = enqueueOffMain(account, changesKey: false) { [weak self] _, epoch -> KeychainReadResult? in
                guard let self, self.currentRemovalEpoch() == epoch else { return nil }
                return Keychain.$backend.withValue(activeBackend) {
                    Keychain.read(account: account)
                }
            }
            Task { @MainActor [weak self] in
                guard let readResult = await queued.task.value, let self else { return }
                switch readResult {
                case .value:
                    self.applyConfirmedPresence(
                        .present, for: account, sequence: queued.sequence, epoch: queued.epoch)
                case .notFound:
                    self.applyConfirmedPresence(
                        .missing, for: account, sequence: queued.sequence, epoch: queued.epoch)
                case .failed:
                    break
                }
            }
        }
    }

    func loadSecretResult(for account: String) async -> KeySecretLoadResult {
        guard !account.isEmpty else { return .notFound(revision: 0) }
        let activeBackend = resolvedBackend()
        let queued = enqueueOffMain(account, changesKey: false) { [weak self] _, epoch -> KeychainReadResult? in
            guard let self, self.currentRemovalEpoch() == epoch else { return nil }
            return Keychain.$backend.withValue(activeBackend) {
                Keychain.read(account: account)
            }
        }
        guard let readResult = await queued.task.value else {
            return .stale
        }
        switch readResult {
        case .value:
            applyConfirmedPresence(.present, for: account, sequence: queued.sequence, epoch: queued.epoch)
        case .notFound:
            applyConfirmedPresence(.missing, for: account, sequence: queued.sequence, epoch: queued.epoch)
        case .failed:
            break
        }
        guard self.revisions[account] == queued.revision,
            self.currentRemovalEpoch() == queued.epoch
        else {
            return .stale
        }
        switch readResult {
        case .value(let value):
            return .loaded(value: value, revision: queued.revision)
        case .notFound:
            return .notFound(revision: queued.revision)
        case .failed(let status):
            return .failed(status)
        }
    }

    func loadSecret(for account: String) async -> String {
        while true {
            switch await loadSecretResult(for: account) {
            case .loaded(let value, _): return value
            case .notFound, .failed: return ""
            case .stale: continue
            }
        }
    }

    @discardableResult
    func beginSaveSecret(
        _ value: String,
        for account: String,
        completion: (@MainActor @Sendable (Bool) -> Void)? = nil
    ) -> Task<Bool, Never> {
        guard !account.isEmpty else {
            return Task { @MainActor in
                completion?(false)
                return false
            }
        }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let activeBackend = resolvedBackend()
        let queued = enqueueOffMain(account, changesKey: true) { [weak self] _, epoch -> Bool in
            guard let self, self.currentRemovalEpoch() == epoch else { return false }
            return Keychain.$backend.withValue(activeBackend) {
                Keychain.$suppressPresenceNotification.withValue(true) {
                    Keychain.set(trimmed, account: account)
                }
            }
        }
        return Task { @MainActor [weak self] in
            let stored = await queued.task.value
            if let self, stored {
                self.applyConfirmedPresence(
                    trimmed.isEmpty ? .missing : .present,
                    for: account,
                    sequence: queued.sequence,
                    epoch: queued.epoch
                )
                self.notifyMutation(account: account)
            }
            completion?(stored)
            return stored
        }
    }

    func saveSecret(_ value: String, for account: String) async -> Bool {
        await beginSaveSecret(value, for: account).value
    }

    func loadOrCreateToken(
        for account: String,
        generate: @escaping @Sendable () throws -> String
    ) async -> Result<(value: String, revision: UInt64), KeySecretTokenError> {
        guard !account.isEmpty else { return .failure(.writeUnverified) }
        let activeBackend = resolvedBackend()
        let queued = enqueueOffMain(account, changesKey: true) {
            [weak self] _, epoch -> Result<String, KeySecretTokenError> in
            guard let self, self.currentRemovalEpoch() == epoch else {
                return .failure(.supersededByRemoval)
            }
            return Keychain.$backend.withValue(activeBackend) {
                Keychain.$suppressPresenceNotification.withValue(true) {
                    switch Keychain.read(account: account) {
                    case .value(let existing):
                        return .success(existing)
                    case .failed(let status):
                        return .failure(.readFailed(status))
                    case .notFound:
                        guard let fresh = try? generate() else {
                            return .failure(.generationFailed)
                        }
                        guard Keychain.set(fresh, account: account) else {
                            return .failure(.writeUnverified)
                        }
                        return .success(fresh)
                    }
                }
            }
        }
        switch await queued.task.value {
        case .success(let token):
            applyConfirmedPresence(.present, for: account, sequence: queued.sequence, epoch: queued.epoch)
            return .success((token, queued.revision))
        case .failure(let error):
            return .failure(error)
        }
    }

    func rotateToken(
        for account: String,
        generate: @escaping @Sendable () throws -> String
    ) async -> Result<(value: String, revision: UInt64), KeySecretTokenError> {
        guard !account.isEmpty else { return .failure(.writeUnverified) }
        let activeBackend = resolvedBackend()
        let queued = enqueueOffMain(account, changesKey: true) {
            [weak self] _, epoch -> Result<String, KeySecretTokenError> in
            guard let self, self.currentRemovalEpoch() == epoch else {
                return .failure(.supersededByRemoval)
            }
            return Keychain.$backend.withValue(activeBackend) {
                Keychain.$suppressPresenceNotification.withValue(true) {
                    guard let fresh = try? generate() else {
                        return .failure(.generationFailed)
                    }
                    guard Keychain.set(fresh, account: account) else {
                        return .failure(.writeUnverified)
                    }
                    return .success(fresh)
                }
            }
        }
        switch await queued.task.value {
        case .success(let token):
            applyConfirmedPresence(.present, for: account, sequence: queued.sequence, epoch: queued.epoch)
            return .success((token, queued.revision))
        case .failure(let error):
            return .failure(error)
        }
    }

    func removeAll() async -> Bool {
        let activeEpoch = advanceRemovalEpoch()
        let priorBarrier = removalBarrier
        let priorTails = Array(accountTails.values)
        var removalSequences: [String: UInt64] = [:]
        let allAccounts = Set(entries.keys).union(accountTails.keys)
        for account in allAccounts {
            let next = (revisions[account] ?? 0) &+ 1
            revisions[account] = next
            let nextSeq = (opSequences[account] ?? 0) &+ 1
            opSequences[account] = nextSeq
            removalSequences[account] = nextSeq
        }
        let activeBackend = resolvedBackend()
        let barrierTask = Task.detached(priority: .userInitiated) { () -> Bool in
            await priorBarrier?.value
            for tail in priorTails {
                await tail.value
            }
            return Keychain.$backend.withValue(activeBackend) {
                Keychain.$suppressPresenceNotification.withValue(true) {
                    Keychain.removeAll()
                }
            }
        }
        removalBarrier = Task.detached(priority: .userInitiated) {
            _ = await barrierTask.value
        }
        let cleared = await barrierTask.value
        if cleared && currentRemovalEpoch() == activeEpoch {
            for (account, entry) in entries {
                let seq = removalSequences[account] ?? 0
                if seq >= (publishedSequences[account] ?? 0) {
                    publishedSequences[account] = seq
                    entry.update(.missing)
                }
            }
            notifyMutation(account: nil)
        }
        return cleared
    }

    func recordWrite(account: String, hasKey: Bool) {
        guard !account.isEmpty else { return }
        let next = (revisions[account] ?? 0) &+ 1
        revisions[account] = next
        let nextSeq = (opSequences[account] ?? 0) &+ 1
        opSequences[account] = nextSeq
        publishedSequences[account] = nextSeq
        presence(for: account).update(hasKey ? .present : .missing)
        notifyMutation(account: account)
    }

    func recordRemoveAll() {
        _ = advanceRemovalEpoch()
        for (account, entry) in entries {
            let next = (revisions[account] ?? 0) &+ 1
            revisions[account] = next
            let nextSeq = (opSequences[account] ?? 0) &+ 1
            opSequences[account] = nextSeq
            publishedSequences[account] = nextSeq
            entry.update(.missing)
        }
        notifyMutation(account: nil)
    }

    nonisolated static func notifyWrite(account: String, hasKey: Bool, backend: any KeychainBackend) {
        Task { @MainActor in
            if backend is SystemKeychain {
                shared.recordWrite(account: account, hasKey: hasKey)
            } else {
                store(for: backend).recordWrite(account: account, hasKey: hasKey)
            }
        }
    }

    nonisolated static func notifyRemoveAll(backend: any KeychainBackend) {
        Task { @MainActor in
            if backend is SystemKeychain {
                shared.recordRemoveAll()
            } else {
                store(for: backend).recordRemoveAll()
            }
        }
    }
}

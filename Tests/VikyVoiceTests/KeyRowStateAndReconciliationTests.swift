import Foundation
import Security
import Synchronization
import Testing

@testable import VikyVoice

private final class GateSignal: @unchecked Sendable {
    private let releaseSemaphore = DispatchSemaphore(value: 0)
    private let enteredCount = Mutex(0)

    var hasEntered: Bool {
        enteredCount.withLock { $0 > 0 }
    }

    func enterAndWait() {
        enteredCount.withLock { $0 += 1 }
        releaseSemaphore.wait()
    }

    func release() {
        releaseSemaphore.signal()
    }
}

private final class ScriptedKeychainBackend: KeychainBackend, @unchecked Sendable {
    private struct State {
        var storage: [String: Data] = [:]
        var shouldFailWrites = false
        var failWriteAfterSuccessCount: Int?
        var successfulWrites = 0
        var failNextReadsCount = 0
        var readCount = 0
        var failReadStatus: OSStatus = errSecInteractionNotAllowed
        var readGates: [GateSignal] = []
        var writeGates: [GateSignal] = []
        var operationDelayMicroseconds: UInt32 = 0
    }

    private let state = Mutex(State())

    var readCount: Int {
        state.withLock { $0.readCount }
    }

    func seed(_ value: String, for account: String) {
        state.withLock { $0.storage[account] = Data(value.utf8) }
    }

    func storedValue(for account: String) -> String {
        state.withLock { current in
            guard let data = current.storage[account] else { return "" }
            return String(data: data, encoding: .utf8) ?? ""
        }
    }

    func setShouldFailWrites(_ fail: Bool) {
        state.withLock { $0.shouldFailWrites = fail }
    }

    func setFailWritesAfterSuccesses(_ count: Int?) {
        state.withLock {
            $0.failWriteAfterSuccessCount = count
            $0.successfulWrites = 0
        }
    }

    func failNextReads(_ count: Int, status: OSStatus = errSecInteractionNotAllowed) {
        state.withLock {
            $0.failNextReadsCount = count
            $0.failReadStatus = status
        }
    }

    func setOperationDelayMicroseconds(_ usec: UInt32) {
        state.withLock { $0.operationDelayMicroseconds = usec }
    }

    func enqueueReadGate(_ gate: GateSignal) {
        state.withLock { $0.readGates.append(gate) }
    }

    func enqueueWriteGate(_ gate: GateSignal) {
        state.withLock { $0.writeGates.append(gate) }
    }

    func copyMatching(_ query: [String: Any]) -> (OSStatus, AnyObject?) {
        let (gate, delay) = state.withLock { current -> (GateSignal?, UInt32) in
            current.readCount += 1
            let nextGate = current.readGates.isEmpty ? nil : current.readGates.removeFirst()
            return (nextGate, current.operationDelayMicroseconds)
        }
        gate?.enterAndWait()
        if delay > 0 { usleep(delay) }
        return state.withLock { current in
            if current.failNextReadsCount > 0 {
                current.failNextReadsCount -= 1
                return (current.failReadStatus, nil)
            }
            guard let account = query[kSecAttrAccount as String] as? String,
                let data = current.storage[account]
            else {
                return (errSecItemNotFound, nil)
            }
            return (errSecSuccess, data as CFData)
        }
    }

    func add(_ attributes: [String: Any]) -> OSStatus {
        let (gate, delay) = state.withLock { current -> (GateSignal?, UInt32) in
            let nextGate = current.writeGates.isEmpty ? nil : current.writeGates.removeFirst()
            return (nextGate, current.operationDelayMicroseconds)
        }
        gate?.enterAndWait()
        if delay > 0 { usleep(delay) }
        return state.withLock { current in
            if current.shouldFailWrites { return errSecAuthFailed }
            if let limit = current.failWriteAfterSuccessCount, current.successfulWrites >= limit {
                return errSecAuthFailed
            }
            guard let account = attributes[kSecAttrAccount as String] as? String,
                let data = attributes[kSecValueData as String] as? Data
            else {
                return errSecParam
            }
            if current.storage[account] != nil { return errSecDuplicateItem }
            current.storage[account] = data
            current.successfulWrites += 1
            return errSecSuccess
        }
    }

    func update(_ query: [String: Any], _ changes: [String: Any]) -> OSStatus {
        let delay = state.withLock { $0.operationDelayMicroseconds }
        if delay > 0 { usleep(delay) }
        return state.withLock { current in
            if current.shouldFailWrites { return errSecAuthFailed }
            if let limit = current.failWriteAfterSuccessCount, current.successfulWrites >= limit {
                return errSecAuthFailed
            }
            guard let account = query[kSecAttrAccount as String] as? String,
                let data = changes[kSecValueData as String] as? Data
            else {
                return errSecParam
            }
            current.storage[account] = data
            current.successfulWrites += 1
            return errSecSuccess
        }
    }

    func delete(_ query: [String: Any]) -> OSStatus {
        let delay = state.withLock { $0.operationDelayMicroseconds }
        if delay > 0 { usleep(delay) }
        return state.withLock { current in
            if current.shouldFailWrites { return errSecAuthFailed }
            if let account = query[kSecAttrAccount as String] as? String {
                current.storage.removeValue(forKey: account)
            } else {
                current.storage.removeAll()
            }
            return errSecSuccess
        }
    }
}

private struct SeededRNG {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed
    }

    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state
    }

    mutating func int(in range: Range<Int>) -> Int {
        let span = UInt64(range.upperBound - range.lowerBound)
        return range.lowerBound + Int(next() % span)
    }
}

@MainActor
@Suite("Key row state machine, MCP reconciliation, and ordered presence", .serialized, IsolatedSettings())
struct KeyRowStateAndReconciliationTests {
    private func waitForGate(_ gate: GateSignal) async -> Bool {
        await waitForObserved(within: .seconds(2)) { gate.hasEntered }
    }

    @Test("Blocking 1: retained failed draft cannot overwrite a newer key saved by a second editor")
    func retainedFailedDraftCannotOverwriteNewerSaveFromSecondEditor() async {
        let backend = ScriptedKeychainBackend()
        let drafts = APIKeyDraftStore()
        let account = KeychainAccounts.groq

        let first = APIKeyRowController(
            account: account,
            verifier: { _, _ in .valid },
            keychainBackend: backend,
            draftStore: drafts
        )
        let second = APIKeyRowController(
            account: account,
            verifier: { _, _ in .valid },
            keychainBackend: backend,
            draftStore: drafts
        )

        backend.setShouldFailWrites(true)
        first.text = "obsolete-failed-draft"
        first.handlePageHidden()
        await first.waitForPendingWrite()
        #expect(drafts.draft(for: account) == "obsolete-failed-draft")

        backend.setShouldFailWrites(false)
        second.text = "newer-valid-key"
        second.commitIfNeeded()
        await second.waitForPendingWrite()
        #expect(backend.storedValue(for: account) == "newer-valid-key")
        #expect(drafts.draft(for: account) == nil)

        let readGate = GateSignal()
        backend.enqueueReadGate(readGate)
        first.syncFromStore()
        #expect(await waitForGate(readGate))
        first.handlePageHidden()
        readGate.release()
        await first.waitForPendingWrite()

        #expect(backend.storedValue(for: account) == "newer-valid-key")
        #expect(!first.saveFailed)
    }

    @Test("Blocking 1: retained failed draft cannot recreate a key erased by Remove All Data")
    func retainedFailedDraftCannotRecreateErasedKeyAfterRemoveAll() async {
        let backend = ScriptedKeychainBackend()
        let drafts = APIKeyDraftStore()
        let store = KeyPresenceStore.store(for: backend)
        let account = KeychainAccounts.groq

        let first = APIKeyRowController(
            account: account,
            verifier: { _, _ in .valid },
            keychainBackend: backend,
            draftStore: drafts
        )

        backend.setShouldFailWrites(true)
        first.text = "erased-failed-draft"
        first.handlePageHidden()
        await first.waitForPendingWrite()
        #expect(drafts.draft(for: account) == "erased-failed-draft")

        backend.setShouldFailWrites(false)
        let removed = await store.removeAll()
        #expect(removed)
        drafts.clearAll()

        let readGate = GateSignal()
        backend.enqueueReadGate(readGate)
        first.syncFromStore()
        #expect(await waitForGate(readGate))
        first.handlePageHidden()
        readGate.release()
        await first.waitForPendingWrite()

        #expect(backend.storedValue(for: account).isEmpty)
        #expect(!first.saveFailed)
    }

    @Test("Blocking 1 / Decision 2: hiding an unchanged failed draft never auto-retries it")
    func hidingUnchangedFailedDraftDoesNotAutoRetrySave() async {
        let backend = ScriptedKeychainBackend()
        let drafts = APIKeyDraftStore()
        let account = KeychainAccounts.groq

        let row = APIKeyRowController(
            account: account,
            verifier: { _, _ in .valid },
            keychainBackend: backend,
            draftStore: drafts
        )
        backend.setShouldFailWrites(true)
        row.text = "unchanged-failed"
        row.commitIfNeeded()
        await row.waitForPendingWrite()
        #expect(row.saveFailed)

        backend.setShouldFailWrites(false)
        row.handlePageHidden()
        await row.waitForPendingWrite()
        #expect(backend.storedValue(for: account).isEmpty)
        #expect(drafts.draft(for: account) == "unchanged-failed")

        row.syncFromStore()
        let reloaded = await waitForObserved(within: .seconds(1)) { !row.isLoading }
        #expect(reloaded)
        row.retrySave()
        await row.waitForPendingWrite()
        #expect(backend.storedValue(for: account) == "unchanged-failed")
        #expect(drafts.draft(for: account) == nil)
    }

    @Test("Blocking 2: restoring A or clearing while save B is pending stores what the user did last")
    func undoingPendingChangeRestoresOriginalAndManualClearRemovesPendingKey() async {
        let backend = ScriptedKeychainBackend()
        let drafts = APIKeyDraftStore()
        let account = KeychainAccounts.groq
        let row = APIKeyRowController(
            account: account,
            verifier: { _, _ in .valid },
            keychainBackend: backend,
            draftStore: drafts
        )

        row.text = "key-A"
        row.commitIfNeeded()
        await row.waitForPendingWrite()
        #expect(backend.storedValue(for: account) == "key-A")

        let writeGate = GateSignal()
        backend.enqueueWriteGate(writeGate)
        row.text = "key-B"
        row.commitIfNeeded()
        #expect(await waitForGate(writeGate))

        row.text = "key-A"
        row.commitIfNeeded()
        row.handlePageHidden()
        writeGate.release()
        await row.waitForPendingWrite()
        #expect(backend.storedValue(for: account) == "key-A")

        let secondBackend = ScriptedKeychainBackend()
        let secondRow = APIKeyRowController(
            account: account,
            verifier: { _, _ in .valid },
            keychainBackend: secondBackend,
            draftStore: APIKeyDraftStore()
        )
        let secondGate = GateSignal()
        secondBackend.enqueueWriteGate(secondGate)
        secondRow.text = "key-newly-entered"
        secondRow.commitIfNeeded()
        #expect(await waitForGate(secondGate))

        secondRow.text = ""
        secondRow.commitIfNeeded()
        secondRow.handlePageHidden()
        secondGate.release()
        await secondRow.waitForPendingWrite()
        #expect(secondBackend.storedValue(for: account).isEmpty)
    }

    @Test("Blocking 4: MCP recovered read after unverified rotation reconciles the running listener")
    func mcpRecoveredReadAfterUnverifiedRotationReconcilesRunningListener() async throws {
        let backend = ScriptedKeychainBackend()
        let port = Int.random(in: 41000...49000)
        SettingsPreferences.defaults.set(true, forKey: SettingsKeys.mcpServerEnabled)
        SettingsPreferences.defaults.set(port, forKey: SettingsKeys.mcpServerPort)
        SettingsPreferences.defaults.set(true, forKey: SettingsKeys.mcpRequireAuth)

        let controller = MCPServerController(keychainBackend: backend)
        defer {
            Task { @MainActor in await controller.shutdown() }
        }
        controller.setEnabled(true)
        let started = await waitForObserved(within: .seconds(3)) {
            if case .running = controller.status { return true }
            return false
        }
        #expect(started)
        let firstToken = controller.tokenSnapshot.value
        #expect(!firstToken.isEmpty)
        #expect(controller.activeListenerToken == firstToken)

        backend.failNextReads(1, status: errSecInteractionNotAllowed)
        var rotationFailed = false
        do {
            _ = try await controller.regenerateTokenAsync()
        } catch {
            rotationFailed = true
        }
        #expect(rotationFailed)
        #expect(!controller.tokenSnapshot.canCopy)
        #expect(controller.tokenSnapshot.error != nil)
        let storedAfterUnverified = backend.storedValue(for: KeychainAccounts.mcp)
        #expect(!storedAfterUnverified.isEmpty)
        #expect(storedAfterUnverified != firstToken)

        _ = await controller.loadCurrentToken()
        let reconciled = await waitForObserved(within: .seconds(3)) {
            if case .running = controller.status,
                controller.activeListenerToken == storedAfterUnverified,
                controller.tokenSnapshot.value == storedAfterUnverified,
                controller.tokenSnapshot.canCopy,
                controller.tokenSnapshot.error == nil
            {
                return true
            }
            return false
        }
        #expect(reconciled)
        await controller.shutdown()
    }

    private func enableMCPServer() {
        SettingsPreferences.defaults.set(true, forKey: SettingsKeys.mcpServerEnabled)
        SettingsPreferences.defaults.set(Int.random(in: 41000...49000), forKey: SettingsKeys.mcpServerPort)
        SettingsPreferences.defaults.set(true, forKey: SettingsKeys.mcpRequireAuth)
    }

    @Test("A token read that finishes during startup never restarts a server the user turned off")
    func lateTokenReadDuringStartupRespectsDisable() async {
        let backend = ScriptedKeychainBackend()
        backend.seed("stored-token", for: KeychainAccounts.mcp)
        enableMCPServer()
        let gate = GateSignal()
        backend.enqueueReadGate(gate)

        let controller = MCPServerController(keychainBackend: backend)
        controller.setEnabled(true)
        #expect(await waitForGate(gate))
        #expect(controller.status == .starting)
        async let loaded = controller.loadCurrentToken()
        SettingsPreferences.defaults.set(false, forKey: SettingsKeys.mcpServerEnabled)
        controller.setEnabled(false)
        gate.release()

        #expect(await loaded == "stored-token")
        await controller.shutdown()
        #expect(backend.readCount == 2)
        #expect(!controller.tokenSnapshot.isRefreshing)
        #expect(controller.tokenSnapshot.error == nil)
    }

    @Test("Opening the MCP page during startup does not restart a server that serves the same token")
    func tokenReadDuringStartupDoesNotRestartMatchingServer() async {
        let backend = ScriptedKeychainBackend()
        backend.seed("stored-token", for: KeychainAccounts.mcp)
        enableMCPServer()
        let gate = GateSignal()
        backend.enqueueReadGate(gate)

        let controller = MCPServerController(keychainBackend: backend)
        controller.setEnabled(true)
        #expect(await waitForGate(gate))
        async let loaded = controller.loadCurrentToken()
        gate.release()

        #expect(await loaded == "stored-token")
        let copyable = await waitForObserved(within: .seconds(3)) {
            controller.activeListenerToken == "stored-token" && controller.tokenSnapshot.canCopy
        }
        #expect(copyable)
        await controller.shutdown()
        #expect(backend.readCount == 2)
    }

    @Test("Turning the server off cancels a queued restart for a changed token")
    func disableCancelsQueuedTokenRestart() async {
        let backend = ScriptedKeychainBackend()
        backend.seed("first-token", for: KeychainAccounts.mcp)
        enableMCPServer()

        let controller = MCPServerController(keychainBackend: backend)
        controller.setEnabled(true)
        let started = await waitForObserved(within: .seconds(3)) {
            controller.activeListenerToken == "first-token"
        }
        #expect(started)

        backend.seed("second-token", for: KeychainAccounts.mcp)
        #expect(await controller.loadCurrentToken() == "second-token")
        SettingsPreferences.defaults.set(false, forKey: SettingsKeys.mcpServerEnabled)
        controller.setEnabled(false)
        await controller.shutdown()

        #expect(backend.readCount == 2)
        #expect(!controller.tokenSnapshot.isRefreshing)
        #expect(controller.tokenSnapshot.error == nil)
        #expect(controller.tokenSnapshot.value == "second-token")
    }

    @Test("Nonblocking 1: a rejected second write preserves confirmed presence from the first write")
    func rejectedSecondWritePreservesConfirmedPresenceFromFirstWrite() async {
        let backend = ScriptedKeychainBackend()
        let store = KeyPresenceStore.store(for: backend)
        let account = KeychainAccounts.groq
        let presence = store.presence(for: account)

        store.refresh(account: account)
        let confirmedMissing = await waitForObserved(within: .seconds(1)) { presence.state == .missing }
        #expect(confirmedMissing)

        let firstGate = GateSignal()
        backend.enqueueWriteGate(firstGate)
        backend.setFailWritesAfterSuccesses(1)

        let first = store.beginSaveSecret("valid-first-key", for: account)
        #expect(await waitForGate(firstGate))
        let second = store.beginSaveSecret("rejected-second-key", for: account)

        firstGate.release()
        let firstOK = await first.value
        let secondOK = await second.value

        #expect(firstOK)
        #expect(!secondOK)
        #expect(backend.storedValue(for: account) == "valid-first-key")
        #expect(presence.state == .present)
    }

    @Test("Audit: undoing back to an earlier key after an external save commits the user's restored key")
    func undoBackToEarlierKeyAfterExternalSaveCommitsRestoredKey() async {
        let backend = ScriptedKeychainBackend()
        let drafts = APIKeyDraftStore()
        let store = KeyPresenceStore.store(for: backend)
        let account = KeychainAccounts.groq

        let row = APIKeyRowController(
            account: account,
            verifier: { _, _ in .valid },
            keychainBackend: backend,
            draftStore: drafts
        )
        row.text = "key-A"
        row.commitIfNeeded()
        await row.waitForPendingWrite()
        #expect(backend.storedValue(for: account) == "key-A")

        row.text = "key-B-draft"
        let externalSaved = await store.saveSecret("key-external", for: account)
        #expect(externalSaved)
        #expect(backend.storedValue(for: account) == "key-external")

        row.text = "key-A"
        row.commitEdited()
        await row.waitForPendingWrite()
        #expect(backend.storedValue(for: account) == "key-A")
    }

    @Test(
        "after another writer replaces the key, emptying the field deletes it only when that is the last action",
        arguments: [true, false])
    func emptyingFieldAfterExternalSave(clearsAfterReplacement: Bool) async {
        let backend = ScriptedKeychainBackend()
        let store = KeyPresenceStore.store(for: backend)
        let account = KeychainAccounts.groq
        let row = APIKeyRowController(
            account: account, verifier: { _, _ in .valid }, keychainBackend: backend, draftStore: APIKeyDraftStore())
        row.text = "key-A"
        row.commitIfNeeded()
        await row.waitForPendingWrite()

        row.text = "key-B-draft"
        if !clearsAfterReplacement { row.text = "" }
        #expect(await store.saveSecret("key-external", for: account))
        if clearsAfterReplacement { row.text = "" }
        row.commitEdited()
        row.handlePageHidden()
        await row.waitForPendingWrite()

        #expect(backend.storedValue(for: account) == (clearsAfterReplacement ? "" : "key-external"))
    }

    @Test("a field emptied while loading never deletes a key another row saves afterwards")
    func emptiedFieldWhileLoadingKeepsNewerKeyFromAnotherRow() async {
        let backend = ScriptedKeychainBackend()
        let drafts = APIKeyDraftStore()
        let account = KeychainAccounts.groq
        backend.seed("key-A", for: account)
        drafts.storeFailedDraft("key-B-failed", for: account)
        let row = APIKeyRowController(
            account: account, verifier: { _, _ in .valid }, keychainBackend: backend, draftStore: drafts)
        let other = APIKeyRowController(
            account: account, verifier: { _, _ in .valid }, keychainBackend: backend, draftStore: drafts)
        let gate = GateSignal()
        backend.enqueueReadGate(gate)
        row.syncFromStore()
        #expect(await waitForGate(gate))

        row.text = ""
        other.text = "key-C"
        other.commitNow()
        gate.release()
        await other.waitForPendingWrite()
        #expect(await waitForObserved(within: .seconds(2)) { !row.isLoading && row.savedValue == "key-C" })
        #expect(row.text == "key-C")

        row.handlePageHidden()
        await row.waitForPendingWrite()
        #expect(backend.storedValue(for: account) == "key-C")
    }

    @Test("Decision 4: randomized multi-row sequences always store the user's last saveable action")
    func randomActionSequencesAcrossTwoRowsMatchLastCommittedIntent() async {
        let account = KeychainAccounts.groq
        let seeds: [UInt64] = [11, 29, 47, 73, 101, 137, 199, 251, 307, 409, 521, 643]

        for seed in seeds {
            var rng = SeededRNG(seed: seed)
            let backend = ScriptedKeychainBackend()
            backend.setOperationDelayMicroseconds(150)
            let drafts = APIKeyDraftStore()
            let store = KeyPresenceStore.store(for: backend)

            let rows = [
                APIKeyRowController(
                    account: account,
                    verifier: { _, _ in .valid },
                    keychainBackend: backend,
                    draftStore: drafts
                ),
                APIKeyRowController(
                    account: account,
                    verifier: { _, _ in .valid },
                    keychainBackend: backend,
                    draftStore: drafts
                ),
            ]
            var rowVisible = [true, false]
            var previousText = ["", ""]
            var expectedStored = ""
            var writesFail = false
            var counter = 0

            rows[0].syncFromStore()
            let initialLoaded = await waitForObserved(within: .seconds(1)) { !rows[0].isLoading }
            #expect(initialLoaded)

            func settleAll() async {
                await rows[0].waitForPendingWrite()
                await rows[1].waitForPendingWrite()
                _ = await store.loadSecretResult(for: account)
            }

            for _ in 0..<40 {
                let idx = rng.int(in: 0..<2)
                let row = rows[idx]
                let op = rng.int(in: 0..<11)
                switch op {
                case 0:
                    if !rowVisible[idx] {
                        rowVisible[idx] = true
                        row.syncFromStore()
                    }
                    previousText[idx] = row.text
                    counter += 1
                    row.text = "k-\(seed)-\(counter)"
                case 1:
                    if !rowVisible[idx] {
                        rowVisible[idx] = true
                        row.syncFromStore()
                    }
                    let restore = previousText[idx]
                    previousText[idx] = row.text
                    row.text = restore
                case 2:
                    if rowVisible[idx], !row.isLoading {
                        let candidate = row.text.trimmingCharacters(in: .whitespacesAndNewlines)
                        let wasDirty = row.isDirty
                        row.commitIfNeeded()
                        if wasDirty && !writesFail {
                            expectedStored = candidate
                        }
                    }
                case 3:
                    if rowVisible[idx], !row.isLoading {
                        row.clearSavedKey()
                        if !writesFail {
                            expectedStored = ""
                        }
                    }
                case 4:
                    if rowVisible[idx], row.saveFailed {
                        let candidate = row.text.trimmingCharacters(in: .whitespacesAndNewlines)
                        row.retrySave()
                        if !writesFail {
                            expectedStored = candidate
                        }
                    }
                case 5:
                    if rowVisible[idx] {
                        let willCommitNewEdit = row.hasUnattemptedChange
                        let candidate = row.text.trimmingCharacters(in: .whitespacesAndNewlines)
                        rowVisible[idx] = false
                        row.handlePageHidden()
                        if willCommitNewEdit && !writesFail {
                            expectedStored = candidate
                        }
                    }
                case 6:
                    rowVisible[idx] = true
                    row.syncFromStore()
                case 7:
                    counter += 1
                    let externalValue = rng.int(in: 0..<4) == 0 ? "" : "ext-\(seed)-\(counter)"
                    let saved = await store.saveSecret(externalValue, for: account)
                    if saved {
                        expectedStored = externalValue
                    }
                case 8:
                    store.refresh(account: account)
                case 9:
                    await settleAll()
                    writesFail.toggle()
                    backend.setShouldFailWrites(writesFail)
                case 10:
                    await settleAll()
                    backend.setShouldFailWrites(false)
                    writesFail = false
                    let removed = await store.removeAll()
                    #expect(removed)
                    drafts.clearAll()
                    expectedStored = ""
                    #expect(backend.storedValue(for: account).isEmpty, "seed \(seed) not empty after removeAll")
                default:
                    break
                }
            }

            await settleAll()
            #expect(
                backend.storedValue(for: account) == expectedStored,
                "seed \(seed): expected \(expectedStored), got \(backend.storedValue(for: account))"
            )
            let expectedPresence: KeyPresenceState = expectedStored.isEmpty ? .missing : .present
            let settledPresence = await waitForObserved(within: .seconds(1)) {
                store.presence(for: account).state == expectedPresence
            }
            #expect(settledPresence, "seed \(seed): presence did not match \(expectedPresence)")
        }
    }
}

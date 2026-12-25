import AppKit
import Foundation
import Security
import ServiceManagement
import SwiftUI
import Synchronization
import Testing
import VikyEngineCore

@testable import VikyVoice

private final class SignalGate: @unchecked Sendable {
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

private final class ControlledKeychainBackend: KeychainBackend, @unchecked Sendable {
    private struct State {
        var storage: [String: Data] = [:]
        var readStatusOverride: OSStatus?
        var shouldFailWrites = false
        var shouldFailDeletes = false
        var writeCount = 0
        var deleteCount = 0
        var writeOrder: [String] = []
        var readGates: [SignalGate] = []
        var writeGates: [SignalGate] = []
    }

    private let state = Mutex(State())

    func seed(_ value: String, for account: String) {
        state.withLock { $0.storage[account] = Data(value.utf8) }
    }

    func storedValue(for account: String) -> String {
        state.withLock { current in
            guard let data = current.storage[account] else { return "" }
            return String(data: data, encoding: .utf8) ?? ""
        }
    }

    func setReadStatusOverride(_ status: OSStatus?) {
        state.withLock { $0.readStatusOverride = status }
    }

    func setShouldFailWrites(_ fail: Bool) {
        state.withLock { $0.shouldFailWrites = fail }
    }

    func setShouldFailDeletes(_ fail: Bool) {
        state.withLock { $0.shouldFailDeletes = fail }
    }

    func enqueueReadGate(_ gate: SignalGate) {
        state.withLock { $0.readGates.append(gate) }
    }

    func enqueueWriteGate(_ gate: SignalGate) {
        state.withLock { $0.writeGates.append(gate) }
    }

    var writeCount: Int { state.withLock { $0.writeCount } }
    var deleteCount: Int { state.withLock { $0.deleteCount } }
    var writeOrder: [String] { state.withLock { $0.writeOrder } }

    func copyMatching(_ query: [String: Any]) -> (OSStatus, AnyObject?) {
        let gate: SignalGate? = state.withLock { current in
            current.readGates.isEmpty ? nil : current.readGates.removeFirst()
        }
        gate?.enterAndWait()
        return state.withLock { current in
            if let override = current.readStatusOverride {
                return (override, nil)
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
        let gate: SignalGate? = state.withLock { current in
            current.writeGates.isEmpty ? nil : current.writeGates.removeFirst()
        }
        gate?.enterAndWait()
        return state.withLock { current in
            current.writeCount += 1
            if current.shouldFailWrites { return errSecAuthFailed }
            guard let account = attributes[kSecAttrAccount as String] as? String,
                let data = attributes[kSecValueData as String] as? Data
            else {
                return errSecParam
            }
            if current.storage[account] != nil { return errSecDuplicateItem }
            current.storage[account] = data
            if let text = String(data: data, encoding: .utf8) {
                current.writeOrder.append(text)
            }
            return errSecSuccess
        }
    }

    func update(_ query: [String: Any], _ changes: [String: Any]) -> OSStatus {
        return state.withLock { current in
            current.writeCount += 1
            if current.shouldFailWrites { return errSecAuthFailed }
            guard let account = query[kSecAttrAccount as String] as? String,
                let data = changes[kSecValueData as String] as? Data
            else {
                return errSecParam
            }
            current.storage[account] = data
            if let text = String(data: data, encoding: .utf8) {
                current.writeOrder.append(text)
            }
            return errSecSuccess
        }
    }

    func delete(_ query: [String: Any]) -> OSStatus {
        return state.withLock { current in
            current.deleteCount += 1
            if current.shouldFailDeletes || current.shouldFailWrites { return errSecAuthFailed }
            if let account = query[kSecAttrAccount as String] as? String {
                current.storage.removeValue(forKey: account)
            } else {
                current.storage.removeAll()
            }
            return errSecSuccess
        }
    }
}

@MainActor
@Suite("Key ordering, honesty, login refresh and page reset regressions", .serialized, IsolatedSettings())
struct KeyOrderingAndHonestyTests {
    @Test("Finding 1: Return before initial load completes leaves the stored key intact")
    func untouchedReturnBeforeInitialLoadLeavesSavedKeyIntact() async {
        let backend = ControlledKeychainBackend()
        backend.seed("gsk_existing", for: KeychainAccounts.groq)
        let readGate = SignalGate()
        backend.enqueueReadGate(readGate)

        let controller = APIKeyRowController(
            account: KeychainAccounts.groq,
            verifier: { _, _ in .valid },
            keychainBackend: backend
        )
        controller.syncFromStore()
        #expect(await waitForGate(readGate))

        controller.commitNow()
        await controller.waitForPendingWrite()
        readGate.release()

        let loaded = await waitForObserved(within: .seconds(1)) {
            controller.text == "gsk_existing"
        }
        #expect(loaded)
        #expect(backend.storedValue(for: KeychainAccounts.groq) == "gsk_existing")
        #expect(backend.deleteCount == 0)
        #expect(backend.writeCount == 0)
    }

    @Test("Finding 1: Return on a kept page after another editor updated the key leaves the newer key intact")
    func untouchedReturnAfterHideAndExternalEditLeavesNewerKeyIntact() async {
        let backend = ControlledKeychainBackend()
        backend.seed("gsk_old", for: KeychainAccounts.groq)

        let controller = APIKeyRowController(
            account: KeychainAccounts.groq,
            verifier: { _, _ in .valid },
            keychainBackend: backend
        )
        controller.syncFromStore()
        let firstLoaded = await waitForObserved(within: .seconds(1)) {
            controller.text == "gsk_old"
        }
        #expect(firstLoaded)

        controller.handlePageHidden()
        #expect(controller.text.isEmpty)
        #expect(controller.savedValue.isEmpty)

        backend.seed("gsk_new", for: KeychainAccounts.groq)
        let readGate = SignalGate()
        backend.enqueueReadGate(readGate)

        controller.syncFromStore()
        #expect(await waitForGate(readGate))
        controller.commitNow()
        await controller.waitForPendingWrite()
        readGate.release()

        let reloaded = await waitForObserved(within: .seconds(1)) {
            controller.text == "gsk_new"
        }
        #expect(reloaded)
        #expect(backend.storedValue(for: KeychainAccounts.groq) == "gsk_new")
        #expect(backend.writeCount == 0)
        #expect(backend.deleteCount == 0)
    }

    @Test("Finding 1: untouched Return after load is a no-op while explicit Clear deletes the key")
    func untouchedReturnAfterLoadNoOpsWhileClearDeletes() async {
        let backend = ControlledKeychainBackend()
        backend.seed("gsk_saved", for: KeychainAccounts.groq)

        let controller = APIKeyRowController(
            account: KeychainAccounts.groq,
            verifier: { _, _ in .valid },
            keychainBackend: backend
        )
        controller.syncFromStore()
        let loaded = await waitForObserved(within: .seconds(1)) {
            controller.text == "gsk_saved" && !controller.isLoading
        }
        #expect(loaded)

        controller.commitNow()
        await controller.waitForPendingWrite()
        #expect(backend.writeCount == 0)
        #expect(backend.deleteCount == 0)
        #expect(backend.storedValue(for: KeychainAccounts.groq) == "gsk_saved")

        controller.clearSavedKey()
        await controller.waitForPendingWrite()
        #expect(backend.deleteCount == 1)
        #expect(backend.storedValue(for: KeychainAccounts.groq).isEmpty)
    }

    @Test("Finding 2: overlapping saves for the same account serialize in submission order")
    func overlappingSavesSerializeInSubmissionOrder() async {
        let backend = ControlledKeychainBackend()
        let firstWriteGate = SignalGate()
        backend.enqueueWriteGate(firstWriteGate)

        let store = KeyPresenceStore.store(for: backend)
        let first = store.beginSaveSecret("key-A", for: KeychainAccounts.groq)
        #expect(await waitForGate(firstWriteGate))

        let second = store.beginSaveSecret("key-B", for: KeychainAccounts.groq)
        try? await Task.sleep(for: .milliseconds(40))
        #expect(backend.storedValue(for: KeychainAccounts.groq).isEmpty)

        firstWriteGate.release()
        let firstResult = await first.value
        let secondResult = await second.value

        #expect(firstResult)
        #expect(secondResult)
        #expect(backend.storedValue(for: KeychainAccounts.groq) == "key-B")
        #expect(backend.writeOrder == ["key-A", "key-B"])
    }

    @Test("a refresh queued during a read does not turn a saved key into an empty answer")
    func refreshDuringReadKeepsTheLoadedKey() async {
        let backend = ControlledKeychainBackend()
        backend.seed("saved-key", for: KeychainAccounts.groq)
        let readGate = SignalGate()
        backend.enqueueReadGate(readGate)
        let store = KeyPresenceStore.store(for: backend)

        let load = Task { @MainActor in await store.loadSecretResult(for: KeychainAccounts.groq) }
        #expect(await waitForGate(readGate))
        store.refresh(account: KeychainAccounts.groq)
        readGate.release()

        guard case .loaded(let value, _) = await load.value else {
            Issue.record("a read superseded only by another read must still answer")
            return
        }
        #expect(value == "saved-key")
        #expect(store.presence(for: KeychainAccounts.groq).isPresent)
    }

    @Test("a read overtaken by a save answers with the newly saved key")
    func readOvertakenBySaveAnswersWithTheNewKey() async {
        let backend = ControlledKeychainBackend()
        backend.seed("old-key", for: KeychainAccounts.groq)
        let readGate = SignalGate()
        backend.enqueueReadGate(readGate)
        let store = KeyPresenceStore.store(for: backend)

        let load = Task { @MainActor in await store.loadSecret(for: KeychainAccounts.groq) }
        #expect(await waitForGate(readGate))
        let save = store.beginSaveSecret("new-key", for: KeychainAccounts.groq)
        readGate.release()

        #expect(await save.value)
        #expect(await load.value == "new-key")
    }

    @Test("Finding 2: a delayed earlier write cannot recreate a key after Remove All Data")
    func delayedWriteCannotSurviveRemoveAllData() async {
        let backend = ControlledKeychainBackend()
        let writeGate = SignalGate()
        backend.enqueueWriteGate(writeGate)

        let store = KeyPresenceStore.store(for: backend)
        let inFlightWrite = store.beginSaveSecret("key-in-flight", for: KeychainAccounts.groq)
        let queuedWrite = store.beginSaveSecret("key-queued-before-wipe", for: KeychainAccounts.groq)
        #expect(await waitForGate(writeGate))

        let removalTask = Task { @MainActor in
            await AppDataLocations.removeAllDataDetailedAsync(
                locations: [],
                trashItem: { _ in },
                removeHousekeeping: { _ in },
                removeKeychain: { await store.removeAll() },
                unregisterLoginItem: {},
                clearDefaults: {},
                applyAppearance: {}
            )
        }
        try? await Task.sleep(for: .milliseconds(30))
        writeGate.release()

        _ = await inFlightWrite.value
        let queuedResult = await queuedWrite.value
        let removalResult = await removalTask.value
        #expect(!queuedResult)
        #expect(removalResult.isComplete)
        #expect(backend.storedValue(for: KeychainAccounts.groq).isEmpty)
        #expect(store.presence(for: KeychainAccounts.groq).state == .missing)
    }

    @Test("Finding 3: a failed earlier save never overwrites newer typing")
    func failedCommitDoesNotOverwriteNewerTyping() async {
        let backend = ControlledKeychainBackend()
        backend.setShouldFailWrites(true)
        let writeGate = SignalGate()
        backend.enqueueWriteGate(writeGate)
        let drafts = APIKeyDraftStore()

        let controller = APIKeyRowController(
            account: KeychainAccounts.groq,
            verifier: { _, _ in .valid },
            keychainBackend: backend,
            draftStore: drafts
        )
        controller.text = "key-A"
        controller.commitIfNeeded()
        #expect(await waitForGate(writeGate))

        controller.text = "key-B"
        writeGate.release()
        await controller.waitForPendingWrite()

        #expect(controller.text == "key-B")
        #expect(!controller.saveFailed)
        #expect(controller.isDirty)
        #expect(drafts.draft(for: KeychainAccounts.groq) != "key-A")
    }

    @Test("Finding 3: returning to a failed draft does not clobber fresh typing when async read finishes")
    func asyncSyncWithFailedDraftDoesNotClobberFreshTyping() async {
        let backend = ControlledKeychainBackend()
        backend.seed("key-stored", for: KeychainAccounts.groq)
        let drafts = APIKeyDraftStore()
        drafts.storeFailedDraft("key-failed", for: KeychainAccounts.groq)
        let readGate = SignalGate()
        backend.enqueueReadGate(readGate)

        let controller = APIKeyRowController(
            account: KeychainAccounts.groq,
            verifier: { _, _ in .valid },
            keychainBackend: backend,
            draftStore: drafts
        )
        controller.syncFromStore()
        #expect(await waitForGate(readGate))

        controller.text = "key-fresh"
        readGate.release()

        let settled = await waitForObserved(within: .seconds(1)) {
            controller.savedValue == "key-stored"
        }
        #expect(settled)
        #expect(controller.text == "key-fresh")
        #expect(!controller.saveFailed)
    }

    @Test("Finding 3: repair sheet Done waits for an in-flight Return save and stays open on failure")
    func repairSheetDoneAfterReturnAwaitsPendingWriteAndStaysOpenOnFailure() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let backend = ControlledKeychainBackend()
        backend.setShouldFailWrites(true)
        let writeGate = SignalGate()
        backend.enqueueWriteGate(writeGate)
        let account = KeychainAccounts.groq
        let drafts = APIKeyDraftStore()
        var doneCount = 0

        let hosting = NSHostingView(
            rootView: TransformationAPIKeyRepairSheet(
                account: account,
                providerLabel: "Groq",
                keychainBackend: backend,
                draftStore: drafts,
                verifyAPIKey: { _, _ in .valid },
                onSaved: {},
                onDone: { doneCount += 1 }
            )
            .themed(.folio, colorScheme: .light)
        )
        hosting.sizingOptions = []
        let window = NSWindow(
            contentRect: NSRect(x: 80, y: 80, width: 520, height: 400),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.orderFrontImperceptibly()
        defer { window.close() }

        hosting.frame = NSRect(x: 0, y: 0, width: 520, height: 400)
        hosting.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .milliseconds(50))
        spinRunLoop(0.05)

        let field = try #require(findFirstSecureField(in: hosting))
        field.stringValue = "key-failing-after-return"
        NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: field)
        spinRunLoop(0.05)
        field.sendAction(field.action, to: field.target)
        #expect(await waitForGate(writeGate))

        let doneFrame = try #require(findControlWindowFrame(in: hosting, identifier: "repair-api-key-done"))
        try clickPoint(NSPoint(x: doneFrame.midX, y: doneFrame.midY), in: window)
        spinRunLoop(0.05)
        #expect(doneCount == 0)

        writeGate.release()
        try? await Task.sleep(for: .milliseconds(100))
        spinRunLoop(0.05)
        #expect(doneCount == 0)
        #expect(drafts.draft(for: account) == "key-failing-after-return")
    }

    @Test("Finding 4: Keychain read errors keep confirmed or neutral presence instead of marking missing")
    func keychainReadErrorRetainsConfirmedPresenceInsteadOfMarkingMissing() async {
        let backend = ControlledKeychainBackend()
        backend.seed("gsk_live", for: KeychainAccounts.groq)
        let store = KeyPresenceStore.store(for: backend)
        let presence = store.presence(for: KeychainAccounts.groq)

        store.refresh(account: KeychainAccounts.groq)
        let becamePresent = await waitForObserved(within: .seconds(1)) { presence.state == .present }
        #expect(becamePresent)

        backend.setReadStatusOverride(errSecInteractionNotAllowed)
        store.refresh(account: KeychainAccounts.groq)
        try? await Task.sleep(for: .milliseconds(80))
        #expect(presence.state == .present)

        let unknownPresence = store.presence(for: KeychainAccounts.openai)
        store.refresh(account: KeychainAccounts.openai)
        try? await Task.sleep(for: .milliseconds(80))
        #expect(unknownPresence.state == .unknown)
    }

    @Test("Finding 4: failed clear never publishes missing")
    func failedClearDoesNotPublishMissing() async {
        let backend = ControlledKeychainBackend()
        backend.seed("gsk_live", for: KeychainAccounts.groq)
        let store = KeyPresenceStore.store(for: backend)
        let presence = store.presence(for: KeychainAccounts.groq)

        store.refresh(account: KeychainAccounts.groq)
        let becamePresent = await waitForObserved(within: .seconds(1)) { presence.state == .present }
        #expect(becamePresent)

        backend.setShouldFailDeletes(true)
        let writeTask = store.beginSaveSecret("", for: KeychainAccounts.groq)
        #expect(presence.state == .present)
        let cleared = await writeTask.value
        #expect(!cleared)
        #expect(presence.state == .present)
    }

    @Test("Finding 5: concurrent first-use MCP token loads produce one identical token")
    func concurrentFirstUseMCPTokenLoadsReturnOneIdenticalToken() async {
        let backend = ControlledKeychainBackend()
        let firstWriteGate = SignalGate()
        backend.enqueueWriteGate(firstWriteGate)

        let controller = MCPServerController()
        let loadA = Task { await controller.loadCurrentToken(keychainBackend: backend) }
        #expect(await waitForGate(firstWriteGate))
        let loadB = Task { await controller.loadCurrentToken(keychainBackend: backend) }
        try? await Task.sleep(for: .milliseconds(40))
        firstWriteGate.release()

        let tokenA = await loadA.value
        let tokenB = await loadB.value
        #expect(!tokenA.isEmpty)
        #expect(tokenA == tokenB)
        #expect(backend.storedValue(for: KeychainAccounts.mcp) == tokenA)
        #expect(backend.writeCount == 1)
    }

    @Test("Finding 5: concurrent MCP token rotations serialize in submission order")
    func concurrentMCPTokenRotationsSerialize() async throws {
        let backend = ControlledKeychainBackend()
        backend.seed("initial-token", for: KeychainAccounts.mcp)
        let firstRotateGate = SignalGate()
        backend.enqueueWriteGate(firstRotateGate)

        let controller = MCPServerController()
        let rotateA = Task { try await controller.regenerateTokenAsync(keychainBackend: backend) }
        #expect(await waitForGate(firstRotateGate))
        let rotateB = Task { try await controller.regenerateTokenAsync(keychainBackend: backend) }
        try? await Task.sleep(for: .milliseconds(40))
        firstRotateGate.release()

        let tokenA = try await rotateA.value
        let tokenB = try await rotateB.value
        #expect(tokenA != tokenB)
        #expect(backend.storedValue(for: KeychainAccounts.mcp) == tokenB)
        #expect(controller.tokenSnapshot.value == tokenB)
        await controller.shutdown()
    }

    @Test("Finding 5: MCP listener and published Copy token match on first start, restart, and rotation")
    func mcpListenerAndPublishedTokenMatchAcrossLifecycle() async throws {
        let backend = ControlledKeychainBackend()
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
        #expect(backend.storedValue(for: KeychainAccounts.mcp) == firstToken)

        controller.restart()
        let restarted = await waitForObserved(within: .seconds(3)) {
            if case .running = controller.status, controller.activeListenerToken == firstToken {
                return true
            }
            return false
        }
        #expect(restarted)
        #expect(controller.tokenSnapshot.value == firstToken)

        let rotated = try await controller.regenerateTokenAsync()
        #expect(rotated != firstToken)
        let rotatedRunning = await waitForObserved(within: .seconds(3)) {
            if case .running = controller.status, controller.activeListenerToken == rotated {
                return true
            }
            return false
        }
        #expect(rotatedRunning)
        #expect(controller.tokenSnapshot.value == rotated)
        #expect(backend.storedValue(for: KeychainAccounts.mcp) == rotated)
        await controller.shutdown()
    }

    @Test("Finding 5: MCP token load does not overwrite Keychain on a read error")
    func mcpTokenLoadDoesNotGenerateOnReadError() async {
        let backend = ControlledKeychainBackend()
        backend.seed("existing-mcp-token", for: KeychainAccounts.mcp)
        backend.setReadStatusOverride(errSecInteractionNotAllowed)

        let controller = MCPServerController()
        let token = await controller.loadCurrentToken(keychainBackend: backend)
        #expect(token.isEmpty)
        #expect(backend.writeCount == 0)
        backend.setReadStatusOverride(nil)
        #expect(backend.storedValue(for: KeychainAccounts.mcp) == "existing-mcp-token")
    }

    @Test("Finding 14: LoginItemStore refresh reconciles Launch at login when macOS state changes externally")
    func loginItemRefreshReconcilesPreferenceOnExternalRemoval() async throws {
        let suite = "LoginItemRefreshReconcile.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            LoginItemStore.setProbeForTesting(status: nil)
            defaults.removePersistentDomain(forName: suite)
        }
        defaults.set(true, forKey: SettingsKeys.launchAtLogin)

        LoginItemStore.setProbeForTesting(status: { (true, .notRegistered) })
        LoginItemStore.shared.refresh(defaults: defaults)
        let turnedOff = await waitForObserved(within: .seconds(1)) {
            LoginItemStore.shared.registrationState == .disabled
                && defaults.bool(forKey: SettingsKeys.launchAtLogin) == false
        }
        #expect(turnedOff)

        LoginItemStore.setProbeForTesting(status: { (true, .enabled) })
        LoginItemStore.shared.refresh(defaults: defaults)
        let turnedOn = await waitForObserved(within: .seconds(1)) {
            LoginItemStore.shared.registrationState == .enabled
                && defaults.bool(forKey: SettingsKeys.launchAtLogin) == true
        }
        #expect(turnedOn)
    }

    @Test("Finding 14: a stale login-item refresh probe cannot overwrite a newer refresh")
    func staleLoginItemRefreshCannotOverwriteNewerRefresh() async throws {
        let suite = "LoginItemStaleRefresh.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            LoginItemStore.setProbeForTesting(status: nil)
            defaults.removePersistentDomain(forName: suite)
        }
        defaults.set(true, forKey: SettingsKeys.launchAtLogin)
        let staleGate = SignalGate()
        let probeCalls = Mutex(0)

        LoginItemStore.setProbeForTesting(status: {
            let call = probeCalls.withLock { current -> Int in
                current += 1
                return current
            }
            if call == 1 {
                staleGate.enterAndWait()
                return (true, .enabled)
            }
            return (true, .notRegistered)
        })

        LoginItemStore.shared.refresh(defaults: defaults)
        #expect(await waitForGate(staleGate))

        LoginItemStore.shared.refresh(defaults: defaults)
        let becameDisabled = await waitForObserved(within: .seconds(1)) {
            LoginItemStore.shared.registrationState == .disabled
        }
        #expect(becameDisabled)

        staleGate.release()
        try? await Task.sleep(for: .milliseconds(60))
        #expect(LoginItemStore.shared.registrationState == .disabled)
        #expect(defaults.bool(forKey: SettingsKeys.launchAtLogin) == false)
    }

    @Test("Finding 14: refresh does not fight an in-flight user Launch at login toggle")
    func loginItemRefreshDoesNotFightInFlightUserToggle() async throws {
        let suite = "LoginItemInFlightToggle.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            LoginItemStore.setProbeForTesting(status: nil)
            defaults.removePersistentDomain(forName: suite)
        }
        defaults.set(false, forKey: SettingsKeys.launchAtLogin)
        let updateGate = SignalGate()
        LoginItemStore.setProbeForTesting(
            status: { (true, .notRegistered) },
            update: { requested in
                updateGate.enterAndWait()
                return requested ? .enabled : .disabled
            }
        )

        LoginItemStore.shared.setEnabled(true, defaults: defaults)
        #expect(await waitForGate(updateGate))
        #expect(defaults.bool(forKey: SettingsKeys.launchAtLogin) == true)

        LoginItemStore.shared.refresh(defaults: defaults)
        try? await Task.sleep(for: .milliseconds(40))
        #expect(defaults.bool(forKey: SettingsKeys.launchAtLogin) == true)

        updateGate.release()
        let settled = await waitForObserved(within: .seconds(1)) {
            LoginItemStore.shared.registrationState == .enabled
                && defaults.bool(forKey: SettingsKeys.launchAtLogin) == true
        }
        #expect(settled)
    }

    @Test("Finding 16: RecordingsPane clears missing-audio playback error when hidden")
    func recordingsPaneClearsPlaybackErrorOnHide() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let isolated = IsolatedStore()
        defer { isolated.removeFiles() }
        let playback = LibraryPlaybackController()
        let visibility = PageVisibility(isShown: true)
        let appState = AppState(store: isolated.store)
        let host = NSHostingView(
            rootView: RecordingsListView(store: isolated.store, appState: appState, externalPlayback: playback)
                .environment(\.pageVisibility, visibility)
                .themed(.folio, colorScheme: .light)
        )
        host.sizingOptions = []
        let window = NSWindow(
            contentRect: NSRect(x: 40, y: 40, width: 720, height: 600),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontImperceptibly()
        defer { window.close() }

        host.frame = NSRect(x: 0, y: 0, width: 720, height: 600)
        host.layoutSubtreeIfNeeded()
        spinRunLoop(0.05)

        let missingID = UUID()
        playback.play(id: missingID, urls: [isolated.directory.appending(path: "missing.caf")])
        let errored = await waitForObserved(within: .seconds(1)) {
            playback.playbackError?.id == missingID
        }
        #expect(errored)

        visibility.setShown(false)
        spinRunLoop(0.05)
        #expect(playback.playbackError == nil)
    }

    @Test("Finding 16: RecordingSettingsView cancels in-flight microphone load when hidden")
    func recordingSettingsIgnoresDeviceLoadCompletingWhileHidden() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let isolated = IsolatedStore()
        defer { isolated.removeFiles() }
        let suite = "RecordingHiddenLoad.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("stale-mic", forKey: SettingsKeys.inputDeviceID)

        let loadGate = SignalGate()
        let hooks = MainWindowPageHooks()
        hooks.recordingDeviceLoader = {
            loadGate.enterAndWait()
            return [MicrophoneDevice(id: "stale-mic", name: "Stale Mic", modelID: "stale-model")]
        }
        let visibility = PageVisibility(isShown: true)
        let appState = AppState(store: isolated.store)
        let host = NSHostingView(
            rootView: RecordingSettingsView(appState: appState, defaults: defaults, hooks: hooks)
                .environment(\.pageVisibility, visibility)
                .defaultAppStorage(defaults)
                .themed(.folio, colorScheme: .light)
        )
        host.sizingOptions = []
        let window = NSWindow(
            contentRect: NSRect(x: 40, y: 40, width: 720, height: 600),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontImperceptibly()
        defer { window.close() }

        host.frame = NSRect(x: 0, y: 0, width: 720, height: 600)
        host.layoutSubtreeIfNeeded()
        #expect(await waitForGate(loadGate))

        visibility.setShown(false)
        spinRunLoop(0.05)
        loadGate.release()
        spinRunLoop(0.1)

        #expect(defaults.string(forKey: SettingsKeys.inputDeviceModelID) != "stale-model")
    }

    @Test("Finding 16: HFAddModelRow ignores validation finishing after collapse or page hide")
    func hfAddModelRowIgnoresValidationAfterCollapse() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let isolated = IsolatedStore()
        defer { isolated.removeFiles() }
        let failure = EngineFailure(module: .stt, kind: .recoverable, code: "test", message: "test")
        let localModels = LocalModelStore(lifecycle: .unavailable(failure))
        let validateGate = SignalGate()
        let visibility = PageVisibility(isShown: true)
        let host = NSHostingView(
            rootView: HFAddModelRow(
                store: localModels,
                validateRepo: { ref in
                    validateGate.enterAndWait()
                    return .validated(
                        HFValidator.ValidatedModel(
                            repoID: ref.repoID,
                            variant: "v1",
                            displayName: "Stale Custom Model",
                            sizeLabel: "100 MB",
                            tokenizerNote: nil
                        )
                    )
                }
            )
            .environment(\.pageVisibility, visibility)
            .themed(.folio, colorScheme: .light)
        )
        host.sizingOptions = []
        let window = NSWindow(
            contentRect: NSRect(x: 40, y: 40, width: 640, height: 300),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontImperceptibly()
        defer { window.close() }

        host.frame = NSRect(x: 0, y: 0, width: 640, height: 300)
        host.layoutSubtreeIfNeeded()
        spinRunLoop(0.05)

        let openFrame = try #require(findControlWindowFrame(in: host, identifier: "hf-add-open"))
        try clickPoint(NSPoint(x: openFrame.midX, y: openFrame.midY), in: window)
        spinRunLoop(0.05)

        let field = try #require(findFirstTextField(in: host))
        field.stringValue = "org/stale-whisper"
        NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: field)
        spinRunLoop(0.05)

        let validateFrame = try #require(findControlWindowFrame(in: host, identifier: "hf-add-validate"))
        try clickPoint(NSPoint(x: validateFrame.midX, y: validateFrame.midY), in: window)
        #expect(await waitForGate(validateGate))

        visibility.setShown(false)
        spinRunLoop(0.05)
        validateGate.release()
        try? await Task.sleep(for: .milliseconds(80))
        spinRunLoop(0.05)

        #expect(localModels.customModels.isEmpty)
    }

    private func findFirstTextField(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.isEditable { return field }
        for subview in view.subviews {
            if let found = findFirstTextField(in: subview) { return found }
        }
        return nil
    }

    private func waitForGate(_ gate: SignalGate) async -> Bool {
        await waitForObserved(within: .seconds(2)) { gate.hasEntered }
    }

    private func spinRunLoop(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private func findFirstSecureField(in view: NSView) -> NSSecureTextField? {
        if let field = view as? NSSecureTextField { return field }
        for subview in view.subviews {
            if let found = findFirstSecureField(in: subview) { return found }
        }
        return nil
    }

    private func clickPoint(_ point: NSPoint, in window: NSWindow) throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(
                NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
                )
            )
            window.sendEvent(event)
            spinRunLoop(0.03)
        }
    }
}

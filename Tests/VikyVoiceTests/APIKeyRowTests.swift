import AppKit
import Foundation
import Security
import SwiftUI
import Testing

@testable import VikyVoice

final class FakeKeychainBackend: KeychainBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: Data] = [:]
    var shouldFailWrites = false
    private(set) var writeAttempts = 0

    func copyMatching(_ query: [String: Any]) -> (OSStatus, AnyObject?) {
        lock.lock()
        defer { lock.unlock() }
        guard let account = query[kSecAttrAccount as String] as? String,
            let data = storage[account]
        else {
            return (errSecItemNotFound, nil)
        }
        return (errSecSuccess, data as CFData)
    }

    func add(_ attributes: [String: Any]) -> OSStatus {
        lock.lock()
        defer { lock.unlock() }
        writeAttempts += 1
        if shouldFailWrites { return errSecAuthFailed }
        guard let account = attributes[kSecAttrAccount as String] as? String,
            let data = attributes[kSecValueData as String] as? Data
        else {
            return errSecParam
        }
        if storage[account] != nil { return errSecDuplicateItem }
        storage[account] = data
        return errSecSuccess
    }

    func update(_ query: [String: Any], _ changes: [String: Any]) -> OSStatus {
        lock.lock()
        defer { lock.unlock() }
        writeAttempts += 1
        if shouldFailWrites { return errSecAuthFailed }
        guard let account = query[kSecAttrAccount as String] as? String,
            let data = changes[kSecValueData as String] as? Data
        else {
            return errSecParam
        }
        storage[account] = data
        return errSecSuccess
    }

    func delete(_ query: [String: Any]) -> OSStatus {
        lock.lock()
        defer { lock.unlock() }
        if shouldFailWrites { return errSecAuthFailed }
        if let account = query[kSecAttrAccount as String] as? String {
            storage.removeValue(forKey: account)
        } else {
            storage.removeAll()
        }
        return errSecSuccess
    }

    func storedValue(for account: String) -> String {
        lock.lock()
        defer { lock.unlock() }
        guard let data = storage[account] else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }
}

@MainActor
private final class ControlledVerifier {
    private var pending: [(account: String, key: String, continuation: CheckedContinuation<KeyVerifyResult, Never>)] =
        []
    private(set) var calls: [(account: String, key: String)] = []

    func verify(account: String, key: String) async -> KeyVerifyResult {
        calls.append((account, key))
        return await withCheckedContinuation { continuation in
            pending.append((account, key, continuation))
        }
    }

    func finishNext(with result: KeyVerifyResult) {
        guard !pending.isEmpty else { return }
        let entry = pending.removeFirst()
        entry.continuation.resume(returning: result)
    }
}

@MainActor
@Suite("API key row persistence and verification", .serialized)
struct APIKeyRowTests {
    private func findSecureFields(in view: NSView) -> [NSSecureTextField] {
        var result: [NSSecureTextField] = []
        if let field = view as? NSSecureTextField { result.append(field) }
        for subview in view.subviews { result.append(contentsOf: findSecureFields(in: subview)) }
        return result
    }

    @Test(
        "Suspicion A & Finding 12: a typed API key survives switching panes without pressing Return or blurring and uses the injected verifier"
    )
    func typedKeySurvivesDisappearWithoutBlur() async throws {
        _ = NSApplication.shared
        let backend = FakeKeychainBackend()
        let verifier = ControlledVerifier()
        let drafts = APIKeyDraftStore()
        let toasts = ToastCenter(autoDismissDelay: .seconds(10)) { _ in }

        let view = APIKeysSettingsView(
            verifier: { await verifier.verify(account: $0, key: $1) },
            keychainBackend: backend,
            draftStore: drafts,
            toastCenter: toasts
        )
        .themed(.folio, colorScheme: .light)
        let hosting = NSHostingView(rootView: view)
        hosting.sizingOptions = []
        let window = NSWindow(
            contentRect: NSRect(x: 40, y: 40, width: 640, height: 700),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.orderFrontImperceptibly()
        defer {
            verifier.finishNext(with: .valid)
            window.close()
        }

        hosting.frame = NSRect(x: 0, y: 0, width: 640, height: 700)
        hosting.layoutSubtreeIfNeeded()
        spinRunLoop(0.05)

        let field = try #require(findSecureFields(in: hosting).first)
        field.stringValue = "gsk_typed_before_switch"
        NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: field)
        spinRunLoop(0.05)

        window.contentView = nil
        spinRunLoop(0.05)

        let stored = await waitForObserved(within: .seconds(1)) {
            backend.storedValue(for: KeychainAccounts.groq) == "gsk_typed_before_switch"
        }
        #expect(stored)
        let verified = await waitForObserved(within: .seconds(1)) { verifier.calls.count == 1 }
        #expect(verified)
        #expect(verifier.calls.first?.account == KeychainAccounts.groq)
        #expect(verifier.calls.first?.key == "gsk_typed_before_switch")
        #expect(toasts.current == nil)
    }

    @Test(
        "Finding 1: a failed write during a pane switch preserves the draft in memory, posts a review toast, and retries or discards on return"
    )
    func failedWriteSurvivesPaneSwitchAnnouncesToastAndRetriesOnReturn() async throws {
        _ = NSApplication.shared
        let backend = FakeKeychainBackend()
        backend.shouldFailWrites = true
        let verifier = ControlledVerifier()
        let drafts = APIKeyDraftStore()
        let toasts = ToastCenter(autoDismissDelay: .seconds(10)) { _ in }
        var reviewedAccount: String?

        func makeWindow() -> (NSWindow, NSView) {
            let view = APIKeysSettingsView(
                verifier: { await verifier.verify(account: $0, key: $1) },
                keychainBackend: backend,
                draftStore: drafts,
                toastCenter: toasts,
                onReviewAccount: { reviewedAccount = $0 }
            )
            .themed(.folio, colorScheme: .light)
            let hosting = NSHostingView(rootView: view)
            hosting.sizingOptions = []
            let window = NSWindow(
                contentRect: NSRect(x: 40, y: 40, width: 640, height: 700),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentView = hosting
            window.orderFrontImperceptibly()
            hosting.frame = NSRect(x: 0, y: 0, width: 640, height: 700)
            hosting.layoutSubtreeIfNeeded()
            spinRunLoop(0.08)
            return (window, hosting)
        }

        let (firstWindow, firstHosting) = makeWindow()
        defer { firstWindow.close() }
        let field = try #require(findSecureFields(in: firstHosting).first)
        field.stringValue = "gsk_locked_draft"
        NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: field)
        spinRunLoop(0.05)

        firstWindow.contentView = nil
        spinRunLoop(0.05)

        let draftStored = await waitForObserved(within: .seconds(1)) {
            drafts.draft(for: KeychainAccounts.groq) == "gsk_locked_draft" && toasts.current != nil
        }
        #expect(draftStored)
        #expect(backend.storedValue(for: KeychainAccounts.groq).isEmpty)
        let toast = try #require(toasts.current)
        #expect(toast.kind == .error)
        #expect(toast.actionTitle == "Review")
        toast.action?()
        #expect(reviewedAccount == KeychainAccounts.groq)

        let (returnWindow, returnHosting) = makeWindow()
        defer {
            verifier.finishNext(with: .valid)
            returnWindow.close()
        }
        let restoredField = try #require(findSecureFields(in: returnHosting).first)
        #expect(restoredField.stringValue == "gsk_locked_draft")
        let errorAnchor = try #require(
            findControlWindowFrame(in: returnHosting, identifier: "api-key-save-failed")
        )
        let retryButton = try #require(findLowestButtonWindowFrame(in: returnHosting, inside: errorAnchor))

        backend.shouldFailWrites = false
        try clickPoint(NSPoint(x: retryButton.midX, y: retryButton.midY), in: returnWindow)
        spinRunLoop(0.08)

        let retried = await waitForObserved(within: .seconds(1)) {
            backend.storedValue(for: KeychainAccounts.groq) == "gsk_locked_draft"
                && drafts.draft(for: KeychainAccounts.groq) == nil
                && toasts.current == nil
        }
        #expect(retried)
        let verified = await waitForObserved(within: .seconds(1)) { verifier.calls.count == 1 }
        #expect(verified)

        backend.shouldFailWrites = true
        restoredField.stringValue = "gsk_discard_me"
        NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: restoredField)
        spinRunLoop(0.05)
        returnWindow.contentView = nil
        spinRunLoop(0.05)
        let secondDraftStored = await waitForObserved(within: .seconds(1)) {
            drafts.draft(for: KeychainAccounts.groq) == "gsk_discard_me" && toasts.current?.kind == .error
        }
        #expect(secondDraftStored)

        let (discardWindow, discardHosting) = makeWindow()
        defer { discardWindow.close() }
        let discardAnchor = try #require(
            findControlWindowFrame(in: discardHosting, identifier: "api-key-discard-draft")
        )
        try clickPoint(NSPoint(x: discardAnchor.midX, y: discardAnchor.midY), in: discardWindow)
        spinRunLoop(0.08)

        let discarded = await waitForObserved(within: .seconds(1)) {
            drafts.draft(for: KeychainAccounts.groq) == nil
                && toasts.current == nil
                && findSecureFields(in: discardHosting).first?.stringValue == "gsk_locked_draft"
        }
        #expect(discarded)
    }

    private func spinRunLoop(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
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

    @Test("S17: a failed Keychain write stays dirty and retries cleanly without editing the text")
    func failedSaveRetriesWithoutReEditing() async {
        let backend = FakeKeychainBackend()
        backend.shouldFailWrites = true
        var savedCount = 0
        let controller = APIKeyRowController(
            account: KeychainAccounts.groq,
            onSaved: { savedCount += 1 },
            verifier: { _, _ in .valid },
            keychainBackend: backend
        )

        controller.text = "gsk_retry_me"
        controller.commitIfNeeded()
        await controller.waitForPendingWrite()
        #expect(controller.saveFailed)
        #expect(controller.isDirty)
        #expect(savedCount == 0)
        #expect(backend.storedValue(for: KeychainAccounts.groq).isEmpty)

        backend.shouldFailWrites = false
        controller.commitIfNeeded()
        await controller.waitForPendingWrite()
        #expect(!controller.saveFailed)
        #expect(savedCount == 1)
        #expect(backend.storedValue(for: KeychainAccounts.groq) == "gsk_retry_me")
    }

    @Test("S18: saving a key stores it regardless of probe outcome and reports Checking, valid, rejected, inconclusive")
    func verificationStatesAndPersistence() async {
        let backend = FakeKeychainBackend()
        let verifier = ControlledVerifier()
        var savedCount = 0
        let controller = APIKeyRowController(
            account: KeychainAccounts.openai,
            onSaved: { savedCount += 1 },
            verifier: { await verifier.verify(account: $0, key: $1) },
            keychainBackend: backend
        )

        controller.text = "sk_good"
        controller.commitIfNeeded()
        await controller.waitForPendingWrite()
        #expect(savedCount == 1)
        #expect(backend.storedValue(for: KeychainAccounts.openai) == "sk_good")
        #expect(controller.verification == .checking)

        let startedFirst = await waitForObserved(within: .seconds(1)) { !verifier.calls.isEmpty }
        #expect(startedFirst)
        verifier.finishNext(with: .valid)
        let reachedValid = await waitForObserved(within: .seconds(1)) { controller.verification == .valid }
        #expect(reachedValid)

        controller.text = "sk_bad"
        controller.commitIfNeeded()
        await controller.waitForPendingWrite()
        #expect(backend.storedValue(for: KeychainAccounts.openai) == "sk_bad")
        let startedSecond = await waitForObserved(within: .seconds(1)) { verifier.calls.count == 2 }
        #expect(startedSecond)
        verifier.finishNext(with: .rejected)
        let reachedRejected = await waitForObserved(within: .seconds(1)) { controller.verification == .rejected }
        #expect(reachedRejected)
        #expect(backend.storedValue(for: KeychainAccounts.openai) == "sk_bad")

        controller.text = "sk_offline"
        controller.commitIfNeeded()
        await controller.waitForPendingWrite()
        let startedThird = await waitForObserved(within: .seconds(1)) { verifier.calls.count == 3 }
        #expect(startedThird)
        verifier.finishNext(with: .inconclusive)
        let reachedInconclusive = await waitForObserved(within: .seconds(1)) {
            controller.verification == .inconclusive
        }
        #expect(reachedInconclusive)
        #expect(backend.storedValue(for: KeychainAccounts.openai) == "sk_offline")
    }

    @Test("S18: Custom key is stored but never verified")
    func customKeyIsNeverVerified() async {
        let backend = FakeKeychainBackend()
        let verifier = ControlledVerifier()
        let controller = APIKeyRowController(
            account: KeychainAccounts.custom,
            verifier: { await verifier.verify(account: $0, key: $1) },
            keychainBackend: backend
        )

        controller.text = "custom_secret"
        controller.commitIfNeeded()
        await controller.waitForPendingWrite()
        #expect(backend.storedValue(for: KeychainAccounts.custom) == "custom_secret")
        #expect(controller.verification == .idle)
        #expect(verifier.calls.isEmpty)
    }

    @Test("S18: a stale verification result arriving after an edit or clear is ignored")
    func staleVerificationResultIsIgnored() async {
        let backend = FakeKeychainBackend()
        let verifier = ControlledVerifier()
        let controller = APIKeyRowController(
            account: KeychainAccounts.anthropic,
            verifier: { await verifier.verify(account: $0, key: $1) },
            keychainBackend: backend
        )

        controller.text = "sk-ant-first"
        controller.commitIfNeeded()
        await controller.waitForPendingWrite()
        let started = await waitForObserved(within: .seconds(1)) { verifier.calls.count == 1 }
        #expect(started)

        controller.text = ""
        controller.commitNow()
        await controller.waitForPendingWrite()
        #expect(controller.verification == .idle)

        verifier.finishNext(with: .valid)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(controller.verification == .idle)
    }

    @Test("S18: Anthropic and Google read-only probes map 200, 401 and network errors with fake transport")
    func anthropicAndGoogleReadOnlyProbes() async throws {
        let response: @Sendable (Int, URL) throws -> HTTPURLResponse = { code, url in
            try #require(HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil))
        }

        let anthropicValid = await APIKeyVerifier.verify(account: KeychainAccounts.anthropic, key: "ant-key") { req in
            #expect(req.httpMethod == "GET")
            #expect(req.url?.absoluteString == "https://api.anthropic.com/v1/models")
            #expect(req.value(forHTTPHeaderField: "x-api-key") == "ant-key")
            return (Data(#"{"data":[]}"#.utf8), try response(200, try #require(req.url)))
        }
        #expect(anthropicValid == .valid)

        let anthropicRejected = await APIKeyVerifier.verify(account: KeychainAccounts.anthropic, key: "bad") { req in
            (Data(), try response(401, try #require(req.url)))
        }
        #expect(anthropicRejected == .rejected)

        let googleRejected = await APIKeyVerifier.verify(account: KeychainAccounts.google, key: "bad") { req in
            #expect(req.httpMethod == "GET")
            #expect(req.url?.absoluteString == "https://generativelanguage.googleapis.com/v1beta/models")
            #expect(req.value(forHTTPHeaderField: "x-goog-api-key") == "bad")
            return (
                Data(
                    #"{"error":{"code":400,"message":"API key not valid.","details":[{"reason":"API_KEY_INVALID"}]}}"#
                        .utf8),
                try response(400, try #require(req.url))
            )
        }
        #expect(googleRejected == .rejected)

        let customNeverCalled = await APIKeyVerifier.verify(account: KeychainAccounts.custom, key: "k") { _ in
            Issue.record("Custom key must never send a network probe")
            throw CancellationError()
        }
        #expect(customNeverCalled == .inconclusive)
    }

    @Test("a limited ElevenLabs key that cannot read the account is not called rejected")
    func limitedElevenLabsKeyIsNotRejected() async {
        func verdict(_ body: String) async -> KeyVerifyResult {
            await APIKeyVerifier.verify(account: KeychainAccounts.elevenLabs, key: "test-key") { request in
                let url = try #require(request.url)
                let response = try #require(
                    HTTPURLResponse(url: url, statusCode: 401, httpVersion: nil, headerFields: nil))
                return (Data(body.utf8), response)
            }
        }
        #expect(await verdict(#"{"detail":{"status":"missing_permissions"}}"#) == .inconclusive)
        #expect(await verdict(#"{"detail":{"status":"invalid_api_key"}}"#) == .rejected)
    }

    @Test("clearing drafts forgets every key that could not be saved")
    @MainActor
    func clearingDraftsForgetsUnsavedKeys() {
        let drafts = APIKeyDraftStore()
        drafts.storeFailedDraft("typed-key", for: KeychainAccounts.groq)
        drafts.clearAll()
        #expect(drafts.draft(for: KeychainAccounts.groq) == nil)
    }

    @Test("Finding 3: probes require documented endpoint URLs, JSON payloads, and specific Google invalid-key signals")
    func probesValidateEndpointShapesAndGoogleSignals() async throws {
        let response: @Sendable (Int, URL) throws -> HTTPURLResponse = { code, url in
            try #require(HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil))
        }

        #expect(
            APIKeyVerifier.probeRequest(account: KeychainAccounts.openRouter, key: "k")?.url?.absoluteString
                == "https://openrouter.ai/api/v1/key"
        )
        #expect(
            APIKeyVerifier.probeRequest(account: KeychainAccounts.xai, key: "k")?.url?.absoluteString
                == "https://api.x.ai/v1/api-key"
        )

        let html200 = await APIKeyVerifier.verify(account: KeychainAccounts.anthropic, key: "ant") { req in
            (Data("<html><body>Sign in</body></html>".utf8), try response(200, try #require(req.url)))
        }
        #expect(html200 == .inconclusive)

        let empty200 = await APIKeyVerifier.verify(account: KeychainAccounts.google, key: "g") { req in
            (Data(), try response(200, try #require(req.url)))
        }
        #expect(empty200 == .inconclusive)

        let googleGeneric400 = await APIKeyVerifier.verify(account: KeychainAccounts.google, key: "g") { req in
            (
                Data(#"{"error":{"code":400,"message":"Invalid argument"}}"#.utf8),
                try response(400, try #require(req.url))
            )
        }
        #expect(googleGeneric400 == .inconclusive)

        let googleInvalidKey400 = await APIKeyVerifier.verify(account: KeychainAccounts.google, key: "bad") { req in
            (
                Data(
                    #"{"error":{"code":400,"message":"API key not valid.","details":[{"reason":"API_KEY_INVALID"}]}}"#
                        .utf8),
                try response(400, try #require(req.url))
            )
        }
        #expect(googleInvalidKey400 == .rejected)
    }

    @Test(
        "Finding 3: shipping URLSession transport refuses redirects and validates documented JSON across all 9 providers"
    )
    func shippingTransportRefusesRedirectsAndValidatesAllProviders() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProbeURLProtocol.self]
        let fallbackURL = try #require(URL(string: "https://invalid.local"))
        let makeHTTP: @Sendable (URLRequest, Int, [String: String]?) -> HTTPURLResponse = { request, status, headers in
            let url = request.url ?? fallbackURL
            return HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)
                ?? HTTPURLResponse()
        }

        for account in [
            KeychainAccounts.groq,
            KeychainAccounts.openRouter,
            KeychainAccounts.anthropic,
            KeychainAccounts.google,
        ] {
            StubProbeURLProtocol.reset { request in
                (makeHTTP(request, 302, ["Location": "https://evil.example/steal"]), Data())
            }
            let verdict = await APIKeyVerifier.verify(account: account, key: "secret-key", configuration: config)
            #expect(verdict == .inconclusive)
            #expect(StubProbeURLProtocol.recordedRequests.count == 1)
            #expect(StubProbeURLProtocol.recordedRequests.first?.url?.host != "evil.example")
        }

        StubProbeURLProtocol.reset { request in
            (makeHTTP(request, 200, nil), Data("<html>Captive portal</html>".utf8))
        }
        #expect(
            await APIKeyVerifier.verify(account: KeychainAccounts.groq, key: "k", configuration: config)
                == .inconclusive
        )

        let validCases: [(String, String, String)] = [
            (KeychainAccounts.groq, "https://api.groq.com/openai/v1/models", #"{"data":[]}"#),
            (KeychainAccounts.openai, "https://api.openai.com/v1/models", #"{"data":[]}"#),
            (KeychainAccounts.mistral, "https://api.mistral.ai/v1/models", #"{"data":[]}"#),
            (KeychainAccounts.fireworks, "https://api.fireworks.ai/inference/v1/models", #"{"data":[]}"#),
            (KeychainAccounts.openRouter, "https://openrouter.ai/api/v1/key", #"{"data":{"label":"ok"}}"#),
            (KeychainAccounts.xai, "https://api.x.ai/v1/api-key", #"{"redacted_api_key":"xai-***"}"#),
            (KeychainAccounts.elevenLabs, "https://api.elevenlabs.io/v1/user", #"{"subscription":{}}"#),
            (KeychainAccounts.anthropic, "https://api.anthropic.com/v1/models", #"{"data":[]}"#),
            (KeychainAccounts.google, "https://generativelanguage.googleapis.com/v1beta/models", #"{"models":[]}"#),
        ]

        for (account, expectedURL, body) in validCases {
            StubProbeURLProtocol.reset { request in
                (makeHTTP(request, 200, nil), Data(body.utf8))
            }
            let verdict = await APIKeyVerifier.verify(account: account, key: "valid-key", configuration: config)
            #expect(verdict == .valid)
            #expect(StubProbeURLProtocol.recordedRequests.first?.url?.absoluteString == expectedURL)

            StubProbeURLProtocol.reset { request in
                (makeHTTP(request, 200, nil), Data("{}".utf8))
            }
            let wrongShape = await APIKeyVerifier.verify(account: account, key: "valid-key", configuration: config)
            #expect(wrongShape == .inconclusive)
        }

        StubProbeURLProtocol.reset { request in
            (makeHTTP(request, 403, nil), Data(#"{"error":{"message":"missing scope"}}"#.utf8))
        }
        #expect(
            await APIKeyVerifier.verify(account: KeychainAccounts.openai, key: "scoped", configuration: config)
                == .inconclusive
        )
    }
}

private final class StubProbeURLProtocol: URLProtocol, @unchecked Sendable {
    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var handler: (@Sendable (URLRequest) -> (HTTPURLResponse, Data))?
        var requests: [URLRequest] = []
    }

    private static let state = State()

    static var recordedRequests: [URLRequest] {
        state.lock.withLock { state.requests }
    }

    static func reset(handler: @escaping @Sendable (URLRequest) -> (HTTPURLResponse, Data)) {
        state.lock.withLock {
            state.requests.removeAll()
            state.handler = handler
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let activeHandler = Self.state.lock.withLock { () -> (@Sendable (URLRequest) -> (HTTPURLResponse, Data))? in
            Self.state.requests.append(request)
            return Self.state.handler
        }
        guard let activeHandler else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }
        let (response, data) = activeHandler(request)
        if (300..<400).contains(response.statusCode),
            let location = response.value(forHTTPHeaderField: "Location"),
            let nextURL = URL(string: location)
        {
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: nextURL), redirectResponse: response)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

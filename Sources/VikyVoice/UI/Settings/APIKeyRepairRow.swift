import Foundation
import Observation
import SwiftUI

struct APIKeyAccountInfo: Sendable {
    let account: String
    let label: String
    let voice: Bool
    let transform: Bool
    let speech: Bool
    let supportsVerification: Bool

    static let all: [APIKeyAccountInfo] = [
        APIKeyAccountInfo(
            account: KeychainAccounts.groq, label: "Groq", voice: true, transform: true, speech: false,
            supportsVerification: true),
        APIKeyAccountInfo(
            account: KeychainAccounts.openai, label: "OpenAI", voice: true, transform: true, speech: true,
            supportsVerification: true),
        APIKeyAccountInfo(
            account: KeychainAccounts.elevenLabs, label: "ElevenLabs", voice: true, transform: false, speech: true,
            supportsVerification: true),
        APIKeyAccountInfo(
            account: KeychainAccounts.mistral, label: "Mistral", voice: true, transform: true, speech: false,
            supportsVerification: true),
        APIKeyAccountInfo(
            account: KeychainAccounts.fireworks, label: "Fireworks", voice: true, transform: false, speech: false,
            supportsVerification: true),
        APIKeyAccountInfo(
            account: KeychainAccounts.xai, label: "xAI", voice: true, transform: false, speech: true,
            supportsVerification: true),
        APIKeyAccountInfo(
            account: KeychainAccounts.anthropic, label: "Anthropic", voice: false, transform: true, speech: false,
            supportsVerification: true),
        APIKeyAccountInfo(
            account: KeychainAccounts.google, label: "Google", voice: false, transform: true, speech: true,
            supportsVerification: true),
        APIKeyAccountInfo(
            account: KeychainAccounts.openRouter, label: "OpenRouter", voice: true, transform: true, speech: true,
            supportsVerification: true),
        APIKeyAccountInfo(
            account: KeychainAccounts.custom, label: "Custom", voice: true, transform: false, speech: false,
            supportsVerification: false),
    ]

    static func info(for account: String) -> APIKeyAccountInfo {
        if let found = all.first(where: { $0.account == account }) {
            return found
        }
        return APIKeyAccountInfo(
            account: account,
            label: account.capitalized,
            voice: false,
            transform: false,
            speech: false,
            supportsVerification: false
        )
    }
}

enum APIKeyVerificationState: Equatable, Sendable {
    case idle
    case checking
    case valid
    case rejected
    case inconclusive
}

enum APIKeyVerifier {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)
    typealias VerifyClosure = @Sendable (_ account: String, _ key: String) async -> KeyVerifyResult

    private final class RedirectRefusingDelegate: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest
        ) async -> URLRequest? {
            nil
        }
    }

    static func verify(
        account: String,
        key: String,
        configuration: URLSessionConfiguration? = nil,
        transport: Transport? = nil
    ) async -> KeyVerifyResult {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, APIKeyAccountInfo.info(for: account).supportsVerification else {
            return .inconclusive
        }
        if let transport {
            return await verifyOverHTTP(account: account, key: trimmed, transport: transport)
        }
        let sessionConfig = (configuration?.copy() as? URLSessionConfiguration) ?? .ephemeral
        sessionConfig.timeoutIntervalForRequest = 10
        sessionConfig.timeoutIntervalForResource = 10
        sessionConfig.httpCookieStorage = nil
        sessionConfig.urlCache = nil
        return await verifyOverHTTP(account: account, key: trimmed) { request in
            let session = URLSession(configuration: sessionConfig)
            defer { session.finishTasksAndInvalidate() }
            let delegate = RedirectRefusingDelegate()
            return try await session.data(for: request, delegate: delegate)
        }
    }

    static func probeRequest(account: String, key: String) -> URLRequest? {
        switch account {
        case KeychainAccounts.groq:
            return bearerRequest("https://api.groq.com/openai/v1/models", key: key)
        case KeychainAccounts.openai:
            return bearerRequest("https://api.openai.com/v1/models", key: key)
        case KeychainAccounts.mistral:
            return bearerRequest("https://api.mistral.ai/v1/models", key: key)
        case KeychainAccounts.fireworks:
            return bearerRequest("https://api.fireworks.ai/inference/v1/models", key: key)
        case KeychainAccounts.openRouter:
            return bearerRequest("https://openrouter.ai/api/v1/key", key: key)
        case KeychainAccounts.xai:
            return bearerRequest("https://api.x.ai/v1/api-key", key: key)
        case KeychainAccounts.elevenLabs:
            guard let url = URL(string: "https://api.elevenlabs.io/v1/user") else { return nil }
            var request = URLRequest(url: url, timeoutInterval: 10)
            request.httpMethod = "GET"
            request.setValue(key, forHTTPHeaderField: "xi-api-key")
            return request
        case KeychainAccounts.anthropic:
            guard let url = URL(string: "https://api.anthropic.com/v1/models") else { return nil }
            var request = URLRequest(url: url, timeoutInterval: 10)
            request.httpMethod = "GET"
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            return request
        case KeychainAccounts.google:
            guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models") else { return nil }
            var request = URLRequest(url: url, timeoutInterval: 10)
            request.httpMethod = "GET"
            request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
            return request
        default:
            return nil
        }
    }

    private static func bearerRequest(_ urlString: String, key: String) -> URLRequest? {
        guard let url = URL(string: urlString) else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpMethod = "GET"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        return request
    }

    private static func verifyOverHTTP(account: String, key: String, transport: Transport) async -> KeyVerifyResult {
        guard let request = probeRequest(account: account, key: key) else { return .inconclusive }
        do {
            let (data, response) = try await transport(request)
            guard let http = response as? HTTPURLResponse else { return .inconclusive }
            if let expectedHost = request.url?.host?.lowercased(),
                let actualHost = http.url?.host?.lowercased(),
                actualHost != expectedHost
            {
                return .inconclusive
            }
            if (200..<300).contains(http.statusCode) {
                return isValidSuccessPayload(account: account, data: data) ? .valid : .inconclusive
            }
            if http.statusCode == 401 {
                if account == KeychainAccounts.elevenLabs, isMissingElevenLabsPermission(data) { return .inconclusive }
                if data.isEmpty || jsonObject(from: data) != nil { return .rejected }
                return .inconclusive
            }
            if account == KeychainAccounts.google && (http.statusCode == 400 || http.statusCode == 403) {
                return GoogleAPIErrorSignal.isInvalidKey(data: data) ? .rejected : .inconclusive
            }
            return .inconclusive
        } catch {
            return .inconclusive
        }
    }

    private static func isMissingElevenLabsPermission(_ data: Data) -> Bool {
        let detail = jsonObject(from: data)?["detail"] as? [String: Any]
        return detail?["status"] as? String == "missing_permissions"
    }

    private static func jsonObject(from data: Data) -> [String: Any]? {
        guard !data.isEmpty,
            let parsed = try? JSONSerialization.jsonObject(with: data),
            let object = parsed as? [String: Any]
        else {
            return nil
        }
        return object
    }

    private static func isValidSuccessPayload(account: String, data: Data) -> Bool {
        guard let object = jsonObject(from: data) else { return false }
        switch account {
        case KeychainAccounts.groq,
            KeychainAccounts.openai,
            KeychainAccounts.mistral,
            KeychainAccounts.fireworks,
            KeychainAccounts.anthropic:
            return object["data"] is [Any]
        case KeychainAccounts.openRouter:
            return object["data"] is [String: Any]
        case KeychainAccounts.xai:
            return object["api_key_id"] is String || object["redacted_api_key"] is String
        case KeychainAccounts.elevenLabs:
            return object["subscription"] is [String: Any]
                || object["user_id"] is String
                || object["xi_api_key"] is String
        case KeychainAccounts.google:
            return object["models"] is [Any]
        default:
            return false
        }
    }
}

@MainActor
@Observable
final class APIKeyDraftStore {
    static let shared = APIKeyDraftStore()

    private struct Entry {
        var draft: String
        var toastID: UUID?
        var clearToast: (@MainActor (UUID) -> Void)?
    }

    private var entries: [String: Entry] = [:]

    func draft(for account: String) -> String? {
        entries[account]?.draft
    }

    func storeFailedDraft(
        _ draft: String,
        for account: String,
        toastID: UUID? = nil,
        clearToast: (@MainActor (UUID) -> Void)? = nil
    ) {
        let existing = entries[account]
        entries[account] = Entry(
            draft: draft,
            toastID: toastID ?? existing?.toastID,
            clearToast: clearToast ?? existing?.clearToast
        )
    }

    @discardableResult
    func clearFailedDraft(for account: String) -> UUID? {
        guard let removed = entries.removeValue(forKey: account) else { return nil }
        if let toastID = removed.toastID {
            removed.clearToast?(toastID)
        }
        return removed.toastID
    }

    func clearAll() {
        let existing = Array(entries.values)
        entries.removeAll()
        for entry in existing {
            if let toastID = entry.toastID {
                entry.clearToast?(toastID)
            }
        }
    }
}

@MainActor
@Observable
final class APIKeyRowController {
    let info: APIKeyAccountInfo
    var text: String {
        didSet {
            guard text != oldValue, !isSettingText else { return }
            handleEdit()
        }
    }
    private var confirmedValue: String? {
        didSet {
            guard confirmedValue != nil else { return }
            replacedExternally = false
            clearsReplacedKey = false
        }
    }
    var savedValue: String { confirmedValue ?? "" }
    private(set) var isLoading = false
    private(set) var verification: APIKeyVerificationState = .idle

    @ObservationIgnored private let onSaved: () -> Void
    @ObservationIgnored private let verifier: APIKeyVerifier.VerifyClosure
    @ObservationIgnored private let keyStore: KeyPresenceStore
    private let draftStore: APIKeyDraftStore
    @ObservationIgnored private let onFailedDisappear: (@MainActor (_ account: String, _ label: String) -> UUID?)?
    @ObservationIgnored private let onClearToast: (@MainActor (UUID) -> Void)?
    private var pendingSaveValue: String?
    private var hasUnattemptedEdit = false
    private var clearsReplacedKey = false
    @ObservationIgnored private var replacedExternally = false
    @ObservationIgnored private var isHidden = false
    @ObservationIgnored private var isSettingText = false
    @ObservationIgnored private var writeID: UInt64 = 0
    @ObservationIgnored private var writeTask: Task<Void, Never>?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var verificationTask: Task<Void, Never>?
    @ObservationIgnored private var mutationObserverID: UUID?

    init(
        account: String,
        onSaved: @escaping () -> Void = {},
        verifier: @escaping APIKeyVerifier.VerifyClosure = { await APIKeyVerifier.verify(account: $0, key: $1) },
        keychainBackend: (any KeychainBackend)? = nil,
        draftStore: APIKeyDraftStore? = nil,
        onFailedDisappear: (@MainActor (_ account: String, _ label: String) -> UUID?)? = nil,
        onClearToast: (@MainActor (UUID) -> Void)? = nil
    ) {
        let info = APIKeyAccountInfo.info(for: account)
        let resolvedKeyStore =
            if let keychainBackend {
                KeyPresenceStore.store(for: keychainBackend)
            } else {
                KeyPresenceStore.currentStore()
            }
        let resolvedDraftStore = draftStore ?? APIKeyDraftStore()
        self.info = info
        self.keyStore = resolvedKeyStore
        self.draftStore = resolvedDraftStore
        self.onSaved = onSaved
        self.verifier = verifier
        self.onFailedDisappear = onFailedDisappear
        self.onClearToast = onClearToast
        self.text = resolvedDraftStore.draft(for: account) ?? ""
        self.mutationObserverID = resolvedKeyStore.observeMutations { [weak self] changedAccount in
            self?.handleStoreMutation(account: changedAccount)
        }
    }

    isolated deinit {
        if let id = mutationObserverID {
            keyStore.removeMutationObserver(id)
        }
    }

    private var baselineValue: String? {
        pendingSaveValue ?? confirmedValue
    }

    private var trimmedText: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var hasPendingWrite: Bool {
        writeTask != nil
    }

    var hasUnattemptedChange: Bool {
        guard hasUnattemptedEdit else { return false }
        if let baseline = baselineValue {
            return trimmedText != baseline
        }
        return !trimmedText.isEmpty || clearsReplacedKey
    }

    var saveFailed: Bool {
        !hasUnattemptedEdit && pendingSaveValue == nil && draftStore.draft(for: info.account) != nil
    }

    var isDirty: Bool {
        hasUnattemptedChange || saveFailed
    }

    func commitEdited() {
        guard !isLoading, hasUnattemptedChange else { return }
        isHidden = false
        startCommit(rawDraft: text, announceFailureIfHidden: false)
    }

    func commitIfNeeded() {
        guard !isLoading, isDirty else { return }
        isHidden = false
        startCommit(rawDraft: text, announceFailureIfHidden: false)
    }

    func commitNow() {
        commitEdited()
    }

    func retrySave() {
        guard let draft = draftStore.draft(for: info.account) else { return }
        isHidden = false
        setTextProgrammatically(draft)
        startCommit(rawDraft: draft, announceFailureIfHidden: false)
    }

    func clearSavedKey() {
        guard !isLoading else { return }
        isHidden = false
        hasUnattemptedEdit = false
        cancelVerification()
        setTextProgrammatically("")
        clearDraftAndToast()
        if baselineValue != "" {
            startCommit(rawDraft: "", announceFailureIfHidden: false)
        }
    }

    func waitForPendingWrite() async {
        while let pending = writeTask {
            await pending.value
        }
    }

    private func setTextProgrammatically(_ value: String) {
        guard text != value else { return }
        isSettingText = true
        text = value
        isSettingText = false
    }

    private func clearDraftAndToast() {
        if let toastID = draftStore.clearFailedDraft(for: info.account) {
            onClearToast?(toastID)
        }
    }

    private func handleStoreMutation(account changedAccount: String?) {
        if changedAccount == nil {
            draftStore.clearAll()
            confirmedValue = ""
            if !hasUnattemptedEdit && pendingSaveValue == nil {
                setTextProgrammatically("")
                cancelVerification()
            }
            return
        }
        guard changedAccount == info.account else { return }
        clearDraftAndToast()
        guard pendingSaveValue == nil else { return }
        if confirmedValue != nil { replacedExternally = true }
        clearsReplacedKey = false
        confirmedValue = nil
        if trimmedText.isEmpty { hasUnattemptedEdit = false }
        if !isHidden && !hasUnattemptedEdit {
            syncFromStore()
        }
    }

    private func startCommit(rawDraft: String, announceFailureIfHidden: Bool) {
        let trimmed = rawDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        loadTask?.cancel()
        loadTask = nil
        isLoading = false

        writeID &+= 1
        let activeWriteID = writeID
        pendingSaveValue = trimmed
        hasUnattemptedEdit = false
        cancelVerification()
        clearDraftAndToast()

        let account = info.account
        let label = info.label
        let supportsVerification = info.supportsVerification
        let store = keyStore
        let draftStore = self.draftStore
        let onSaved = self.onSaved
        let onFailedDisappear = self.onFailedDisappear
        let onClearToast = self.onClearToast
        let verifier = self.verifier
        let previousWriteTask = writeTask

        let saveTask = store.beginSaveSecret(trimmed, for: account)
        writeTask = Task { @MainActor [weak self] in
            await previousWriteTask?.value
            let stored = await saveTask.value
            if let self {
                let isLatest = self.writeID == activeWriteID
                if stored {
                    self.confirmedValue = trimmed
                    if isLatest {
                        self.writeTask = nil
                        self.pendingSaveValue = nil
                        if !self.hasUnattemptedEdit {
                            if self.isHidden {
                                self.clearCleanSecretMemory()
                            } else {
                                self.setTextProgrammatically(trimmed)
                            }
                            self.clearDraftAndToast()
                            onSaved()
                            if trimmed.isEmpty || !supportsVerification {
                                self.cancelVerification()
                            } else {
                                self.startVerification(for: trimmed)
                            }
                        } else {
                            onSaved()
                        }
                    } else {
                        onSaved()
                    }
                    return
                }
                guard isLatest else { return }
                self.writeTask = nil
                self.pendingSaveValue = nil
                guard !self.hasUnattemptedEdit else { return }
                self.cancelVerification()
                if announceFailureIfHidden || self.isHidden {
                    let toastID = onFailedDisappear?(account, label)
                    draftStore.storeFailedDraft(rawDraft, for: account, toastID: toastID, clearToast: onClearToast)
                } else {
                    draftStore.storeFailedDraft(rawDraft, for: account, clearToast: onClearToast)
                }
                if self.isHidden {
                    self.clearCleanSecretMemory()
                }
                return
            }
            if stored {
                if let toastID = draftStore.clearFailedDraft(for: account) {
                    onClearToast?(toastID)
                }
                onSaved()
                if !trimmed.isEmpty && supportsVerification {
                    _ = await verifier(account, trimmed)
                }
                return
            }
            if announceFailureIfHidden {
                let toastID = onFailedDisappear?(account, label)
                draftStore.storeFailedDraft(rawDraft, for: account, toastID: toastID, clearToast: onClearToast)
            } else {
                draftStore.storeFailedDraft(rawDraft, for: account, clearToast: onClearToast)
            }
        }
    }

    private func clearCleanSecretMemory() {
        cancelVerification()
        setTextProgrammatically("")
        if confirmedValue != nil { confirmedValue = nil }
        replacedExternally = false
        clearsReplacedKey = false
        hasUnattemptedEdit = false
    }

    func handleDisappear() {
        guard !isHidden else { return }
        isHidden = true
        loadTask?.cancel()
        loadTask = nil
        isLoading = false
        if hasUnattemptedChange {
            startCommit(rawDraft: text, announceFailureIfHidden: true)
        } else if !hasPendingWrite {
            clearCleanSecretMemory()
        }
    }

    func handlePageHidden() {
        handleDisappear()
    }

    func syncFromStore() {
        isHidden = false
        cancelVerification()
        if !hasUnattemptedEdit && pendingSaveValue == nil {
            if let pending = draftStore.draft(for: info.account) {
                setTextProgrammatically(pending)
            } else if text != savedValue {
                setTextProgrammatically(savedValue)
            }
        }
        loadTask?.cancel()
        isLoading = true
        let account = info.account
        let store = keyStore
        let pendingWrite = writeTask
        loadTask = Task { @MainActor [weak self] in
            await pendingWrite?.value
            guard !Task.isCancelled, let self else { return }
            var result = await store.loadSecretResult(for: account)
            while case .stale = result, !Task.isCancelled {
                result = await store.loadSecretResult(for: account)
            }
            guard !Task.isCancelled else { return }
            self.loadTask = nil
            self.isLoading = false
            switch result {
            case .stale, .failed:
                return
            case .loaded(let current, _):
                if self.confirmedValue != current { self.confirmedValue = current }
            case .notFound:
                if self.confirmedValue != "" { self.confirmedValue = "" }
            }
            guard !self.hasUnattemptedEdit, self.pendingSaveValue == nil else { return }
            if let pending = self.draftStore.draft(for: account) {
                self.setTextProgrammatically(pending)
            } else {
                self.setTextProgrammatically(self.savedValue)
            }
        }
    }

    func discardEdits() {
        isHidden = false
        hasUnattemptedEdit = false
        cancelVerification()
        clearDraftAndToast()
        if let confirmedValue {
            setTextProgrammatically(confirmedValue)
        } else {
            setTextProgrammatically("")
            if !isLoading && !hasPendingWrite {
                syncFromStore()
            }
        }
    }

    func cancelVerification() {
        verificationTask?.cancel()
        verificationTask = nil
        if verification != .idle {
            verification = .idle
        }
    }

    private func handleEdit() {
        isHidden = false
        cancelVerification()
        if !isLoading, let baseline = baselineValue, trimmedText == baseline {
            hasUnattemptedEdit = false
            if pendingSaveValue == nil {
                clearDraftAndToast()
            }
        } else {
            hasUnattemptedEdit = true
            clearsReplacedKey = replacedExternally && trimmedText.isEmpty
        }
    }

    private func startVerification(for key: String) {
        verificationTask?.cancel()
        verification = .checking
        let account = info.account
        let verifier = self.verifier
        verificationTask = Task { [weak self] in
            let result = await verifier(account, key)
            guard !Task.isCancelled, let self else { return }
            guard self.trimmedText == key else { return }
            self.verification =
                switch result {
                case .valid: .valid
                case .rejected: .rejected
                case .inconclusive: .inconclusive
                }
        }
    }
}

struct APIKeyRepairRow: View {
    let showCapabilities: Bool
    @State private var ownedController: APIKeyRowController?
    private let externalController: APIKeyRowController?

    init(
        account: String,
        onSaved: @escaping () -> Void = {},
        showCapabilities: Bool = false,
        verifier: @escaping APIKeyVerifier.VerifyClosure = { await APIKeyVerifier.verify(account: $0, key: $1) },
        keychainBackend: (any KeychainBackend)? = nil,
        draftStore: APIKeyDraftStore? = nil,
        onFailedDisappear: (@MainActor (_ account: String, _ label: String) -> UUID?)? = nil,
        onClearToast: (@MainActor (UUID) -> Void)? = nil
    ) {
        self.showCapabilities = showCapabilities
        self.externalController = nil
        self._ownedController = State(
            initialValue: APIKeyRowController(
                account: account,
                onSaved: onSaved,
                verifier: verifier,
                keychainBackend: keychainBackend,
                draftStore: draftStore,
                onFailedDisappear: onFailedDisappear,
                onClearToast: onClearToast
            )
        )
    }

    init(
        controller: APIKeyRowController,
        showCapabilities: Bool = false
    ) {
        self.showCapabilities = showCapabilities
        self.externalController = controller
        self._ownedController = State(initialValue: nil)
    }

    var body: some View {
        if let controller = externalController ?? ownedController {
            APIKeyRepairRowBody(controller: controller, showCapabilities: showCapabilities)
        }
    }
}

private struct APIKeyRepairRowBody: View {
    @Environment(\.theme) private var theme
    @Environment(\.pageVisibility) private var pageVisibility
    @Bindable var controller: APIKeyRowController
    let showCapabilities: Bool

    private var showsStatus: Bool {
        controller.saveFailed || controller.verification != .idle
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 14) {
                HStack(spacing: 8) {
                    Text(controller.info.label)
                        .textRole(.row)
                        .foregroundStyle(.ink(.title))
                    if showCapabilities {
                        APIKeyCapabilityBadges(info: controller.info)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                EntryField(
                    placeholder: "API key",
                    text: $controller.text,
                    isSecure: true,
                    width: 224,
                    clearable: true,
                    onFocusChange: { focused in
                        if !focused { controller.commitEdited() }
                    },
                    onCommit: {
                        controller.commitEdited()
                    },
                    onClear: {
                        controller.clearSavedKey()
                    }
                )
                .layoutPriority(1)
                .accessibilityLabel("\(controller.info.label) API key")
            }
            .padding(.top, theme.metrics.rowVerticalPadding)
            .padding(.bottom, showsStatus ? 5 : theme.metrics.rowVerticalPadding)
            .frame(minHeight: showsStatus ? theme.metrics.controlHeight + 12 : theme.metrics.rowMinHeight)

            statusBanner
        }
        .settingFocus(.apiKey(controller.info.account))
        .onPageAppear {
            controller.syncFromStore()
        }
        .onPageHidden {
            controller.handlePageHidden()
        }
        .onDisappear {
            if pageVisibility?.wasEverShown ?? true {
                controller.handleDisappear()
            }
        }
    }

    @ViewBuilder
    private var statusBanner: some View {
        if controller.saveFailed {
            HStack(spacing: 8) {
                InlineStatus(.error, "Not saved — Keychain write failed", actionTitle: "Retry") {
                    controller.retrySave()
                }
                .libraryControlID("api-key-save-failed")
                ActionButton("Discard") {
                    controller.discardEdits()
                }
                .libraryControlID("api-key-discard-draft")
            }
            .padding(.bottom, 10)
        } else {
            switch controller.verification {
            case .idle:
                EmptyView()
            case .checking:
                InlineStatus(.working, "Checking…")
                    .padding(.bottom, 10)
            case .valid:
                InlineStatus(.success, "Key works")
                    .padding(.bottom, 10)
            case .rejected:
                InlineStatus(.error, "Key rejected")
                    .padding(.bottom, 10)
            case .inconclusive:
                InlineStatus(.warning, "Couldn't check")
                    .padding(.bottom, 10)
            }
        }
    }
}

private struct APIKeyCapabilityBadges: View {
    @Environment(\.theme) private var theme
    let info: APIKeyAccountInfo

    var body: some View {
        HStack(spacing: 4) {
            if info.voice { badge("mic", help: "Speech to text") }
            if info.transform { badge("wand.and.stars", help: "Text transformations") }
            if info.speech { badge("headphones", help: "Text to speech") }
        }
    }

    private func badge(_ systemName: String, help: String) -> some View {
        let radius: CGFloat = theme.id == .folio ? 7 : 6
        return Image(systemName: systemName)
            .iconRole(.inline)
            .foregroundStyle(.ink(.label))
            .frame(width: 22, height: 22)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(.fill(.badgeFill))
            )
            .help(help)
            .accessibilityLabel(help)
    }
}

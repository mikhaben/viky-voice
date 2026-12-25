import Foundation
import Observation

@MainActor
@Observable
final class CloudKeySetup {
    static let providers = STTProviderKind.allCases.filter(\.needsAPIKey)
    static let unverifiedNotice = "Couldn't verify the key (offline?) — saved anyway."

    var provider: STTProviderKind = .groq {
        didSet { if provider != oldValue { problem = nil } }
    }
    var key = "" {
        didSet { if key != oldValue { problem = nil } }
    }
    private(set) var problem: String?
    private(set) var notice: String?
    private(set) var isVerifying = false

    private let verify: (STTProviderKind, String) async -> KeyVerifyResult
    private let select: @MainActor (STTProviderKind) -> Void

    init(
        verify: @escaping (STTProviderKind, String) async -> KeyVerifyResult = { await $0.verifyAPIKey($1) },
        select: @escaping @MainActor (STTProviderKind) -> Void
    ) {
        self.verify = verify
        self.select = select
    }

    var trimmedKey: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }

    func submit() async -> Bool {
        let provider = provider
        let key = trimmedKey
        guard !isVerifying, !key.isEmpty else { return false }
        let keyStore = KeyPresenceStore.currentStore()
        isVerifying = true
        defer { isVerifying = false }
        let result = await verify(provider, key)
        guard self.provider == provider, trimmedKey == key else { return false }
        guard result != .rejected else {
            problem = "This key was rejected by \(provider.label). Check it and try again."
            return false
        }
        guard await keyStore.saveSecret(key, for: provider.keychainAccount) else {
            problem = "Couldn't save the key to your Keychain. Unlock it, then try again."
            return false
        }
        _ = APIKeyDraftStore.shared.clearFailedDraft(for: provider.keychainAccount)
        notice = result == .inconclusive ? Self.unverifiedNotice : nil
        problem = nil
        self.key = ""
        select(provider)
        return true
    }
}

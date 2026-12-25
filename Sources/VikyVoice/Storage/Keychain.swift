import Foundation
import Security

enum KeychainReadResult: Equatable, Sendable {
    case value(String)
    case notFound
    case failed(OSStatus)
}

protocol KeychainBackend: Sendable {
    func copyMatching(_ query: [String: Any]) -> (OSStatus, AnyObject?)
    func add(_ attributes: [String: Any]) -> OSStatus
    func update(_ query: [String: Any], _ changes: [String: Any]) -> OSStatus
    func delete(_ query: [String: Any]) -> OSStatus
}

struct SystemKeychain: KeychainBackend {
    func copyMatching(_ query: [String: Any]) -> (OSStatus, AnyObject?) {
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return (status, result)
    }

    func add(_ attributes: [String: Any]) -> OSStatus {
        SecItemAdd(attributes as CFDictionary, nil)
    }

    func update(_ query: [String: Any], _ changes: [String: Any]) -> OSStatus {
        SecItemUpdate(query as CFDictionary, changes as CFDictionary)
    }

    func delete(_ query: [String: Any]) -> OSStatus {
        SecItemDelete(query as CFDictionary)
    }
}

struct TestHostKeychainRefusal: KeychainBackend {
    static func message(_ operation: String, _ query: [String: Any]) -> String {
        let account = query[kSecAttrAccount as String] as? String ?? "every account"
        return "Keychain \(operation) for \(account) reached the login keychain from a test host. "
            + "Run the test inside Keychain.$backend.withValue(_:) with a fake backend."
    }

    func copyMatching(_ query: [String: Any]) -> (OSStatus, AnyObject?) {
        preconditionFailure(Self.message("read", query))
    }

    func add(_ attributes: [String: Any]) -> OSStatus {
        preconditionFailure(Self.message("add", attributes))
    }

    func update(_ query: [String: Any], _ changes: [String: Any]) -> OSStatus {
        preconditionFailure(Self.message("update", query))
    }

    func delete(_ query: [String: Any]) -> OSStatus {
        preconditionFailure(Self.message("delete", query))
    }
}

/// Minimal SecItem wrapper for API keys — generic password class, service = bundle id,
/// account = provider name ("groq" / "elevenlabs" / "custom").
enum Keychain {
    @TaskLocal static var backend: any KeychainBackend =
        Store.testProcessDataRoot == nil ? SystemKeychain() : TestHostKeychainRefusal()
    @TaskLocal static var suppressPresenceNotification = false

    private static var service: String {
        Bundle.main.bundleIdentifier ?? "com.mikeben.vikyvoice"
    }

    /// Stores `value` for `account`, or clears the slot when `value` is whitespace-only. Returns
    /// whether the new value is verifiably on disk: the write adds the item, or updates it in place
    /// when one already exists, and never deletes the existing item first — so a rejected write
    /// (locked keychain, ACL rejection) leaves the previous key intact instead of dropping it.
    /// Success is gated on a matching read-back; clearing returns true only once the slot is
    /// verifiably empty.
    @discardableResult
    static func set(_ value: String, account: String) -> Bool {
        // Keys arrive from paste-prone settings fields — a trailing newline/space would ride into
        // the auth header and turn a valid key into an opaque 401. Whitespace-only means "no key"
        // and falls through to the delete.
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        guard !value.isEmpty else {
            // Clearing is only truthfully done if the slot is now empty — a locked keychain can fail
            // the delete and leave the old secret in place, which must not report success.
            let deleteStatus = backend.delete(query)
            if deleteStatus == errSecSuccess || deleteStatus == errSecItemNotFound {
                if !suppressPresenceNotification {
                    KeyPresenceStore.notifyWrite(account: account, hasKey: false, backend: backend)
                }
                Log.event(.storage, .info, "keychain.clear account=\(account) outcome=ok")
                return true
            }
            Log.event(.storage, .error, "keychain.clear account=\(account) status=\(deleteStatus) outcome=failed")
            return false
        }
        // Add first; update in place on a duplicate. The existing item is never removed before the
        // new value lands, so there's no window where a failed write leaves the slot empty.
        let data = Data(value.utf8)
        var attributes = query
        attributes[kSecValueData as String] = data
        var status = backend.add(attributes)
        if status == errSecDuplicateItem {
            status = backend.update(query, [kSecValueData as String: data])
        }
        // SecItemAdd/Update can report success against a locked keychain that stored nothing
        // retrievable, so only a matching read-back proves the write.
        if status == errSecSuccess, case .value(let readBack) = read(account: account), readBack == value {
            if !suppressPresenceNotification {
                KeyPresenceStore.notifyWrite(account: account, hasKey: true, backend: backend)
            }
            Log.event(.storage, .info, "keychain.set account=\(account) outcome=ok")
            return true
        }
        if status == errSecSuccess {
            // Accepted but the read-back doesn't match — the stored contents are now unknown.
            Log.event(.storage, .fault, "keychain.set account=\(account) outcome=unverified")
        } else {
            // Rejected outright, so the add/update never touched the existing item.
            Log.event(.storage, .error, "keychain.set account=\(account) status=\(status) outcome=rejected")
        }
        return false
    }

    static func read(account: String) -> KeychainReadResult {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        let (status, result) = backend.copyMatching(query)
        if status == errSecItemNotFound {
            return .notFound
        }
        guard status == errSecSuccess else {
            return .failed(status)
        }
        guard let data = result as? Data,
            let value = String(data: data, encoding: .utf8)
        else {
            return .failed(errSecDecode)
        }
        // Keys saved before `set` started trimming may still carry pasted whitespace.
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? .notFound : .value(trimmed)
    }

    static func get(account: String) -> String {
        if case .value(let value) = read(account: account) {
            return value
        }
        return ""
    }

    /// Deletes every item this app owns — matched on the service (the bundle id), so it clears
    /// each provider key and the MCP token without needing a list of accounts that could fall out
    /// of date as providers are added. Nothing else on the keychain shares this service.
    ///
    /// Used by "Remove All Data": deleting the app leaves these behind, and a stale API key
    /// outliving the app that stored it is the one piece of this footprint that actually matters.
    @discardableResult
    static func removeAll() -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
        ]
        let status = backend.delete(query)
        // `errSecItemNotFound` means there was nothing to delete, which is success here.
        let cleared = status == errSecSuccess || status == errSecItemNotFound
        if cleared && !suppressPresenceNotification {
            KeyPresenceStore.notifyRemoveAll(backend: backend)
        }
        return cleared
    }
}

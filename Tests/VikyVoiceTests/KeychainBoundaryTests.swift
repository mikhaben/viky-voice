import Foundation
import Security
import Synchronization
import Testing

@testable import VikyVoice

final class InMemoryKeychain: KeychainBackend {
    private let state = Mutex<(items: [String: Data], calls: [String], dropsWrites: Bool)>(([:], [], false))

    init(dropsWrites: Bool = false) {
        state.withLock { $0.dropsWrites = dropsWrites }
    }

    var calls: [String] { state.withLock { $0.calls } }
    var items: [String: Data] { state.withLock { $0.items } }

    func seed(_ value: String, account: String) {
        state.withLock { $0.items[account] = Data(value.utf8) }
    }

    func removeEverything() { state.withLock { $0.items.removeAll() } }

    private func account(_ query: [String: Any]) -> String? {
        query[kSecAttrAccount as String] as? String
    }

    func copyMatching(_ query: [String: Any]) -> (OSStatus, AnyObject?) {
        state.withLock { state in
            state.calls.append("read \(account(query) ?? "*")")
            guard let key = account(query), let data = state.items[key] else { return (errSecItemNotFound, nil) }
            return (errSecSuccess, data as NSData)
        }
    }

    func add(_ attributes: [String: Any]) -> OSStatus {
        state.withLock { state in
            let key = account(attributes) ?? "*"
            state.calls.append("add \(key)")
            if state.items[key] != nil { return errSecDuplicateItem }
            if !state.dropsWrites { state.items[key] = attributes[kSecValueData as String] as? Data }
            return errSecSuccess
        }
    }

    func update(_ query: [String: Any], _ changes: [String: Any]) -> OSStatus {
        state.withLock { state in
            let key = account(query) ?? "*"
            state.calls.append("update \(key)")
            if !state.dropsWrites { state.items[key] = changes[kSecValueData as String] as? Data }
            return errSecSuccess
        }
    }

    func delete(_ query: [String: Any]) -> OSStatus {
        state.withLock { state in
            if let key = account(query) {
                state.calls.append("delete \(key)")
                return state.items.removeValue(forKey: key) == nil ? errSecItemNotFound : errSecSuccess
            }
            state.calls.append("delete *")
            state.items.removeAll()
            return errSecSuccess
        }
    }
}

enum KeychainSourceScan {
    static func liveCalls(in source: String) -> [String] {
        source.split(separator: "\n").map(String.init)
            .filter { $0.contains(#/\bSecItem(CopyMatching|Add|Update|Delete)\(/#) }
    }

    static func withoutSystemBackend(_ source: String) -> String {
        guard let start = source.range(of: "struct SystemKeychain: KeychainBackend {"),
            let end = source.range(of: "\n}\n", range: start.upperBound..<source.endIndex)
        else { return source }
        return source.replacingCharacters(in: start.lowerBound..<end.upperBound, with: "")
    }

    static var sourcesDirectory: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Sources")
    }
}

@Suite("Keychain boundary")
struct KeychainBoundaryTests {
    @Test("a test host reaches the refusing backend by default, never the login keychain")
    func testHostDefaultRefuses() {
        #expect(Store.testProcessDataRoot != nil)
        #expect(Keychain.backend is TestHostKeychainRefusal)
    }

    @Test("the refusal names the operation and account but never the value")
    func refusalMessageCarriesNoSecret() {
        let message = TestHostKeychainRefusal.message(
            "add",
            [
                kSecAttrAccount as String: "groq",
                kSecValueData as String: Data("stored-value-marker".utf8),
            ])
        #expect(message.contains("add for groq"))
        #expect(message.contains("Keychain.$backend.withValue"))
        #expect(!message.contains("stored-value-marker"))
    }

    @Test("get, set, update, clear and remove-all all route through the injected backend")
    func everyPathRoutesThroughTheBackend() {
        let fake = InMemoryKeychain()
        Keychain.$backend.withValue(fake) {
            #expect(Keychain.get(account: "groq") == "")
            #expect(Keychain.set(" first-key\n", account: "groq"))
            #expect(Keychain.get(account: "groq") == "first-key")
            #expect(Keychain.set("second-key", account: "groq"))
            #expect(Keychain.get(account: "groq") == "second-key")
            #expect(Keychain.set("  ", account: "groq"))
            #expect(Keychain.get(account: "groq") == "")
            #expect(Keychain.set("mcp-token", account: "mcp"))
            #expect(Keychain.removeAll())
        }
        #expect(
            fake.calls == [
                "read groq",
                "add groq", "read groq", "read groq",
                "add groq", "update groq", "read groq", "read groq",
                "delete groq", "read groq",
                "add mcp", "read mcp",
                "delete *",
            ])
        #expect(fake.items.isEmpty)
    }

    @Test("a write the backend accepts but does not keep still reports failure")
    func unverifiedWriteFails() {
        let fake = InMemoryKeychain(dropsWrites: true)
        Keychain.$backend.withValue(fake) {
            #expect(Keychain.set("key", account: "groq") == false)
        }
    }

    @Test("no source file calls SecItem outside the system backend")
    func onlyTheSystemBackendCallsSecItem() throws {
        let files = try #require(
            FileManager.default.enumerator(
                at: KeychainSourceScan.sourcesDirectory, includingPropertiesForKeys: nil)
        )
        .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        #expect(files.count > 50)
        var offenders: [String] = []
        var systemCalls = 0
        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            let outside = KeychainSourceScan.liveCalls(in: KeychainSourceScan.withoutSystemBackend(source))
            offenders += outside.map { "\(file.lastPathComponent): \($0.trimmingCharacters(in: .whitespaces))" }
            systemCalls += KeychainSourceScan.liveCalls(in: source).count - outside.count
        }
        #expect(offenders.isEmpty)
        #expect(systemCalls == 4)
    }

    @Test("the scan flags the direct SecItem routing the backend replaced")
    func scanRejectsDirectRouting() {
        let directRouting = """
            static func get(account: String) -> String {
                var result: AnyObject?
                guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return "" }
            }
            """
        #expect(KeychainSourceScan.liveCalls(in: KeychainSourceScan.withoutSystemBackend(directRouting)).count == 1)
    }

    @Test("test-host isolation stays active outside DEBUG")
    func testHostIsolationDoesNotDependOnDebugFlag() throws {
        let storeSource = try String(
            contentsOf: KeychainSourceScan.sourcesDirectory.appending(path: "VikyVoice/Storage/Store.swift"),
            encoding: .utf8
        )
        let start = try #require(storeSource.range(of: "nonisolated static var testProcessDataRoot: URL? {"))
        let end = try #require(
            storeSource.range(of: "\n    }", range: start.upperBound..<storeSource.endIndex)
        )
        let body = String(storeSource[start.lowerBound..<end.upperBound])
        #expect(!body.contains("#if DEBUG"))
        #expect(Store.testProcessDataRoot(forProcessName: "swiftpm-testing-helper") != nil)
        #expect(Store.testProcessDataRoot(forProcessName: "xctest") != nil)
        #expect(Store.testProcessDataRoot(forProcessName: "VikyVoice") == nil)
    }
}

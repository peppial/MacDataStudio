import Testing
import Foundation
@testable import DataStudioCore

@Suite struct ProfileStoreTests {
    func tempDir() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("pstore-\(UUID().uuidString)")
    }

    let sample = [
        ConnectionProfile(id: UUID(), name: "a", host: "h", port: 3307, user: "u", database: "d", ssl: .off,
                          caPath: "/ca", certPath: nil, keyPath: nil,
                          ssh: SSHSettings(host: "s", port: 22, user: "su", identityFile: "/id", usePassword: true)),
        ConnectionProfile(id: UUID(), name: "b", host: "h2", user: "u2", ssl: .off),
    ]

    @Test func roundTripAndNoPassword() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ProfileStore(directory: dir)
        try store.save(sample)
        #expect(try store.load() == sample)
        let data = try Data(contentsOf: dir.appendingPathComponent("connections.json"))
        func keys(_ o: Any) -> [String] {
            if let d = o as? [String: Any] { return d.keys.map { $0 } + d.values.flatMap(keys) }
            if let a = o as? [Any] { return a.flatMap(keys) }
            return []
        }
        let all = keys(try JSONSerialization.jsonObject(with: data))
        #expect(!all.isEmpty)
        #expect(!all.contains { $0.lowercased().contains("password") && $0 != "usePassword" })
    }

    @Test func missingFile() throws {
        #expect(try ProfileStore(directory: tempDir()).load() == [])
    }

    @Test func keychainRoundTrip() throws {
        let account = "test:\(UUID().uuidString)"
        defer { Keychain.delete(account: account) }
        try Keychain.set("s3cret", account: account)
        #expect(Keychain.get(account: account) == "s3cret")
        try Keychain.set("other", account: account)
        #expect(Keychain.get(account: account) == "other")
        Keychain.delete(account: account)
        #expect(Keychain.get(account: account) == nil)
    }
}

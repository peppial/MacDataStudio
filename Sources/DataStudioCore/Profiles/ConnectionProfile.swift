import Foundation

public struct SSHSettings: Codable, Hashable, Sendable {
    public var host: String
    public var port: Int
    public var user: String
    public var identityFile: String?
    public var usePassword: Bool

    public init(host: String, port: Int = 22, user: String, identityFile: String? = nil, usePassword: Bool = false) {
        self.host = host; self.port = port; self.user = user
        self.identityFile = identityFile; self.usePassword = usePassword
    }
}

public struct ConnectionProfile: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var host: String
    public var port: Int
    public var user: String
    public var database: String?
    public var ssl: SSLMode
    public var caPath: String?
    public var certPath: String?
    public var keyPath: String?
    public var ssh: SSHSettings?

    public init(id: UUID = UUID(), name: String, host: String, port: Int = 3306, user: String,
                database: String? = nil, ssl: SSLMode = .off, caPath: String? = nil,
                certPath: String? = nil, keyPath: String? = nil, ssh: SSHSettings? = nil) {
        self.id = id; self.name = name; self.host = host; self.port = port; self.user = user
        self.database = database; self.ssl = ssl; self.caPath = caPath
        self.certPath = certPath; self.keyPath = keyPath; self.ssh = ssh
    }
}

/// Persists profiles as JSON. Passwords never go here; they live in the Keychain.
public final class ProfileStore: Sendable {
    private let directory: URL
    private var file: URL { directory.appendingPathComponent("connections.json") }

    public init(directory: URL) { self.directory = directory }

    public func load() throws -> [ConnectionProfile] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        return try JSONDecoder().decode([ConnectionProfile].self, from: Data(contentsOf: file))
    }

    public func save(_ profiles: [ConnectionProfile]) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(profiles).write(to: file, options: .atomic)
    }
}

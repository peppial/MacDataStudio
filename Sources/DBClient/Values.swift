import Foundation
import DataStudioCore

public struct ConnectConfig: Sendable {
    public var host: String
    public var port: Int
    public var user: String
    public var password: String
    public var database: String?
    public var ssl: SSLMode
    /// CA certificate file (checked only with `.verifyCA`), client certificate and key files (any TLS mode).
    public var caPath, certPath, keyPath: String?

    public init(host: String, port: Int, user: String, password: String, database: String?, ssl: SSLMode,
                caPath: String? = nil, certPath: String? = nil, keyPath: String? = nil) {
        self.host = host; self.port = port; self.user = user; self.password = password
        self.database = database; self.ssl = ssl
        self.caPath = caPath; self.certPath = certPath; self.keyPath = keyPath
    }
}

public struct DBError: Error, Sendable, LocalizedError {
    public var code: UInt32
    public var sqlState: String
    public var message: String
    public init(code: UInt32, sqlState: String, message: String) {
        self.code = code; self.sqlState = sqlState; self.message = message
    }
    public var errorDescription: String? { "\(message) (\(code))" }
}

public struct ColumnMeta: Sendable, Hashable {
    public var name, orgName, table, orgTable, database, typeName: String
    public var isBinary, isPrimaryKey, isNotNull: Bool
}

public struct ResultSet: Sendable {
    public var columns: [ColumnMeta]
    public var rows: [[Value]]
    public var truncated: Bool
}

public enum StatementResult: Sendable {
    case rows(ResultSet)
    case affected(rows: UInt64, lastInsertID: UInt64)
}

public struct ServerInfo: Sendable {
    public var flavor: ServerFlavor
    public var version: String
    public var threadID: UInt64
    public var noBackslashEscapes: Bool
    /// A transaction is open on this connection (`START TRANSACTION`, or autocommit off after a statement).
    public internal(set) var inTransaction = false
}

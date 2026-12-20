import Foundation
import CMariaDB
import DataStudioCore

public enum DBClient {
    public static func clientVersion() -> String { String(cString: mysql_get_client_info()) }
}

/// One server session. Every Connector/C call runs on this actor's own serial queue,
/// so blocking network I/O never occupies Swift's cooperative thread pool.
public actor DBConnection {
    private let queue = DispatchSerialQueue(label: "com.peppial.MacDataStudio.db")
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    // unsafe: touched only on `queue`, plus deinit, where nothing else can still reference self (isolated deinit needs macOS 15.4).
    nonisolated(unsafe) private var db: UnsafeMutablePointer<MYSQL>?
    public private(set) var info = ServerInfo(flavor: .mysql, version: "", threadID: 0, noBackslashEscapes: false)
    private let config: ConnectConfig
    /// Test seam: point the cancel side connection somewhere that refuses, to exercise the close fallback.
    var sidePortOverride: Int?
    func setSidePortOverride(_ port: Int?) { sidePortOverride = port }

    /// mysql_library_init is not thread-safe; a static let runs it exactly once.
    private static let libraryInit: Void = { _ = mysql_server_init(0, nil, nil) }()

    public init(_ config: ConnectConfig) async throws {
        Self.libraryInit
        self.config = config
        db = mysql_init(nil)
        // self is fully initialized: from here on the async init runs on `queue`.
        try connect()
    }

    deinit {
        if let db { mysql_close(db) }
    }

    private func connect() throws {
        dispatchPrecondition(condition: .onQueue(queue)) // the blocking connect must not run on the cooperative pool
        mysql_thread_init()
        guard let db else { throw DBError(code: 2008, sqlState: "HY000", message: "Out of memory") }
        try Self.realConnect(db, config)
        // A peer that vanishes without closing the socket (sleep, dead tunnel) is detected in ~30 s instead of never.
        // No read timeout: legitimate long queries must be able to run.
        let fd = Int32(mysql_get_socket(db))
        // Best-effort: a failed setsockopt only loses dead-peer detection, so results are ignored.
        for (level, name, value) in [(SOL_SOCKET, SO_KEEPALIVE, 1), (IPPROTO_TCP, TCP_KEEPALIVE, 15),
                                     (IPPROTO_TCP, TCP_KEEPINTVL, 5), (IPPROTO_TCP, TCP_KEEPCNT, 3)] {
            var v = Int32(value)
            setsockopt(fd, level, name, &v, socklen_t(MemoryLayout<Int32>.size))
        }
        let rs = try execute("SELECT @@version, @@sql_mode")
        guard case .rows(let r)? = rs.first, let row = r.rows.first,
              case .text(let version) = row[0] else { throw DBError(code: 2000, sqlState: "HY000", message: "No server version") }
        let sqlMode = if case .text(let m) = row[1] { m } else { "" }
        info = ServerInfo(flavor: version.contains("MariaDB") ? .mariadb : .mysql, version: version,
                          threadID: UInt64(mysql_thread_id(db)),
                          noBackslashEscapes: sqlMode.contains("NO_BACKSLASH_ESCAPES"))
    }

    private static func realConnect(_ db: UnsafeMutablePointer<MYSQL>, _ c: ConnectConfig) throws {
        var timeout: UInt32 = 15, localInfile: UInt32 = 0
        var enforce: my_bool = c.ssl == .off ? 0 : 1
        var verify: my_bool = c.ssl == .verifyCA ? 1 : 0
        mysql_options(db, MYSQL_SET_CHARSET_NAME, "utf8mb4")
        mysql_options(db, MYSQL_OPT_CONNECT_TIMEOUT, &timeout)
        mysql_options(db, MYSQL_OPT_LOCAL_INFILE, &localInfile)
        // Connector/C 3.4 turns TLS and certificate verification on by default: set both every time.
        mysql_options(db, MYSQL_OPT_SSL_ENFORCE, &enforce)
        mysql_options(db, MYSQL_OPT_SSL_VERIFY_SERVER_CERT, &verify)
        // Client cert/key also apply to `.required` (mutual TLS without verifying the server).
        // verifyCA without a CA file: use the system bundle that ships with macOS (no Homebrew trust store on a clean machine).
        let ca = c.ssl == .verifyCA && (c.caPath ?? "").isEmpty ? "/etc/ssl/cert.pem" : c.caPath
        if c.ssl != .off { mysql_ssl_set(db, c.keyPath, c.certPath, ca, nil, nil) }
        let flags = UInt(CLIENT_FOUND_ROWS) | UInt(CLIENT_MULTI_RESULTS)
        guard mysql_real_connect(db, c.host, c.user, c.password, c.database, UInt32(c.port), nil, flags) != nil else {
            throw Self.error(db)
        }
    }

    /// Runs one statement and returns every result it produces (several for `CALL`).
    /// With `rowLimit`, stops after that many rows per result set and marks it `truncated`.
    public func execute(_ sql: String, rowLimit: Int? = nil) throws -> [StatementResult] {
        let db = try open()
        defer { syncEscapeMode() }
        try query(db, sql)
        var results: [StatementResult] = []
        defer { if let db = self.db { discardPendingResults(db) } } // cancelAndFree may have closed the handle
        while true {
            if let res = mysql_use_result(db) {
                let columns = Self.columns(res)
                var rows: [[Value]] = [], truncated = false
                while let row = mysql_fetch_row(res) {
                    if let rowLimit, rows.count >= rowLimit { truncated = true; break }
                    rows.append(Self.values(row, res, columns))
                }
                if truncated {
                    // The statement is killed, so any later result sets (CALL) are lost too.
                    cancelAndFree(res)
                    results.append(.rows(ResultSet(columns: columns, rows: rows, truncated: true)))
                    return results
                }
                mysql_free_result(res)
                if mysql_errno(db) != 0 { throw Self.error(db) }
                results.append(.rows(ResultSet(columns: columns, rows: rows, truncated: false)))
            } else if mysql_field_count(db) == 0 {
                results.append(.affected(rows: mysql_affected_rows(db), lastInsertID: mysql_insert_id(db)))
            } else {
                throw Self.error(db)
            }
            let next = mysql_next_result(db)
            if next > 0 { throw Self.error(db) }
            if next < 0 { return results }
        }
    }

    /// Streams the first result set of `sql` unbuffered, calling `onBatch` every `batchSize` rows (and once for the rest).
    public func stream(_ sql: String, batchSize: Int, _ onBatch: ([ColumnMeta], [[Value]]) throws -> Void) throws {
        let db = try open()
        defer { syncEscapeMode() }
        try query(db, sql)
        defer { if let db = self.db { discardPendingResults(db) } } // cancelAndFree may have closed the handle
        guard let res = mysql_use_result(db) else {
            if mysql_field_count(db) == 0 { return }
            throw Self.error(db)
        }
        let columns = Self.columns(res)
        var batch: [[Value]] = []
        var pendingBytes = 0
        batch.reserveCapacity(batchSize)
        while let row = mysql_fetch_row(res) {
            batch.append(Self.values(row, res, columns))
            let lengths = mysql_fetch_lengths(res)!
            for i in columns.indices { pendingBytes += Int(lengths[i]) }
            // Also flush on size: rows of large BLOBs would otherwise pile up to batchSize rows of memory.
            if batch.count >= batchSize || pendingBytes >= 8 << 20 {
                pendingBytes = 0
                do { try onBatch(columns, batch) } catch { cancelAndFree(res); throw error }
                batch.removeAll(keepingCapacity: true)
            }
        }
        mysql_free_result(res)
        if mysql_errno(db) != 0 { throw Self.error(db) }
        if !batch.isEmpty { try onBatch(columns, batch) }
    }

    public func ping() -> Bool {
        mysql_thread_init()
        guard let db else { return false }
        return mysql_ping(db) == 0
    }

    public func close() {
        mysql_thread_init()
        if let db { mysql_close(db) }
        db = nil
    }

    /// Cancels the statement running on `threadID` from a separate short-lived connection,
    /// so it never waits behind the busy connection's actor.
    public static func killQuery(config: ConnectConfig, threadID: UInt64) async throws {
        let killer = try await DBConnection(config)
        _ = try await killer.execute("KILL QUERY \(threadID)")
        await killer.close()
    }

    // MARK: - Helpers

    /// For tests: the TCP socket, to check keepalive options.
    func socketFD() -> Int32 { db.map { Int32(mysql_get_socket($0)) } ?? -1 }

    /// Mirrors the server's live status flags (updated on every OK/EOF packet) into `info`: the sql_mode escape flag,
    /// which callers read right before generating SQL, and whether a transaction is open.
    private func syncEscapeMode() {
        guard let db else { return }
        let status = db.pointee.server_status
        info.noBackslashEscapes = status & UInt32(SERVER_STATUS_NO_BACKSLASH_ESCAPES) != 0
        info.inTransaction = status & UInt32(SERVER_STATUS_IN_TRANS) != 0
    }

    private func open() throws -> UnsafeMutablePointer<MYSQL> {
        mysql_thread_init()
        guard let db else { throw DBError(code: 2006, sqlState: "HY000", message: "Connection is closed") }
        return db
    }

    /// Stops the server sending the rest of `res` (KILL QUERY from a side connection, waited for),
    /// then frees it: freeing a use_result handle otherwise reads every remaining row.
    /// The 1317 "interrupted" error this leaves on the handle is dropped; the next statement clears it.
    /// If the KILL can't be delivered, the connection is closed instead (later calls throw 2006).
    private func cancelAndFree(_ res: UnsafeMutablePointer<MYSQL_RES>) {
        var killed = false
        if let side = mysql_init(nil) {
            var c = config
            if let sidePortOverride { c.port = sidePortOverride }
            if (try? Self.realConnect(side, c)) != nil {
                let sql = "KILL QUERY \(info.threadID)"
                killed = mysql_real_query(side, sql, UInt(sql.utf8.count)) == 0
            }
            mysql_close(side)
        }
        guard let db else { mysql_free_result(res); return }
        if killed {
            mysql_free_result(res)
            discardPendingResults(db)
        } else {
            // Shut the socket first so freeing the result (and mysql_close) can't read the rest of it.
            shutdown(Int32(mysql_get_socket(db)), SHUT_RDWR)
            mysql_free_result(res)
            close()
        }
    }

    private func query(_ db: UnsafeMutablePointer<MYSQL>, _ sql: String) throws {
        if mysql_real_query(db, sql, UInt(sql.utf8.count)) != 0 { throw Self.error(db) }
    }

    /// Reads and frees any results left unread after an error or a single-result `stream`,
    /// so the connection is not left "out of sync".
    private func discardPendingResults(_ db: UnsafeMutablePointer<MYSQL>) {
        while mysql_more_results(db) != 0, mysql_next_result(db) == 0 {
            if let r = mysql_use_result(db) { mysql_free_result(r) }
        }
    }

    private static func error(_ db: UnsafeMutablePointer<MYSQL>) -> DBError {
        DBError(code: mysql_errno(db), sqlState: String(cString: mysql_sqlstate(db)), message: String(cString: mysql_error(db)))
    }

    private static func columns(_ res: UnsafeMutablePointer<MYSQL_RES>) -> [ColumnMeta] {
        let n = Int(mysql_num_fields(res))
        guard n > 0, let fields = mysql_fetch_fields(res) else { return [] }
        return (0..<n).map { i in
            let f = fields[i]
            func s(_ p: UnsafeMutablePointer<CChar>?, _ len: UInt32) -> String {
                guard let p else { return "" }
                return String(decoding: UnsafeRawBufferPointer(start: p, count: Int(len)), as: UTF8.self)
            }
            return ColumnMeta(name: s(f.name, f.name_length), orgName: s(f.org_name, f.org_name_length),
                              table: s(f.table, f.table_length), orgTable: s(f.org_table, f.org_table_length),
                              database: s(f.db, f.db_length), typeName: typeName(f),
                              isBinary: f.charsetnr == 63 && binaryTypes.contains(f.type),
                              isPrimaryKey: f.flags & UInt32(PRI_KEY_FLAG) != 0,
                              isNotNull: f.flags & UInt32(NOT_NULL_FLAG) != 0)
        }
    }

    /// String-ish types whose charset 63 means raw bytes (numbers/dates also report 63 but arrive as text).
    private static let binaryTypes: Set<enum_field_types> = [
        MYSQL_TYPE_STRING, MYSQL_TYPE_VAR_STRING, MYSQL_TYPE_VARCHAR, MYSQL_TYPE_TINY_BLOB, MYSQL_TYPE_MEDIUM_BLOB,
        MYSQL_TYPE_LONG_BLOB, MYSQL_TYPE_BLOB, MYSQL_TYPE_BIT, MYSQL_TYPE_GEOMETRY, MYSQL_TYPE_VECTOR,
    ]

    private static func values(_ row: MYSQL_ROW, _ res: UnsafeMutablePointer<MYSQL_RES>, _ columns: [ColumnMeta]) -> [Value] {
        let lengths = mysql_fetch_lengths(res)!
        return columns.indices.map { i in
            guard let p = row[i] else { return .null }
            let buf = UnsafeRawBufferPointer(start: p, count: Int(lengths[i]))
            return columns[i].isBinary ? .bytes(Data(buf)) : .text(String(decoding: buf, as: UTF8.self))
        }
    }

    private static func typeName(_ f: MYSQL_FIELD) -> String {
        let binary = f.charsetnr == 63
        switch f.type {
        case MYSQL_TYPE_DECIMAL, MYSQL_TYPE_NEWDECIMAL: return "DECIMAL"
        case MYSQL_TYPE_TINY: return "TINYINT"
        case MYSQL_TYPE_SHORT: return "SMALLINT"
        case MYSQL_TYPE_INT24: return "MEDIUMINT"
        case MYSQL_TYPE_LONG: return "INT"
        case MYSQL_TYPE_LONGLONG: return "BIGINT"
        case MYSQL_TYPE_FLOAT: return "FLOAT"
        case MYSQL_TYPE_DOUBLE: return "DOUBLE"
        case MYSQL_TYPE_NULL: return "NULL"
        case MYSQL_TYPE_TIMESTAMP, MYSQL_TYPE_TIMESTAMP2: return "TIMESTAMP"
        case MYSQL_TYPE_DATE, MYSQL_TYPE_NEWDATE: return "DATE"
        case MYSQL_TYPE_TIME, MYSQL_TYPE_TIME2: return "TIME"
        case MYSQL_TYPE_DATETIME, MYSQL_TYPE_DATETIME2: return "DATETIME"
        case MYSQL_TYPE_YEAR: return "YEAR"
        case MYSQL_TYPE_BIT: return "BIT"
        case MYSQL_TYPE_JSON: return "JSON"
        case MYSQL_TYPE_ENUM: return "ENUM"
        case MYSQL_TYPE_SET: return "SET"
        case MYSQL_TYPE_GEOMETRY: return "GEOMETRY"
        case MYSQL_TYPE_VECTOR: return "VECTOR"
        case MYSQL_TYPE_TINY_BLOB, MYSQL_TYPE_MEDIUM_BLOB, MYSQL_TYPE_LONG_BLOB, MYSQL_TYPE_BLOB:
            return binary ? "BLOB" : "TEXT"
        case MYSQL_TYPE_VARCHAR, MYSQL_TYPE_VAR_STRING: return binary ? "VARBINARY" : "VARCHAR"
        case MYSQL_TYPE_STRING: return binary ? "BINARY" : "CHAR"
        default: return "UNKNOWN"
        }
    }
}

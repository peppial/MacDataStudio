import Testing
import Foundation
@testable import DBClient
import DataStudioCore

@Suite(.enabled(if: TestServers.available)) struct ConnectionTests {
    static let both = [TestServers.mysql, TestServers.mariadb]

    private func rows(_ r: [StatementResult]) -> ResultSet? {
        if case .rows(let rs)? = r.first { return rs }
        return nil
    }

    @Test(arguments: zip(both, [ServerFlavor.mysql, .mariadb]))
    func connectsAndDetectsFlavor(config: ConnectConfig, flavor: ServerFlavor) async throws {
        let c = try await DBConnection(config)
        let info = await c.info
        #expect(info.flavor == flavor)
        #expect(info.threadID > 0)
        #expect(!info.version.isEmpty)
    }

    @Test func mysqlCachingSha2WithAndWithoutTLS() async throws {
        var cfg = TestServers.mysql
        cfg.ssl = .required
        let tls = try await DBConnection(cfg)
        #expect(cipher(try await tls.execute("SHOW SESSION STATUS LIKE 'Ssl_cipher'")) != "")
        // A user nobody else logs in as, with its auth cache flushed: the `.off` login below
        // must take caching_sha2_password's full-auth path (RSA key exchange, no TLS).
        _ = try await tls.execute("DROP USER IF EXISTS 'sha2'@'%'")
        _ = try await tls.execute("CREATE USER 'sha2'@'%' IDENTIFIED WITH caching_sha2_password BY 'sha2pass'")
        _ = try await tls.execute("FLUSH PRIVILEGES")
        let plain = try await DBConnection(ConnectConfig(host: cfg.host, port: cfg.port, user: "sha2", password: "sha2pass", database: nil, ssl: .off))
        #expect(cipher(try await plain.execute("SHOW SESSION STATUS LIKE 'Ssl_cipher'")) == "")
        cfg.ssl = .off
        let rootPlain = try await DBConnection(cfg)
        #expect(await rootPlain.ping())
    }

    private func cipher(_ r: [StatementResult]) -> String? {
        guard case .text(let s)? = rows(r)?.rows.first?[1] else { return nil }
        return s
    }

    @Test func mariadbEd25519Connects() async throws {
        let c = try await DBConnection(TestServers.mariadbEd25519)
        #expect(await c.ping())
    }

    @Test(arguments: both) func textValuesRoundTrip(config: ConnectConfig) async throws {
        let c = try await DBConnection(config)
        let rs = try #require(rows(try await c.execute("SELECT name, balance FROM users ORDER BY id", rowLimit: nil)))
        #expect(rs.columns.map(\.name) == ["name", "balance"])
        #expect(rs.rows.count == 3)
        #expect(rs.rows[0][1] == .text("10.5000"))
        #expect(rs.rows[2][0] == .text("Zoë 🙂"))
        #expect(!rs.truncated)
    }

    @Test(arguments: both) func columnMetadata(config: ConnectConfig) async throws {
        let c = try await DBConnection(config)
        let rs = try #require(rows(try await c.execute("SELECT id, email, data FROM blobs JOIN users USING (id) LIMIT 1")))
        #expect(rs.columns[0].isPrimaryKey && rs.columns[0].isNotNull && !rs.columns[0].isBinary)
        #expect(rs.columns[1].isNotNull && !rs.columns[1].isBinary && rs.columns[1].orgTable == "users")
        #expect(rs.columns[2].isBinary && rs.columns[2].database == "shop")
        #expect(rs.rows[0][2] == .bytes(Data([0xDE, 0xAD, 0xBE, 0xEF])))
    }

    @Test(arguments: both) func rowLimitTruncatesAndDrains(config: ConnectConfig) async throws {
        let c = try await DBConnection(config)
        let rs = try #require(rows(try await c.execute("SELECT * FROM big", rowLimit: 1000)))
        #expect(rs.rows.count == 1000)
        #expect(rs.truncated)
        #expect(rows(try await c.execute("SELECT 1", rowLimit: nil))?.rows == [[.text("1")]])
    }

    @Test(arguments: both) func streamsInBatches(config: ConnectConfig) async throws {
        let c = try await DBConnection(config)
        var batches = 0, total = 0
        try await c.stream("SELECT * FROM big", batchSize: 5000) { cols, rows in
            #expect(cols.count == 2)
            batches += 1
            total += rows.count
        }
        #expect(batches == 40)
        #expect(total == 200_000)
    }

    @Test(arguments: both) func callReturnsEveryResultSet(config: ConnectConfig) async throws {
        let c = try await DBConnection(config)
        let r = try await c.execute("CALL two_results()")
        let sets = r.compactMap { if case .rows(let rs) = $0 { rs } else { nil } }
        #expect(sets.count == 2)
        #expect(sets.map(\.rows) == [[[.text("1")]], [[.text("2")]]])
        #expect(rows(try await c.execute("SELECT 3"))?.rows == [[.text("3")]])
    }

    @Test(arguments: both) func syntaxErrorThrows1064(config: ConnectConfig) async throws {
        let c = try await DBConnection(config)
        let e = await #expect(throws: DBError.self) { try await c.execute("SELEC 1") }
        #expect(e?.code == 1064)
        #expect(e?.sqlState == "42000")
    }

    @Test(arguments: both) func foundRowsCountsUnchangedRows(config: ConnectConfig) async throws {
        let c = try await DBConnection(config)
        let r = try await c.execute("UPDATE users SET name = name WHERE id = 1")
        guard case .affected(let n, _)? = r.first else { Issue.record("expected .affected, got \(r)"); return }
        #expect(n == 1)
    }

    @Test(arguments: both) func killQueryCancelsRunningStatement(config: ConnectConfig) async throws {
        let c = try await DBConnection(config)
        let tid = await c.info.threadID
        let running = Task { try await c.execute("SELECT SLEEP(30)") }
        try await Task.sleep(for: .milliseconds(500))
        let start = ContinuousClock.now
        try await DBConnection.killQuery(config: config, threadID: tid)
        switch await running.result {
        case .success(let r): #expect(rows(r)?.rows == [[.text("1")]])
        case .failure(let e): #expect((e as? DBError)?.code == 1317)
        }
        #expect(ContinuousClock.now - start < .seconds(3))
        #expect(await c.ping())
    }

    @Test(arguments: both) func droppedConnectionFailsFast(config: ConnectConfig) async throws {
        let c = try await DBConnection(config)
        let tid = await c.info.threadID
        let killer = try await DBConnection(config)
        _ = try await killer.execute("KILL \(tid)")
        let start = ContinuousClock.now
        await #expect(throws: DBError.self) { try await c.execute("SELECT 1") }
        #expect(ContinuousClock.now - start < .seconds(5))
        #expect(await c.ping() == false)
    }

    // A cross join of `big` with itself would take hours to drain: truncation must cancel it, not read it.
    @Test(.timeLimit(.minutes(1)), arguments: both) func rowLimitOnHugeResultReturnsFast(config: ConnectConfig) async throws {
        let c = try await DBConnection(config)
        let start = ContinuousClock.now
        let rs = try #require(rows(try await c.execute("SELECT * FROM big a CROSS JOIN big b", rowLimit: 1000)))
        #expect(ContinuousClock.now - start < .seconds(3))
        #expect(rs.rows.count == 1000)
        #expect(rs.truncated)
        #expect(rows(try await c.execute("SELECT 1"))?.rows == [[.text("1")]])
    }

    struct Stop: Error {}

    @Test(.timeLimit(.minutes(1)), arguments: both) func streamAbortedByCallbackReturnsFast(config: ConnectConfig) async throws {
        let c = try await DBConnection(config)
        let start = ContinuousClock.now
        var batches = 0
        await #expect(throws: Stop.self) {
            try await c.stream("SELECT * FROM big a CROSS JOIN big b", batchSize: 1000) { _, _ in
                batches += 1
                throw Stop()
            }
        }
        #expect(batches == 1)
        #expect(ContinuousClock.now - start < .seconds(3))
        #expect(rows(try await c.execute("SELECT 1"))?.rows == [[.text("1")]])
    }

    @Test(.timeLimit(.minutes(1)), arguments: both) func truncationClosesConnectionWhenCancelFails(config: ConnectConfig) async throws {
        let c = try await DBConnection(config)
        await c.setSidePortOverride(1) // nothing listens: the KILL side connection is refused
        let start = ContinuousClock.now
        let rs = try #require(rows(try await c.execute("SELECT * FROM big a CROSS JOIN big b", rowLimit: 1000)))
        #expect(ContinuousClock.now - start < .seconds(3))
        #expect(rs.rows.count == 1000 && rs.truncated)
        let e = await #expect(throws: DBError.self) { try await c.execute("SELECT 1") }
        #expect(e?.code == 2006)
    }

    @Test(.timeLimit(.minutes(1)), arguments: both) func abortedStreamClosesConnectionWhenCancelFails(config: ConnectConfig) async throws {
        let c = try await DBConnection(config)
        await c.setSidePortOverride(1)
        let start = ContinuousClock.now
        await #expect(throws: Stop.self) {
            try await c.stream("SELECT * FROM big a CROSS JOIN big b", batchSize: 1000) { _, _ in throw Stop() }
        }
        #expect(ContinuousClock.now - start < .seconds(3))
        let e = await #expect(throws: DBError.self) { try await c.execute("SELECT 1") }
        #expect(e?.code == 2006)
    }

    @Test func tcpKeepAliveIsOn() async throws {
        let c = try await DBConnection(TestServers.mysql)
        let fd = await c.socketFD()
        func opt(_ level: Int32, _ name: Int32) -> Int32 {
            var v: Int32 = 0, len = socklen_t(MemoryLayout<Int32>.size)
            getsockopt(fd, level, name, &v, &len)
            return v
        }
        #expect(opt(SOL_SOCKET, SO_KEEPALIVE) != 0)
        #expect(opt(IPPROTO_TCP, TCP_KEEPALIVE) == 15)
        #expect(opt(IPPROTO_TCP, TCP_KEEPINTVL) == 5)
        #expect(opt(IPPROTO_TCP, TCP_KEEPCNT) == 3)
    }

    @Test func closeIsIdempotentAndLaterCallsThrow() async throws {
        let c = try await DBConnection(TestServers.mysql)
        await c.close()
        await c.close()
        #expect(await c.ping() == false)
        await #expect(throws: DBError.self) { try await c.execute("SELECT 1") }
    }

    @Test func badPasswordThrows() async throws {
        var cfg = TestServers.mariadb
        cfg.password = "wrong"
        let e = await #expect(throws: DBError.self) { try await DBConnection(cfg) }
        #expect(e?.code == 1045)
    }
}

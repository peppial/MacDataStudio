import Testing
import Foundation
@testable import DBClient
import DataStudioCore

@Suite(.enabled(if: TestServers.available)) struct EditApplierTests {
    static let both = [TestServers.mysql, TestServers.mariadb]

    func insertRow(_ c: DBConnection, _ t: String, _ email: String) async throws -> String {
        let r = try await c.execute("INSERT INTO shop.\(t) (name, email) VALUES ('t', '\(email)')")
        guard case .affected(_, let id) = r[0] else { throw DBError(code: 0, sqlState: "", message: "no id") }
        return String(id)
    }
    func names(_ c: DBConnection, _ t: String, _ email: String) async throws -> [String] {
        let r = try await c.execute("SELECT name FROM shop.\(t) WHERE email = '\(email)'")
        guard case .rows(let rs) = r[0] else { return [] }
        return rs.rows.map { if case .text(let s) = $0[0] { return s } else { return "NULL" } }
    }

    @Test(arguments: both)
    func batchCommits(config: ConnectConfig) async throws {
        let c = try await DBConnection(config)
        let t = "edit_" + UUID().uuidString.prefix(8).lowercased()
        _ = try await c.execute("CREATE TABLE shop.\(t) LIKE shop.users")
        let u = UUID().uuidString, ins = "ins-\(u)", del = "del-\(u)"
        do {
            let id = try await insertRow(c, t, "upd-\(u)"), delId = try await insertRow(c, t, del)
            let kinds: [PendingChange] = [.update(key: ["id": .text(id)], set: ["name": .text("new")]),
                                          .insert(["name": .text("ins"), "email": .text(ins)]),
                                          .delete(key: ["id": .text(delId)])]
            try await EditApplier.apply(editStatements(kinds, table: TableRef(database: "shop", table: t), noBackslashEscapes: await c.info.noBackslashEscapes), kinds: kinds, expectedNoBackslashEscapes: await c.info.noBackslashEscapes, on: c)
            #expect(try await names(c, t, "upd-\(u)") == ["new"])
            #expect(try await names(c, t, ins) == ["ins"])
            #expect(try await names(c, t, del) == [])
        } catch { _ = try? await c.execute("DROP TABLE shop.\(t)"); throw error }
        _ = try await c.execute("DROP TABLE shop.\(t)")
    }

    @Test(arguments: both)
    func staleRowRollsBack(config: ConnectConfig) async throws {
        let c = try await DBConnection(config), other = try await DBConnection(config)
        let t = "edit_" + UUID().uuidString.prefix(8).lowercased()
        _ = try await c.execute("CREATE TABLE shop.\(t) LIKE shop.users")
        let u = UUID().uuidString, ins = "ins-\(u)"
        do {
            let id = try await insertRow(c, t, "stale-\(u)")
            _ = try await other.execute("DELETE FROM shop.\(t) WHERE id = \(id)")
            let kinds: [PendingChange] = [.update(key: ["id": .text(id)], set: ["name": .text("x")]),
                                          .insert(["name": .text("ins"), "email": .text(ins)])]
            do {
                try await EditApplier.apply(editStatements(kinds, table: TableRef(database: "shop", table: t), noBackslashEscapes: false), kinds: kinds, expectedNoBackslashEscapes: false, on: c)
                Issue.record("expected EditConflict")
            } catch let e as EditConflict { #expect(e.index == 0 && e.affected == 0) }
            #expect(try await names(c, t, ins) == [])
        } catch { _ = try? await c.execute("DROP TABLE shop.\(t)"); throw error }
        _ = try await c.execute("DROP TABLE shop.\(t)")
    }

    @Test(arguments: both)
    func roundTrip(config: ConnectConfig) async throws {
        let c = try await DBConnection(config)
        let t = "edit_" + UUID().uuidString.prefix(8).lowercased()
        _ = try await c.execute("CREATE TABLE shop.\(t) LIKE shop.users")
        let u = UUID().uuidString, email = "rt-\(u)", text = "a\\b'c"
        let kinds: [PendingChange] = [.insert(["name": .text(text), "email": .text(email)])]
        do {
            try await EditApplier.apply(editStatements(kinds, table: TableRef(database: "shop", table: t), noBackslashEscapes: await c.info.noBackslashEscapes), kinds: kinds, expectedNoBackslashEscapes: await c.info.noBackslashEscapes, on: c)
            #expect(try await names(c, t, email) == [text])
        } catch { _ = try? await c.execute("DROP TABLE shop.\(t)"); throw error }
        _ = try await c.execute("DROP TABLE shop.\(t)")
    }

    @Test(arguments: both)
    func laterConflictRollsBackEarlierInsert(config: ConnectConfig) async throws {
        let c = try await DBConnection(config), other = try await DBConnection(config)
        let t = "edit_" + UUID().uuidString.prefix(8).lowercased()
        _ = try await c.execute("CREATE TABLE shop.\(t) LIKE shop.users")
        let u = UUID().uuidString, ins = "ins-\(u)", after = "after-\(u)"
        do {
            let id = try await insertRow(c, t, "stale-\(u)")
            _ = try await other.execute("DELETE FROM shop.\(t) WHERE id = \(id)")
            let kinds: [PendingChange] = [.insert(["name": .text("ins"), "email": .text(ins)]),
                                          .update(key: ["id": .text(id)], set: ["name": .text("x")])]
            do {
                try await EditApplier.apply(editStatements(kinds, table: TableRef(database: "shop", table: t), noBackslashEscapes: false), kinds: kinds, expectedNoBackslashEscapes: false, on: c)
                Issue.record("expected EditConflict")
            } catch let e as EditConflict { #expect(e.index == 1 && e.affected == 0) }
            #expect(try await names(other, t, ins) == [])
            // No transaction left open: an autocommit insert on c must be visible to the other connection.
            _ = try await insertRow(c, t, after)
            #expect(try await names(other, t, after) == ["t"])
        } catch { _ = try? await c.execute("DROP TABLE shop.\(t)"); throw error }
        _ = try await c.execute("DROP TABLE shop.\(t)")
    }

    @Test(arguments: both)
    func escapeModeFollowsSqlMode(config: ConnectConfig) async throws {
        let c = try await DBConnection(config)
        _ = try await c.execute("SET SESSION sql_mode='NO_BACKSLASH_ESCAPES'")
        #expect(await c.info.noBackslashEscapes)
        _ = try await c.execute("SET SESSION sql_mode=''")
        #expect(await c.info.noBackslashEscapes == false)
    }

    @Test(arguments: both)
    func inTransactionFollowsServerAndBlocksApply(config: ConnectConfig) async throws {
        let c = try await DBConnection(config)
        #expect(await c.info.inTransaction == false)
        _ = try await c.execute("START TRANSACTION")
        #expect(await c.info.inTransaction)
        let kinds: [PendingChange] = [.insert([:])]
        await #expect(throws: OpenTransactionError.self) {
            try await EditApplier.apply(["INSERT INTO shop.nokey () VALUES ()"], kinds: kinds, expectedNoBackslashEscapes: await c.info.noBackslashEscapes, on: c)
        }
        #expect(await c.info.inTransaction) // the user's transaction was left alone
        _ = try await c.execute("ROLLBACK")
        #expect(await c.info.inTransaction == false)
    }

    @Test(arguments: both)
    func escapeModeMismatchWritesNothing(config: ConnectConfig) async throws {
        let c = try await DBConnection(config)
        let t = "edit_" + UUID().uuidString.prefix(8).lowercased()
        _ = try await c.execute("CREATE TABLE shop.\(t) LIKE shop.users")
        let email = "esc-\(UUID().uuidString)"
        let kinds: [PendingChange] = [.insert(["name": .text("a\\b"), "email": .text(email)])]
        let sql = editStatements(kinds, table: TableRef(database: "shop", table: t), noBackslashEscapes: false)
        let oldMode = try await c.execute("SELECT @@SESSION.sql_mode")
        guard case .rows(let r)? = oldMode.first, case .text(let mode) = r.rows[0][0] else { throw DBError(code: 0, sqlState: "", message: "no mode") }
        do {
            _ = try await c.execute("SET SESSION sql_mode='NO_BACKSLASH_ESCAPES'")
            await #expect(throws: EscapeModeChangedError.self) {
                try await EditApplier.apply(sql, kinds: kinds, expectedNoBackslashEscapes: false, on: c)
            }
            _ = try await c.execute("SET SESSION sql_mode=\(sqlLiteral(.text(mode), noBackslashEscapes: true))")
            #expect(try await names(c, t, email) == [])
        } catch { _ = try? await c.execute("DROP TABLE shop.\(t)"); throw error }
        _ = try await c.execute("DROP TABLE shop.\(t)")
    }
}

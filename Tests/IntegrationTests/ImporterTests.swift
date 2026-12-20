import Testing
import Foundation
@testable import DBClient
import DataStudioCore

@Suite(.enabled(if: TestServers.available)) struct ImporterTests {
    static let both = [TestServers.mysql, TestServers.mariadb]

    func tmpCSV(_ s: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("imp-\(UUID().uuidString).csv")
        try s.write(to: url, atomically: true, encoding: .utf8)
        return url
    }
    func count(_ c: DBConnection, _ t: String) async throws -> Int {
        guard case .rows(let rs) = try await c.execute("SELECT COUNT(*) FROM shop.\(t)")[0], case .text(let s) = rs.rows[0][0] else { return -1 }
        return Int(s) ?? -1
    }
    func scratch(_ name: String) -> String { name + "_" + UUID().uuidString.prefix(8).lowercased() }

    @Test(arguments: both)
    func imports1200Rows(config: ConnectConfig) async throws {
        let c = try await DBConnection(config)
        let t = scratch("imp")
        _ = try await c.execute("CREATE TABLE shop.\(t) (id INT NOT NULL, name VARCHAR(50) NULL)")
        let url = try tmpCSV("ID,Name\n" + (1...1200).map { $0 == 7 ? "\($0),\"it's \\\\ \"\"q\"\"\"" : "\($0),n\($0)" }.joined(separator: "\n") + "\n")
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            let r = try CSVReader(url: url, options: CSVOptions())
            let n = try await Importer.importCSV(r, into: TableRef(database: "shop", table: t), mapping: [0: "id", 1: "name"], on: c) { _ in }
            #expect(n == 1200)
            #expect(try await count(c, t) == 1200)
            guard case .rows(let rs) = try await c.execute("SELECT name FROM shop.\(t) WHERE id = 7")[0] else { return }
            #expect(rs.rows[0][0] == .text("it's \\\\ \"q\""))
        } catch { _ = try? await c.execute("DROP TABLE shop.\(t)"); throw error }
        _ = try await c.execute("DROP TABLE shop.\(t)")
    }

    @Test(arguments: both)
    func violationRollsBack(config: ConnectConfig) async throws {
        let c = try await DBConnection(config)
        let t = scratch("imp")
        _ = try await c.execute("CREATE TABLE shop.\(t) (id INT NOT NULL, name VARCHAR(50) NOT NULL)")
        let url = try tmpCSV("id,name\n" + (1...1200).map { $0 == 701 ? "\($0),\\N" : "\($0),n" }.joined(separator: "\n") + "\n")
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            let r = try CSVReader(url: url, options: CSVOptions())
            do {
                _ = try await Importer.importCSV(r, into: TableRef(database: "shop", table: t), mapping: [0: "id", 1: "name"], on: c) { _ in }
                Issue.record("expected failure")
            } catch let e as ImportError { #expect((501...1000).contains(e.row)) }
            #expect(try await count(c, t) == 0)
            // ragged row
            let bad = try tmpCSV("id,name\n1,a\n2\n")
            defer { try? FileManager.default.removeItem(at: bad) }
            do {
                _ = try await Importer.importCSV(try CSVReader(url: bad, options: CSVOptions()), into: TableRef(database: "shop", table: t), mapping: [0: "id", 1: "name"], on: c) { _ in }
                Issue.record("expected failure")
            } catch let e as ImportError { #expect(e.row == 2) }
            #expect(try await count(c, t) == 0)
        } catch { _ = try? await c.execute("DROP TABLE shop.\(t)"); throw error }
        _ = try await c.execute("DROP TABLE shop.\(t)")
    }

    @Test(arguments: both)
    func scriptStopsAtFirstFailure(config: ConnectConfig) async throws {
        let c = try await DBConnection(config)
        let t = scratch("t9")
        defer { Task { _ = try? await c.execute("DROP TABLE IF EXISTS shop.\(t)") } }
        let sql = "-- c\nCREATE TABLE shop.\(t)(a INT); INSERT INTO shop.\(t) VALUES (1); INSERT INTO shop.nope_\(t) VALUES (1); INSERT INTO shop.\(t) VALUES (2);"
        do {
            try await Importer.runScript(sql, on: c) { _, _ in }
            Issue.record("expected failure")
        } catch let e as ScriptError { #expect(e.index == 2) }
        #expect(try await count(c, t) == 1)
        _ = try await c.execute("DROP TABLE shop.\(t)")
    }

    @Test(arguments: both)
    func scriptSkipsIgnoredVersionComments(config: ConnectConfig) async throws {
        let c = try await DBConnection(config)
        let n = try await Importer.runScript("/*!40101 SET @x=1 */;\n/*!99999 SELECT 1 */;\n", on: c) { _, _ in }
        #expect(n == 2)
        guard case .rows(let rs) = try await c.execute("SELECT @x")[0] else { Issue.record("no rows"); return }
        #expect(rs.rows[0][0] == .text("1"))
    }

    @Test(arguments: both)
    func csvRoundTripKeepsNullAndEmpty(config: ConnectConfig) async throws {
        let c = try await DBConnection(config)
        let src = scratch("rt"), dst = scratch("rt")
        for t in [src, dst] { _ = try await c.execute("CREATE TABLE shop.\(t) (id INT NOT NULL, v VARCHAR(20) NULL)") }
        _ = try await c.execute("INSERT INTO shop.\(src) VALUES (1, NULL), (2, ''), (3, 'x')")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("rt-\(UUID().uuidString).csv")
        defer { try? FileManager.default.removeItem(at: url) }
        try await Export.table(config: config, table: TableRef(database: "shop", table: src), format: .csv, to: url) { _ in }
        let r = try CSVReader(url: url, options: CSVOptions(emptyIsNull: true))
        _ = try await Importer.importCSV(r, into: TableRef(database: "shop", table: dst), mapping: [0: "id", 1: "v"], on: c) { _ in }
        guard case .rows(let rs) = try await c.execute("SELECT v FROM shop.\(dst) ORDER BY id")[0] else { Issue.record("no rows"); return }
        #expect(rs.rows.map { $0[0] } == [.null, .text(""), .text("x")])
        _ = try await c.execute("DROP TABLE shop.\(src), shop.\(dst)")
    }
}

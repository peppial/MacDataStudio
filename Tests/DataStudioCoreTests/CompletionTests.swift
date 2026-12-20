import Foundation
import Testing
@testable import DataStudioCore

private func col(_ name: String, _ type: String, _ ordinal: Int) -> ColumnInfo {
    ColumnInfo(name: name, type: type, nullable: true, defaultValue: nil, extra: "", comment: "", ordinal: ordinal)
}

private func table(_ name: String, _ cols: [String]) -> TableSchema {
    TableSchema(name: name, isView: false, columns: cols.enumerated().map { col($1, "int", $0 + 1) })
}

/// Fixture: shop.{users, orders, `order items`}, other.logs.
let fixtureSchema = SchemaSnapshot(databases: [
    "shop": [
        "users": table("users", ["id", "name", "email"]),
        "orders": table("orders", ["id", "user_id", "total", "created_at"]),
        "order items": table("order items", ["id", "my col"]),
    ],
    "other": ["logs": table("logs", ["id", "msg"])],
])

/// `|` marks the cursor.
private func run(_ s: String, flavor: ServerFlavor = .mysql, schema: SchemaSnapshot = fixtureSchema) -> CompletionResult {
    let cursor = s.utf16.distance(from: s.utf16.startIndex, to: s.utf16.firstIndex(of: 124)!)
    let sql = s.replacingOccurrences(of: "|", with: "")
    return CompletionEngine(schema: schema, flavor: flavor, currentDatabase: "shop").complete(sql: sql, cursor: cursor)
}

private func complete(_ s: String, flavor: ServerFlavor = .mysql) -> [String] { run(s, flavor: flavor).items.map(\.label) }

@Suite struct CompletionTests {
    @Test func tableAfterFrom() {
        let r = run("SELECT * FROM us|")
        #expect(r.items.first?.label == "users")
        #expect(r.items.first?.kind == .table)
        #expect(r.replaceRange == 14..<16)
    }

    @Test func dbQualifiedTables() {
        #expect(complete("SELECT * FROM other.|") == ["logs"])
    }

    @Test func aliasDeclaredAfterCursor() {
        #expect(complete("SELECT u.| FROM users u") == ["id", "name", "email"])
        #expect(complete("SELECT u.na| FROM users AS u JOIN orders o ON o.user_id = u.id").first == "name")
    }

    @Test func joinAlias() {
        #expect(complete("SELECT * FROM users u JOIN orders o ON o.|") == ["id", "user_id", "total", "created_at"])
    }

    @Test func whereColumns() {
        let r = run("SELECT * FROM users WHERE em|")
        #expect(r.items.first?.label == "email")
        #expect(r.items.first?.kind == .column)
    }

    @Test func statementLocal() {
        let l = complete("SELECT * FROM users; SELECT * FROM orders WHERE to|")
        #expect(l.contains("total"))
        #expect(!l.contains("email"))
    }

    @Test func quotedNames() {
        #expect(run("SELECT * FROM `order items` oi WHERE oi.my|").items.first?.insertText == "`my col`")
        let r = run("SELECT * FROM `order items` oi WHERE oi.`my|")
        #expect(r.items.first?.insertText == "`my col`")
        #expect(r.replaceRange == 40..<43)
    }

    @Test func keywords() {
        let r = run("SEL|")
        #expect(r.items.first?.label == "SELECT")
        #expect(r.items.first?.kind == .keyword)
    }

    @Test func updateAndInsert() {
        #expect(complete("UPDATE users SET em|").first == "email")
        #expect(Set(complete("INSERT INTO ord|").prefix(2)) == ["order items", "orders"])
    }

    @Test func emojiBeforeCursor() {
        let r = run("SELECT '🙂', u.| FROM users u")
        #expect(r.replaceRange == 15..<15)
        #expect(r.items.map(\.label) == ["id", "name", "email"])
        let p = run("SELECT '🙂', na| FROM users")
        #expect(p.items.first?.label == "name")
        #expect(p.replaceRange == 13..<15)
    }

    @Test func insideStringOrComment() {
        #expect(complete("SELECT * FROM users WHERE name = 'u.|'").isEmpty)
        #expect(complete("SELECT * FROM users -- us|").isEmpty)
        #expect(complete("SELECT * FROM users /* us| */").isEmpty)
    }

    @Test func onDuplicateKeyUpdate() {
        let a = run("INSERT INTO users (id,email) VALUES (1,'x') ON DUPLICATE KEY UPDATE em|").items
        #expect(a.first?.label == "email" && a.first?.kind == .column)
        #expect(!a.contains { $0.kind == .table })
        #expect(complete("INSERT INTO users (id,email) VALUES (1,'x') ON DUPLICATE KEY UPDATE email = 'y', na|").first == "name")
        #expect(complete("UPDATE us|").first == "users")
    }

    @Test func laterStatementAliasDoesNotLeak() {
        #expect(complete("SELECT x.`na|; SELECT * FROM users x").isEmpty)
        #expect(complete("SELECT x.na|; SELECT * FROM users x").isEmpty)
    }

    @Test func groupOrderOfferBY() {
        #expect(complete("SELECT * FROM users GROUP B|").first == "BY")
        #expect(complete("SELECT * FROM users ORDER B|").first == "BY")
        let r = run("SELECT * FROM users ORDER |").items
        #expect(r.first?.label == "BY")
        #expect(r.allSatisfy { $0.kind == .keyword })
    }

    @Test func flavor() {
        let my = complete("RETUR|", flavor: .mysql)
        #expect(my.contains("RETURN") && my.contains("RETURNS") && !my.contains("RETURNING"))
        #expect(complete("RETUR|", flavor: .mariadb).contains("RETURNING"))
    }

    @Test func halfTypedSQL() {
        #expect(complete("SELECT * FROM users WHERE (em|").first == "email")
        let r = run("SELECT u.| FROM")
        #expect(r.items.allSatisfy { $0.kind != .table })
        #expect(complete("SELECT * FROM users WHERE |").prefix(3) == ["id", "name", "email"])
        let afterTable = run("SELECT * FROM users |").items
        #expect(afterTable.contains { $0.label == "WHERE" })
        #expect(afterTable.allSatisfy { $0.kind == .keyword })
        #expect(complete("SELECT other.logs.| FROM other.logs") == ["id", "msg"])
        #expect(complete("SELECT l.| FROM other.logs l") == ["id", "msg"])
        #expect(complete("SELECT * FROM users, ord|").first == "order items")
        #expect(complete("SELECT * FROM users LEFT JOIN o|").contains("orders"))
        #expect(complete("SELECT 1;|").first == "ADD")
    }

    @Test func performance() {
        var tables: [String: TableSchema] = [:]
        for i in 0..<5000 { tables["t\(i)"] = table("t\(i)", (0..<20).map { "c\($0)" }) }
        let schema = SchemaSnapshot(databases: ["shop": tables])
        let clock = ContinuousClock()
        var engine: CompletionEngine?
        let initTime = clock.measure { engine = CompletionEngine(schema: schema, flavor: .mysql, currentDatabase: "shop") }
        var result: CompletionResult?
        let completeTime = clock.measure { result = engine!.complete(sql: "SELECT t. FROM t4999 t", cursor: 9) }
        print("CompletionEngine.init: \(initTime), complete: \(completeTime)")
        #expect(result?.items.count == 20)
        #expect(initTime < .milliseconds(500))
        #expect(completeTime < .milliseconds(50))
    }
}

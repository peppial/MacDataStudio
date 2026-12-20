import Foundation
import DataStudioCore

public enum SchemaLoader {
    private static let system = "('information_schema','performance_schema','mysql','sys')"

    private static func rows(_ c: DBConnection, _ sql: String) async throws -> [[Value]] {
        var out: [[Value]] = []
        for r in try await c.execute(sql) { if case .rows(let rs) = r { out += rs.rows } }
        return out
    }

    private static func str(_ v: Value) -> String {
        switch v {
        case .null: return ""
        case .text(let s): return s
        case .bytes(let d): return String(decoding: d, as: UTF8.self)
        }
    }

    private static func column(_ r: [Value], offset: Int, flavor: ServerFlavor) -> ColumnInfo {
        var def: String? = r[offset + 2] == .null ? nil : str(r[offset + 2])
        // MariaDB: bare NULL means no default; string literals come back quoted with '' doubled.
        if flavor == .mariadb, let d = def {
            if d == "NULL" { def = nil }
            else if d.count >= 2, d.hasPrefix("'"), d.hasSuffix("'") {
                def = String(d.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
            }
        }
        return ColumnInfo(name: str(r[offset]), type: str(r[offset + 1]), nullable: str(r[offset + 3]) == "YES",
                          defaultValue: def, extra: str(r[offset + 4]), comment: str(r[offset + 5]),
                          ordinal: Int(str(r[offset + 6])) ?? 0)
    }

    private static let columnList = "COLUMN_NAME AS n, COLUMN_TYPE AS t, COLUMN_DEFAULT AS d, IS_NULLABLE AS nl, EXTRA AS x, COLUMN_COMMENT AS c, ORDINAL_POSITION AS o"

    public static func databases(_ c: DBConnection) async throws -> [String] {
        try await rows(c, "SELECT SCHEMA_NAME AS n FROM information_schema.SCHEMATA ORDER BY SCHEMA_NAME").map { str($0[0]) }
    }

    public static func loadSnapshot(_ c: DBConnection) async throws -> SchemaSnapshot {
        let flavor = await c.info.flavor
        var snap = SchemaSnapshot()
        for r in try await rows(c, "SELECT TABLE_SCHEMA AS s, TABLE_NAME AS n, TABLE_TYPE AS t FROM information_schema.TABLES WHERE TABLE_SCHEMA NOT IN \(system)") {
            snap.databases[str(r[0]), default: [:]][str(r[1])] = TableSchema(name: str(r[1]), isView: str(r[2]) == "VIEW", columns: [])
        }
        for r in try await rows(c, "SELECT TABLE_SCHEMA AS s, TABLE_NAME AS tn, \(columnList) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA NOT IN \(system) ORDER BY TABLE_SCHEMA, TABLE_NAME, ORDINAL_POSITION") {
            let (db, tn) = (str(r[0]), str(r[1]))
            snap.databases[db]?[tn]?.columns.append(column(r, offset: 2, flavor: flavor))
        }
        return snap
    }

    public static func loadStructure(_ c: DBConnection, database: String, table: String) async throws -> TableStructure {
        let info = await c.info
        let db = sqlLiteral(.text(database), noBackslashEscapes: info.noBackslashEscapes)
        let tb = sqlLiteral(.text(table), noBackslashEscapes: info.noBackslashEscapes)
        let columns = try await rows(c, "SELECT \(columnList) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = \(db) AND TABLE_NAME = \(tb) ORDER BY ORDINAL_POSITION")
            .map { column($0, offset: 0, flavor: info.flavor) }

        var indexes: [IndexInfo] = []
        for r in try await rows(c, "SELECT INDEX_NAME AS n, COLUMN_NAME AS c, NON_UNIQUE AS u, INDEX_TYPE AS t FROM information_schema.STATISTICS WHERE TABLE_SCHEMA = \(db) AND TABLE_NAME = \(tb) ORDER BY INDEX_NAME, SEQ_IN_INDEX") {
            let (name, col) = (str(r[0]), str(r[1]))
            if let i = indexes.firstIndex(where: { $0.name == name }) { indexes[i].columns.append(col) }
            else { indexes.append(IndexInfo(name: name, columns: [col], unique: str(r[2]) == "0", type: str(r[3]))) }
        }

        var fks: [ForeignKeyInfo] = []
        let fkSQL = """
            SELECT k.CONSTRAINT_NAME AS n, k.COLUMN_NAME AS c, k.REFERENCED_TABLE_SCHEMA AS rs, k.REFERENCED_TABLE_NAME AS rt, \
            k.REFERENCED_COLUMN_NAME AS rc, r.UPDATE_RULE AS ur, r.DELETE_RULE AS dr \
            FROM information_schema.KEY_COLUMN_USAGE k JOIN information_schema.REFERENTIAL_CONSTRAINTS r \
            ON r.CONSTRAINT_SCHEMA = k.CONSTRAINT_SCHEMA AND r.CONSTRAINT_NAME = k.CONSTRAINT_NAME AND r.TABLE_NAME = k.TABLE_NAME \
            WHERE k.TABLE_SCHEMA = \(db) AND k.TABLE_NAME = \(tb) AND k.REFERENCED_TABLE_NAME IS NOT NULL \
            ORDER BY k.CONSTRAINT_NAME, k.ORDINAL_POSITION
            """
        for r in try await rows(c, fkSQL) {
            let (name, col, rc) = (str(r[0]), str(r[1]), str(r[4]))
            if let i = fks.firstIndex(where: { $0.name == name }) { fks[i].columns.append(col); fks[i].refColumns.append(rc) }
            else { fks.append(ForeignKeyInfo(name: name, columns: [col], refDatabase: str(r[2]), refTable: str(r[3]), refColumns: [rc], onUpdate: str(r[5]), onDelete: str(r[6]))) }
        }

        let isView = !(try await rows(c, "SELECT 1 FROM information_schema.TABLES WHERE TABLE_SCHEMA = \(db) AND TABLE_NAME = \(tb) AND TABLE_TYPE = 'VIEW'")).isEmpty
        let q = "\(quoteIdentifier(database)).\(quoteIdentifier(table))"
        let ddl = try await rows(c, "SHOW CREATE \(isView ? "VIEW" : "TABLE") \(q)").first.map { str($0[1]) } ?? ""
        return TableStructure(columns: columns, indexes: indexes, foreignKeys: fks, ddl: ddl)
    }
}

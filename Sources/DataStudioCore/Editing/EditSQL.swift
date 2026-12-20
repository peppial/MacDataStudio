import Foundation

public struct TableRef: Hashable, Sendable {
    public var database: String, table: String
    public init(database: String, table: String) { self.database = database; self.table = table }
}

public enum PendingChange: Sendable, Equatable {
    case update(key: [String: Value], set: [String: Value])
    case insert([String: Value])
    case delete(key: [String: Value])
}

public struct EditConflict: Error {
    public var index: Int
    public var statement: String
    public var affected: UInt64
    public init(index: Int, statement: String, affected: UInt64) {
        self.index = index; self.statement = statement; self.affected = affected
    }
}

/// One statement per change; columns in sorted order, no trailing `;`.
public func editStatements(_ changes: [PendingChange], table: TableRef, noBackslashEscapes: Bool) -> [String] {
    let target = quoteIdentifier(table.database) + "." + quoteIdentifier(table.table)
    func lit(_ v: Value) -> String { sqlLiteral(v, noBackslashEscapes: noBackslashEscapes) }
    func `where`(_ key: [String: Value]) -> String {
        key.sorted { $0.key < $1.key }.map {
            if case .null = $0.value { return quoteIdentifier($0.key) + " IS NULL" }
            return quoteIdentifier($0.key) + " = " + lit($0.value)
        }.joined(separator: " AND ")
    }
    return changes.map { change in
        switch change {
        case .update(let key, let set):
            let assigns = set.sorted { $0.key < $1.key }.map { quoteIdentifier($0.key) + " = " + lit($0.value) }
            return "UPDATE \(target) SET \(assigns.joined(separator: ", ")) WHERE \(`where`(key)) LIMIT 1"
        case .insert(let row):
            let r = row.sorted { $0.key < $1.key }
            return "INSERT INTO \(target) (\(r.map { quoteIdentifier($0.key) }.joined(separator: ", "))) VALUES (\(r.map { lit($0.value) }.joined(separator: ", ")))"
        case .delete(let key):
            return "DELETE FROM \(target) WHERE \(`where`(key)) LIMIT 1"
        }
    }
}

/// PRIMARY columns, else the first unique index whose columns are all NOT NULL, else nil.
public func editableKey(_ s: TableStructure) -> [String]? {
    if let p = s.indexes.first(where: { $0.name == "PRIMARY" }) { return p.columns }
    let notNull = Set(s.columns.filter { !$0.nullable }.map(\.name))
    return s.indexes.first { $0.unique && !$0.columns.isEmpty && $0.columns.allSatisfy(notNull.contains) }?.columns
}

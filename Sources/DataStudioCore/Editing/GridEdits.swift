import Foundation

/// Loaded rows use their row index; added rows use -1, -2, …
public typealias RowID = Int

/// Pending grid edits over one loaded page. Rows are addressed by grid row: the loaded rows first, then added rows.
public struct GridEdits: Sendable {
    public enum RowState: Sendable { case clean, edited, inserted, deleted }

    public let columns: [String]
    public let rows: [[Value]]
    public let key: [String]
    public private(set) var pending: [RowID: PendingChange] = [:]
    /// Added rows in creation order.
    public private(set) var newRows: [RowID] = []
    private var nextNew = -1

    public init(columns: [String], rows: [[Value]], key: [String]) {
        self.columns = columns; self.rows = rows; self.key = key
    }

    public var rowCount: Int { rows.count + newRows.count }
    public var hasChanges: Bool { !pending.isEmpty }

    public func rowID(_ row: Int) -> RowID { row < rows.count ? row : newRows[row - rows.count] }

    private func original(_ row: Int) -> [String: Value] {
        Dictionary(zip(columns, rows[row]), uniquingKeysWith: { a, _ in a })
    }
    private func originalKey(_ row: Int) -> [String: Value] {
        let o = original(row)
        return Dictionary(uniqueKeysWithValues: key.map { ($0, o[$0] ?? .null) })
    }

    public func state(row: Int) -> RowState {
        switch pending[rowID(row)] {
        case nil: .clean
        case .update?: .edited
        case .insert?: .inserted
        case .delete?: .deleted
        }
    }

    /// What the grid shows: the pending value, else the loaded one. Nil for an added row's unset column (server default).
    public func value(row: Int, column: Int) -> Value? {
        let name = columns[column]
        switch pending[rowID(row)] {
        case .update(_, let set)?: return set[name] ?? rows[row][column]
        case .insert(let r)?: return r[name]
        default: return row < rows.count ? rows[row][column] : nil
        }
    }

    public func isEdited(row: Int, column: Int) -> Bool {
        switch pending[rowID(row)] {
        case .update(_, let set)?: set[columns[column]] != nil
        case .insert(let r)?: r[columns[column]] != nil
        default: false
        }
    }

    /// Deleted rows are left alone. Setting a loaded cell back to its original value drops it from the update.
    public mutating func set(row: Int, column: String, to v: Value) {
        let id = rowID(row)
        switch pending[id] {
        case .delete?: return
        case .insert(var r)?:
            r[column] = v
            pending[id] = .insert(r)
        case .update(let k, var set)?:
            set[column] = original(row)[column] == v ? nil : v
            pending[id] = set.isEmpty ? nil : .update(key: k, set: set)
        case nil:
            guard original(row)[column] != v else { return }
            pending[id] = .update(key: originalKey(row), set: [column: v])
        }
    }

    /// Returns the new row's grid row.
    @discardableResult public mutating func addRow() -> Int {
        let id = nextNew
        nextNew -= 1
        newRows.append(id)
        pending[id] = .insert([:])
        return rowCount - 1
    }

    /// Loaded rows become a delete by their original key (replacing any update); added rows are removed.
    public mutating func delete(rows gridRows: IndexSet) {
        let ids = gridRows.map(rowID)
        for id in ids {
            if id < 0 { pending[id] = nil; newRows.removeAll { $0 == id } }
            else { pending[id] = .delete(key: originalKey(id)) }
        }
    }

    public mutating func revert() { pending = [:]; newRows = []; nextNew = -1 }

    /// Updates, then deletes, then inserts; row order within each group.
    public var ordered: [(id: RowID, change: PendingChange)] {
        func group(_ c: PendingChange) -> Int {
            switch c { case .update: 0; case .delete: 1; case .insert: 2 }
        }
        return pending.map { (id: $0.key, change: $0.value) }
            .sorted { (group($0.change), abs($0.id)) < (group($1.change), abs($1.id)) }
    }

    public func statements(table: TableRef, noBackslashEscapes: Bool) -> [String] {
        editStatements(ordered.map(\.change), table: table, noBackslashEscapes: noBackslashEscapes)
    }

    /// 1-based grid row of the change behind statement `index` of `ordered`.
    public func gridRow(forStatement index: Int) -> Int {
        let id = ordered[index].id
        return (id >= 0 ? id : rows.count + (newRows.firstIndex(of: id) ?? 0)) + 1
    }
}

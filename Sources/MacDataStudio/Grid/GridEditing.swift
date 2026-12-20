import Foundation
import Observation
import DBClient
import DataStudioCore

/// Pending edits of one browsed page; the merge rules live in `GridEdits` (unit-tested).
@MainActor @Observable
final class GridEditing {
    /// Statements exactly as previewed, parallel to their changes and 1-based grid rows (for the conflict message).
    struct Batch {
        let statements: [String]
        let kinds: [PendingChange]
        let gridRows: [Int]
        let noBackslashEscapes: Bool
    }

    let table: TableRef
    private(set) var edits: GridEdits
    var key: [String] { edits.key }
    var pending: [RowID: PendingChange] { edits.pending }

    init(table: TableRef, key: [String], result: ResultSet) {
        self.table = table
        edits = GridEdits(columns: result.columns.map(\.name), rows: result.rows, key: key)
    }

    func setCell(row: Int, column: String, to v: Value) { edits.set(row: row, column: column, to: v) }
    func setNull(row: Int, column: String) { setCell(row: row, column: column, to: .null) }
    @discardableResult func addRow() -> Int { edits.addRow() }
    func deleteRows(_ rows: IndexSet) { edits.delete(rows: rows) }
    func revert() { edits.revert() }

    func statements(noBackslashEscapes: Bool) -> [String] {
        edits.statements(table: table, noBackslashEscapes: noBackslashEscapes)
    }

    func batch(noBackslashEscapes: Bool) -> Batch {
        let s = statements(noBackslashEscapes: noBackslashEscapes)
        return Batch(statements: s, kinds: edits.ordered.map(\.change), gridRows: s.indices.map(edits.gridRow(forStatement:)),
              noBackslashEscapes: noBackslashEscapes)
    }
}

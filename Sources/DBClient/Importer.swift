import Foundation
import DataStudioCore

/// `row` is the 1-based CSV data row (first row of the failing batch for server errors); 0 when no row applies.
public struct ImportError: Error, Sendable, LocalizedError {
    public var row: Int
    public var message: String
    public var errorDescription: String? { row > 0 ? "Row \(row): \(message)" : message }
}

/// `index` is the 0-based position among the runnable statements.
public struct ScriptError: Error, Sendable, LocalizedError {
    public var index: Int
    public var statement: String
    public var underlying: DBError
    public var errorDescription: String? { "Statement \(index + 1) failed: \(underlying.errorDescription ?? underlying.message)" }
}

public enum Importer {
    /// One transaction of multi-row INSERTs. Any error or cancellation rolls back (and closes `on` if the rollback fails).
    /// Returns the number of rows inserted. The caller owns `on` and closes it.
    public static func importCSV(_ r: CSVReader, into table: TableRef, mapping: [Int: String], on conn: DBConnection,
                                 batchSize: Int = 500, progress: @Sendable (Int) -> Void) async throws -> Int {
        let cols = mapping.sorted { $0.key < $1.key }
        guard !cols.isEmpty else { throw ImportError(row: 0, message: "No columns are mapped") }
        let head = "INSERT INTO " + quoteIdentifier(table.database) + "." + quoteIdentifier(table.table)
            + " (" + cols.map { quoteIdentifier($0.value) }.joined(separator: ", ") + ") VALUES "
        let expected = r.header()?.count
        var batch: [[Value]] = [], batchStart = 1, total = 0

        func flush() async throws {
            guard !batch.isEmpty else { return }
            try Task.checkCancellation()
            let nbe = await conn.info.noBackslashEscapes
            let values = batch.map { "(" + $0.map { sqlLiteral($0, noBackslashEscapes: nbe) }.joined(separator: ", ") + ")" }
            do { _ = try await conn.execute(head + values.joined(separator: ",")) }
            catch let e as DBError { throw ImportError(row: batchStart, message: e.errorDescription ?? e.message) }
            total += batch.count
            batchStart += batch.count
            batch = []
            progress(total)
        }

        _ = try await conn.execute("START TRANSACTION")
        do {
            var n = 0, width = expected
            for row in r {
                n += 1
                if width == nil { width = row.count }
                guard row.count == width else { throw ImportError(row: n, message: "Expected \(width!) fields but found \(row.count)") }
                guard let m = cols.last?.key, m < row.count else { throw ImportError(row: n, message: "Mapped column is beyond the row's fields") }
                batch.append(cols.map { row[$0.key] })
                if batch.count >= batchSize { try await flush() }
            }
            if let e = r.error { throw ImportError(row: e.row, message: e.message) }
            try await flush()
            try Task.checkCancellation()
            _ = try await conn.execute("COMMIT")
            return total
        } catch {
            do { _ = try await conn.execute("ROLLBACK") } catch { await conn.close() }
            throw error
        }
    }

    /// Runs each statement in order on `conn`; no rollback (scripts may contain DDL).
    @discardableResult
    public static func runScript(_ sql: String, on conn: DBConnection, progress: @Sendable (Int, Int) -> Void) async throws -> Int {
        // shortcut: whole script read into memory, stream it if multi-GB dumps matter
        let u = Array(sql.utf16)
        let ranges = runnableStatementRanges(sql)
        progress(0, ranges.count)
        for (i, r) in ranges.enumerated() {
            try Task.checkCancellation()
            let stmt = String(decoding: u[r], as: UTF16.self)
            // shortcut: a SELECT in a script buffers its whole result (rowLimit 1 would KILL a CALL mid-procedure), add a drain-and-discard execute if huge script SELECTs matter.
            do { _ = try await conn.execute(stmt, rowLimit: nil) }
            catch let e as DBError where e.code == 1065 { /* ER_EMPTY_QUERY: a version comment this server ignores */ }
            catch let e as DBError { throw ScriptError(index: i, statement: stmt, underlying: e) }
            progress(i + 1, ranges.count)
        }
        return ranges.count
    }
}

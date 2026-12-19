import Foundation
import DataStudioCore

public enum Export {
    /// Mutated only inside the stream callback, which runs serially on the connection's queue.
    private final class State: @unchecked Sendable {
        var w: any RowWriter, began = false, count = 0
        init(_ w: any RowWriter) { self.w = w }
    }

    /// Runs `body` against a temp file beside `url`, then moves it into place (replacing). Any failure removes the temp file.
    static func replacing(_ url: URL, _ body: (FileHandle) async throws -> Void) async throws {
        let fm = FileManager.default
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).part")
        guard fm.createFile(atPath: tmp.path, contents: nil) else {
            throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: url.path])
        }
        do {
            let h = try FileHandle(forWritingTo: tmp)
            defer { try? h.close() }
            try await body(h)
            try h.close()
            try Task.checkCancellation() // a late cancel must not report success
            if fm.fileExists(atPath: url.path) { _ = try fm.replaceItemAt(url, withItemAt: tmp) } else { try fm.moveItem(at: tmp, to: url) }
        } catch {
            try? fm.removeItem(at: tmp)
            throw error
        }
    }

    /// Streams `SELECT *` over its own connection (the session's stays free). `progress` gets the running row count per batch.
    /// Cancelling the calling task stops the export and removes the partial file.
    public static func table(config: ConnectConfig, table: TableRef, format: ExportFormat, to url: URL,
                             progress: @Sendable (Int) -> Void) async throws {
        let conn = try await DBConnection(config)
        do {
            try await replacing(url) { h in
                let sql = "SELECT * FROM " + quoteIdentifier(table.database) + "." + quoteIdentifier(table.table)
                let st = State(makeWriter(format, output: h, table: table, noBackslashEscapes: await conn.info.noBackslashEscapes))
                try await conn.stream(sql, batchSize: 5000) { @Sendable cols, rows in
                    try Task.checkCancellation()
                    if !st.began { try st.w.begin(columns: cols.map(\.name)); st.began = true }
                    try st.w.write(rows)
                    st.count += rows.count
                    progress(st.count)
                }
                var w = st.w
                if !st.began { // no rows, so no batch carried the column names
                    guard case .rows(let rs)? = try await conn.execute(sql + " LIMIT 0").first else { return }
                    try w.begin(columns: rs.columns.map(\.name))
                }
                try w.finish()
            }
        } catch {
            await conn.close()
            throw error
        }
        await conn.close()
    }

    /// Writes an in-memory result (`table` is nil for ad-hoc queries, so SQL uses `result`).
    public static func result(_ rs: ResultSet, format: ExportFormat, table: TableRef? = nil, noBackslashEscapes: Bool, to url: URL,
                              progress: @Sendable (Int) -> Void = { _ in }) async throws {
        try await replacing(url) { h in
            var w = makeWriter(format, output: h, table: table, noBackslashEscapes: noBackslashEscapes)
            try w.begin(columns: rs.columns.map(\.name))
            for start in stride(from: 0, to: rs.rows.count, by: 5000) {
                try Task.checkCancellation()
                let end = min(start + 5000, rs.rows.count)
                try w.write(Array(rs.rows[start..<end]))
                progress(end)
            }
            try w.finish()
        }
    }
}

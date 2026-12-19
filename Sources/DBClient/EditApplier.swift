import Foundation
import DataStudioCore

public enum EditApplier {
    /// Runs all statements in one transaction, isolated on the connection actor so no other call can join it.
    /// Note: `START TRANSACTION` implicitly commits any transaction the user left open on this connection. `kinds` must be parallel to `statements` (precondition).
    /// An UPDATE/DELETE not affecting exactly 1 row throws `EditConflict`; any error rolls back and is rethrown.
    public static func apply(_ statements: [String], kinds: [PendingChange], on c: isolated DBConnection) async throws {
        precondition(statements.count == kinds.count, "statements and kinds must be parallel")
        _ = try c.execute("START TRANSACTION")
        do {
            for (i, sql) in statements.enumerated() {
                let results = try c.execute(sql)
                if case .insert = kinds[i] { continue }
                var affected: UInt64 = 0
                if case .affected(let n, _)? = results.last { affected = n }
                if affected != 1 { throw EditConflict(index: i, statement: sql, affected: affected) }
            }
            _ = try c.execute("COMMIT")
        } catch {
            // Original error wins; if ROLLBACK fails, closing the connection makes the server roll back.
            if (try? c.execute("ROLLBACK")) == nil { c.close() }
            throw error
        }
    }
}

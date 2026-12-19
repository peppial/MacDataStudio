import Foundation
import DataStudioCore

public enum EditApplier {
    /// Runs all statements in one transaction. `kinds` must be parallel to `statements` (precondition).
    /// An UPDATE/DELETE not affecting exactly 1 row throws `EditConflict`; any error rolls back and is rethrown.
    public static func apply(_ statements: [String], kinds: [PendingChange], on c: DBConnection) async throws {
        precondition(statements.count == kinds.count, "statements and kinds must be parallel")
        _ = try await c.execute("START TRANSACTION")
        do {
            for (i, sql) in statements.enumerated() {
                let results = try await c.execute(sql)
                if case .insert = kinds[i] { continue }
                var affected: UInt64 = 0
                if case .affected(let n, _)? = results.last { affected = n }
                if affected != 1 { throw EditConflict(index: i, statement: sql, affected: affected) }
            }
            _ = try await c.execute("COMMIT")
        } catch {
            _ = try? await c.execute("ROLLBACK") // original error wins over a rollback failure
            throw error
        }
    }
}

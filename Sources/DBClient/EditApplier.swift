import Foundation
import DataStudioCore

/// Thrown instead of applying edits, because `START TRANSACTION` would silently commit the user's open transaction.
public struct OpenTransactionError: Error, LocalizedError {
    public static let message = "This connection has an open transaction (from a query tab). COMMIT or ROLLBACK it first."
    public var errorDescription: String? { Self.message }
}

/// Thrown instead of applying edits when the connection's NO_BACKSLASH_ESCAPES mode is not the one the statements were generated for.
public struct EscapeModeChangedError: Error, LocalizedError {
    public var errorDescription: String? { "The server's SQL mode changed since the statements were generated — nothing was saved. Review again." }
}

public enum EditApplier {
    /// Runs all statements in one transaction, isolated on the connection actor so no other call can join it.
    /// Refuses with `OpenTransactionError` while a transaction is open, since `START TRANSACTION` would commit it. `kinds` must be parallel to `statements` (precondition).
    /// An UPDATE/DELETE not affecting exactly 1 row throws `EditConflict`; any error rolls back and is rethrown.
    /// `expectedNoBackslashEscapes`: the escape mode the statements were generated with; a mismatch throws `EscapeModeChangedError`.
    public static func apply(_ statements: [String], kinds: [PendingChange], expectedNoBackslashEscapes: Bool, on c: isolated DBConnection) async throws {
        precondition(statements.count == kinds.count, "statements and kinds must be parallel")
        if c.info.inTransaction { throw OpenTransactionError() }
        if c.info.noBackslashEscapes != expectedNoBackslashEscapes { throw EscapeModeChangedError() }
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

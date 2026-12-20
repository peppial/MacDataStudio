import Foundation

/// One page of a table. `filter` is the user's own WHERE expression, run as typed; blank means none.
public func browseQuery(_ t: TableRef, filter: String?, sort: (column: String, ascending: Bool)?, page: Int, pageSize: Int = 500) -> String {
    var sql = "SELECT * FROM \(quoteIdentifier(t.database)).\(quoteIdentifier(t.table))"
    if let f = filter?.trimmingCharacters(in: .whitespacesAndNewlines), !f.isEmpty { sql += " WHERE (\(f))" }
    if let sort { sql += " ORDER BY \(quoteIdentifier(sort.column)) \(sort.ascending ? "ASC" : "DESC")" }
    return sql + " LIMIT \(pageSize) OFFSET \(page * pageSize)"
}

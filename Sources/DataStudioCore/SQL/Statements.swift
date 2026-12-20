import Foundation

/// `statementRanges` minus those holding only whitespace and comments (nothing to send to the server).
/// Version comments (`/*!40101 ... */`, `/*M!100616 ... */`) are executable, so they count.
public func runnableStatementRanges(_ sql: String) -> [Range<Int>] {
    let u = Array(sql.utf16)
    return statementRanges(sql).filter { r in
        tokenize(String(decoding: u[r], as: UTF16.self)).contains { $0.kind != .whitespace && ($0.kind != .comment || $0.text.hasPrefix("/*!") || $0.text.hasPrefix("/*M!")) }
    }
}

/// The statement to run for a caret: the last one starting at or before it, else the first.
/// Unlike completion's rule, a caret just after `;` runs the statement it ends, not the next one.
public func runStatementRange(among ranges: [Range<Int>], at caret: Int) -> Range<Int>? {
    ranges.last { $0.lowerBound <= caret } ?? ranges.first
}

private func significant(_ sql: String) -> [Token] {
    tokenize(sql).filter { $0.kind != .whitespace && $0.kind != .comment }
}

/// First word is CREATE, ALTER, DROP, RENAME or TRUNCATE: the schema may have changed.
public func isDDL(_ sql: String) -> Bool {
    guard let t = significant(sql).first, t.kind == .word else { return false }
    return ["CREATE", "ALTER", "DROP", "RENAME", "TRUNCATE"].contains(t.text.uppercased())
}

/// The database named by a `USE db` statement, unquoted.
public func useTarget(_ sql: String) -> String? {
    let t = significant(sql)
    guard t.count == 2 || (t.count == 3 && t[2].kind == .semicolon),
          t[0].kind == .word, t[0].text.uppercased() == "USE",
          t[1].kind == .word || (t[1].kind == .quotedIdentifier && t[1].isTerminated) else { return nil }
    return t[1].text
}

/// True unless the statement starts with a read-only keyword, i.e. re-running it might repeat side effects.
public func rerunNeedsConfirmation(_ sql: String) -> Bool {
    guard let t = significant(sql).first, t.kind == .word else { return true }
    return !["SELECT", "WITH", "SHOW", "DESCRIBE", "DESC", "EXPLAIN", "TABLE", "VALUES"].contains(t.text.uppercased())
}

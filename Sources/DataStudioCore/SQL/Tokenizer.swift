import Foundation
public enum TokenKind: Sendable, Equatable {
    case word, quotedIdentifier, string, number, comment, variable, op, dot, comma, semicolon, lparen, rparen, whitespace
}

public struct Token: Sendable, Equatable {
    public let kind: TokenKind
    /// UTF-16 offsets into the source string.
    public let range: Range<Int>
    /// Source text; for `quotedIdentifier` the unquoted name.
    public let text: String
    /// False only for an unterminated string, quoted identifier or block comment.
    public let isTerminated: Bool
}

private func str(_ u: ArraySlice<UInt16>) -> String { String(decoding: u, as: UTF16.self) }
private func ch(_ c: Character) -> UInt16 { c.utf16.first! }
private func isWordChar(_ c: UInt16) -> Bool {
    (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || c == 0x5F || c == 0x24 || c >= 0x80
}
private func isDigit(_ c: UInt16) -> Bool { c >= 0x30 && c <= 0x39 }

/// Scans one token starting at `i` (always makes progress). `withText: false` leaves `text` empty (hot path for splitting).
private func scan(_ u: [UInt16], _ i: Int, withText: Bool = true) -> Token {
    let n = u.count
    let c = u[i]
    func tok(_ kind: TokenKind, _ end: Int, _ terminated: Bool = true, text: @autoclosure () -> String? = nil) -> Token {
        Token(kind: kind, range: i..<end, text: withText ? text() ?? str(u[i..<end]) : "", isTerminated: terminated)
    }
    func at(_ j: Int) -> UInt16 { j < n ? u[j] : 0 }

    if c <= 0x20 {
        var j = i + 1
        while j < n, u[j] <= 0x20 { j += 1 }
        return tok(.whitespace, j)
    }
    // Quoted: string (' or ") honours backslash and doubled quote; backtick only doubling.
    if c == ch("'") || c == ch("\"") || c == ch("`") {
        var j = i + 1
        var closed = false
        while j < n {
            if u[j] == ch("\\"), c != ch("`") { j += 2; continue }
            if u[j] == c {
                if at(j + 1) == c { j += 2; continue }
                closed = true; j += 1; break
            }
            j += 1
        }
        j = min(j, n)
        if c == ch("`") {
            return tok(.quotedIdentifier, j, closed, text: str(u[(i + 1)..<(closed ? j - 1 : j)]).replacingOccurrences(of: "``", with: "`"))
        }
        return tok(.string, j, closed)
    }
    if c == ch("#") || (c == ch("-") && at(i + 1) == ch("-") && at(i + 2) <= 0x20) {
        var j = i
        while j < n, u[j] != 0x0A { j += 1 }
        return tok(.comment, j)
    }
    if c == ch("/"), at(i + 1) == ch("*") {
        var j = i + 2
        while j < n, !(u[j] == ch("*") && at(j + 1) == ch("/")) { j += 1 }
        let closed = j < n
        return tok(.comment, closed ? j + 2 : n, closed)
    }
    if isDigit(c) || (c == ch(".") && isDigit(at(i + 1))) {
        let hex = c == ch("0") && (at(i + 1) | 0x20) == ch("x")
        var j = i + 1
        while j < n {
            let d = u[j]
            if isWordChar(d) && d != ch("$") || d == ch(".") { j += 1 }
            else if !hex, (d == ch("+") || d == ch("-")), (u[j - 1] | 0x20) == ch("e") { j += 1 }
            else { break }
        }
        return tok(.number, j)
    }
    if c == ch("@") {
        var j = i + 1
        while j < n, u[j] == ch("@") { j += 1 }
        while j < n, isWordChar(u[j]) { j += 1 }
        return tok(.variable, j)
    }
    if isWordChar(c) {
        var j = i + 1
        while j < n, isWordChar(u[j]) { j += 1 }
        return tok(.word, j)
    }
    switch c {
    case ch("."): return tok(.dot, i + 1)
    case ch(","): return tok(.comma, i + 1)
    case ch(";"): return tok(.semicolon, i + 1)
    case ch("("): return tok(.lparen, i + 1)
    case ch(")"): return tok(.rparen, i + 1)
    default: return tok(.op, i + 1)
    }
}

public func tokenize(_ sql: String) -> [Token] {
    let u = Array(sql.utf16)
    var out: [Token] = []
    var i = 0
    while i < u.count {
        let t = scan(u, i)
        out.append(t)
        i = t.range.upperBound
    }
    return out
}

/// Trimmed UTF-16 ranges of each statement. Splits on `;` (or the current `DELIMITER`)
/// outside strings, comments and quoted identifiers; DELIMITER lines belong to no statement.
public func statementRanges(_ sql: String) -> [Range<Int>] {
    let u = Array(sql.utf16)
    let n = u.count
    var out: [Range<Int>] = []
    var delim = Array(";".utf16)
    var start = 0
    var i = 0
    var lineStart = true // only whitespace seen since the last newline

    func close(_ end: Int) {
        var a = start, b = end
        while a < b, u[a] <= 0x20 { a += 1 }
        while b > a, u[b - 1] <= 0x20 { b -= 1 }
        if a < b { out.append(a..<b) }
    }
    func matchesDelim(_ q: Int) -> Bool {
        q + delim.count <= n && u[q..<(q + delim.count)].elementsEqual(delim)
    }

    while i < n {
        let t = scan(u, i, withText: false)
        let end = t.range.upperBound
        switch t.kind {
        case .whitespace:
            if u[i..<end].contains(0x0A) { lineStart = true }
            i = end
            continue
        case .string, .quotedIdentifier, .comment:
            break
        default:
            if lineStart, t.kind == .word, end - i == 9, str(u[i..<end]).lowercased() == "delimiter", at(u, end) <= 0x20, at(u, end) != 0x0A {
                var e = end
                while e < n, u[e] != 0x0A { e += 1 }
                let arg = str(u[end..<e]).split(whereSeparator: { $0.isWhitespace }).first.map { Array($0.utf16) }
                if let arg {
                    close(i); delim = arg
                    start = min(e + 1, n); i = start; lineStart = true
                    continue
                }
            }
            // Delimiter may start anywhere inside this token or span into the next one.
            if let q = (i..<end).first(where: matchesDelim) {
                close(q)
                start = q + delim.count; i = start; lineStart = false
                continue
            }
        }
        lineStart = false
        i = end
    }
    close(n)
    return out
}

private func at(_ u: [UInt16], _ i: Int) -> UInt16 { i < u.count ? u[i] : 0 }

/// The statement containing `cursor` (a UTF-16 offset): the first range ending at or after it, else the last.
public func statementRange(in sql: String, at cursor: Int) -> Range<Int> {
    statementRange(among: statementRanges(sql), at: cursor) ?? cursor..<cursor
}

/// Same rule over precomputed ranges; nil when there are none.
public func statementRange(among ranges: [Range<Int>], at cursor: Int) -> Range<Int>? {
    ranges.first(where: { $0.upperBound >= cursor }) ?? ranges.last
}

import Foundation

public enum ExportFormat: CaseIterable, Sendable {
    case csv, json, sqlInsert

    public var fileExtension: String { switch self { case .csv: "csv"; case .json: "json"; case .sqlInsert: "sql" } }
    public var title: String { switch self { case .csv: "CSV"; case .json: "JSON"; case .sqlInsert: "SQL INSERT" } }
}

/// Writes rows to a file as they arrive; `begin` once, `write` per batch, `finish` once.
public protocol RowWriter {
    mutating func begin(columns: [String]) throws
    mutating func write(_ rows: [[Value]]) throws
    mutating func finish() throws
}

public func makeWriter(_ f: ExportFormat, output: FileHandle, table: TableRef?, noBackslashEscapes: Bool) -> any RowWriter {
    switch f {
    case .csv: CSVWriter(out: output)
    case .json: JSONWriter(out: output)
    case .sqlInsert: SQLInsertWriter(out: output, table: table, noBackslashEscapes: noBackslashEscapes)
    }
}

struct CSVWriter: RowWriter {
    let out: FileHandle

    private func field(_ v: Value) -> String {
        let s: String
        switch v {
        case .null: return ""
        case .text(let t): s = t
        case .bytes(let d): s = "0x" + hex(d)
        }
        guard s.isEmpty || s.contains(where: { $0 == "," || $0 == "\"" || $0 == "\r" || $0 == "\n" || $0 == "\r\n" }) else { return s }
        return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    mutating func begin(columns: [String]) throws { try out.write(contentsOf: Data(line(columns.map { .text($0) }).utf8)) }
    mutating func write(_ rows: [[Value]]) throws { try out.write(contentsOf: Data(rows.map(line).joined().utf8)) }
    mutating func finish() throws {}
    private func line(_ r: [Value]) -> String { r.map(field).joined(separator: ",") + "\r\n" }
}

struct JSONWriter: RowWriter {
    let out: FileHandle
    private var keys: [String] = []
    private var first = true

    init(out: FileHandle) { self.out = out }

    private static func string(_ s: String) -> String {
        var r = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": r += "\\\""
            case "\\": r += "\\\\"
            case "\n": r += "\\n"
            case "\r": r += "\\r"
            case "\t": r += "\\t"
            case "\u{2028}": r += "\\u2028"
            case "\u{2029}": r += "\\u2029"
            case _ where u.value < 0x20: r += String(format: "\\u%04x", u.value)
            default: r.unicodeScalars.append(u)
            }
        }
        return r + "\""
    }

    mutating func begin(columns: [String]) throws {
        var seen: [String: Int] = [:]
        keys = columns.map { c in // duplicate labels (a.id, b.id) would collide as JSON keys
            seen[c, default: 0] += 1
            return Self.string(seen[c]! == 1 ? c : "\(c)_\(seen[c]!)")
        }
        try out.write(contentsOf: Data("[".utf8))
    }

    mutating func write(_ rows: [[Value]]) throws {
        var s = ""
        for row in rows {
            s += first ? "\n" : ",\n"
            first = false
            let cells = zip(keys, row).map { k, v -> String in
                switch v {
                case .null: k + ":null"
                case .text(let t): k + ":" + Self.string(t)
                case .bytes(let d): k + ":\"" + d.base64EncodedString() + "\""
                }
            }
            s += "{" + cells.joined(separator: ",") + "}"
        }
        try out.write(contentsOf: Data(s.utf8))
    }

    mutating func finish() throws { try out.write(contentsOf: Data((first ? "]\n" : "\n]\n").utf8)) }
}

struct SQLInsertWriter: RowWriter {
    static let rowsPerStatement = 100
    let out: FileHandle
    let table: TableRef?
    let noBackslashEscapes: Bool
    private var prefix = ""
    private var pending: [String] = []

    init(out: FileHandle, table: TableRef?, noBackslashEscapes: Bool) {
        self.out = out; self.table = table; self.noBackslashEscapes = noBackslashEscapes
    }

    mutating func begin(columns: [String]) throws {
        let target = table.map { quoteIdentifier($0.database) + "." + quoteIdentifier($0.table) } ?? quoteIdentifier("result")
        prefix = "INSERT INTO \(target) (" + columns.map(quoteIdentifier).joined(separator: ", ") + ") VALUES\n"
    }

    mutating func write(_ rows: [[Value]]) throws {
        var s = ""
        for r in rows {
            pending.append("(" + r.map { sqlLiteral($0, noBackslashEscapes: noBackslashEscapes) }.joined(separator: ", ") + ")")
            if pending.count == Self.rowsPerStatement { s += statement() }
        }
        if !s.isEmpty { try out.write(contentsOf: Data(s.utf8)) }
    }

    mutating func finish() throws {
        if !pending.isEmpty { try out.write(contentsOf: Data(statement().utf8)) }
    }

    private mutating func statement() -> String {
        defer { pending.removeAll(keepingCapacity: true) }
        return prefix + pending.joined(separator: ",\n") + ";\n"
    }
}

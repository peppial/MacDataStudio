import Foundation

func hex<S: Sequence>(_ d: S) -> String where S.Element == UInt8 { d.map { String(format: "%02X", $0) }.joined() }

/// `<N bytes> 0x…` with the first 16 bytes in uppercase hex.
public func bytesSummary(_ d: Data) -> String {
    d.isEmpty ? "<0 bytes>" : "<\(d.count) bytes> 0x" + hex(d.prefix(16)) + (d.count > 16 ? "…" : "")
}

/// Line breaks shown as ⏎ so a cell stays on one line.
public func oneLine(_ s: String) -> String {
    var out = ""
    var skipLF = false
    for u in s.unicodeScalars {
        defer { skipLF = u == "\r" }
        if u == "\n" { if !skipLF { out += "⏎" } } else if u == "\r" { out += "⏎" } else { out.unicodeScalars.append(u) }
    }
    return out
}

public func tooltipText(_ s: String, max: Int = 1000) -> String {
    s.count > max ? String(s.prefix(max)) + "…" : s
}

/// One cell's raw value for the clipboard: NULL is empty, text unquoted, bytes as full hex.
public func copyText(_ v: Value) -> String {
    switch v {
    case .null: ""
    case .text(let s): s
    case .bytes(let d): "0x" + hex(d)
    }
}

/// Header row plus rows, tab separated; NULL is empty, awkward fields are quoted CSV-style.
public func tsv(columns: [String], rows: [[Value]]) -> String {
    func field(_ s: String) -> String {
        s.unicodeScalars.contains { "\t\r\n\"".unicodeScalars.contains($0) } ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s
    }
    func cell(_ v: Value) -> String {
        switch v {
        case .null: ""
        case .text(let s): field(s)
        case .bytes(let d): "0x" + hex(d)
        }
    }
    return ([columns.map(field)] + rows.map { $0.map(cell) }).map { $0.joined(separator: "\t") + "\n" }.joined()
}

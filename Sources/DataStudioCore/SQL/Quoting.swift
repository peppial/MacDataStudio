/// Always backtick-quotes, doubling inner backticks.
public func quoteIdentifier(_ name: String) -> String {
    "`" + name.replacingOccurrences(of: "`", with: "``") + "`"
}

/// Bare when `^[A-Za-z_][A-Za-z0-9_$]*$` and not a reserved word, else `quoteIdentifier`.
public func identifierForInsert(_ name: String) -> String {
    func letter(_ c: UInt8) -> Bool { (c | 0x20) >= 0x61 && (c | 0x20) <= 0x7A || c == 0x5F }
    let u = Array(name.utf8)
    let bare = !u.isEmpty && letter(u[0]) && u.allSatisfy { letter($0) || ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x24 }
    return bare && !Keywords.reserved.contains(name.uppercased()) ? name : quoteIdentifier(name)
}

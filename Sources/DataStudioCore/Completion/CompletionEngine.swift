public enum CompletionKind: Sendable, Hashable { case keyword, function, database, table, view, column }

public struct CompletionItem: Sendable, Hashable {
    public let label: String
    public let insertText: String
    public let kind: CompletionKind
    /// Column type, or the table's database.
    public let detail: String

    public init(label: String, insertText: String, kind: CompletionKind, detail: String) {
        self.label = label; self.insertText = insertText; self.kind = kind; self.detail = detail
    }
}

public struct CompletionResult: Sendable, Equatable {
    /// UTF-16 range of the typed prefix (including an opening backtick) to replace.
    public let replaceRange: Range<Int>
    public let items: [CompletionItem]
}

/// Statement-local, tokenizer-based completion. Build once per schema load; `complete` is cheap.
public struct CompletionEngine: Sendable {
    private struct Candidate: Sendable { let item: CompletionItem; let lower: String }
    private struct Database: Sendable { let tables: [String: TableSchema]; let items: [Candidate] }
    private struct Ref { let db: String?; let table: String; let alias: String? }

    private static let maxItems = 200
    private static let tableClauses: Set<String> = ["FROM", "JOIN", "STRAIGHT_JOIN", "UPDATE", "INTO", "TABLE", "DESCRIBE"]
    private static let columnClauses: Set<String> = ["SELECT", "WHERE", "ON", "AND", "OR", "GROUP", "ORDER", "BY", "HAVING", "SET"]
    private static let refClauses: Set<String> = ["FROM", "JOIN", "STRAIGHT_JOIN", "UPDATE", "INTO"]

    /// Keys are lowercased names.
    private let databases: [String: Database]
    private let databaseOrder: [String]
    private let databaseItems: [Candidate]
    private let keywordItems: [Candidate]
    private let functionItems: [Candidate]
    private let currentDatabase: String?

    public init(schema: SchemaSnapshot, flavor: ServerFlavor, currentDatabase: String?) {
        var dbs: [String: Database] = [:]
        for (dbName, tables) in schema.databases {
            var byName: [String: TableSchema] = [:]
            var items: [Candidate] = []
            items.reserveCapacity(tables.count)
            for t in tables.values {
                let lower = t.name.lowercased()
                byName[lower] = t
                items.append(Candidate(item: CompletionItem(label: t.name, insertText: identifierForInsert(t.name),
                                                            kind: t.isView ? .view : .table, detail: dbName), lower: lower))
            }
            items.sort { $0.lower < $1.lower }
            dbs[dbName.lowercased()] = Database(tables: byName, items: items)
        }
        databases = dbs
        databaseOrder = dbs.keys.sorted()
        databaseItems = schema.databases.keys.sorted { $0.lowercased() < $1.lowercased() }.map {
            Candidate(item: CompletionItem(label: $0, insertText: identifierForInsert($0), kind: .database, detail: ""), lower: $0.lowercased())
        }
        func catalog(_ names: [String], _ kind: CompletionKind) -> [Candidate] {
            names.sorted().map { Candidate(item: CompletionItem(label: $0, insertText: $0, kind: kind, detail: ""), lower: $0.lowercased()) }
        }
        keywordItems = catalog(Keywords.keywords(for: flavor), .keyword)
        functionItems = catalog(Keywords.functions(for: flavor), .function)
        self.currentDatabase = currentDatabase?.lowercased()
    }

    /// `cursor` is a UTF-16 offset into `sql`.
    public func complete(sql: String, cursor rawCursor: Int) -> CompletionResult {
        let u = Array(sql.utf16)
        let cursor = min(max(rawCursor, 0), u.count)
        let stmt = statementRange(in: sql, at: cursor)
        let lo = min(stmt.lowerBound, cursor), hi = max(stmt.upperBound, cursor)
        let none = CompletionResult(replaceRange: cursor..<cursor, items: [])

        // Text before and after the cursor are tokenized separately so a half-typed `quote doesn't swallow the rest.
        var before = tokenize(String(decoding: u[lo..<cursor], as: UTF16.self))
        if let semi = before.lastIndex(where: { $0.kind == .semicolon }) { before.removeSubrange(...semi) }
        var after = tokenize(String(decoding: u[cursor..<hi], as: UTF16.self))
        if let semi = after.firstIndex(where: { $0.kind == .semicolon }) { after.removeSubrange(semi...) }

        var prefix = ""
        var replaceStart = cursor
        if let last = before.last {
            switch last.kind {
            case .string, .comment:
                let lineComment = last.kind == .comment && !last.text.hasPrefix("/*")
                if !last.isTerminated || lineComment { return none }
            case .number, .variable:
                return none
            case .word, .quotedIdentifier where !last.isTerminated: // `where` binds to .quotedIdentifier only
                prefix = last.text
                replaceStart = lo + last.range.lowerBound
                before.removeLast()
            default: break
            }
        }

        let refs = Self.references(in: (before + after).filter { $0.kind != .whitespace && $0.kind != .comment })
        let sig = before.filter { $0.kind != .whitespace && $0.kind != .comment }
        let clause = Self.lastClause(sig)

        var groups: [[Candidate]] = []
        if before.last?.kind == .dot {
            // `q.` or `dbq.q.` — tokens must be adjacent.
            let n = before.count
            guard n >= 2, let q = Self.name(before[n - 2]) else { return none }
            let dbq = n >= 4 && before[n - 3].kind == .dot ? Self.name(before[n - 4]) : nil
            let ql = q.lowercased()
            let aliased = refs.first { $0.alias?.lowercased() == ql }
            if let dbq {
                groups = [columns(of: lookup(db: dbq, table: q))]
            } else if aliased == nil, Self.isTableContext(Array(sig.dropLast(2))), let db = databases[ql] {
                groups = [db.items]
            } else if let t = aliased.flatMap({ lookup(db: $0.db, table: $0.table) })
                        ?? refs.lazy.filter({ $0.table.lowercased() == ql }).compactMap({ lookup(db: $0.db, table: $0.table) }).first
                        ?? lookup(db: nil, table: q) {
                groups = [columns(of: t)]
            } else if aliased == nil, let db = databases[ql] {
                groups = [db.items]
            }
        } else if let w = sig.last.map(Self.upper), w == "GROUP" || w == "ORDER" {
            let by = Candidate(item: CompletionItem(label: "BY", insertText: "BY", kind: .keyword, detail: ""), lower: "by")
            groups = [[by], keywordItems]
        } else if Self.isTableContext(sig) {
            groups = [currentDatabase.flatMap { databases[$0]?.items } ?? []]
            let p = prefix.lowercased()
            if currentDatabase == nil || (!p.isEmpty && databaseItems.contains { $0.lower.hasPrefix(p) }) {
                groups.append(databaseItems)
            }
        } else if let clause, Self.columnClauses.contains(clause) {
            var seen = Set<String>()
            for r in refs {
                guard let t = lookup(db: r.db, table: r.table) else { continue }
                if seen.insert("\(r.db?.lowercased() ?? "")\u{0}\(t.name)").inserted { groups.append(columns(of: t)) }
            }
            groups += [functionItems, keywordItems]
        } else {
            groups = [keywordItems]
        }
        return CompletionResult(replaceRange: replaceStart..<cursor, items: Self.rank(groups, prefix: prefix))
    }

    /// Prefix matches before substring matches; order within each group is the context order. Deduped by label.
    private static func rank(_ groups: [[Candidate]], prefix: String) -> [CompletionItem] {
        let p = prefix.lowercased()
        var prefixHits: [CompletionItem] = [], substringHits: [CompletionItem] = []
        for c in groups.joined() {
            if p.isEmpty || c.lower.hasPrefix(p) { prefixHits.append(c.item) }
            else if substringHits.count < maxItems, c.lower.contains(p) { substringHits.append(c.item) }
        }
        var seen = Set<String>()
        var out: [CompletionItem] = []
        for item in prefixHits + substringHits where seen.insert(item.label).inserted {
            out.append(item)
            if out.count == maxItems { break }
        }
        return out
    }

    private func columns(of table: TableSchema?) -> [Candidate] {
        (table?.columns ?? []).map {
            Candidate(item: CompletionItem(label: $0.name, insertText: identifierForInsert($0.name), kind: .column, detail: $0.type),
                      lower: $0.name.lowercased())
        }
    }

    /// Qualified: that db only. Unqualified: current db, then every db (first match by sorted name).
    private func lookup(db: String?, table: String) -> TableSchema? {
        let t = table.lowercased()
        if let db { return databases[db.lowercased()]?.tables[t] }
        if let cur = currentDatabase, let hit = databases[cur]?.tables[t] { return hit }
        for name in databaseOrder { if let hit = databases[name]?.tables[t] { return hit } }
        return nil
    }

    private static func upper(_ t: Token) -> String { t.kind == .word ? t.text.uppercased() : t.text }

    private static func name(_ t: Token) -> String? { t.kind == .word || t.kind == .quotedIdentifier ? t.text : nil }

    /// Last clause keyword before the cursor (multi-word clauses resolve to their final word: `GROUP BY` → BY, `LEFT JOIN` → JOIN).
    private static func lastClause(_ sig: [Token]) -> String? {
        for i in sig.indices.reversed() where sig[i].kind == .word && (i == 0 || sig[i - 1].kind != .dot) {
            let w = sig[i].text.uppercased()
            // ON DUPLICATE KEY UPDATE assigns columns of the INSERT's table.
            if w == "UPDATE", i >= 2, upper(sig[i - 2]) == "DUPLICATE", upper(sig[i - 1]) == "KEY" { return "SET" }
            if tableClauses.contains(w) || columnClauses.contains(w) { return w }
        }
        return nil
    }

    /// Right after a table clause keyword (or a comma in a FROM/UPDATE list): a table name is expected.
    private static func isTableContext(_ sig: [Token]) -> Bool {
        guard let clause = lastClause(sig), tableClauses.contains(clause), let prev = sig.last.map(upper) else { return false }
        return prev == clause || (prev == "," && (clause == "FROM" || clause == "UPDATE"))
    }

    /// `(FROM|JOIN|UPDATE|INTO) [db.]table [AS] alias`, plus comma lists after FROM/UPDATE.
    private static func references(in toks: [Token]) -> [Ref] {
        func ident(_ i: Int) -> String? {
            guard i < toks.count, let n = name(toks[i]) else { return nil }
            return toks[i].kind == .word && Keywords.reserved.contains(n.uppercased()) ? nil : n
        }
        var refs: [Ref] = []
        var i = 0
        while i < toks.count {
            let w = toks[i].kind == .word ? toks[i].text.uppercased() : ""
            i += 1
            guard refClauses.contains(w) else { continue }
            while var table = ident(i) {
                var db: String?
                i += 1
                if i + 1 < toks.count, toks[i].kind == .dot, let t2 = ident(i + 1) { db = table; table = t2; i += 2 }
                if i < toks.count, toks[i].kind == .word, toks[i].text.uppercased() == "AS" { i += 1 }
                let alias = ident(i)
                if alias != nil { i += 1 }
                refs.append(Ref(db: db, table: table, alias: alias))
                guard (w == "FROM" || w == "UPDATE"), i < toks.count, toks[i].kind == .comma else { break }
                i += 1
            }
        }
        return refs
    }
}

extension CompletionEngine {
    /// `complete` scoped to the statement at `cursor`, given `statementRanges(sql)` already computed for this text,
    /// so a keystroke in a long script doesn't rescan all of it. `replaceRange` is in `sql`'s UTF-16 offsets.
    public func complete(sql: String, cursor: Int, statements: [Range<Int>]) -> CompletionResult {
        let u = sql.utf16
        let cursor = min(max(cursor, 0), u.count)
        let stmt = statementRange(among: statements, at: cursor) ?? cursor..<cursor
        let lo = min(stmt.lowerBound, cursor), hi = max(stmt.upperBound, cursor)
        let a = u.index(u.startIndex, offsetBy: lo), b = u.index(a, offsetBy: hi - lo)
        let r = complete(sql: String(Substring(u[a..<b])), cursor: cursor - lo)
        return CompletionResult(replaceRange: (r.replaceRange.lowerBound + lo)..<(r.replaceRange.upperBound + lo), items: r.items)
    }
}

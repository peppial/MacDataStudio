public enum ServerFlavor: Sendable, Hashable { case mysql, mariadb }

public struct ColumnInfo: Sendable, Hashable {
    public var name: String
    public var type: String
    public var nullable: Bool
    public var defaultValue: String?
    public var extra: String
    public var comment: String
    public var ordinal: Int

    public init(name: String, type: String, nullable: Bool, defaultValue: String?, extra: String, comment: String, ordinal: Int) {
        self.name = name; self.type = type; self.nullable = nullable; self.defaultValue = defaultValue
        self.extra = extra; self.comment = comment; self.ordinal = ordinal
    }
}

public struct TableSchema: Sendable, Hashable {
    public var name: String
    public var isView: Bool
    /// Sorted by ordinal.
    public var columns: [ColumnInfo]

    public init(name: String, isView: Bool, columns: [ColumnInfo]) {
        self.name = name; self.isView = isView; self.columns = columns.sorted { $0.ordinal < $1.ordinal }
    }
}

public struct SchemaSnapshot: Sendable {
    /// db → table name → table.
    public var databases: [String: [String: TableSchema]]

    public init(databases: [String: [String: TableSchema]] = [:]) { self.databases = databases }

    /// Case-insensitive lookup (exact match preferred).
    public func table(_ name: String, in db: String) -> TableSchema? {
        let tables = databases[db] ?? databases.first { $0.key.caseInsensitiveCompare(db) == .orderedSame }?.value
        return tables?[name] ?? tables?.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
}

public struct IndexInfo: Sendable, Hashable {
    public var name: String
    public var columns: [String]
    public var unique: Bool
    public var type: String

    public init(name: String, columns: [String], unique: Bool, type: String) {
        self.name = name; self.columns = columns; self.unique = unique; self.type = type
    }
}

public struct ForeignKeyInfo: Sendable, Hashable {
    public var name: String
    public var columns: [String]
    public var refDatabase: String
    public var refTable: String
    public var refColumns: [String]
    public var onUpdate: String
    public var onDelete: String

    public init(name: String, columns: [String], refDatabase: String, refTable: String, refColumns: [String], onUpdate: String, onDelete: String) {
        self.name = name; self.columns = columns; self.refDatabase = refDatabase; self.refTable = refTable
        self.refColumns = refColumns; self.onUpdate = onUpdate; self.onDelete = onDelete
    }
}

public struct TableStructure: Sendable, Hashable {
    public var columns: [ColumnInfo]
    public var indexes: [IndexInfo]
    public var foreignKeys: [ForeignKeyInfo]
    public var ddl: String

    public init(columns: [ColumnInfo], indexes: [IndexInfo], foreignKeys: [ForeignKeyInfo], ddl: String) {
        self.columns = columns; self.indexes = indexes; self.foreignKeys = foreignKeys; self.ddl = ddl
    }
}

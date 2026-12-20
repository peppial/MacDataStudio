import Foundation

/// One editor tab as restored on launch; its text lives in `<id>.sql` next to the index.
public struct SavedTab: Codable, Equatable, Sendable {
    public var id: UUID
    public var profileID: UUID?
    public var database: String?
    public var fileURL: URL?

    public init(id: UUID, profileID: UUID? = nil, database: String? = nil, fileURL: URL? = nil) {
        self.id = id; self.profileID = profileID; self.database = database; self.fileURL = fileURL
    }
}

/// Editor-tab autosave: `index.json` (order + per-tab settings) and one `<id>.sql` per tab.
public final class TabStore: Sendable {
    private let directory: URL
    private var index: URL { directory.appendingPathComponent("index.json") }

    public init(directory: URL) { self.directory = directory }

    private func file(_ id: UUID) -> URL { directory.appendingPathComponent("\(id.uuidString).sql") }

    public func load() throws -> [SavedTab] {
        guard FileManager.default.fileExists(atPath: index.path) else { return [] }
        return try JSONDecoder().decode([SavedTab].self, from: Data(contentsOf: index))
    }

    /// Empty when the tab never autosaved.
    public func text(of id: UUID) -> String { (try? String(contentsOf: file(id), encoding: .utf8)) ?? "" }

    public func saveIndex(_ tabs: [SavedTab]) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(tabs).write(to: index, options: .atomic)
    }

    public func saveText(_ text: String, of id: UUID) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try text.write(to: file(id), atomically: true, encoding: .utf8)
    }

    public func delete(_ id: UUID) { try? FileManager.default.removeItem(at: file(id)) }
}

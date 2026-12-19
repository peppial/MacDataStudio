import Foundation
import Observation
import DBClient

/// Minimal stand-in; Task 10 fleshes this out.
enum StatementOutcome {
    case rows(sql: String, ResultSet)
    case affected(sql: String, rows: UInt64)
    case error(sql: String, DBError)
}

@MainActor @Observable
final class EditorDocument {
    let id = UUID()
    var text: String
    var fileURL: URL?
    var profileID: UUID?
    var database: String?
    var results: [StatementOutcome] = []

    init(text: String = "", profileID: UUID? = nil, database: String? = nil) {
        self.text = text; self.profileID = profileID; self.database = database
    }
}

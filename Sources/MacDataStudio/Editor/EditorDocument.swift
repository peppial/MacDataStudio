import Foundation
import Observation
import DBClient
import DataStudioCore

enum StatementOutcome {
    case rows(sql: String, ResultSet)
    case affected(sql: String, rows: UInt64)
    case error(sql: String, DBError)
}

@MainActor @Observable
final class EditorDocument {
    let id: UUID
    var text: String
    var fileURL: URL?
    var profileID: UUID?
    var database: String?
    var results: [StatementOutcome] = []
    var rowLimit = 1000
    private(set) var isRunning = false

    @ObservationIgnored weak var app: AppModel?
    /// Text last written to the autosave file.
    @ObservationIgnored var autosavedText: String?
    /// The tab's text view; kept for the tab's lifetime so undo, selection and scroll survive tab switches.
    @ObservationIgnored lazy var editor = SQLEditorController(document: self)

    init(id: UUID = UUID(), text: String = "", profileID: UUID? = nil, database: String? = nil, fileURL: URL? = nil) {
        self.id = id; self.text = text; self.profileID = profileID; self.database = database; self.fileURL = fileURL
    }

    var session: ConnectionSession? { profileID.flatMap { app?.session(for: $0) } }

    /// `all`: every statement. Otherwise the selection's statements, or else the statement at the caret.
    /// Comment-only statements are skipped; stops at the first error.
    func run(all: Bool) async {
        guard !isRunning, let s = session, s.state == .connected else { return }
        let sel = editor.textView.selectedRange()
        let source = !all && sel.length > 0 ? (text as NSString).substring(with: sel) : text
        let ranges = runnableStatementRanges(source)
        let picked = all || sel.length > 0 ? ranges : statementRange(among: ranges, at: sel.location).map { [$0] } ?? []
        let statements = picked.map { (source as NSString).substring(with: NSRange($0)) }
        guard !statements.isEmpty else { return }
        isRunning = true
        results = []
        var ddl = false
        for sql in statements {
            do {
                // The connection is shared by every tab of this profile; each tab keeps its own database.
                if let db = database, db != s.currentDatabase { _ = try await s.run("USE \(quoteIdentifier(db))", rowLimit: nil) }
                for r in try await s.run(sql, rowLimit: rowLimit) {
                    switch r {
                    case .rows(let rs): results.append(.rows(sql: sql, rs))
                    case .affected(let n, _): results.append(.affected(sql: sql, rows: n))
                    }
                }
                if let db = useTarget(sql) { database = db; app?.scheduleAutosave() }
                ddl = ddl || isDDL(sql)
            } catch {
                results.append(.error(sql: sql, error as? DBError ?? DBError(code: 0, sqlState: "", message: error.localizedDescription)))
                break
            }
        }
        isRunning = false
        if ddl { await s.refreshSchema() }
    }
}

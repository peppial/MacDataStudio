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
    /// Bumped whenever results are replaced, so the grid knows to rebuild.
    var generation = 0
    /// Each outcome's position among the outcomes of its own statement (a CALL can yield several result sets).
    var positions: [Int] = []
    /// Why the last Fetch all failed; the earlier rows stay on screen.
    var fetchError: String?

    @ObservationIgnored weak var app: AppModel?
    /// Text last written to the autosave file.
    @ObservationIgnored var autosavedText: String?
    /// The tab's text view; kept for the tab's lifetime so undo, selection and scroll survive tab switches.
    @ObservationIgnored lazy var editor = SQLEditorController(document: self)

    init(id: UUID = UUID(), text: String = "", profileID: UUID? = nil, database: String? = nil, fileURL: URL? = nil) {
        self.id = id; self.text = text; self.profileID = profileID; self.database = database; self.fileURL = fileURL
    }

    var session: ConnectionSession? { profileID.flatMap { app?.session(for: $0) } }
    /// This tab holds its session's run (so Stop here cancels its own query).
    var isRunning: Bool { session?.runOwner == id }

    /// `all`: every statement. Otherwise the selection's statements, or else the statement at the caret.
    /// Comment-only statements are skipped; stops at the first error.
    func run(all: Bool) async {
        guard let s = session, s.state == .connected, s.runOwner == nil else { return }
        let sel = editor.textView.selectedRange()
        let source = !all && sel.length > 0 ? (text as NSString).substring(with: sel) : text
        let ranges = runnableStatementRanges(source)
        let picked = all || sel.length > 0 ? ranges : runStatementRange(among: ranges, at: sel.location).map { [$0] } ?? []
        let statements = picked.map { (source as NSString).substring(with: NSRange($0)) }
        // Claimed before the first await, so no other tab's USE can slip between ours and our statements.
        guard !statements.isEmpty, s.beginRun(id) else { return }
        defer { s.endRun() }
        if database == nil { database = s.currentDatabase; app?.scheduleAutosave() }
        results = []; positions = []; fetchError = nil; generation += 1
        var ddl = false
        for sql in statements {
            do {
                // The connection is shared by every tab of this profile; each tab keeps its own database.
                if let db = database, db != s.currentDatabase { _ = try await s.run("USE \(quoteIdentifier(db))", rowLimit: nil) }
                for (k, r) in try await s.run(sql, rowLimit: rowLimit).enumerated() {
                    positions.append(k)
                    switch r {
                    case .rows(let rs): results.append(.rows(sql: sql, rs))
                    case .affected(let n, _): results.append(.affected(sql: sql, rows: n))
                    }
                }
                if let db = useTarget(sql) { database = db; app?.scheduleAutosave() }
                ddl = ddl || isDDL(sql)
            } catch let e as DBError where e.code == 1065 {
                continue // ER_EMPTY_QUERY: a version comment this server ignores
            } catch {
                positions.append(0)
                results.append(.error(sql: sql, error as? DBError ?? DBError(code: 0, sqlState: "", message: error.localizedDescription)))
                break
            }
        }
        if ddl { await s.refreshSchema() }
    }

    /// Re-runs outcome `index`'s statement without a row limit and replaces it in place (same busy gate and USE step as `run`).
    func fetchAll(_ index: Int) async {
        guard let s = session, s.state == .connected, results.indices.contains(index),
              case .rows(let sql, _) = results[index], s.beginRun(id) else { return }
        defer { s.endRun() }
        fetchError = nil
        let pos = positions.indices.contains(index) ? positions[index] : 0
        do {
            if let db = database, db != s.currentDatabase { _ = try await s.run("USE \(quoteIdentifier(db))", rowLimit: nil) }
            let sets = try await s.run(sql, rowLimit: nil)
            guard sets.indices.contains(pos), case .rows(let rs) = sets[pos], results.indices.contains(index) else {
                fetchError = "The statement no longer returns the same result sets"
                return
            }
            results[index] = .rows(sql: sql, rs)
            generation += 1
        } catch {
            fetchError = (error as? DBError)?.errorDescription ?? error.localizedDescription
        }
    }
}

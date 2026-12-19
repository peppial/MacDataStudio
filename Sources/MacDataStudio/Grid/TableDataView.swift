import SwiftUI
import Observation
import DBClient
import DataStudioCore

/// One table-data tab: pages of `browseQuery`, editable when the table has a usable key.
/// Its SQL is database-qualified, so it does not take the editor's run gate (`beginRun`).
@MainActor @Observable
final class TableDataModel {
    static let pageSize = 500

    let session: ConnectionSession
    let table: TableRef
    var page = 0
    var sort: (column: String, ascending: Bool)?
    var filterText = ""
    private(set) var filter: String?
    private(set) var result: ResultSet?
    private(set) var editing: GridEditing?
    private(set) var structure: TableStructure?
    private(set) var structureError: String?
    private(set) var loading = false
    private(set) var error: String?
    /// Bumped whenever the grid must be rebuilt (new page, Revert).
    private(set) var generation = 0
    /// Set while the submit preview sheet is open.
    var preview: GridEditing.Batch?
    private(set) var submitting = false
    var submitError: String?

    init(session: ConnectionSession, table: TableRef) { self.session = session; self.table = table }

    var hasChanges: Bool { editing?.edits.hasChanges == true }
    var readOnlyReason: String? {
        if let structureError { return "Read-only: cannot load the table structure (\(structureError))" }
        if let structure, editableKey(structure) == nil { return "Read-only: this table has no primary or unique NOT NULL key" }
        return nil
    }

    func start() async {
        guard result == nil, !loading else { return }
        await load()
    }

    /// Loads the structure first (once it succeeds) for the key, then the current page.
    func load() async {
        guard let c = session.connection else { error = "Not connected"; return }
        loading = true
        defer { loading = false }
        if structure == nil {
            do {
                structure = try await SchemaLoader.loadStructure(c, database: table.database, table: table.table)
                structureError = nil
            } catch { session.fail(error); structureError = ConnectionSession.describe(error) }
        }
        do {
            let sql = browseQuery(table, filter: filter, sort: sort, page: page, pageSize: Self.pageSize)
            guard case .rows(let rs)? = try await c.execute(sql, rowLimit: nil).first else { error = "No rows returned"; return }
            result = rs
            editing = makeEditing(rs)
            error = nil
            generation += 1
        } catch {
            session.fail(error)
            self.error = ConnectionSession.describe(error)
        }
    }

    private func makeEditing(_ rs: ResultSet) -> GridEditing? {
        guard let structure, let key = editableKey(structure) else { return nil }
        let names = Set(rs.columns.map(\.name))
        guard rs.columns.count == names.count, key.allSatisfy(names.contains) else { return nil }
        return GridEditing(table: table, key: key, result: rs)
    }

    func go(toPage p: Int) async {
        let old = page
        page = p
        await load()
        if error != nil { page = old } // the old page is still on screen
    }

    func applyFilter() async {
        filter = filterText
        page = 0
        await load()
    }

    /// Ascending, descending, none.
    func cycleSort(_ column: String) async {
        guard !hasChanges, !loading else { return }
        if let s = sort, s.column == column { sort = s.ascending ? (column, false) : nil } else { sort = (column, true) }
        page = 0
        await load()
    }

    func revert() {
        editing?.revert()
        submitError = nil
        generation += 1
    }

    /// Builds the preview from the live escape mode, unless a transaction is open.
    func prepareSubmit() async {
        guard let c = session.connection, let editing else { submitError = "Not connected"; return }
        guard editing.edits.hasChanges else { return }
        let info = await c.info
        guard !info.inTransaction else { submitError = OpenTransactionError.message; return }
        submitError = nil
        preview = editing.batch(noBackslashEscapes: info.noBackslashEscapes)
    }

    /// Runs the previewed statements in one transaction. On any failure nothing is saved and the edits stay pending.
    func submit() async {
        guard let batch = preview, let c = session.connection, let editing else { return }
        submitting = true
        defer { submitting = false }
        // The escape mode could have changed since the preview (a query running in another tab): never run stale SQL.
        let now = editing.batch(noBackslashEscapes: await c.info.noBackslashEscapes)
        guard now.statements == batch.statements else {
            preview = now
            submitError = "Changes or SQL mode changed — review again"
            return
        }
        do {
            try await EditApplier.apply(batch.statements, kinds: batch.kinds, expectedNoBackslashEscapes: batch.noBackslashEscapes, on: c)
            // Committed: clear now, so a failing reload can't leave them pending for a duplicate submit.
            revert()
            preview = nil
            submitError = nil
            await load()
        } catch let e as EditConflict {
            preview = nil
            let row = batch.gridRows.indices.contains(e.index) ? batch.gridRows[e.index] : e.index + 1
            submitError = "Row \(row) was changed or deleted by someone else — nothing was saved"
        } catch {
            preview = nil
            session.fail(error)
            if let e = error as? DBError, [2006, 2013, 2055].contains(e.code) {
                submitError = "The connection was lost — the changes may have been saved. Reload to check before submitting again."
            } else {
                submitError = ConnectionSession.describe(error)
            }
        }
    }
}

/// The model lives in `AppModel.tabState`, so pending edits survive tab switches.
struct TableDataView: View {
    let model: TableDataModel

    var body: some View {
        let m = model
        VStack(spacing: 0) {
            toolbar(m).padding(.horizontal, 8).padding(.vertical, 5)
            Divider()
            if let r = m.readOnlyReason { banner(r, color: .orange) }
            if let e = m.error { banner(e, color: .red) }
            if let e = m.submitError { banner(e, color: .red) }
            if let rs = m.result {
                ResultGridView(result: rs, editing: m.editing, sort: m.sort,
                               onHeaderClick: { col in endCellEditing(); Task { await m.cycleSort(col) } })
                    .id(m.generation)
            } else {
                Group { if m.loading { ProgressView() } else { Text("No data").foregroundStyle(.secondary) } }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task { await m.start() }
        .sheet(isPresented: Binding(get: { m.preview != nil }, set: { if !$0 { m.preview = nil } })) {
            SubmitPreviewSheet(statements: m.preview?.statements ?? [], submitting: m.submitting, error: m.submitError,
                               onCancel: { m.preview = nil }, onSubmit: { Task { await m.submit() } })
        }
    }

    private func toolbar(_ m: TableDataModel) -> some View {
        let locked = m.hasChanges || m.loading
        let count = m.result?.rows.count ?? 0
        let first = m.page * TableDataModel.pageSize
        return HStack(spacing: 8) {
            TextField("WHERE expression, e.g. id > 10 — press Return", text: Binding(get: { m.filterText }, set: { m.filterText = $0 }))
                .textFieldStyle(.roundedBorder).font(.system(.body, design: .monospaced))
                .onSubmit { Task { await m.applyFilter() } }
                .disabled(locked)
            Button { Task { await m.go(toPage: m.page - 1) } } label: { Image(systemName: "chevron.left") }
                .disabled(locked || m.page == 0).help("Previous page")
            Text(count == 0 ? "no rows" : "rows \((first + 1).formatted())–\((first + count).formatted())")
                .monospacedDigit().foregroundStyle(.secondary)
            Button { Task { await m.go(toPage: m.page + 1) } } label: { Image(systemName: "chevron.right") }
                .disabled(locked || count < TableDataModel.pageSize).help("Next page")
            Button { Task { await m.load() } } label: { Image(systemName: "arrow.clockwise") }
                .disabled(locked).help("Reload")
            if m.hasChanges { Text("Submit or Revert changes first").font(.caption).foregroundStyle(.secondary) }
            if m.loading { ProgressView().controlSize(.small) }
            if m.editing != nil {
                Button("Revert") { endCellEditing(); m.revert() }.disabled(!m.hasChanges)
                // Not disabled on hasChanges: the first edit may still be in the open field editor.
                Button("Submit…") { endCellEditing(); Task { await m.prepareSubmit() } }.disabled(m.submitting)
            }
        }
    }

    /// Commits the grid cell being typed into (SwiftUI buttons don't take first responder, so its field editor stays open).
    private func endCellEditing() { NSApp.keyWindow?.makeFirstResponder(nil) }

    private func banner(_ text: String, color: Color) -> some View {
        Text(text).foregroundStyle(color).textSelection(.enabled).lineLimit(3)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8).padding(.vertical, 4)
            .background(color.opacity(0.1))
    }
}

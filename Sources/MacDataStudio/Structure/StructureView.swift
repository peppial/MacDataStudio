import SwiftUI
import Observation
import DBClient
import DataStudioCore

@MainActor @Observable
final class StructureModel {
    let session: ConnectionSession
    let table: TableRef
    private(set) var structure: TableStructure?
    private(set) var error: String?
    private(set) var loading = false

    init(session: ConnectionSession, table: TableRef) { self.session = session; self.table = table }

    func load() async {
        guard let c = session.connection else { error = "Not connected"; return }
        loading = true
        defer { loading = false }
        do {
            structure = try await SchemaLoader.loadStructure(c, database: table.database, table: table.table)
            error = nil
        } catch {
            session.fail(error)
            self.error = ConnectionSession.describe(error)
        }
    }
}

/// Columns, indexes, foreign keys, then the DDL.
struct StructureView: View {
    let model: StructureModel

    private struct Row<T>: Identifiable { let id: Int; let v: T }
    private func rows<T>(_ a: [T]) -> [Row<T>] { a.enumerated().map { Row(id: $0.offset, v: $0.element) } }

    var body: some View {
        let m = model
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("\(m.table.database).\(m.table.table)").font(.headline)
                if m.loading { ProgressView().controlSize(.small) }
                if let e = m.error { Text(e).foregroundStyle(.red).lineLimit(2).textSelection(.enabled) }
                Spacer()
                Button { Task { await m.load() } } label: { Label("Refresh", systemImage: "arrow.clockwise") }.disabled(m.loading)
            }
            if let s = m.structure {
                VSplitView {
                    Table(rows(s.columns)) {
                        TableColumn("Column") { Text($0.v.name) }
                        TableColumn("Type") { Text($0.v.type) }
                        TableColumn("Nullable") { Text($0.v.nullable ? "YES" : "NO") }
                        TableColumn("Default") { r in
                            if let d = r.v.defaultValue { Text(d) } else { Text("NULL").italic().foregroundStyle(.secondary) }
                        }
                        TableColumn("Extra") { Text($0.v.extra) }
                        TableColumn("Comment") { Text($0.v.comment) }
                    }.frame(minHeight: 80)
                    Table(rows(s.indexes)) {
                        TableColumn("Index") { Text($0.v.name) }
                        TableColumn("Columns") { Text($0.v.columns.joined(separator: ", ")) }
                        TableColumn("Unique") { Text($0.v.unique ? "YES" : "NO") }
                        TableColumn("Type") { Text($0.v.type) }
                    }.frame(minHeight: 60)
                    Table(rows(s.foreignKeys)) {
                        TableColumn("Foreign key") { Text($0.v.name) }
                        TableColumn("Columns") { Text($0.v.columns.joined(separator: ", ")) }
                        TableColumn("References") { r in
                            Text("\(r.v.refDatabase).\(r.v.refTable) (\(r.v.refColumns.joined(separator: ", ")))")
                        }
                        TableColumn("On update") { Text($0.v.onUpdate) }
                        TableColumn("On delete") { Text($0.v.onDelete) }
                    }.frame(minHeight: 60)
                    ReadOnlySQLView(text: s.ddl).frame(minHeight: 80)
                }
            } else {
                Spacer()
            }
        }
        .padding(8)
        .task { if m.structure == nil && !m.loading { await m.load() } }
    }
}

import SwiftUI
import DataStudioCore

struct EditorTabView: View {
    @Environment(AppModel.self) private var model
    let doc: EditorDocument

    var body: some View {
        let session = doc.session
        VStack(spacing: 0) {
            toolbar(session).padding(.horizontal, 8).padding(.vertical, 5)
            Divider()
            VSplitView {
                SQLEditor(controller: doc.editor).frame(minHeight: 120)
                results.frame(minHeight: 60, idealHeight: 160) // Task 11 replaces this with the grid
            }
        }
    }

    private func toolbar(_ session: ConnectionSession?) -> some View {
        HStack(spacing: 8) {
            Picker("Connection", selection: Binding(get: { doc.profileID }, set: { select(profile: $0) })) {
                Text("No connection").tag(UUID?.none)
                ForEach(model.profiles) { Text($0.name).tag(UUID?.some($0.id)) }
            }
            .labelsHidden().frame(width: 170)
            Picker("Database", selection: Binding(get: { doc.database }, set: { doc.database = $0; model.scheduleAutosave() })) {
                Text("No database").tag(String?.none)
                ForEach(databases(session), id: \.self) { Text($0).tag(String?.some($0)) }
            }
            .labelsHidden().frame(width: 170)
            status(session)
            Spacer()
            if let e = session?.cancelError { Text("Stop failed: \(e)").font(.caption).foregroundStyle(.red).lineLimit(1).help(e) }
            Text("Limit")
            TextField("Limit", value: Binding(get: { doc.rowLimit }, set: { if $0 > 0 { doc.rowLimit = $0 } }),
                      format: .number.grouping(.never))
                .frame(width: 70).multilineTextAlignment(.trailing)
            Button { Task { await doc.run(all: false) } } label: { Label("Run", systemImage: "play.fill") }
                .disabled(session?.state != .connected || session?.runOwner != nil)
                .help("Run the selection, or the statement at the cursor (⌘↩). Run all: ⇧⌘↩")
            Button { Task { await session?.cancel() } } label: { Label("Stop", systemImage: "stop.fill") }
                .disabled(!doc.isRunning)
        }
    }

    /// The tab's database stays listed even before the schema loads (or if it was dropped).
    private func databases(_ s: ConnectionSession?) -> [String] {
        let names = s?.databaseNames ?? []
        guard let db = doc.database, !names.contains(db) else { return names }
        return [db] + names
    }

    @ViewBuilder private func status(_ s: ConnectionSession?) -> some View {
        switch s?.state {
        case nil: Text("Not connected").foregroundStyle(.secondary)
        case .disconnected: Button("Connect") { Task { await s?.connect() } }
        case .connecting: ProgressView().controlSize(.small)
        case .connected: Text(doc.isRunning ? "Running…" : s?.runOwner != nil ? "Busy in another tab" : "Connected").foregroundStyle(.secondary)
        case .failed(let m):
            Button("Reconnect") { Task { await s?.reconnect() } }
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red).help(m)
        }
    }

    private func select(profile id: UUID?) {
        doc.profileID = id
        doc.database = id.flatMap { id in model.profiles.first { $0.id == id }?.database }.flatMap { $0.isEmpty ? nil : $0 }
        model.scheduleAutosave()
        if let s = doc.session, s.state == .disconnected { Task { await s.connect() } }
    }

    private var results: some View {
        List(Array(doc.results.enumerated()), id: \.offset) { _, outcome in
            switch outcome {
            case .rows(let sql, let rs):
                row("\(rs.rows.count) rows" + (rs.truncated ? " (truncated at limit)" : ""), sql)
            case .affected(let sql, let n):
                row("\(n) rows affected", sql)
            case .error(let sql, let e):
                row(e.errorDescription ?? e.message, sql).foregroundStyle(.red)
            }
        }
    }

    private func row(_ summary: String, _ sql: String) -> some View {
        HStack {
            Text(summary).textSelection(.enabled)
            Text(sql).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
        }
    }
}

import SwiftUI
import AppKit
import UniformTypeIdentifiers
import DataStudioCore

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    private let expandedState = State(initialValue: Set<String>())
    private var expanded: Set<String> { get { expandedState.wrappedValue } nonmutating set { expandedState.wrappedValue = newValue } }
    /// Only database and table rows carry a tag, so only they can be selected.
    private let selectionState = State(initialValue: SidebarKey?.none)

    /// A database row (table nil) or a table row.
    struct SidebarKey: Hashable { let profileID: UUID, db: String, table: String? }

    var body: some View {
        List(selection: selectionState.projectedValue) {
            ForEach(model.profiles) { p in
                if let s = model.session(for: p.id) { profileRow(p, s) }
            }
        }
        .contextMenu(forSelectionType: SidebarKey.self) { keys in
            if keys.count == 1, let k = keys.first {
                if let t = k.table { tableMenu(k.profileID, k.db, t) }
                else { Button("New Query") { model.newQuery(profileID: k.profileID, db: k.db) } }
            }
        } primaryAction: { keys in
            for k in keys { if let t = k.table { model.openData(profileID: k.profileID, db: k.db, table: t) } }
        }
        .toolbar {
            ToolbarItem { Button { model.editing = ConnectionProfile(name: "", host: "127.0.0.1", user: "root") } label: { Label("New Connection", systemImage: "plus") } }
        }
    }

    private func binding(_ key: String, onOpen: @escaping () -> Void = {}) -> Binding<Bool> {
        Binding(get: { expanded.contains(key) },
                set: { if $0 { expanded.insert(key); onOpen() } else { expanded.remove(key) } })
    }

    private func profileRow(_ p: ConnectionProfile, _ s: ConnectionSession) -> some View {
        DisclosureGroup(isExpanded: binding(p.id.uuidString) { if s.state == .disconnected { Task { await s.connect() } } }) {
            ForEach(s.databaseNames, id: \.self) { db in
                DisclosureGroup(isExpanded: binding("\(p.id)/\(db)")) {
                    let tables = (s.schema.databases[db] ?? [:]).values
                        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                    ForEach(tables, id: \.name) { t in tableRow(p, db, t) }
                } label: {
                    Label(db, systemImage: "cylinder").tag(SidebarKey(profileID: p.id, db: db, table: nil))
                }
            }
            if case .failed(let msg) = s.state {
                Text(msg).font(.caption).foregroundStyle(.red).textSelection(.enabled)
                Button("Reconnect") { Task { await s.reconnect() } }
            }
        } label: {
            HStack {
                Label(p.name, systemImage: "server.rack")
                Spacer()
                indicator(s.state)
            }
            .contextMenu { profileMenu(p, s) }
        }
    }

    @ViewBuilder private func indicator(_ state: ConnectionSession.State) -> some View {
        switch state {
        case .disconnected: EmptyView()
        case .connecting: ProgressView().controlSize(.small)
        case .connected: Circle().fill(.green).frame(width: 8, height: 8)
        case .failed(let m): Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red).help(m)
        }
    }

    @ViewBuilder private func profileMenu(_ p: ConnectionProfile, _ s: ConnectionSession) -> some View {
        if s.state == .connected { Button("Disconnect") { s.disconnect() } }
        else { Button("Connect") { Task { await s.connect() } } }
        Button("Refresh") { Task { await s.refreshSchema() } }.disabled(s.state != .connected)
        Button("New Query") { model.newQuery(profileID: p.id) }
        Button("Run SQL File…") {
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [UTType(filenameExtension: "sql") ?? .plainText]
            if panel.runModal() == .OK, let url = panel.url { model.scriptJob = ScriptJob(session: s, url: url) }
        }.disabled(s.state != .connected)
        Divider()
        Button("Edit…") { model.editing = p }
        Button("Delete", role: .destructive) { model.delete(p) }
    }

    private func tableRow(_ p: ConnectionProfile, _ db: String, _ t: TableSchema) -> some View {
        Label(t.name, systemImage: t.isView ? "eye" : "tablecells")
            .tag(SidebarKey(profileID: p.id, db: db, table: t.name))
    }

    @ViewBuilder private func tableMenu(_ profileID: UUID, _ db: String, _ table: String) -> some View {
        let k = (profileID: profileID, db: db, table: table)
        let s = model.session(for: k.profileID)
        let isView = s?.schema.databases[k.db]?[k.table]?.isView ?? false
        Button("New Query") { model.newQuery(profileID: k.profileID, db: k.db, text: "SELECT * FROM \(quoteIdentifier(k.table));\n") }
        Divider()
        Button("Open Data") { model.openData(profileID: k.profileID, db: k.db, table: k.table) }
        Button("Structure") { model.openStructure(profileID: k.profileID, db: k.db, table: k.table) }
        Button("Export…") {
            if let c = s?.connectConfig { model.exportJob = ExportJob(.table(c, TableRef(database: k.db, table: k.table))) }
        }.disabled(s?.connectConfig == nil)
        Button("Import CSV…") {
            guard let s, let c = s.connectConfig else { return }
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [.commaSeparatedText, .tabSeparatedText, .plainText]
            guard panel.runModal() == .OK, let url = panel.url else { return }
            let cols = (s.schema.databases[k.db]?[k.table]?.columns ?? []).map(\.name)
            model.importJob = ImportJob(config: c, table: TableRef(database: k.db, table: k.table), url: url, tableColumns: cols)
        }.disabled(isView || s?.state != .connected)
    }
}

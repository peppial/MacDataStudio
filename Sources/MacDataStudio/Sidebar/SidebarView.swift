import SwiftUI
import AppKit
import UniformTypeIdentifiers
import DataStudioCore

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    private let expandedState = State(initialValue: Set<String>())
    private var expanded: Set<String> { get { expandedState.wrappedValue } nonmutating set { expandedState.wrappedValue = newValue } }

    var body: some View {
        List {
            ForEach(model.profiles) { p in
                if let s = model.session(for: p.id) { profileRow(p, s) }
            }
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
                    Label(db, systemImage: "cylinder").contextMenu { Button("New Query") { model.newQuery(profileID: p.id, db: db) } }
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
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { model.openData(profileID: p.id, db: db, table: t.name) }
            .contextMenu {
                Button("Open Data") { model.openData(profileID: p.id, db: db, table: t.name) }
                Button("Structure") { model.openStructure(profileID: p.id, db: db, table: t.name) }
                Button("Export…") {
                    if let c = model.session(for: p.id)?.connectConfig { model.exportJob = ExportJob(.table(c, TableRef(database: db, table: t.name))) }
                }.disabled(model.session(for: p.id)?.connectConfig == nil)
                Button("Import CSV…") {
                    guard let s = model.session(for: p.id), let c = s.connectConfig else { return }
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [.commaSeparatedText, .tabSeparatedText, .plainText]
                    guard panel.runModal() == .OK, let url = panel.url else { return }
                    let cols = (s.schema.databases[db]?[t.name]?.columns ?? []).map(\.name)
                    model.importJob = ImportJob(config: c, table: TableRef(database: db, table: t.name), url: url, tableColumns: cols)
                }.disabled(t.isView || model.session(for: p.id)?.state != .connected)
            }
    }
}

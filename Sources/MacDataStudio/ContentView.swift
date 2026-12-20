import SwiftUI
import DataStudioCore

struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            SidebarView().navigationSplitViewColumnWidth(min: 200, ideal: 260)
        } detail: {
            VStack(spacing: 0) {
                if !model.tabs.isEmpty { tabBar; Divider() }
                if let tab = model.tabs.first(where: { $0.id == model.selectedTab }) {
                    switch tab.kind {
                    case .editor(let doc):
                        EditorTabView(doc: doc).id(tab.id)
                    case .tableData(let pid, let db, let t):
                        if let s = model.sessions[pid] {
                            TableDataView(model: model.tabState(tab.id) { TableDataModel(session: s, table: TableRef(database: db, table: t)) }).id(tab.id)
                        }
                    case .structure(let pid, let db, let t):
                        if let s = model.sessions[pid] {
                            StructureView(model: model.tabState(tab.id) { StructureModel(session: s, table: TableRef(database: db, table: t)) }).id(tab.id)
                        }
                    }
                } else {
                    Text("Select a table or open a new query").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .sheet(item: $model.exportJob) { job in
            ExportSheet(job: job) { error in
                model.exportJob = nil
                if let error { model.errorMessage = "Export failed: \(ConnectionSession.describe(error))" }
            }
        }
        .sheet(item: $model.importJob) { job in ImportCSVSheet(job: job) { model.importJob = nil } }
        .sheet(item: $model.scriptJob) { job in RunScriptSheet(job: job) { model.scriptJob = nil } }
        .sheet(item: $model.editing) { ConnectionEditorView(profile: $0) }
        .alert("Error", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK") {}
        } message: { Text(model.errorMessage ?? "") }
        .frame(minWidth: 800, minHeight: 500)
    }

    private var tabBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                ForEach(model.tabs) { tab in
                    HStack(spacing: 4) {
                        Text(tab.title)
                        Button { model.close(tab) } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(tab.id == model.selectedTab ? Color.accentColor.opacity(0.25) : .clear, in: RoundedRectangle(cornerRadius: 5))
                    .onTapGesture { model.selectedTab = tab.id }
                }
            }.padding(4)
        }
    }
}

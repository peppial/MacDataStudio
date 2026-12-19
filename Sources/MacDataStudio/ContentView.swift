import SwiftUI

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
                    if case .editor(let doc) = tab.kind {
                        EditorTabView(doc: doc).id(tab.id)
                    } else {
                        Text(placeholder(tab.kind)).frame(maxWidth: .infinity, maxHeight: .infinity) // Task 13
                    }
                } else {
                    Text("Select a table or open a new query").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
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

    private func placeholder(_ k: WorkspaceTabKind) -> String {
        switch k {
        case .editor: ""
        case .tableData(_, let db, let t): "Data of \(db).\(t) (Task 13)"
        case .structure(_, let db, let t): "Structure of \(db).\(t) (Task 13)"
        }
    }
}

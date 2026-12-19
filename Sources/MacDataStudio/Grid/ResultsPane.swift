import SwiftUI
import DBClient
import DataStudioCore

struct ResultsPane: View {
    let doc: EditorDocument
    let selection = State(initialValue: 0)
    let confirming = State<Int?>(initialValue: nil)

    var body: some View {
        let outcomes = doc.results
        let i = min(selection.wrappedValue, max(outcomes.count - 1, 0))
        VStack(spacing: 0) {
            if outcomes.isEmpty {
                Text("Run a query to see results").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Picker("Result", selection: selection.projectedValue) {
                    ForEach(Array(outcomes.enumerated()), id: \.offset) { n, o in Text(title(o, n + 1)).tag(n) }
                }
                .pickerStyle(.segmented).labelsHidden().padding(6)
                Divider()
                detail(outcomes[i], i)
            }
        }
        .alert("Fetch all re-runs this statement. Run it again?", isPresented: Binding(
            get: { confirming.wrappedValue != nil }, set: { if !$0 { confirming.wrappedValue = nil } })) {
            Button("Run") { if let i = confirming.wrappedValue { Task { await doc.fetchAll(i) } } }
            Button("Cancel", role: .cancel) {}
        }
        .onChange(of: outcomes.count) { _, n in selection.wrappedValue = max(n - 1, 0) }
    }

    private func title(_ o: StatementOutcome, _ n: Int) -> String {
        switch o {
        case .rows: "Result \(n)"
        case .affected(_, let r): "\(r) affected"
        case .error: "Error"
        }
    }

    @ViewBuilder private func detail(_ o: StatementOutcome, _ i: Int) -> some View {
        switch o {
        case .rows(let sql, let rs):
            if rs.truncated {
                HStack {
                    Text("Showing first \(rs.rows.count.formatted()) rows — ")
                    Button("Fetch all") {
                        if rerunNeedsConfirmation(sql) { confirming.wrappedValue = i } else { Task { await doc.fetchAll(i) } }
                    }
                    .disabled(doc.session?.runOwner != nil).help("Re-runs the statement without the row limit")
                    if doc.isRunning { ProgressView().controlSize(.small) }
                    if let e = doc.fetchError { Text(e).foregroundStyle(.red).lineLimit(1).help(e) }
                    Spacer()
                    exportButton(rs)
                }
                .padding(.horizontal, 8).padding(.vertical, 4).background(.quaternary)
            } else {
                HStack { Spacer(); exportButton(rs) }.padding(.horizontal, 8).padding(.vertical, 2).background(.quaternary)
            }
            ResultGridView(result: rs).id("\(doc.generation)-\(i)")
        case .affected(let sql, let n):
            message("\(n) rows affected", sql: sql)
        case .error(let sql, let e):
            message("Error \(e.code): \(e.message)", sql: sql, color: .red)
        }
    }

    private func exportButton(_ rs: ResultSet) -> some View {
        Button("Export…") {
            doc.app?.exportJob = ExportJob(.result(rs, noBackslashEscapes: doc.session?.info?.noBackslashEscapes ?? false))
        }
        .controlSize(.small)
    }

    private func message(_ text: String, sql: String, color: Color = .primary) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(text).foregroundStyle(color).textSelection(.enabled)
            Text(sql).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary).lineLimit(3).textSelection(.enabled)
        }
        .padding(10).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

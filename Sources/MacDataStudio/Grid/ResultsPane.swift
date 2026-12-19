import SwiftUI
import DBClient

struct ResultsPane: View {
    let doc: EditorDocument
    let selection = State(initialValue: 0)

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
        case .rows(_, let rs):
            if rs.truncated {
                HStack {
                    Text("Showing first \(rs.rows.count.formatted()) rows — ")
                    Button("Fetch all") { Task { await doc.fetchAll(i) } }.disabled(doc.session?.runOwner != nil)
                    if doc.isRunning { ProgressView().controlSize(.small) }
                    Spacer()
                }
                .padding(.horizontal, 8).padding(.vertical, 4).background(.quaternary)
            }
            ResultGridView(result: rs).id("\(doc.generation)-\(i)")
        case .affected(let sql, let n):
            message("\(n) rows affected", sql: sql)
        case .error(let sql, let e):
            message("Error \(e.code): \(e.message)", sql: sql, color: .red)
        }
    }

    private func message(_ text: String, sql: String, color: Color = .primary) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(text).foregroundStyle(color).textSelection(.enabled)
            Text(sql).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary).lineLimit(3).textSelection(.enabled)
        }
        .padding(10).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

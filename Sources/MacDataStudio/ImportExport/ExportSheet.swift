import SwiftUI
import AppKit
import Observation
import DBClient
import DataStudioCore

/// One export, from choosing a format to done. The sheet shows the picker, then progress.
@MainActor @Observable
final class ExportJob: Identifiable {
    enum Source {
        case table(ConnectConfig, TableRef)
        case result(ResultSet, noBackslashEscapes: Bool)
    }

    let source: Source
    var format = ExportFormat.csv
    private(set) var rows: Int?
    @ObservationIgnored private var task: Task<Void, Never>?

    init(_ source: Source) { self.source = source }

    var baseName: String { if case .table(_, let t) = source { t.table } else { "result" } }
    var truncatedNote: String? {
        if case .result(let r, _) = source, r.truncated { return "Only the \(r.rows.count.formatted()) rows fetched so far are exported." }
        return nil
    }

    /// Asks for a destination, then runs the export; `done` gets the error, if any, once the sheet should close.
    func start(done: @escaping (Error?) -> Void) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = baseName + "." + format.fileExtension
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        rows = 0
        let (source, format) = (source, format)
        task = Task { [weak self] in
            do {
                switch source {
                case .table(let config, let t):
                    try await Export.table(config: config, table: t, format: format, to: url) { n in
                        Task { @MainActor in self?.rows = n } // one hop per 5000-row batch
                    }
                case .result(let rs, let nbe):
                    try await Export.result(rs, format: format, noBackslashEscapes: nbe, to: url) { n in
                        Task { @MainActor in self?.rows = n }
                    }
                }
                done(nil)
            } catch is CancellationError { done(nil) } catch { done(error) }
        }
    }

    func cancel() { task?.cancel() }
}

struct ExportSheet: View {
    let job: ExportJob
    let close: (Error?) -> Void

    var body: some View {
        @Bindable var job = job
        VStack(alignment: .leading, spacing: 12) {
            if let n = job.rows {
                Text("Exporting \(job.baseName)…").font(.headline)
                HStack { ProgressView().controlSize(.small); Text("\(n.formatted()) rows written") }
                HStack { Spacer(); Button("Cancel") { job.cancel() } }
            } else {
                Text("Export \(job.baseName)").font(.headline)
                Picker("Format", selection: $job.format) {
                    ForEach(ExportFormat.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                if let note = job.truncatedNote { Text(note).font(.caption).foregroundStyle(.secondary) }
                HStack {
                    Spacer()
                    Button("Cancel", role: .cancel) { close(nil) }.keyboardShortcut(.cancelAction)
                    Button("Export…") { job.start(done: close) }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20).frame(width: 340)
        .interactiveDismissDisabled(job.rows != nil)
    }
}

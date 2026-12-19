import SwiftUI
import AppKit
import Observation
import DBClient
import DataStudioCore

/// One CSV import: options, column mapping, progress, result.
@MainActor @Observable
final class ImportJob: Identifiable {
    enum Stage { case options, mapping, running, done(String, failed: Bool) }

    let config: ConnectConfig, table: TableRef, url: URL, tableColumns: [String]
    var stage = Stage.options
    var delimiter: Character = ","
    var hasHeader = true
    var emptyIsNull = false
    var nullToken = "\\N"
    var problem: String?
    private(set) var csvColumns: [String] = []
    /// CSV column index → table column; absent means skip.
    var mapping: [Int: String] = [:]
    private(set) var rows = 0
    @ObservationIgnored private var task: Task<Void, Never>?

    init(config: ConnectConfig, table: TableRef, url: URL, tableColumns: [String]) {
        self.config = config; self.table = table; self.url = url; self.tableColumns = tableColumns
    }

    private var options: CSVOptions {
        CSVOptions(delimiter: delimiter, hasHeader: hasHeader, emptyIsNull: emptyIsNull, nullToken: nullToken.isEmpty ? nil : nullToken)
    }

    func toMapping() {
        do {
            let r = try CSVReader(url: url, options: options)
            if let h = r.header() { csvColumns = h }
            else if let first = r.first(where: { _ in true }) { csvColumns = first.indices.map { "Column \($0 + 1)" } }
            if let e = r.error { throw e }
            guard !csvColumns.isEmpty else { problem = "The file has no rows."; return }
        } catch let e { problem = ConnectionSession.describe(e); return }
        problem = nil
        mapping = [:]
        if hasHeader {
            for (i, h) in csvColumns.enumerated() {
                if let c = tableColumns.first(where: { $0.caseInsensitiveCompare(h) == .orderedSame }) { mapping[i] = c }
            }
        }
        stage = .mapping
    }

    func run() {
        stage = .running
        let (config, table, url, options, mapping) = (config, table, url, options, mapping)
        task = Task { [weak self] in
            var message: String, failed = false
            let conn: DBConnection
            do { conn = try await DBConnection(config) } catch {
                self?.stage = .done(ConnectionSession.describe(error), failed: true); return
            }
            do {
                let r = try CSVReader(url: url, options: options)
                let n = try await Importer.importCSV(r, into: table, mapping: mapping, on: conn) { n in
                    Task { @MainActor in self?.rows = n }
                }
                message = "Imported \(n.formatted()) rows."
            } catch is CancellationError {
                message = "Cancelled. The import was rolled back. Tables that don't support transactions (e.g. MyISAM) keep rows already inserted."
            } catch { message = ConnectionSession.describe(error) + "\nThe import was rolled back. Tables that don't support transactions (e.g. MyISAM) keep rows already inserted."; failed = true }
            await conn.close()
            self?.stage = .done(message, failed: failed)
        }
    }

    func cancel() { task?.cancel() }
}

struct ImportCSVSheet: View {
    let job: ImportJob
    let close: () -> Void

    var body: some View {
        @Bindable var job = job
        VStack(alignment: .leading, spacing: 12) {
            Text("Import into \(job.table.table)").font(.headline)
            switch job.stage {
            case .options:
                Text(job.url.lastPathComponent).font(.caption).foregroundStyle(.secondary)
                Picker("Delimiter", selection: $job.delimiter) {
                    Text("Comma ,").tag(Character(","))
                    Text("Semicolon ;").tag(Character(";"))
                    Text("Tab").tag(Character("\t"))
                }
                Toggle("First row is a header", isOn: $job.hasHeader)
                Toggle("Empty unquoted fields are NULL", isOn: $job.emptyIsNull)
                TextField("NULL token (blank for none)", text: $job.nullToken)
                if let e = job.problem { Text(e).foregroundStyle(.red) }
                HStack {
                    Spacer()
                    Button("Cancel", role: .cancel, action: close).keyboardShortcut(.cancelAction)
                    Button("Next") { job.toMapping() }.keyboardShortcut(.defaultAction)
                }
            case .mapping:
                ScrollView {
                    Grid(alignment: .leading) {
                        ForEach(Array(job.csvColumns.enumerated()), id: \.offset) { i, name in
                            GridRow {
                                Text(name).lineLimit(1)
                                Image(systemName: "arrow.right")
                                Picker("", selection: Binding(get: { job.mapping[i] ?? "" }, set: { job.mapping[i] = $0.isEmpty ? nil : $0 })) {
                                    Text("Skip").tag("")
                                    ForEach(job.tableColumns, id: \.self) { Text($0).tag($0) }
                                }.labelsHidden()
                            }
                        }
                    }
                }.frame(maxHeight: 300)
                Text("Runs as one transaction; any error rolls everything back.").font(.caption).foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("Cancel", role: .cancel, action: close).keyboardShortcut(.cancelAction)
                    Button("Import") { job.run() }.keyboardShortcut(.defaultAction).disabled(job.mapping.isEmpty)
                }
            case .running:
                HStack { ProgressView().controlSize(.small); Text("\(job.rows.formatted()) rows inserted…") }
                HStack { Spacer(); Button("Cancel") { job.cancel() } }
            case .done(let msg, let failed):
                Text(msg).foregroundStyle(failed ? .red : .primary).textSelection(.enabled)
                HStack { Spacer(); Button("Done", action: close).keyboardShortcut(.defaultAction) }
            }
        }
        .padding(20).frame(width: 420)
        .interactiveDismissDisabled(!isIdle)
    }

    private var isIdle: Bool { if case .running = job.stage { false } else { true } }
}

import SwiftUI
import AppKit
import Observation
import DBClient
import DataStudioCore

/// One .sql file run: choose a database, run with progress, result.
@MainActor @Observable
final class ScriptJob: Identifiable {
    enum Stage { case options, running, done(String, failed: Bool) }

    let session: ConnectionSession, url: URL
    var database: String
    var stage = Stage.options
    private(set) var done = 0
    private(set) var total = 0
    @ObservationIgnored private var task: Task<Void, Never>?

    init(session: ConnectionSession, url: URL) {
        self.session = session; self.url = url
        database = session.currentDatabase ?? session.databaseNames.first ?? ""
    }

    func run() {
        guard let config = session.connectConfig else { return }
        stage = .running
        let (url, db, session) = (url, database, session)
        task = Task { [weak self] in
            var message: String, failed = false
            do {
                let conn = try await DBConnection(config)
                do {
                    // shortcut: whole script read into memory, stream it if multi-GB dumps matter
                    let sql = try await Task.detached { try String(contentsOf: url, encoding: .utf8) }.value
                    if !db.isEmpty { _ = try await conn.execute("USE " + quoteIdentifier(db)) }
                    let n = try await Importer.runScript(sql, on: conn) { d, t in
                        Task { @MainActor in self?.done = d; self?.total = t }
                    }
                    message = "Ran \(n) statements."
                } catch is CancellationError {
                    message = "Cancelled after \(self?.done ?? 0) of \(self?.total ?? 0) statements. Statements already run are not rolled back."
                } catch let e as ScriptError {
                    message = "Statement \(e.index + 1) failed: \(e.underlying.errorDescription ?? e.underlying.message)\n\n\(e.statement)\n\nStatements before it were already run and are not rolled back."
                    failed = true
                } catch { message = ConnectionSession.describe(error); failed = true }
                await conn.close()
            } catch { message = ConnectionSession.describe(error); failed = true }
            await session.refreshSchema()
            self?.stage = .done(message, failed: failed)
        }
    }

    func cancel() { task?.cancel() }
}

struct RunScriptSheet: View {
    let job: ScriptJob
    let close: () -> Void

    var body: some View {
        @Bindable var job = job
        VStack(alignment: .leading, spacing: 12) {
            Text("Run \(job.url.lastPathComponent)").font(.headline)
            switch job.stage {
            case .options:
                Picker("Database", selection: $job.database) {
                    ForEach(job.session.databaseNames, id: \.self) { Text($0).tag($0) }
                }
                Text("Statements already run are not rolled back.").font(.caption).foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("Cancel", role: .cancel, action: close).keyboardShortcut(.cancelAction)
                    Button("Run") { job.run() }.keyboardShortcut(.defaultAction)
                }
            case .running:
                HStack { ProgressView().controlSize(.small); Text("Statement \(job.done.formatted()) of \(job.total.formatted())") }
                Text("Statements already run are not rolled back.").font(.caption).foregroundStyle(.secondary)
                HStack { Spacer(); Button("Cancel") { job.cancel() } }
            case .done(let msg, let failed):
                ScrollView { Text(msg).foregroundStyle(failed ? .red : .primary).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(maxHeight: 240)
                HStack { Spacer(); Button("Done", action: close).keyboardShortcut(.defaultAction) }
            }
        }
        .padding(20).frame(width: 440)
        .interactiveDismissDisabled({ if case .running = job.stage { true } else { false } }())
    }
}

import Foundation
import Observation
import DBClient
import DataStudioCore

/// A live connection (plus optional SSH tunnel) opened from a profile.
struct OpenedConnection: Sendable {
    let connection: DBConnection
    let tunnel: SSHTunnel?
    let config: ConnectConfig

    /// Always a fresh tunnel (they are one-shot). `sshAccount` is the Keychain account the askpass helper reads.
    static func open(_ p: ConnectionProfile, password: String, sshAccount: String?) async throws -> OpenedConnection {
        var host = p.host, port = p.port
        var tunnel: SSHTunnel?
        if let ssh = p.ssh {
            let t = SSHTunnel(settings: ssh, remoteHost: p.host, remotePort: p.port,
                              askpassExecutable: Bundle.main.executableURL!,
                              passwordAccount: ssh.usePassword ? sshAccount : nil)
            port = try await t.start()
            host = "127.0.0.1"
            tunnel = t
        }
        let config = ConnectConfig(host: host, port: port, user: p.user, password: password, database: p.database,
                                   ssl: p.ssl, caPath: p.caPath, certPath: p.certPath, keyPath: p.keyPath)
        do {
            return OpenedConnection(connection: try await DBConnection(config), tunnel: tunnel, config: config)
        } catch {
            await Task.detached { tunnel?.stop() }.value
            throw error
        }
    }

    func close() async {
        await connection.close()
        await Task.detached { tunnel?.stop() }.value // stop() blocks on waitUntilExit
    }
}

@MainActor @Observable
final class ConnectionSession {
    enum State: Equatable { case disconnected, connecting, connected, failed(String) }

    let profile: ConnectionProfile
    private(set) var state: State = .disconnected
    private(set) var schema = SchemaSnapshot()
    private(set) var databaseNames: [String] = []
    private(set) var info: ServerInfo?
    private(set) var cancelError: String?
    /// Database the shared connection is in: the profile's on connect, then the last successful `USE`.
    private(set) var currentDatabase: String?
    /// Bumped whenever `schema` changes, so editors know to rebuild their completion engine.
    private(set) var schemaGeneration = 0
    /// The editor tab running statements; one at a time, since tabs share this connection (and its current database).
    private(set) var runOwner: UUID?
    private var opened: OpenedConnection?
    /// Bumped by every connect and disconnect so an in-flight connect can tell it was superseded.
    private var generation = 0
    var connection: DBConnection? { opened?.connection }
    /// Where to open further connections (the tunnel's local end when SSH is used).
    var connectConfig: ConnectConfig? { opened?.config }

    init(profile: ConnectionProfile) { self.profile = profile }

    private static let system: Set<String> = ["information_schema", "performance_schema", "mysql", "sys"]
    private static let lostCodes: Set<UInt32> = [2006, 2013, 2055]

    func connect() async {
        guard state != .connecting, state != .connected else { return }
        if case .failed = state { disconnect() } // release the dead connection and tunnel first
        generation += 1
        let g = generation
        state = .connecting
        let id = profile.id.uuidString
        do {
            let o = try await OpenedConnection.open(profile, password: Keychain.get(account: "db:\(id)") ?? "",
                                                    sshAccount: "ssh:\(id)")
            guard g == generation else { await o.close(); return }
            opened = o
            currentDatabase = profile.database.flatMap { $0.isEmpty ? nil : $0 }
            info = await o.connection.info
            try await loadSchema(o.connection)
            guard g == generation else { return } // disconnect() already closed `o`
            state = .connected
        } catch {
            guard g == generation else { return }
            let o = opened
            opened = nil
            Task { await o?.close() }
            state = .failed(Self.describe(error))
        }
    }

    func disconnect() {
        generation += 1
        let o = opened
        opened = nil; info = nil; schema = SchemaSnapshot(); databaseNames = []; currentDatabase = nil
        schemaGeneration += 1
        state = .disconnected
        Task { await o?.close() }
    }

    /// App termination: blocking is fine here.
    func shutdown() {
        guard let o = opened else { return }
        opened = nil
        o.tunnel?.stop() // first: closing the DB queues behind any running query
        let done = DispatchSemaphore(value: 0)
        Task.detached { await o.close(); done.signal() }
        _ = done.wait(timeout: .now() + 3)
    }

    func reconnect() async {
        disconnect()
        await connect()
    }

    func refreshSchema() async {
        guard let c = connection else { return }
        do { try await loadSchema(c) } catch { fail(error) }
    }

    func run(_ sql: String, rowLimit: Int?) async throws -> [StatementResult] {
        guard let c = connection else { throw DBError(code: 2006, sqlState: "HY000", message: "Not connected") }
        do {
            let r = try await c.execute(sql, rowLimit: rowLimit)
            if let db = useTarget(sql) { currentDatabase = db }
            return r
        } catch { fail(error); throw error }
    }

    /// Claims the connection for one tab's run; false while another run holds it. Call `endRun()` on every exit.
    func beginRun(_ owner: UUID) -> Bool {
        guard runOwner == nil else { return false }
        runOwner = owner
        cancelError = nil
        return true
    }

    func endRun() { runOwner = nil }

    func cancel() async {
        guard let o = opened, let info else { return }
        do {
            try await DBConnection.killQuery(config: o.config, threadID: info.threadID)
            cancelError = nil
        } catch { cancelError = Self.describe(error) }
    }

    private func loadSchema(_ c: DBConnection) async throws {
        let snap = try await SchemaLoader.loadSnapshot(c)
        let all = try await SchemaLoader.databases(c).filter { !Self.system.contains($0.lowercased()) }
        schema = snap
        schemaGeneration += 1
        databaseNames = Array(Set(all).union(snap.databases.keys)).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// A lost connection (2006/2013/2055) marks the session failed, so the user can reconnect.
    func fail(_ error: Error) {
        if let e = error as? DBError, Self.lostCodes.contains(e.code) { state = .failed(Self.describe(e)) }
    }

    static func describe(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}

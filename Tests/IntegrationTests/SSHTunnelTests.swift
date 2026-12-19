import Testing
import Foundation
@testable import DBClient
import DataStudioCore

private let askpass = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().appendingPathComponent(".build/debug/MacDataStudio")

@Suite(.enabled(if: TestServers.canConnect(TestServers.sshPort) && FileManager.default.fileExists(atPath: askpass.path),
                "needs the ssh container on 12222 and a built .build/debug/MacDataStudio"))
struct SSHTunnelTests {
    /// ssh refuses 0644 private keys, so use a 0600 copy in a temp dir (which also holds known_hosts).
    private func sandbox(key: String) throws -> (dir: URL, key: String, opts: [String]) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ssh-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let k = dir.appendingPathComponent("key")
        try FileManager.default.copyItem(atPath: key, toPath: k.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: k.path)
        let opts = ["-o", "StrictHostKeyChecking=accept-new", "-o", "UserKnownHostsFile=\(dir.appendingPathComponent("known_hosts").path)"]
        return (dir, k.path, opts)
    }

    private func tunnel(_ key: String, _ extra: [String]) -> SSHTunnel {
        let s = SSHSettings(host: TestServers.ssh.host, port: TestServers.ssh.port, user: TestServers.ssh.user,
                            identityFile: key, usePassword: false)
        return SSHTunnel(settings: s, remoteHost: "mariadb", remotePort: 3306, askpassExecutable: askpass,
                         passwordAccount: nil, extraOptions: extra)
    }

    @Test(.timeLimit(.minutes(1))) func tunnelsToMariaDBAndStops() async throws {
        let sb = try sandbox(key: TestServers.testKeyPath)
        defer { try? FileManager.default.removeItem(at: sb.dir) }
        let t = tunnel(sb.key, sb.opts)
        let port = try await t.start()
        #expect(t.isRunning)
        var cfg = TestServers.mariadb
        cfg.port = port
        let c = try await DBConnection(cfg)
        let r = try await c.execute("SELECT 1")
        guard case .rows(let rs)? = r.first else { Issue.record("no rows"); return }
        #expect(rs.rows == [[.text("1")]])
        t.stop()
        t.stop()
        #expect(!t.isRunning)
        let start = ContinuousClock.now
        await #expect(throws: DBError.self) { try await c.execute("SELECT 1") }
        #expect(ContinuousClock.now - start < .seconds(5))
    }

    @Test(.timeLimit(.minutes(1))) func wrongKeyIsPermissionDenied() async throws {
        let sb = try sandbox(key: TestServers.wrongKeyPath)
        defer { try? FileManager.default.removeItem(at: sb.dir) }
        let t = tunnel(sb.key, sb.opts + ["-o", "PreferredAuthentications=publickey", "-o", "NumberOfPasswordPrompts=0"])
        let start = ContinuousClock.now
        let e = await #expect(throws: SSHTunnelError.self) { try await t.start() }
        #expect(e?.message.contains("Permission denied") == true)
        #expect(ContinuousClock.now - start < .seconds(20))
        #expect(!t.isRunning)
    }

    // ProxyCommand=sleep makes ssh hang without any network, so start() is deterministically still pending.
    @Test(.timeLimit(.minutes(1))) func stopDuringStartAbortsAndSecondStartIsRejected() async throws {
        let t = tunnel("/nonexistent", ["-o", "ProxyCommand=sleep 60"])
        let first = Task { try await t.start() }
        while !t.isRunning { try await Task.sleep(for: .milliseconds(5)) }
        let e = await #expect(throws: SSHTunnelError.self) { try await t.start() }
        #expect(e?.message == "Tunnel already started")
        t.stop()
        let r = await first.result
        guard case .failure(let err) = r, err is SSHTunnelError else { Issue.record("start() should throw, got \(r)"); return }
        #expect(!t.isRunning)
    }
}

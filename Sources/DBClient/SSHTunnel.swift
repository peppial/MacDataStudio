import Foundation
import Darwin
import DataStudioCore

public struct SSHTunnelError: Error, Sendable, LocalizedError {
    public var message: String
    public init(message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// A `ssh -N -L` child process forwarding a free local port to remoteHost:remotePort.
public final class SSHTunnel: @unchecked Sendable {
    private let settings: SSHSettings
    private let remoteHost: String
    private let remotePort: Int
    private let askpass: URL
    private let passwordAccount: String?
    private let extraOptions: [String]
    private let lock = NSLock()
    private var process: Process?
    private var stderrText = ""
    private var starting = false, stopRequested = false

    /// `extraOptions` (ssh args such as `-o ...`) go just before the destination; meant for tests.
    public init(settings: SSHSettings, remoteHost: String, remotePort: Int, askpassExecutable: URL,
                passwordAccount: String?, extraOptions: [String] = []) {
        self.settings = settings; self.remoteHost = remoteHost; self.remotePort = remotePort
        self.askpass = askpassExecutable; self.passwordAccount = passwordAccount; self.extraOptions = extraOptions
    }

    deinit { stop() }

    public var isRunning: Bool { lock.withLock { process?.isRunning ?? false } }

    /// Starts ssh and returns the local port once it accepts connections.
    public func start() async throws -> Int {
        try lock.withLock {
            guard process == nil, !starting else { throw SSHTunnelError(message: "Tunnel already started") }
            starting = true; stopRequested = false
        }
        defer { lock.withLock { starting = false } }
        let port = try Self.freePort()
        var args = sshArguments(settings, localPort: port, remoteHost: remoteHost, remotePort: remotePort)
        let dest = Array(args.suffix(2)) // "--", destination
        args.removeLast(2)
        args += extraOptions + dest

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["SSH_ASKPASS"] = askpass.path
        env["SSH_ASKPASS_REQUIRE"] = "force"
        env["DS_ASKPASS"] = "1"
        env["DS_SSH_ACCOUNT"] = passwordAccount ?? ""
        env["DS_SSH_USER"] = settings.user
        env["DS_SSH_HOST"] = settings.host
        p.environment = env
        let err = Pipe()
        p.standardError = err
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        lock.withLock { stderrText = "" }
        err.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            guard let self else { return }
            if d.isEmpty { h.readabilityHandler = nil; return }
            self.lock.withLock { self.stderrText += String(decoding: d, as: UTF8.self) }
        }
        // Publish the process under the lock so a concurrent stop() always sees it.
        do {
            try lock.withLock {
                try p.run()
                process = p
            }
        } catch { throw SSHTunnelError(message: "Cannot launch ssh: \(error.localizedDescription)") }

        let deadline = ContinuousClock.now + .seconds(120)
        while ContinuousClock.now < deadline {
            if lock.withLock({ stopRequested }) { stop(); throw SSHTunnelError(message: "Tunnel stopped while starting") }
            if !p.isRunning {
                p.waitUntilExit()
                try? await Task.sleep(for: .milliseconds(100)) // let the handler drain stderr
                err.fileHandleForReading.readabilityHandler = nil
                let text = lock.withLock { stderrText }.trimmingCharacters(in: .whitespacesAndNewlines)
                throw SSHTunnelError(message: text.isEmpty ? "ssh exited with status \(p.terminationStatus)" : text)
            }
            if Self.canConnect(port) { return port }
            do { try await Task.sleep(for: .milliseconds(100)) } catch { stop(); throw error }
        }
        stop()
        throw SSHTunnelError(message: "Timed out after 120 s waiting for the SSH tunnel")
    }

    /// Terminates ssh and waits for it to exit. Safe to call repeatedly.
    public func stop() {
        let p = lock.withLock { () -> Process? in
            if starting { stopRequested = true }
            defer { process = nil }
            return process
        }
        guard let p else { return }
        if p.isRunning { p.terminate() }
        p.waitUntilExit()
    }

    private static func freePort() throws -> Int {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SSHTunnelError(message: "socket() failed") }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let ok = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0 }
        }
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) == 0 }
        }
        guard ok, named else { throw SSHTunnelError(message: "Cannot find a free local port") }
        return Int(UInt16(bigEndian: addr.sin_port))
    }

    private static func canConnect(_ port: Int) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(port).bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        return withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0 }
        }
    }
}

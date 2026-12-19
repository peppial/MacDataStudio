import Foundation
import Darwin
import DBClient

/// Connection constants for the docker test servers (docker/compose.yml).
/// `ConnectConfig` values built from these are in the extension below.
enum TestServers {
    static let host = "127.0.0.1"
    static let mysqlPort = 13306
    static let mariadbPort = 13307
    static let sshPort = 12222
    static let rootUser = "root", rootPassword = "root", database = "shop"
    static let edUser = "ed", edPassword = "edpass"
    static let ssh = (host: host, port: sshPort, user: "tunnel", password: "tunnel")
    // Test-only keys committed in docker/ssh/; the container accepts testKey but not wrongKey.
    static let testKeyPath = dockerPath("ssh/test_key")
    static let wrongKeyPath = dockerPath("ssh/wrong_key")

    private static func dockerPath(_ rel: String) -> String {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("docker/" + rel).path
    }

    /// True when both database ports accept a TCP connection within 1 s.
    static var available: Bool { canConnect(mysqlPort) && canConnect(mariadbPort) }

    static func canConnect(_ port: Int) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(port).bigEndian
        addr.sin_addr.s_addr = inet_addr(host)
        let r = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        if r == 0 { return true }
        guard errno == EINPROGRESS else { return false }
        var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        guard poll(&p, 1, 1000) > 0 else { return false }
        var err: Int32 = 0
        var len = socklen_t(MemoryLayout<Int32>.size)
        getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len)
        return err == 0
    }
}

extension TestServers {
    static let mysql = ConnectConfig(host: host, port: mysqlPort, user: rootUser, password: rootPassword, database: database, ssl: .off)
    static let mariadb = ConnectConfig(host: host, port: mariadbPort, user: rootUser, password: rootPassword, database: database, ssl: .off)
    static let mariadbEd25519 = ConnectConfig(host: host, port: mariadbPort, user: edUser, password: edPassword, database: database, ssl: .off)
}

import Testing
@testable import DataStudioCore

@Suite struct SSHArgumentsTests {
    @Test func exactArguments() {
        let s = SSHSettings(host: "bastion", port: 2222, user: "me", identityFile: "/k", usePassword: false)
        #expect(sshArguments(s, localPort: 50000, remoteHost: "db.internal", remotePort: 3306) == [
            "-N", "-L", "127.0.0.1:50000:db.internal:3306", "-o", "ExitOnForwardFailure=yes",
            "-o", "ServerAliveInterval=30", "-o", "ConnectTimeout=15", "-p", "2222",
            "-i", "/k", "-o", "IdentitiesOnly=yes", "me@bastion",
        ])
    }

    @Test func emptyUserUsesBareHost() {
        let s = SSHSettings(host: "bastion", port: 22, user: "", identityFile: nil, usePassword: false)
        #expect(sshArguments(s, localPort: 1, remoteHost: "h", remotePort: 2).last == "bastion")
    }

    @Test func noIdentityOmitsKeyOptions() {
        let s = SSHSettings(host: "b", port: 22, user: "u", identityFile: nil, usePassword: true)
        let a = sshArguments(s, localPort: 1, remoteHost: "h", remotePort: 2)
        #expect(!a.contains("-i") && !a.contains("IdentitiesOnly=yes"))
    }
}

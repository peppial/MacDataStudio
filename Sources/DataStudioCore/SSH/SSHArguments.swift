/// Arguments for `/usr/bin/ssh` that forward 127.0.0.1:localPort to remoteHost:remotePort via the bastion.
/// The destination (`user@host`) is always last.
public func sshArguments(_ s: SSHSettings, localPort: Int, remoteHost: String, remotePort: Int) -> [String] {
    var a = ["-N", "-L", "127.0.0.1:\(localPort):\(remoteHost):\(remotePort)",
             "-o", "ExitOnForwardFailure=yes", "-o", "ServerAliveInterval=30", "-o", "ConnectTimeout=15",
             "-p", String(s.port)]
    if let key = s.identityFile, !key.isEmpty { a += ["-i", key, "-o", "IdentitiesOnly=yes"] }
    a.append(s.user.isEmpty ? s.host : "\(s.user)@\(s.host)")
    return a
}

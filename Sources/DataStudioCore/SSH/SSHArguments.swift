/// Arguments for `/usr/bin/ssh` that forward 127.0.0.1:localPort to remoteHost:remotePort via the bastion.
/// The destination (`user@host`) is always last, after `--`.
public func sshArguments(_ s: SSHSettings, localPort: Int, remoteHost: String, remotePort: Int) -> [String] {
    var a = ["-N", "-L", "127.0.0.1:\(localPort):\(remoteHost.contains(":") ? "[\(remoteHost)]" : remoteHost):\(remotePort)",
             "-o", "ExitOnForwardFailure=yes", "-o", "ServerAliveInterval=30", "-o", "ConnectTimeout=15",
             "-p", String(s.port)]
    if let key = s.identityFile, !key.isEmpty { a += ["-i", key, "-o", "IdentitiesOnly=yes"] }
    a.append("--") // a host starting with "-" must not be read as an option
    a.append(s.user.isEmpty ? s.host : "\(s.user)@\(s.host)")
    return a
}

/// True when `prompt` is ssh's password prompt for exactly `user@host` (host compared case-insensitively),
/// so the saved password is never sent to a jump host or other prompt.
public func isPasswordPrompt(_ prompt: String, user: String, host: String) -> Bool {
    guard !user.isEmpty, !host.isEmpty else { return false }
    guard let r = prompt.range(of: "\(user)@\(host)'s password:", options: .caseInsensitive) else { return false }
    return prompt[r].hasPrefix("\(user)@") // user is case-sensitive, only the host is not
}

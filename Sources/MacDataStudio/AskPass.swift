import AppKit
import DataStudioCore

/// Runs as the `SSH_ASKPASS` helper: answers ssh's prompt on stdout, returns the exit code.
@MainActor enum AskPass {
    static func run(prompt: String) -> Int32 {
        let account = ProcessInfo.processInfo.environment["DS_SSH_ACCOUNT"] ?? ""
        if prompt.contains("(yes/no") {
            return ask(message: prompt, field: false, ok: "Connect").map { _ in out("yes") } ?? 1
        }
        let env = ProcessInfo.processInfo.environment
        if isPasswordPrompt(prompt, user: env["DS_SSH_USER"] ?? "", host: env["DS_SSH_HOST"] ?? ""), !account.isEmpty, let pw = Keychain.get(account: account) {
            return out(pw)
        }
        return ask(message: prompt, field: true, ok: "OK").map(out) ?? 1
    }

    private static func out(_ s: String) -> Int32 {
        FileHandle.standardOutput.write(Data((s + "\n").utf8))
        return 0
    }

    /// Returns the entered text (empty without a field) or nil on cancel.
    private static func ask(message: String, field: Bool, ok: String) -> String? {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "SSH"
        alert.informativeText = message
        alert.addButton(withTitle: ok)
        alert.addButton(withTitle: "Cancel")
        let input = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        if field { alert.accessoryView = input; alert.window.initialFirstResponder = input }
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return input.stringValue
    }
}

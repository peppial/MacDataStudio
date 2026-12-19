import SwiftUI
import AppKit
import DBClient
import DataStudioCore

struct ConnectionEditorView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let profile: ConnectionProfile
    // CLT has no SwiftUIMacros plugin, so @State is spelled out.
    private let pS: State<ConnectionProfile>
    private let passwordS = State(initialValue: "")
    private let sshPasswordS = State(initialValue: "")
    private let useSSHS: State<Bool>
    private let testingS = State(initialValue: false)
    private let testResultS = State<(ok: Bool, text: String)?>(initialValue: nil)
    private var p: ConnectionProfile { get { pS.wrappedValue } nonmutating set { pS.wrappedValue = newValue } }
    private var pb: Binding<ConnectionProfile> { pS.projectedValue }
    private var password: String { passwordS.wrappedValue }
    private var sshPassword: String { sshPasswordS.wrappedValue }
    private var useSSH: Bool { useSSHS.wrappedValue }
    private var testing: Bool { get { testingS.wrappedValue } nonmutating set { testingS.wrappedValue = newValue } }
    private var testResult: (ok: Bool, text: String)? { get { testResultS.wrappedValue } nonmutating set { testResultS.wrappedValue = newValue } }

    init(profile: ConnectionProfile) {
        self.profile = profile
        pS = State(initialValue: profile)
        useSSHS = State(initialValue: profile.ssh != nil)
    }

    var body: some View {
        Form {
            TextField("Name", text: pb.name)
            TextField("Host", text: pb.host)
            TextField("Port", value: pb.port, format: .number.grouping(.never))
            TextField("User", text: pb.user)
            SecureField("Password", text: passwordS.projectedValue, prompt: Text("unchanged if empty"))
            TextField("Database", text: opt(pb.database))
            Picker("SSL", selection: pb.ssl) {
                Text("Off").tag(SSLMode.off); Text("Required").tag(SSLMode.required); Text("Verify CA").tag(SSLMode.verifyCA)
            }
            if p.ssl != .off || p.certPath != nil || p.keyPath != nil {
                pathField("CA file", opt(pb.caPath))
                pathField("Client cert", opt(pb.certPath))
                pathField("Client key", opt(pb.keyPath))
            }
            Toggle("SSH tunnel", isOn: useSSHS.projectedValue)
            if useSSH { sshSection }
            HStack {
                Button("Test Connection") { test() }.disabled(testing)
                if testing { ProgressView().controlSize(.small) }
                if let r = testResult {
                    Text(r.text).foregroundStyle(r.ok ? .green : .red).textSelection(.enabled).lineLimit(4)
                }
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { save() }.keyboardShortcut(.defaultAction)
                    .disabled(p.name.isEmpty || p.host.isEmpty || p.user.isEmpty)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
    }

    @ViewBuilder private var sshSection: some View {
        let ssh = Binding(get: { p.ssh ?? SSHSettings(host: "", user: "") }, set: { p.ssh = $0 })
        TextField("SSH host", text: ssh.host)
        TextField("SSH port", value: ssh.port, format: .number.grouping(.never))
        TextField("SSH user", text: ssh.user)
        pathField("Identity file", Binding(get: { ssh.wrappedValue.identityFile ?? "" },
                                           set: { ssh.wrappedValue.identityFile = $0.isEmpty ? nil : $0 }))
        Toggle("Use password", isOn: ssh.usePassword)
        if ssh.wrappedValue.usePassword {
            SecureField("SSH password", text: sshPasswordS.projectedValue, prompt: Text("unchanged if empty"))
            Text("Test Connection uses the saved SSH password; save first to change it.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func opt(_ b: Binding<String?>) -> Binding<String> {
        Binding(get: { b.wrappedValue ?? "" }, set: { b.wrappedValue = $0.isEmpty ? nil : $0 })
    }

    private func pathField(_ label: String, _ text: Binding<String>) -> some View {
        HStack {
            TextField(label, text: text)
            Button("Choose…") {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = false
                if panel.runModal() == .OK, let u = panel.url { text.wrappedValue = u.path }
            }
        }
    }

    private func finalProfile() -> ConnectionProfile {
        var out = p
        out.ssh = useSSH ? p.ssh : nil
        if p.ssl == .off { out.caPath = nil }
        return out
    }

    private func save() {
        model.save(finalProfile(), dbPassword: password, sshPassword: useSSH ? sshPassword : "")
        dismiss()
    }

    /// Never writes the Keychain: typed DB password, else the stored one.
    private func test() {
        let prof = finalProfile(), typed = password
        testing = true; testResult = nil
        Task {
            let id = prof.id.uuidString
            do {
                let o = try await OpenedConnection.open(prof, password: typed.isEmpty ? Keychain.get(account: "db:\(id)") ?? "" : typed,
                                                        sshAccount: "ssh:\(id)")
                do {
                    _ = try await o.connection.execute("SELECT 1")
                } catch { await o.close(); throw error }
                let v = await o.connection.info.version
                await o.close()
                testResult = (true, "Connected, server \(v)")
            } catch {
                testResult = (false, (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
            testing = false
        }
    }
}

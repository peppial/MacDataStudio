import AppKit
import Observation
import DataStudioCore

enum WorkspaceTabKind {
    case editor(EditorDocument)
    case tableData(profileID: UUID, db: String, table: String)
    case structure(profileID: UUID, db: String, table: String)
}

struct WorkspaceTab: Identifiable {
    let id = UUID()
    var kind: WorkspaceTabKind
    var title: String
}

@MainActor @Observable
final class AppModel {
    var profiles: [ConnectionProfile] = []
    var sessions: [UUID: ConnectionSession] = [:]
    var tabs: [WorkspaceTab] = []
    var selectedTab: WorkspaceTab.ID?
    var editing: ConnectionProfile?
    var errorMessage: String?

    private let store = ProfileStore(directory: FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("MacDataStudio"))

    init() {
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.shutdownAll() }
        }
        do { profiles = try store.load() } catch { errorMessage = "Cannot read connections: \(error.localizedDescription)" }
    }

    func session(for id: UUID) -> ConnectionSession? {
        if let s = sessions[id] { return s }
        guard let p = profiles.first(where: { $0.id == id }) else { return nil }
        let s = ConnectionSession(profile: p)
        sessions[id] = s
        return s
    }

    /// Empty password fields leave the stored secret alone.
    func save(_ p: ConnectionProfile, dbPassword: String, sshPassword: String) {
        do {
            if !dbPassword.isEmpty { try Keychain.set(dbPassword, account: "db:\(p.id.uuidString)") }
            if !sshPassword.isEmpty { try Keychain.set(sshPassword, account: "ssh:\(p.id.uuidString)") }
            if let i = profiles.firstIndex(where: { $0.id == p.id }) { profiles[i] = p } else { profiles.append(p) }
            try store.save(profiles)
        } catch { errorMessage = "Cannot save: \(error.localizedDescription)" }
        // The session holds an immutable profile copy; drop it so the next connect uses the edit.
        sessions.removeValue(forKey: p.id)?.disconnect()
    }

    func delete(_ p: ConnectionProfile) {
        sessions.removeValue(forKey: p.id)?.disconnect()
        tabs.removeAll { $0.kind.profileID == p.id }
        if !tabs.contains(where: { $0.id == selectedTab }) { selectedTab = tabs.last?.id }
        Keychain.delete(account: "db:\(p.id.uuidString)")
        Keychain.delete(account: "ssh:\(p.id.uuidString)")
        profiles.removeAll { $0.id == p.id }
        do { try store.save(profiles) } catch { errorMessage = "Cannot save: \(error.localizedDescription)" }
    }

    func shutdownAll() { sessions.values.forEach { $0.shutdown() } }

    func newQuery(profileID: UUID, db: String? = nil) {
        add(WorkspaceTab(kind: .editor(EditorDocument(profileID: profileID, database: db)), title: "Query"))
    }

    func openData(profileID: UUID, db: String, table: String) {
        openOnce(.tableData(profileID: profileID, db: db, table: table), title: table)
    }

    func openStructure(profileID: UUID, db: String, table: String) {
        openOnce(.structure(profileID: profileID, db: db, table: table), title: "\(table) (structure)")
    }

    func close(_ tab: WorkspaceTab) {
        tabs.removeAll { $0.id == tab.id }
        if selectedTab == tab.id { selectedTab = tabs.last?.id }
    }

    private func openOnce(_ kind: WorkspaceTabKind, title: String) {
        if let t = tabs.first(where: { $0.kind.key == kind.key }) { selectedTab = t.id } else { add(WorkspaceTab(kind: kind, title: title)) }
    }

    private func add(_ tab: WorkspaceTab) { tabs.append(tab); selectedTab = tab.id }
}

@MainActor extension WorkspaceTabKind {
    var profileID: UUID? {
        switch self {
        case .editor(let d): d.profileID
        case .tableData(let id, _, _), .structure(let id, _, _): id
        }
    }

    /// Identity for de-duplicating table tabs.
    fileprivate var key: String {
        switch self {
        case .editor(let d): "e:\(d.id)"
        case .tableData(let id, let db, let t): "d:\(id)/\(db)/\(t)"
        case .structure(let id, let db, let t): "s:\(id)/\(db)/\(t)"
        }
    }
}

import AppKit
import Observation
import UniformTypeIdentifiers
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
    var exportJob: ExportJob?
    var importJob: ImportJob?
    var scriptJob: ScriptJob?

    /// App data root; `DS_APPDATA_DIR` overrides it (tests and smoke runs keep the real one untouched).
    static let dataDirectory = ProcessInfo.processInfo.environment["DS_APPDATA_DIR"].map { URL(fileURLWithPath: $0) }
        ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("MacDataStudio")
    private let store = ProfileStore(directory: dataDirectory)
    private let tabStore = TabStore(directory: dataDirectory.appendingPathComponent("tabs"))
    private var autosaveTask: Task<Void, Never>?
    /// Table-data and structure tab state; the views are rebuilt on every tab switch, this outlives them.
    @ObservationIgnored private var tabStates: [WorkspaceTab.ID: AnyObject] = [:]
    private static let sqlType = UTType(filenameExtension: "sql") ?? .plainText

    init() {
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveTabs(); self?.shutdownAll() }
        }
        AppDelegate.confirmQuit = { [weak self] in self?.confirmDiscard(where: { _ in true }) ?? true }
        do { profiles = try store.load() } catch { errorMessage = "Cannot read connections: \(error.localizedDescription)" }
        do {
            for t in try tabStore.load() {
                let doc = EditorDocument(id: t.id, text: tabStore.text(of: t.id), profileID: t.profileID, database: t.database, fileURL: t.fileURL)
                doc.autosavedText = doc.text
                add(editor: doc)
            }
        } catch { errorMessage = "Cannot restore tabs: \(error.localizedDescription)" }
    }

    func session(for id: UUID) -> ConnectionSession? {
        if let s = sessions[id] { return s }
        guard let p = profiles.first(where: { $0.id == id }) else { return nil }
        let s = ConnectionSession(profile: p)
        sessions[id] = s
        return s
    }

    /// True if no matching tab has pending grid edits, or the user agrees to discard them.
    func confirmDiscard(where match: (WorkspaceTab) -> Bool) -> Bool {
        guard tabs.contains(where: { match($0) && (tabStates[$0.id] as? TableDataModel)?.hasChanges == true }) else { return true }
        let a = NSAlert()
        a.messageText = "Discard unsaved changes?"
        a.informativeText = "Pending grid edits have not been submitted."
        a.addButton(withTitle: "Discard")
        a.addButton(withTitle: "Cancel")
        return a.runModal() == .alertFirstButtonReturn
    }

    /// Empty password fields leave the stored secret alone. Returns false if the user cancelled.
    @discardableResult
    func save(_ p: ConnectionProfile, dbPassword: String, sshPassword: String) -> Bool {
        // Saving rebuilds the profile's tab state, so pending edits would be lost.
        guard confirmDiscard(where: { $0.kind.profileID == p.id }) else { return false }
        do {
            if !dbPassword.isEmpty { try Keychain.set(dbPassword, account: "db:\(p.id.uuidString)") }
            if !sshPassword.isEmpty { try Keychain.set(sshPassword, account: "ssh:\(p.id.uuidString)") }
            if let i = profiles.firstIndex(where: { $0.id == p.id }) { profiles[i] = p } else { profiles.append(p) }
            try store.save(profiles)
        } catch { errorMessage = "Cannot save: \(error.localizedDescription)" }
        // The session holds an immutable profile copy; drop it so the next connect uses the edit.
        sessions.removeValue(forKey: p.id)?.disconnect()
        for t in tabs where t.kind.profileID == p.id { tabStates[t.id] = nil } // they hold the old session
        return true
    }

    func delete(_ p: ConnectionProfile) {
        let a = NSAlert()
        a.messageText = "Delete profile \(p.name)?"
        a.informativeText = "Its saved password is removed from the Keychain."
        a.addButton(withTitle: "Delete").hasDestructiveAction = true
        a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn,
              confirmDiscard(where: { $0.kind.profileID == p.id }) else { return }
        sessions.removeValue(forKey: p.id)?.disconnect()
        // Editor tabs keep their SQL and just lose the connection; table tabs close.
        for case .editor(let d) in tabs.map(\.kind) where d.profileID == p.id { d.profileID = nil; d.database = nil }
        tabs.removeAll { $0.kind.profileID == p.id }
        tabStates = tabStates.filter { id, _ in tabs.contains { $0.id == id } }
        saveTabs()
        if !tabs.contains(where: { $0.id == selectedTab }) { selectedTab = tabs.last?.id }
        Keychain.delete(account: "db:\(p.id.uuidString)")
        Keychain.delete(account: "ssh:\(p.id.uuidString)")
        profiles.removeAll { $0.id == p.id }
        do { try store.save(profiles) } catch { errorMessage = "Cannot save: \(error.localizedDescription)" }
    }

    func shutdownAll() { sessions.values.forEach { $0.shutdown() } }

    func newQuery(profileID: UUID, db: String? = nil, text: String = "") {
        let fallback = profiles.first { $0.id == profileID }?.database.flatMap { $0.isEmpty ? nil : $0 }
        add(editor: EditorDocument(text: text, profileID: profileID, database: db ?? fallback))
        saveTabs()
    }

    var selectedEditor: EditorDocument? {
        guard case .editor(let d)? = tabs.first(where: { $0.id == selectedTab })?.kind else { return nil }
        return d
    }

    // MARK: Editor tabs: autosave and files

    /// Debounced 1 s after the last edit.
    func scheduleAutosave() {
        autosaveTask?.cancel()
        autosaveTask = Task {
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { saveTabs() }
        }
    }

    /// Writes the index and every editor text that changed since its last autosave.
    func saveTabs() {
        autosaveTask?.cancel()
        var saved: [SavedTab] = []
        do {
            for case .editor(let d) in tabs.map(\.kind) {
                saved.append(SavedTab(id: d.id, profileID: d.profileID, database: d.database, fileURL: d.fileURL))
                if d.autosavedText != d.text { try tabStore.saveText(d.text, of: d.id); d.autosavedText = d.text }
            }
            try tabStore.saveIndex(saved)
        } catch { errorMessage = "Cannot autosave tabs: \(error.localizedDescription)" }
    }

    /// ⌘O: a new editor tab on the current tab's connection.
    func openFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [Self.sqlType]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let text = try String(contentsOf: url, encoding: .utf8)
            let cur = selectedEditor
            add(editor: EditorDocument(text: text, profileID: cur?.profileID, database: cur?.database, fileURL: url))
            saveTabs()
        } catch { errorMessage = "Cannot open \(url.lastPathComponent): \(error.localizedDescription)" }
    }

    /// ⌘S: to the tab's file, asking for one the first time.
    func saveFile() {
        guard let i = tabs.firstIndex(where: { $0.id == selectedTab }), case .editor(let doc) = tabs[i].kind else { return }
        var url = doc.fileURL
        if url == nil {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [Self.sqlType]
            panel.nameFieldStringValue = "Query.sql"
            guard panel.runModal() == .OK else { return }
            url = panel.url
        }
        guard let url else { return }
        do {
            try doc.text.write(to: url, atomically: true, encoding: .utf8)
            doc.fileURL = url
            tabs[i].title = url.lastPathComponent
            saveTabs()
        } catch { errorMessage = "Cannot save \(url.lastPathComponent): \(error.localizedDescription)" }
    }

    func openData(profileID: UUID, db: String, table: String) {
        openOnce(.tableData(profileID: profileID, db: db, table: table), title: table)
    }

    func openStructure(profileID: UUID, db: String, table: String) {
        openOnce(.structure(profileID: profileID, db: db, table: table), title: "\(table) (structure)")
    }

    func tabState<T: AnyObject>(_ id: WorkspaceTab.ID, make: () -> T) -> T {
        if let s = tabStates[id] as? T { return s }
        let s = make()
        tabStates[id] = s
        return s
    }

    func close(_ tab: WorkspaceTab) {
        guard confirmDiscard(where: { $0.id == tab.id }) else { return }
        tabs.removeAll { $0.id == tab.id }
        tabStates[tab.id] = nil
        if selectedTab == tab.id { selectedTab = tabs.last?.id }
        if case .editor(let d) = tab.kind { tabStore.delete(d.id); saveTabs() }
    }

    private func openOnce(_ kind: WorkspaceTabKind, title: String) {
        if let t = tabs.first(where: { $0.kind.key == kind.key }) { selectedTab = t.id } else { add(WorkspaceTab(kind: kind, title: title)) }
    }

    private func add(_ tab: WorkspaceTab) { tabs.append(tab); selectedTab = tab.id }

    private func add(editor doc: EditorDocument) {
        doc.app = self
        add(WorkspaceTab(kind: .editor(doc), title: doc.fileURL?.lastPathComponent ?? "Query"))
    }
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

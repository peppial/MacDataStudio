import SwiftUI
import AppKit

/// Entry point: when launched by ssh as its askpass helper, answer the prompt and exit before SwiftUI starts.
@main
enum Main {
    static func main() {
        if ProcessInfo.processInfo.environment["DS_ASKPASS"] == "1" {
            exit(MainActor.assumeIsolated { AskPass.run(prompt: CommandLine.arguments.dropFirst().first ?? "") })
        }
        MacDataStudioApp.main()
    }
}

/// Vetoes quitting while a table tab has unsubmitted edits; willTerminate still does the shutdown.
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    static var confirmQuit: (() -> Bool)?
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        (Self.confirmQuit?() ?? true) ? .terminateNow : .terminateCancel
    }
}

struct MacDataStudioApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    // CLT has no SwiftUIMacros plugin, so @State is spelled out.
    private let state = State(initialValue: AppModel())
    private var model: AppModel { state.wrappedValue }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(model)
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open…") { model.openFile() }.keyboardShortcut("o")
            }
            CommandGroup(replacing: .saveItem) {
                Button("Save") { model.saveFile() }.keyboardShortcut("s").disabled(model.selectedEditor == nil)
            }
            CommandMenu("Query") {
                Button("Run Statement") { Task { await model.selectedEditor?.run(all: false) } }
                    .keyboardShortcut(.return)
                Button("Run All") { Task { await model.selectedEditor?.run(all: true) } }
                    .keyboardShortcut(.return, modifiers: [.command, .shift])
            }
        }
    }
}

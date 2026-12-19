import SwiftUI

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

struct MacDataStudioApp: App {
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

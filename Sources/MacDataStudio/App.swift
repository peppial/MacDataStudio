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
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    MainActor.assumeIsolated { model.shutdownAll() }
                }
        }
        .commands { CommandGroup(replacing: .newItem) {} }
    }
}

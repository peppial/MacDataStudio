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
    var body: some Scene {
        WindowGroup { Text("MacDataStudio").padding() }
    }
}

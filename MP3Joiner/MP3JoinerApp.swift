import SwiftUI
import AppKit

@main
struct MP3JoinerApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
                .task {
                    try? await Task.sleep(for: .seconds(4))
                    UpdateChecker.shared.check(interactive: false)
                }
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Zkontrolovat aktualizace...") {
                    UpdateChecker.shared.check(interactive: true)
                }
                .keyboardShortcut("u", modifiers: [.command])
            }
        }
    }
}

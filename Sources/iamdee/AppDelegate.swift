import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // Create the shared controller before AppKit makes a default one.
        _ = NSDocumentController.shared
        NSApp.mainMenu = MainMenu.make()
        // Start listening for agents' reports before any file can change.
        _ = AgentEdits.shared
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
        true
    }
}

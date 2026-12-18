import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private let drafts = DraftStore.standard
    private var launchDrafts: [UUID] = []
    private var isLaunching = true
    private var launchOpenedWithoutFiles = false
    private var settingsWindow: SettingsWindowController?

    func applicationWillFinishLaunching(_ notification: Notification) {
        Settings.registerDefaults()
        // Create the shared controller before AppKit makes a default one.
        _ = NSDocumentController.shared
        NSApp.mainMenu = MainMenu.make()
        launchDrafts = (try? drafts.available()) ?? []
        // Start listening for agents' reports before any file can change.
        _ = AgentEdits.shared
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        isLaunching = false
        let restore = launchOpenedWithoutFiles ? Settings.restoreDraftsAtLaunch : Settings.restoreDraftsWithSavedFile
        if restore { reopenDrafts(launchDrafts) }
    }

    /// AppKit asks this at launch when no file was opened, and again when the
    /// application is reopened with no windows. Reopen closed drafts instead
    /// of making a blank document; open a blank one only if there are none.
    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
        if isLaunching {
            launchOpenedWithoutFiles = true
            return !(Settings.restoreDraftsAtLaunch && !launchDrafts.isEmpty)
        }
        guard Settings.reopenClosedDraftsFromDock else { return true }
        do {
            let closed = try closedDrafts()
            if !closed.isEmpty {
                reopenDrafts(closed)
                return false
            }
        } catch {
            NSApp.presentError(error)
        }
        return true
    }

    @objc func showSettings(_ sender: Any?) {
        if settingsWindow == nil { settingsWindow = SettingsWindowController() }
        settingsWindow?.present()
    }

    @objc func reopenClosedDraft(_ sender: Any?) {
        do {
            if let id = try closedDrafts().first { try reopenDraft(id) }
        } catch {
            NSApp.presentError(error)
        }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(reopenClosedDraft(_:)) {
            return (try? closedDrafts().isEmpty) == false
        }
        return true
    }

    private func closedDrafts() throws -> [UUID] {
        let open = Set(NSDocumentController.shared.documents.compactMap { ($0 as? Document)?.draftID })
        return try drafts.available().filter { !open.contains($0) }
    }

    private func reopenDrafts(_ ids: [UUID]) {
        for id in ids.reversed() {
            do { try reopenDraft(id) }
            catch { NSApp.presentError(error) }
        }
    }

    private func reopenDraft(_ id: UUID) throws {
        let controller = NSDocumentController.shared
        let anchor = controller.currentDocument?.windowControllers.first?.window
        let text = try drafts.read(id)
        guard let document = try controller.openUntitledDocumentAndDisplay(false) as? Document else {
            throw CocoaError(.fileReadUnknown)
        }
        document.restoreDraft(text, id: id)
        document.makeWindowControllers()
        if let anchor, let window = document.windowControllers.first?.window {
            anchor.addTabbedWindow(window, ordered: .above)
        }
        document.showWindows()
    }
}

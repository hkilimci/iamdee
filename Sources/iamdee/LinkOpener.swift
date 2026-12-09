import AppKit
import IamdeeCore

/// Carries out `LinkPolicy` for a link opened from a document window.
@MainActor
enum LinkOpener {
    static func open(_ url: URL, from window: NSWindow?) {
        switch LinkPolicy.action(for: url) {
        case .openExternally(let url):
            NSWorkspace.shared.open(url)
        case .openInEditor(let url):
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, error in
                if let error { NSApp.presentError(error) }
            }
        case .reveal(let url):
            NSWorkspace.shared.activateFileViewerSelecting([url])
        case .confirm(let url):
            confirm(url, from: window)
        case .ignore:
            NSSound.beep()
        }
    }

    /// Asks before handing `url` to whichever app claims its scheme.
    private static func confirm(_ url: URL, from window: NSWindow?) {
        let alert = NSAlert()
        alert.messageText = "Open this link?"
        alert.informativeText = "It opens in another app:\n\n\(url.absoluteString)"
        alert.addButton(withTitle: "Open")
        alert.addButton(withTitle: "Cancel")
        let open = { (response: NSApplication.ModalResponse) in
            if response == .alertFirstButtonReturn { NSWorkspace.shared.open(url) }
        }
        if let window {
            alert.beginSheetModal(for: window, completionHandler: open)
        } else {
            open(alert.runModal())
        }
    }
}

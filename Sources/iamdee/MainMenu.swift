import AppKit

/// The menu bar, built in code since the app has no nib.
@MainActor
enum MainMenu {
    static func make() -> NSMenu {
        let menu = NSMenu()
        for submenu in [app(), file(), edit(), format(), view(), window(), help()] {
            let item = NSMenuItem()
            item.submenu = submenu
            menu.addItem(item)
        }
        return menu
    }

    private static func app() -> NSMenu {
        let name = ProcessInfo.processInfo.processName
        let menu = NSMenu(title: name)
        menu.addItem(withTitle: "About \(name)", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        let settings = item("Settings…", #selector(AppDelegate.showSettings(_:)), ",")
        settings.target = NSApp.delegate
        menu.addItem(settings)
        menu.addItem(.separator())
        let services = NSMenu(title: "Services")
        menu.addItem(withTitle: "Services", action: nil, keyEquivalent: "").submenu = services
        NSApp.servicesMenu = services
        menu.addItem(.separator())
        menu.addItem(withTitle: "Hide \(name)", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        menu.addItem(item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]))
        menu.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit \(name)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        return menu
    }

    private static func file() -> NSMenu {
        let menu = NSMenu(title: "File")
        menu.addItem(withTitle: "New", action: #selector(NSDocumentController.newDocument(_:)), keyEquivalent: "n")
        menu.addItem(withTitle: "Open…", action: #selector(NSDocumentController.openDocument(_:)), keyEquivalent: "o")
        let recent = NSMenu(title: "Open Recent")
        recent.addItem(withTitle: "Clear Menu", action: #selector(NSDocumentController.clearRecentDocuments(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Open Recent", action: nil, keyEquivalent: "").submenu = recent
        menu.addItem(withTitle: "Reopen Closed Draft", action: #selector(AppDelegate.reopenClosedDraft(_:)), keyEquivalent: "").target = NSApp.delegate
        menu.addItem(.separator())
        menu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        menu.addItem(withTitle: "Save…", action: #selector(NSDocument.save(_:)), keyEquivalent: "s")
        menu.addItem(item("Save As…", #selector(NSDocument.saveAs(_:)), "s", [.command, .shift]))
        menu.addItem(withTitle: "Revert to Saved", action: #selector(NSDocument.revertToSaved(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Lock Document", action: #selector(EditorWindowController.toggleDocumentLock(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        let export = NSMenu(title: "Export")
        export.addItem(withTitle: "PDF…", action: #selector(Document.exportPDF(_:)), keyEquivalent: "")
        export.addItem(withTitle: "HTML…", action: #selector(Document.exportHTML(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Export", action: nil, keyEquivalent: "").submenu = export
        menu.addItem(.separator())
        menu.addItem(item("Page Setup…", #selector(NSDocument.runPageLayout(_:)), "p", [.command, .shift]))
        menu.addItem(withTitle: "Print…", action: #selector(NSDocument.printDocument(_:)), keyEquivalent: "p")
        return menu
    }

    private static func edit() -> NSMenu {
        let menu = NSMenu(title: "Edit")
        menu.addItem(withTitle: "Undo", action: #selector(EditorWindowController.undoEdit(_:)), keyEquivalent: "z")
        menu.addItem(item("Redo", #selector(EditorWindowController.redoEdit(_:)), "z", [.command, .shift]))
        menu.addItem(.separator())
        menu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        menu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        menu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        menu.addItem(item("Paste and Match Style", #selector(NSTextView.pasteAsPlainText(_:)), "v", [.command, .option, .shift]))
        menu.addItem(withTitle: "Delete", action: #selector(NSText.delete(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        menu.addItem(.separator())
        let find = NSMenu(title: "Find")
        find.addItem(withTitle: "Find…", action: #selector(EditorWindowController.showFindBar(_:)), keyEquivalent: "f")
        find.addItem(withTitle: "Find Next", action: #selector(EditorWindowController.findNextMatch(_:)), keyEquivalent: "g")
        find.addItem(item("Find Previous", #selector(EditorWindowController.findPreviousMatch(_:)), "g", [.command, .shift]))
        menu.addItem(withTitle: "Find", action: nil, keyEquivalent: "").submenu = find
        let spelling = NSMenu(title: "Spelling and Grammar")
        spelling.addItem(withTitle: "Show Spelling and Grammar", action: #selector(NSText.showGuessPanel(_:)), keyEquivalent: ":")
        spelling.addItem(withTitle: "Check Document Now", action: #selector(NSText.checkSpelling(_:)), keyEquivalent: ";")
        spelling.addItem(.separator())
        spelling.addItem(withTitle: "Check Spelling While Typing", action: #selector(NSTextView.toggleContinuousSpellChecking(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Spelling and Grammar", action: nil, keyEquivalent: "").submenu = spelling
        return menu
    }

    private static func format() -> NSMenu {
        let menu = NSMenu(title: "Format")
        let sections = [inlineFormattingItems().map(\.item), textStyleItems(), listItems(), blockFormattingItems().map(\.item)]
        for (index, items) in sections.enumerated() {
            if index > 0 { menu.addItem(.separator()) }
            items.forEach(menu.addItem)
        }
        menu.addItem(.separator())
        let table = NSMenu(title: "Table")
        tableItems().forEach(table.addItem)
        let tableItem = NSMenuItem(title: "Table", action: nil, keyEquivalent: "")
        tableItem.submenu = table
        menu.addItem(tableItem)
        return menu
    }

    static func inlineFormattingItems() -> [(item: NSMenuItem, symbol: String)] {
        [
            (command("Bold", "bold", "b"), "bold"),
            (command("Italic", "italic", "i"), "italic"),
            (command("Strikethrough", "strike", "x", [.command, .shift]), "strikethrough"),
            (command("Inline Code", "code", "e"), "chevron.left.forwardslash.chevron.right"),
            (item("Link…", #selector(EditorWindowController.editLink(_:)), "k"), "link"),
        ]
    }

    static func textStyleItems() -> [NSMenuItem] {
        let body = command("Body Text", "paragraph", "0", [.command, .option])
        let headings = (1...6).map { level in
            let heading = command("Heading \(level)", "heading", "\(level)", [.command, .option])
            heading.tag = level
            return heading
        }
        return [body] + headings
    }

    static func listItems() -> [NSMenuItem] {
        [
            command("Bulleted List", "bulletList", "8", [.command, .shift]),
            command("Numbered List", "orderedList", "7", [.command, .shift]),
            command("Indent", "indent", "]"),
            command("Outdent", "outdent", "["),
        ]
    }

    static func blockFormattingItems() -> [(item: NSMenuItem, symbol: String)] {
        [
            (command("Quote", "blockquote", "b", [.command, .shift]), "quote.opening"),
            (command("Code Block", "codeBlock", "c", [.command, .option]), "terminal"),
            (command("Horizontal Rule", "rule", ""), "minus"),
        ]
    }

    static func tableItems() -> [NSMenuItem] {
        [
            command("Insert Table", "table", ""),
            .separator(),
            tableCommand("Add Row Above", "addRowAbove"),
            tableCommand("Add Row Below", "addRowBelow"),
            tableCommand("Delete Row", "deleteRow"),
            .separator(),
            tableCommand("Add Column Left", "addColumnLeft"),
            tableCommand("Add Column Right", "addColumnRight"),
            tableCommand("Delete Column", "deleteColumn"),
        ]
    }

    private static func tableCommand(_ title: String, _ name: String) -> NSMenuItem {
        let item = item(title, #selector(EditorWindowController.editTable(_:)), "")
        item.representedObject = name
        return item
    }

    private static func view() -> NSMenu {
        let menu = NSMenu(title: "View")
        menu.addItem(withTitle: "Show Markdown Source", action: #selector(EditorWindowController.toggleSourceMode(_:)), keyEquivalent: "/")
        menu.addItem(withTitle: "Load Remote Images", action: #selector(EditorWindowController.loadRemoteImages(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Actual Size", action: #selector(EditorWindowController.actualSize(_:)), keyEquivalent: "0")
        menu.addItem(withTitle: "Zoom In", action: #selector(EditorWindowController.zoomIn(_:)), keyEquivalent: "=")
        menu.addItem(withTitle: "Zoom Out", action: #selector(EditorWindowController.zoomOut(_:)), keyEquivalent: "-")
        menu.addItem(.separator())
        return menu
    }

    private static func window() -> NSMenu {
        let menu = NSMenu(title: "Window")
        menu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        menu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        NSApp.windowsMenu = menu
        return menu
    }

    private static func help() -> NSMenu {
        let menu = NSMenu(title: "Help")
        NSApp.helpMenu = menu
        return menu
    }

    private static func item(
        _ title: String,
        _ action: Selector,
        _ key: String,
        _ modifiers: NSEvent.ModifierFlags = .command
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        return item
    }

    private static func command(
        _ title: String,
        _ name: String,
        _ key: String,
        _ modifiers: NSEvent.ModifierFlags = .command
    ) -> NSMenuItem {
        let item = item(title, #selector(EditorWindowController.formatSelection(_:)), key, modifiers)
        item.representedObject = name
        return item
    }
}

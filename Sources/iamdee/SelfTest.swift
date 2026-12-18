import AppKit
import IamdeeCore
import PDFKit
import WebKit

/// `iamdee --selftest FILE`: opens FILE through NSDocumentController like the
/// app does, edits it through the page the way typing would, and checks the
/// document state and what lands on disk at each step. FILE is overwritten.
@MainActor
struct SelfTest {
    let url: URL
    private var failures = 0

    init(url: URL) {
        self.url = url
    }

    mutating func run() async throws -> Bool {
        let original = try Data(contentsOf: url)
        let document = try await NSDocumentController.shared.openDocument(withContentsOf: url, display: false).0 as! Document
        document.makeWindowControllers()
        let editor = document.windowControllers.first as! EditorWindowController
        let page = editor.bridge.webView
        try await until("editor rendered") { try await js(page, "return !!document.querySelector('.ProseMirror h1')") as? Bool == true }

        check(!document.isDocumentEdited, "a freshly opened document is clean")

        try await documentLock(editor, page)

        try await save(document)
        check(try Data(contentsOf: url) == original, "saving an untouched document leaves the bytes alone")

        try await js(page, """
            const text = document.querySelector('.ProseMirror h1').firstChild;
            document.querySelector('.ProseMirror').focus();
            getSelection().setBaseAndExtent(text, 0, text, 0);
            document.execCommand('insertText', false, 'Edited ');
            return true
            """)
        try await until("edit reported") { document.isDocumentEdited }
        check(document.isDocumentEdited, "typing marks the document edited")

        editor.toggleDocumentLock(nil)
        try await until("lock applied before undo") {
            try await js(page, "return !document.querySelector('.ProseMirror').isContentEditable") as? Bool == true
        }
        editor.undoEdit(nil)
        check(try await js(page, """
            iamdee.history('undo');
            return document.querySelector('.ProseMirror h1').textContent.startsWith('Edited ');
            """) as? Bool == true, "locking blocks undo and preserves pending edits")
        editor.toggleDocumentLock(nil)
        editor.undoEdit(nil)
        try await until("undo reported") { !document.isDocumentEdited }
        check(!document.isDocumentEdited, "undoing back to the saved text clears the edited state")

        editor.redoEdit(nil)
        try await until("redo reported") { document.isDocumentEdited }
        try await save(document)
        let saved = try String(contentsOf: url, encoding: .utf8)
        check(saved.contains("# Edited Heading one\n"), "the edit is saved as markdown")
        check(saved.hasPrefix("---\ntitle: Sample\n"), "front matter survives the save")
        check(saved.contains("- [x] done") && saved.contains("| :-: |"), "GFM survives the save")
        check(!document.isDocumentEdited, "saving clears the edited state")

        try await frontmatterUndo(document, editor, page)

        try "# Changed on disk\n".write(to: url, atomically: true, encoding: .utf8)
        try document.revert(toContentsOf: url, ofType: document.fileType!)
        try await until("revert rendered") {
            try await js(page, "return document.querySelector('.ProseMirror h1')?.textContent") as? String == "Changed on disk"
        }
        check(!document.isDocumentEdited, "revert loads the file from disk")

        try await js(page, "document.querySelector('.ProseMirror').focus(); document.execCommand('selectAll'); return true")
        editor.formatSelection(menuItem("bold"))
        try await save(document)
        check(try String(contentsOf: url, encoding: .utf8) == "# **Changed on disk**\n", "menu formatting commands apply")

        try await toolbarFormatting(editor, page)
        try await save(document)
        document.close()

        try await slashFormatting(in: url.deletingLastPathComponent())
        try await outlineNavigation(in: url.deletingLastPathComponent())
        try await tableCellActions(in: url.deletingLastPathComponent())
        try await draftRecovery(in: url.deletingLastPathComponent())
        try await coEditing(in: url.deletingLastPathComponent())
        try await agentProcesses(in: url.deletingLastPathComponent())
        try await fileFormats(in: url.deletingLastPathComponent())
        try await crashRecovery(in: url.deletingLastPathComponent())
        try await links(in: url.deletingLastPathComponent())
        try await remoteImages(in: url.deletingLastPathComponent())
        try await droppingFiles(in: url.deletingLastPathComponent())
        try await export(in: url.deletingLastPathComponent())

        // `open -a iamdee FILE` should work for any text file, not just .md.
        let folder = url.deletingLastPathComponent()
        for name in ["selftest-notes.txt", "selftest-README", "selftest-page.markdown"] {
            let file = folder.appending(path: name)
            try "plain *text*\n".write(to: file, atomically: true, encoding: .utf8)
            let opened = try? await NSDocumentController.shared.openDocument(withContentsOf: file, display: false).0
            check(opened is Document, "opens \(name) (\(opened?.fileType ?? "no type"))")
            opened?.close()
            try? FileManager.default.removeItem(at: file)
        }
        return failures == 0
    }

    private mutating func documentLock(_ editor: EditorWindowController, _ page: WKWebView) async throws {
        let lock = NSMenuItem(title: "", action: #selector(EditorWindowController.toggleDocumentLock(_:)), keyEquivalent: "")
        editor.toggleDocumentLock(lock)
        check(editor.validateMenuItem(lock) && lock.title == "Unlock Document", "the File menu offers to unlock the locked document")
        try await until("both rendered surfaces are locked") {
            try await js(page, """
                return !document.querySelector('.ProseMirror').isContentEditable
                    && !document.querySelector('.frontmatter').isContentEditable;
                """) as? Bool == true
        }
        check(try await js(page, """
            const before = await iamdee.getMarkdown();
            const heading = document.querySelector('.ProseMirror h1');
            getSelection().selectAllChildren(heading);
            document.execCommand('insertText', false, 'Blocked');
            const format = iamdee.run('bold');
            const drop = iamdee.insertImages([{ src: 'photo.png', alt: 'Photo' }]);
            return !format && !drop && getSelection().toString() === heading.textContent
                && await iamdee.getMarkdown() === before;
            """) as? Bool == true, "locked rendered content is selectable and blocks edits and image insertion")
        editor.toggleSourceMode(nil)
        try await until("source opened read only") {
            try await js(page, """
                const source = document.querySelector('textarea.source');
                return !source.hidden && source.readOnly;
                """) as? Bool == true
        }
        check(try await js(page, """
            const source = document.querySelector('textarea.source');
            const before = source.value;
            source.focus();
            source.select();
            document.execCommand('insertText', false, 'Blocked');
            return source.value === before;
            """) as? Bool == true, "locked Markdown source blocks typing")
        editor.toggleSourceMode(nil)
        try await until("rendered view stays locked after remounting") {
            try await js(page, "return document.querySelector('.ProseMirror')?.getAttribute('contenteditable')") as? String == "false"
        }
        editor.toggleDocumentLock(lock)
        try await until("unlock makes both surfaces editable again") {
            try await js(page, """
                return document.querySelector('.ProseMirror').isContentEditable
                    && document.querySelector('.frontmatter').isContentEditable;
                """) as? Bool == true
        }
    }

    private mutating func toolbarFormatting(_ editor: EditorWindowController, _ page: WKWebView) async throws {
        let bar = editor.formattingBar
        let items = bar.controls
        guard let italic = items.first(where: { $0.toolTip == "Italic" }), let action = italic.action,
              let styles = items.first(where: { $0.toolTip == "Text Style" }) as? NSPopUpButton,
              let styleMenu = styles.menu, let heading = styleMenu.item(withTitle: "Heading 2") else {
            check(false, "the formatting toolbar shows inline commands and text styles")
            return
        }

        try await js(page, """
            const text = document.querySelector('.ProseMirror h1 strong').firstChild;
            document.querySelector('.ProseMirror').focus();
            getSelection().setBaseAndExtent(text, 8, text, 10);
            return true;
            """)
        check(NSApp.sendAction(action, to: italic.target, from: italic), "the toolbar dispatches an inline command")
        try await until("the toolbar formats only the selected word") {
            try await js(page, "return document.querySelector('.ProseMirror h1 em')?.textContent") as? String == "on"
        }
        styleMenu.performActionForItem(at: styleMenu.index(of: heading))
        try await until("the toolbar applies the chosen heading level") {
            try await js(page, "return document.querySelector('.ProseMirror h2')?.textContent") as? String == "Changed on disk"
        }

        check(try await js(page, """
            const text = document.querySelector('.ProseMirror h2 strong').firstChild;
            document.querySelector('.ProseMirror').focus();
            getSelection().setBaseAndExtent(text, 0, text, 7);
            return await iamdee.selectedText() === 'Changed';
            """) as? Bool == true, "the rendered editor exposes its selected word for search")

        editor.toggleSourceMode(nil)
        try await until("formatting controls are disabled in Markdown source") { !italic.isEnabled && !styles.isEnabled }
        if let find = items.first(where: { $0.toolTip == "Find" }), let action = find.action,
           let stack = editor.window?.contentView as? NSStackView,
           let findBar = stack.subviews.first(where: { $0 is FindBar }) as? FindBar {
            try await js(page, """
                const source = document.querySelector('textarea.source');
                source.focus();
                const start = source.value.indexOf('disk');
                source.setSelectionRange(start, start + 4);
                return true;
                """)
            stack.layoutSubtreeIfNeeded()
            let editorFrame = page.frame
            check(find.toolTip == "Find" && find.image != nil && find.isEnabled
                    && NSApp.sendAction(action, to: find.target, from: find) && !findBar.isHidden,
                  "the Find toolbar button opens search in source mode")
            try await until("the selected word prefills search") { findBar.query == "disk" }
            stack.layoutSubtreeIfNeeded()
            check(abs(findBar.frame.midX - stack.bounds.midX) < 1 && abs(findBar.frame.midY - stack.bounds.midY) < 1
                    && findBar.frame.width == 460 && page.frame == editorFrame && stack.subviews.last === findBar,
                  "the search panel is a centered floating box without moving the document")
            check(NSApp.sendAction(action, to: find.target, from: find) && findBar.isHidden,
                  "the Find toolbar button closes search when pressed again")
            check(NSApp.sendAction(action, to: find.target, from: find) && !findBar.isHidden,
                  "the Find toolbar button opens search again")
            if let escape = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: editor.window?.windowNumber ?? 0, context: nil,
                characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53
            ) {
                check(editor.handleFindKeyDown(escape) == nil && findBar.isHidden,
                      "Escape closes the search panel")
            } else {
                check(false, "the test can build an Escape key event")
            }
            stack.layoutSubtreeIfNeeded()
            check(findBar.isHidden && page.frame == editorFrame, "closing search preserves the document layout")
        } else {
            check(false, "the formatting toolbar shows a Find button")
        }
        editor.toggleSourceMode(nil)
        try await until("formatting controls are enabled again in the rendered editor") { italic.isEnabled && styles.isEnabled }

        if let find = items.first(where: { $0.toolTip == "Find" }), let textSurface = bar.surfaces.first {
            bar.layoutSubtreeIfNeeded()
            let lockFrame = bar.lockButton.convert(bar.lockButton.bounds, to: textSurface)
            let findFrame = find.convert(find.bounds, to: textSurface)
            check(bar.lockButton.toolTip == "Lock Document" && lockFrame.maxX <= findFrame.minX,
                  "the lock button sits at the left of the toolbar before search")
        }
        if #available(macOS 26, *) {
            check(bar.surfaces.count == 2 && bar.surfaces.allSatisfy { $0 is NSGlassEffectView },
                  "formatting groups use native glass surfaces")
        }
        if let window = editor.window, let content = window.contentView {
            let originalSize = content.frame.size
            window.setContentSize(NSSize(width: window.minSize.width, height: originalSize.height))
            content.layoutSubtreeIfNeeded()
            let surfacesFit = bar.surfaces.allSatisfy { surface in
                let frame = bar.convert(surface.bounds, from: surface)
                return !frame.isEmpty && bar.bounds.insetBy(dx: -1, dy: -1).contains(frame)
            }
            check(surfacesFit, "both glass groups fit in the minimum-width window")
            window.setContentSize(originalSize)
        }
        guard let tables = items.first(where: { $0.toolTip == "Table" }) as? NSPopUpButton,
              let tableMenu = tables.menu,
              let insert = tableMenu.item(withTitle: "Insert Table"),
              let addRow = tableMenu.item(withTitle: "Add Row Below"),
              let deleteColumn = tableMenu.item(withTitle: "Delete Column") else {
            check(false, "the toolbar offers table row and column commands")
            return
        }
        check(!editor.validateMenuItem(addRow), "table commands are disabled outside a table")
        tableMenu.performActionForItem(at: tableMenu.index(of: insert))
        try await until("the toolbar inserts a table") {
            try await js(page, "return !!document.querySelector('.ProseMirror table')") as? Bool == true
        }
        let size = try await js(page, """
            const table = document.querySelector('.ProseMirror table');
            const paragraph = table.querySelector('td p');
            document.querySelector('.ProseMirror').focus();
            getSelection().collapse(paragraph, 0);
            return [table.rows.length, table.rows[0].cells.length];
            """) as? [Int] ?? []
        guard size.count == 2 else {
            check(false, "the inserted table has body cells")
            return
        }
        try await until("the selected cell enables row and column commands") {
            editor.validateMenuItem(addRow) && editor.validateMenuItem(deleteColumn)
        }
        tableMenu.performActionForItem(at: tableMenu.index(of: addRow))
        try await until("the toolbar adds a row beside the selected cell") {
            try await js(page, "return document.querySelector('.ProseMirror table').rows.length") as? Int == size[0] + 1
        }
        tableMenu.performActionForItem(at: tableMenu.index(of: deleteColumn))
        try await until("the toolbar deletes the selected column") {
            try await js(page, "return document.querySelector('.ProseMirror table').rows[0].cells.length") as? Int == size[1] - 1
        }

        try await js(page, """
            const paragraph = document.querySelector('.ProseMirror td p');
            document.querySelector('.ProseMirror').focus();
            getSelection().collapse(paragraph, 0);
            document.execCommand('insertText', false, '/');
            return true;
            """)
        try await until("slash offers insertions for the selected table cell") {
            try await js(page, """
                return [...document.querySelectorAll('.slash-menu:not([hidden]) [role=option]')]
                    .some(option => option.textContent === 'Add Row Below');
                """) as? Bool == true
        }
        try await js(page, "document.execCommand('insertText', false, 'rowbelow'); return true;")
        try await until("typing filters the slash menu") {
            try await js(page, "return document.querySelectorAll('.slash-menu:not([hidden]) [role=option]').length") as? Int == 1
        }
        try await js(page, """
            document.querySelector('.ProseMirror').dispatchEvent(new KeyboardEvent('keydown', {
                key: 'Enter', bubbles: true, cancelable: true,
            }));
            return true;
            """)
        try await until("the slash menu inserts a row and consumes the trigger") {
            try await js(page, """
                const table = document.querySelector('.ProseMirror table');
                return document.querySelector('.slash-menu').hidden && !table.textContent.includes('/rowbelow')
                    ? table.rows.length : 0;
                """) as? Int == size[0] + 2
        }

        check(!items.contains { $0.toolTip == "Insert" }, "the toolbar has no Insert dropdown")
        for (label, selector) in [("Quote", "blockquote"), ("Code Block", "pre > code"), ("Horizontal Rule", "hr")] {
            guard let button = items.first(where: { $0.toolTip == label }), let action = button.action,
                  !(button is NSPopUpButton), button.image?.isValid == true else {
                check(false, "the toolbar shows a standalone \(label) button")
                continue
            }
            try await editor.bridge.loadAndWait("Toolbar text.\n", directory: nil)
            check(NSApp.sendAction(action, to: button.target, from: button), "the \(label) button dispatches its own action")
            try await until("the \(label) button applies its block command") {
                try await js(page, "return !!document.querySelector('.ProseMirror \(selector)')") as? Bool == true
            }
        }
    }

    private mutating func slashFormatting(in folder: URL) async throws {
        let file = folder.appending(path: "slash-menu.md")
        try "".write(to: file, atomically: true, encoding: .utf8)
        let document = try await NSDocumentController.shared.openDocument(withContentsOf: file, display: false).0 as! Document
        document.makeWindowControllers()
        defer { document.close() }
        let editor = document.windowControllers.first as! EditorWindowController
        let page = editor.bridge.webView
        try await until("the empty document is editable") {
            try await js(page, "return !!document.querySelector('.ProseMirror > p')") as? Bool == true
        }
        check(try await js(page, """
            const paragraph = document.querySelector('.ProseMirror > p');
            const hint = getComputedStyle(paragraph, '::before').content;
            return (hint === 'none' || hint === 'normal')
                && getComputedStyle(document.querySelector('#editor .source')).display === 'none'
                && getComputedStyle(document.querySelector('#editor .frontmatter')).display === 'none';
            """) as? Bool == true, "a new document shows one writing area without a placeholder")
        check(try await js(page, """
            return document.querySelector('.document-outline').hidden && getComputedStyle(document.body).paddingLeft === '0px';
            """) as? Bool == true, "a document without headings reserves no space for Contents")
        try await js(page, """
            const editor = document.querySelector('.ProseMirror');
            editor.focus();
            editor.dispatchEvent(new KeyboardEvent('keydown', { key: '/', bubbles: true, cancelable: true }));
            return true;
            """)
        try await until("the slash menu opens in normal text") {
            try await js(page, "return document.querySelector('.slash-menu:not([hidden])')?.textContent.includes('Heading 1')") as? Bool == true
        }
        let positions = try await js(page, """
            const rect = document.querySelector('.slash-menu').getBoundingClientRect();
            const glyph = document.createRange();
            const text = document.querySelector('.ProseMirror > p:last-child').firstChild;
            glyph.setStart(text, 0);
            glyph.setEnd(text, 1);
            const caret = glyph.getBoundingClientRect();
            return [rect.top, rect.bottom, caret.top, caret.bottom];
            """) as? [Double] ?? []
        check(positions.count == 4 && min(abs(positions[0] - positions[3]), abs(positions[2] - positions[1])) <= 12,
              "the slash menu opens next to the typed glyph (\(positions))")
        try await js(page, "document.execCommand('insertText', false, 'heading'); return true;")
        try await until("filtering normal text leaves the three headings") {
            try await js(page, "return document.querySelectorAll('.slash-menu:not([hidden]) [role=option]').length") as? Int == 3
        }
        try await js(page, """
            const editor = document.querySelector('.ProseMirror');
            for (const key of ['ArrowDown', 'Enter']) {
                editor.dispatchEvent(new KeyboardEvent('keydown', {key, bubbles: true, cancelable: true}));
            }
            return true;
            """)
        try await until("arrow keys and Enter apply the selected insert command") {
            try await js(page, "return !!document.querySelector('.ProseMirror > h2')") as? Bool == true
        }
        try await until("the outline shows the new heading") {
            try await js(page, "return document.querySelector('.document-outline [data-heading]')?.textContent") as? String == "Heading 2"
        }
        try await js(page, """
            document.querySelector('.document-outline [data-heading]').click();
            document.execCommand('insertText', false, 'Overview');
            return true;
            """)
        try await until("clicking a heading moves the caret and typing updates the outline") {
            try await js(page, """
                return document.querySelector('.ProseMirror > h2')?.textContent === 'Overview'
                    && document.querySelector('.document-outline [data-heading]')?.textContent === 'Overview';
                """) as? Bool == true
        }
    }

    private mutating func outlineNavigation(in folder: URL) async throws {
        let file = folder.appending(path: "outline.md")
        let before = (1...7).map { "Introduction \($0).\n\n" }.joined()
        let after = (1...36).map { "Details \($0).\n\n" }.joined()
        try ("# Start\n\n" + before + "## Target\n\n" + after).write(to: file, atomically: true, encoding: .utf8)
        let (document, page) = try await openRendered(file)
        defer { document.close() }
        let editor = document.windowControllers.first as! EditorWindowController
        let bar = editor.formattingBar
        let toggle = bar.outlineButton
        try await until("the native sidebar button shows the open panel state") {
            !toggle.isHiddenOrHasHiddenAncestor && toggle.state == .on
        }
        if let window = editor.window, let content = window.contentView, let formatting = bar.surfaces.first {
            let originalSize = content.frame.size
            window.setContentSize(NSSize(width: window.minSize.width, height: originalSize.height))
            content.layoutSubtreeIfNeeded()
            let sidebar = bar.convert(toggle.bounds, from: toggle)
            let rightGroup = bar.convert(formatting.bounds, from: formatting)
            check(toggle.image?.isValid == true && sidebar.minX >= 0 && sidebar.maxX < rightGroup.minX,
                  "the native sidebar icon sits to the left of the formatting groups at minimum width")
            window.setContentSize(originalSize)
        }
        try await until("two outline headings are shown") {
            try await js(page, "return document.querySelectorAll('.document-outline:not([hidden]) [data-heading]').length") as? Int == 2
        }
        check(try await js(page, """
            window.scrollTo(0, 0);
            const target = document.querySelector('.ProseMirror h2').getBoundingClientRect();
            return target.top > 100 && target.bottom < innerHeight;
            """) as? Bool == true, "the target heading is visible below the top before the jump")
        try await js(page, "document.querySelector('.document-outline [data-heading=\"1\"]').click(); return true;")
        try await until("the outline jumps to a heading already in the viewport and marks it current") {
            try await js(page, """
                const target = document.querySelector('.ProseMirror h2');
                return Math.abs(target.getBoundingClientRect().top) <= 2
                    && target.contains(getSelection().anchorNode)
                    && document.querySelector('.document-outline [aria-current="location"]')?.textContent === 'Target';
                """) as? Bool == true
        }
        let action = #selector(EditorWindowController.toggleOutline(_:))
        NSApp.sendAction(action, to: toggle.target, from: toggle)
        try await until("the sidebar button hides Contents and frees the document width") {
            guard toggle.state == .off, !toggle.isHiddenOrHasHiddenAncestor else { return false }
            return try await js(page, """
                return document.querySelector('.document-outline').hidden && getComputedStyle(document.body).paddingLeft === '0px';
                """) as? Bool == true
        }
        NSApp.sendAction(action, to: toggle.target, from: toggle)
        try await until("the sidebar button reopens Contents and keeps the current heading") {
            guard toggle.state == .on else { return false }
            return try await js(page, """
                const panel = document.querySelector('.document-outline');
                return !panel.hidden && !panel.querySelector('.outline-toggle')
                    && panel.querySelector('[aria-current="location"]')?.textContent === 'Target';
                """) as? Bool == true
        }
        try await editor.bridge.loadAndWait("Plain text\n", directory: nil)
        try await until("Contents and its toolbar button disappear without headings") {
            guard toggle.isHiddenOrHasHiddenAncestor else { return false }
            return try await js(page, """
                return document.querySelector('.document-outline').hidden && getComputedStyle(document.body).paddingLeft === '0px';
                """) as? Bool == true
        }
    }

    private mutating func draftRecovery(in folder: URL) async throws {
        let drafts = DraftStore(folder: folder.appending(path: "test-drafts", directoryHint: .isDirectory))
        let controller = NSDocumentController.shared
        let type = "net.daringfireball.markdown"
        let document = try controller.makeUntitledDocument(ofType: type) as! Document
        document.draftStoreOverride = drafts
        document.makeWindowControllers()
        let editor = document.windowControllers.first as! EditorWindowController
        let page = editor.bridge.webView
        let id = document.draftID
        try await until("the untitled draft is ready") {
            try await js(page, "return !!document.querySelector('.ProseMirror > p')") as? Bool == true
        }
        try await js(page, """
            document.querySelector('.ProseMirror').focus();
            document.execCommand('insertText', false, 'Draft note');
            return true;
            """)
        try await until("untitled text is saved in the recovery store") {
            try drafts.read(id) == "Draft note\n"
        }
        try await js(page, "document.execCommand('insertText', false, ' to keep'); return true;")
        let answer = CloseAnswer()
        document.canClose(withDelegate: answer, shouldClose: #selector(CloseAnswer.document(_:shouldClose:contextInfo:)), contextInfo: nil)
        try await until("an untitled document can close without a save dialog") { answer.shouldClose == true }
        let text = try drafts.read(id)
        check(try text == "Draft note to keep\n" && drafts.available() == [id], "closing preserves the latest draft text")
        document.close()

        let reopened = try controller.makeUntitledDocument(ofType: type) as! Document
        reopened.draftStoreOverride = drafts
        reopened.restoreDraft(text, id: id)
        reopened.makeWindowControllers()
        defer { reopened.close() }
        let reopenedEditor = reopened.windowControllers.first as! EditorWindowController
        try await until("the draft reopens as an untitled document") {
            try await reopenedEditor.bridge.markdown() == text && reopened.fileURL == nil
        }

        let destination = folder.appending(path: "saved-draft.md")
        try await withCheckedThrowingContinuation { (completion: CheckedContinuation<Void, Error>) in
            reopened.save(to: destination, ofType: type, for: .saveAsOperation) { error in
                if let error { completion.resume(throwing: error) }
                else { completion.resume() }
            }
        }
        check(try drafts.available().isEmpty && String(contentsOf: destination, encoding: .utf8) == text,
              "saving a recovered draft as a file removes the recovery copy")
    }

    private mutating func tableCellActions(in folder: URL) async throws {
        let file = folder.appending(path: "table-cell-actions.md")
        try "Intro\n\n| Item | Count |\n| - | - |\n| Pen | 2 |\n| Book | 3 |\n".write(to: file, atomically: true, encoding: .utf8)
        let document = try await NSDocumentController.shared.openDocument(withContentsOf: file, display: false).0 as! Document
        document.makeWindowControllers()
        defer { document.close() }
        let page = (document.windowControllers.first as! EditorWindowController).bridge.webView
        try await until("the table cell fixture renders") {
            try await js(page, "return document.querySelector('.ProseMirror table')?.rows.length") as? Int == 3
        }
        let triggerPosition = try await js(page, """
            const editor = document.querySelector('.ProseMirror');
            const intro = editor.querySelector('p');
            editor.focus();
            getSelection().collapse(intro.firstChild, 0);
            const cell = editor.querySelector('table').rows[2].cells[1];
            const anchor = cell.getBoundingClientRect();
            cell.dispatchEvent(new PointerEvent('pointerover', {bubbles: true, pointerType: 'mouse',
                clientX: anchor.right - 1, clientY: anchor.top + anchor.height / 2}));
            const trigger = document.querySelector('.table-cell-trigger');
            const fromRight = trigger.dataset.edge === 'right';
            cell.dispatchEvent(new PointerEvent('pointermove', {bubbles: true, pointerType: 'mouse',
                clientX: anchor.left + anchor.width / 2, clientY: anchor.top + 1}));
            cell.dispatchEvent(new PointerEvent('pointerout', {bubbles: true, relatedTarget: trigger}));
            const button = trigger.getBoundingClientRect();
            const guide = document.querySelector('.table-edge-guide').getBoundingClientRect();
            return fromRight && trigger.dataset.edge === 'top' && !trigger.hidden && intro.contains(getSelection().anchorNode)
                && Math.abs(button.top + button.height / 2 - anchor.top) <= 1
                && Math.abs(guide.top - anchor.top) <= 1 && guide.width > guide.height;
            """) as? Bool == true
        check(triggerPosition, "moving inside a cell switches to a horizontal guide without moving the caret")

        try await js(page, "document.querySelector('.table-cell-trigger').click(); return true;")
        check(try await js(page, """
            const menu = document.querySelector('.table-cell-menu:not([hidden])');
            return menu?.querySelector('button')?.textContent === 'Add Column Left' && !menu.textContent.includes('Row');
            """) as? Bool == true, "the top edge prioritizes column insertion to the left of the cell")
        check(try await hasDestructiveTableAction(on: page), "the column menu ends with a red Delete Table action")
        check(try await js(page, """
            const table = document.querySelector('.ProseMirror table');
            const marker = document.querySelector('.table-target-highlight');
            const header = table.rows[0].cells[1].getBoundingClientRect();
            const last = table.rows[table.rows.length - 1].cells[1].getBoundingClientRect();
            const shown = marker.getBoundingClientRect();
            const menu = document.querySelector('.table-cell-menu:not([hidden])');
            const action = menu.querySelector('[data-action=deleteColumn]');
            const neutral = getComputedStyle(marker).backgroundColor;
            const matches = !marker.hidden && !marker.hasAttribute('data-destructive') && marker.dataset.group === 'column'
                && Math.abs(shown.left - header.left) <= 1 && Math.abs(shown.right - header.right) <= 1
                && Math.abs(shown.top - header.top) <= 1 && Math.abs(shown.bottom - last.bottom) <= 1;
            table.rows[1].cells[0].dispatchEvent(new PointerEvent('pointermove', {bubbles: true, pointerType: 'mouse'}));
            const pinned = Math.abs(marker.getBoundingClientRect().top - header.top) <= 1;
            action.focus({preventScroll: true});
            return matches && pinned && action.textContent === 'Delete Column “Count”'
                && marker.hasAttribute('data-destructive') && getComputedStyle(marker).backgroundColor !== neutral;
            """) as? Bool == true, "the full column shows its header label and previews deletion on keyboard focus")
        try await chooseTableCellAction("addColumnLeft", on: page)
        try await until("the table menu inserts a column relative to the hovered cell") {
            try await js(page, """
                const table = document.querySelector('.ProseMirror table');
                return table.rows.length === 3 && table.rows[0].cells.length === 3
                    && table.rows[2].cells[1].textContent === '' && table.rows[0].cells[2].textContent === 'Count'
                    && document.querySelector('.table-cell-trigger').hidden;
                """) as? Bool == true
        }

        try await openTableCellMenu(on: page, row: 2, column: 0, edge: "bottom")
        check(try await js(page, """
            return document.querySelector('.table-cell-menu:not([hidden]) button')?.textContent === 'Add Column Right';
            """) as? Bool == true, "the bottom edge prioritizes column insertion to the right")
        try await js(page, "document.querySelector('.table-cell-trigger').click(); return true;")

        try await openTableCellMenu(on: page, row: 1, column: 0, edge: "left")
        check(try await js(page, """
            const cell = document.querySelector('.ProseMirror table').rows[1].cells[0].getBoundingClientRect();
            const guide = document.querySelector('.table-edge-guide').getBoundingClientRect();
            const menu = document.querySelector('.table-cell-menu:not([hidden])');
            return Math.abs(guide.left - cell.left) <= 1 && guide.height > guide.width
                && menu?.querySelector('button')?.textContent === 'Add Row Above' && !menu.textContent.includes('Column');
            """) as? Bool == true, "the left edge aligns a vertical guide and offers row actions")
        check(try await hasDestructiveTableAction(on: page), "the row menu ends with a red Delete Table action")
        check(try await js(page, """
            const table = document.querySelector('.ProseMirror table');
            const marker = document.querySelector('.table-target-highlight');
            const row = table.rows[1].getBoundingClientRect(), shown = marker.getBoundingClientRect();
            const menu = document.querySelector('.table-cell-menu:not([hidden])');
            const action = menu.querySelector('[data-action=deleteRow]');
            const neutral = getComputedStyle(marker).backgroundColor;
            const matches = !marker.hidden && !marker.hasAttribute('data-destructive') && marker.dataset.group === 'row'
                && Math.abs(shown.left - row.left) <= 1 && Math.abs(shown.right - row.right) <= 1
                && Math.abs(shown.top - row.top) <= 1 && Math.abs(shown.bottom - row.bottom) <= 1;
            table.rows[2].cells[0].dispatchEvent(new PointerEvent('pointermove', {bubbles: true, pointerType: 'mouse'}));
            const pinned = Math.abs(marker.getBoundingClientRect().top - row.top) <= 1;
            action.dispatchEvent(new PointerEvent('pointerover', {bubbles: true, pointerType: 'mouse'}));
            const turnsRed = marker.hasAttribute('data-destructive') && getComputedStyle(marker).backgroundColor !== neutral;
            menu.dispatchEvent(new PointerEvent('pointerleave'));
            return matches && pinned && action.textContent === 'Delete Row 1' && turnsRed
                && !marker.hasAttribute('data-destructive');
            """) as? Bool == true, "the pinned row shows its data row number and previews deletion on hover")
        try await chooseTableCellAction("addRowAbove", on: page)
        try await until("the table menu inserts a row relative to the hovered cell") {
            try await js(page, """
                const table = document.querySelector('.ProseMirror table');
                return table.rows.length === 4 && table.rows[1].cells[0].textContent === ''
                    && table.rows[2].cells[0].textContent === 'Pen'
                    && document.querySelector('.table-cell-trigger').hidden;
                """) as? Bool == true
        }

        try await openTableCellMenu(on: page, row: 1, column: 0, edge: "right")
        check(try await js(page, """
            return document.querySelector('.table-cell-menu:not([hidden]) button')?.textContent === 'Add Row Below';
            """) as? Bool == true, "the right edge prioritizes row insertion below the cell")
        try await chooseTableCellAction("addRowBelow", on: page)
        try await until("the table menu inserts a row below the hovered cell") {
            try await js(page, """
                const table = document.querySelector('.ProseMirror table');
                return table.rows.length === 5 && table.rows[2].cells[0].textContent === ''
                    && table.rows[3].cells[0].textContent === 'Pen';
                """) as? Bool == true
        }

        try await openTableCellMenu(on: page, row: 2, column: 0, edge: "right")
        try await chooseTableCellAction("deleteRow", on: page)
        try await until("the table menu deletes the targeted row") {
            try await js(page, "return document.querySelector('.ProseMirror table').rows.length") as? Int == 4
        }

        try await openTableCellMenu(on: page, row: 0, column: 1, edge: "right")
        check(try await js(page, """
            const action = document.querySelector('.table-cell-menu:not([hidden]) [data-action=deleteRow]');
            return action?.disabled && action.textContent === 'Delete Header Row';
            """) as? Bool == true, "the cell menu protects the Markdown header row")
        try await js(page, "document.querySelector('.table-cell-trigger').click(); return true;")

        try await openTableCellMenu(on: page, row: 2, column: 2, edge: "top")
        try await chooseTableCellAction("deleteColumn", on: page)
        try await until("the cell menu deletes the column it was opened from") {
            try await js(page, """
                const table = document.querySelector('.ProseMirror table');
                return table.rows[0].cells.length === 2 && table.rows[0].cells[0].textContent === 'Item'
                    && table.rows[2].cells.length === 2;
                """) as? Bool == true
        }

        try await openTableCellMenu(on: page, row: 2, column: 1, edge: "bottom")
        check(try await js(page, """
            return document.querySelector('.table-cell-menu:not([hidden]) [data-action=deleteColumn]')?.textContent === 'Delete Column 2';
            """) as? Bool == true, "a blank column header falls back to its column number")
        try await chooseTableCellAction("deleteColumn", on: page)
        try await until("the cell menu deletes the last data column") {
            try await js(page, """
                const row = document.querySelector('.ProseMirror table').rows[0];
                return row.cells.length === 1 && row.cells[0].textContent === 'Item';
                """) as? Bool == true
        }

        try await openTableCellMenu(on: page, row: 0, column: 0, edge: "bottom")
        check(try await js(page, """
            return document.querySelector('.table-cell-menu:not([hidden]) button')?.textContent === 'Add Column Right';
            """) as? Bool == true, "the bottom edge prioritizes column insertion to the right")
        check(try await js(page, """
            return document.querySelector('.table-cell-menu:not([hidden]) [data-action=deleteColumn]')?.disabled;
            """) as? Bool == true, "the cell menu protects the last column")
        try await chooseTableCellAction("addColumnRight", on: page)
        try await until("the cell menu can add a column beside the last one") {
            try await js(page, "return document.querySelector('.ProseMirror table').rows[0].cells.length") as? Int == 2
        }

        let snapshot = """
            const table = document.querySelector('.ProseMirror table');
            return JSON.stringify([...table.rows].map(row => [...row.cells].map(cell => cell.textContent)));
            """
        let original = try await js(page, snapshot) as? String ?? ""
        try await openTableCellMenu(on: page, row: 1, column: 1, edge: "top")
        try await chooseTableCellAction("deleteTable", on: page)
        try await until("Delete Table removes the table and keeps the surrounding text") {
            try await js(page, """
                return !document.querySelector('.ProseMirror table') && document.querySelector('.ProseMirror p')?.textContent === 'Intro';
                """) as? Bool == true
        }
        (document.windowControllers.first as! EditorWindowController).undoEdit(nil)
        try await until("one Undo restores the exact table before deletion") {
            try await js(page, snapshot) as? String == original
        }
    }

    private func hasDestructiveTableAction(on page: WKWebView) async throws -> Bool {
        try await js(page, """
            const action = document.querySelector('.table-cell-menu:not([hidden])')?.lastElementChild;
            if (action?.textContent !== 'Delete Table' || action.disabled || action.previousElementSibling?.tagName !== 'HR') return false;
            const red = document.createElement('span');
            red.style.color = 'var(--danger)';
            document.body.append(red);
            const matches = getComputedStyle(action).color === getComputedStyle(red).color;
            red.remove();
            return matches;
            """) as? Bool == true
    }

    private func openTableCellMenu(on page: WKWebView, row: Int, column: Int, edge: String) async throws {
        _ = try await page.callAsyncJavaScript("""
            const cell = document.querySelector('.ProseMirror table').rows[row].cells[column];
            const rect = cell.getBoundingClientRect();
            const clientX = edge === 'left' ? rect.left + 1 : edge === 'right' ? rect.right - 1 : rect.left + rect.width / 2;
            const clientY = edge === 'top' ? rect.top + 1 : edge === 'bottom' ? rect.bottom - 1 : rect.top + rect.height / 2;
            cell.dispatchEvent(new PointerEvent('pointermove', {bubbles: true, pointerType: 'mouse', clientX, clientY}));
            document.querySelector('.table-cell-trigger:not([hidden])')?.click();
            return true;
            """, arguments: ["row": row, "column": column, "edge": edge], contentWorld: .page)
    }

    private func chooseTableCellAction(_ action: String, on page: WKWebView) async throws {
        let selected = try await page.callAsyncJavaScript("""
            const item = [...document.querySelectorAll('.table-cell-menu:not([hidden]) button:enabled')]
                .find(button => button.dataset.action === action);
            item?.click();
            return !!item;
            """, arguments: ["action": action], contentWorld: .page) as? Bool
        if selected != true {
            throw CocoaError(.userCancelled, userInfo: [NSLocalizedDescriptionKey: "table cell menu action unavailable: \(action)"])
        }
    }

    /// Autosave, and another program editing the file while it is open.
    private mutating func coEditing(in folder: URL) async throws {
        let scratch = folder.appending(path: "selftest-coedit")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let file = scratch.appending(path: "coedit.md")
        try "# Title\n\nFirst paragraph.\n\nSecond paragraph.\n".write(to: file, atomically: true, encoding: .utf8)
        let document = try await NSDocumentController.shared.openDocument(withContentsOf: file, display: false).0 as! Document
        document.makeWindowControllers()
        let page = (document.windowControllers.first as! EditorWindowController).bridge.webView
        let shown = { try await page.callAsyncJavaScript("return document.querySelector('.ProseMirror').textContent", contentWorld: .page) as? String ?? "" }
        let onDisk = { try String(contentsOf: file, encoding: .utf8) }
        try await until("editor rendered") { try await shown().contains("Second paragraph.") }

        // An agent rewrites the file in place while nothing is unsaved.
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data("# Title\n\nFirst paragraph.\n\nSecond paragraph, by an agent.\n".utf8))
        try handle.close()
        try await until("in-place write shown") { try await shown().contains("by an agent") }
        check(!document.isDocumentEdited, "a change written in place shows up, and the document stays clean")

        // Then replaces it atomically, as most editors and tools do.
        try "# Title\n\nFirst paragraph.\n\nSecond paragraph, by an agent.\n\nThird.\n".write(to: file, atomically: true, encoding: .utf8)
        try await until("atomic write shown") { try await shown().contains("Third.") }
        check(!document.isDocumentEdited, "an atomic replacement shows up too")

        // An agent whose hook reports its edit gets the change highlighted as its own.
        let hook = #"{"session_id": "selftest", "cwd": "\#(scratch.path)", "hook_event_name": "PreToolUse", "tool_input": {"file_path": "coedit.md"}}"#
        try reportEdit(hook, as: "Selftest agent")
        try await until("report received") { AgentEdits.shared.author(ofChangeTo: file)?.name == "Selftest agent" }
        try "# Title\n\nFirst paragraph.\n\nSecond paragraph, by an agent.\n\nThird, reported.\n".write(to: file, atomically: true, encoding: .utf8)
        try await until("reported write shown") { try await shown().contains("reported") }
        // The unreported edit may be attributed to a running agent in this environment.
        let highlights = try await js(page, """
            const authors = new Map([...document.querySelectorAll('.agent-legend:not([hidden]) .agent-row')]
              .map(row => [row.classList[1], row.querySelector('.agent-name').firstChild.textContent]));
            return [...document.querySelectorAll('.agent-change')].map(mark => ({
              text: mark.textContent,
              author: authors.get(mark.classList[1]) ?? "",
            }));
            """) as? [[String: String]] ?? []
        let unreportedAuthor = highlights.first { $0["text"] == ", by an agent" }?["author"] ?? ""
        check(
            highlights.count == 2 && !unreportedAuthor.isEmpty && unreportedAuthor != "Selftest agent" &&
                highlights.contains { $0["text"] == ", reported" && $0["author"] == "Selftest agent" },
            "a reported edit is highlighted and named, apart from unreported ones (\(highlights))"
        )
        try reportEdit(hook.replacingOccurrences(of: "PreToolUse", with: "PostToolUse"), as: "Selftest agent")

        // The user types while the agent edits another paragraph.
        try await type("My ", intoFirst: "h1", page)
        try await until("edit reported") { document.isDocumentEdited }
        try "# Title\n\nFirst paragraph, edited.\n\nSecond paragraph, by an agent.\n\nThird.\n".write(to: file, atomically: true, encoding: .utf8)
        let merged = "# My Title\n\nFirst paragraph, edited.\n\nSecond paragraph, by an agent.\n\nThird.\n"
        try await until("both edits saved") { try onDisk() == merged }
        check(try onDisk() == merged, "unsaved edits and the agent's edit are merged and autosaved")
        try await until("save settled") { !document.isDocumentEdited && document.saveLabel == .saved }
        check(document.saveLabel == .saved, "the window says it saved")
        try await until("label hidden") { document.saveLabel == .none }
        check(document.saveLabel == .none, "and the label goes away")

        // Two saves at once (Cmd-S during an autosave) take turns.
        try await type("Twice ", intoFirst: "h1", page)
        try await until("edit reported") { document.isDocumentEdited }
        async let first: Void = Self.save(document, to: file)
        async let second: Void = Self.save(document, to: file)
        _ = try await (first, second)
        check(try onDisk().hasPrefix("# Twice My Title") && !document.isDocumentEdited, "overlapping saves both succeed")
        (document.windowControllers.first as! EditorWindowController).undoEdit(nil)
        try await until("undo after saves") { try await shown().hasPrefix("My Title") }
        check(try await shown().hasPrefix("My Title"), "and keep undo history")
        try await until("undo saved") { try onDisk().hasPrefix("# My Title") }

        // A save that fails says so, and the next edit tries again.
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: scratch.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scratch.path) }
        try await type("Unsaved ", intoFirst: "h1", page)
        try await until("failure shown") { if case .failed = document.saveLabel { true } else { false } }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scratch.path)
        if case .failed(let reason) = document.saveLabel {
            check(!reason.isEmpty, "a failed save shows \"\(document.saveLabel.text)\" with the reason")
        } else {
            check(false, "a failed save shows Not Saved")
        }
        try await type("Retried ", intoFirst: "h1", page)
        try await until("retry saved") { try onDisk().hasPrefix("# Retried Unsaved My Title") }
        try await until("label cleared") { document.saveLabel == .saved || document.saveLabel == .none }
        check(try onDisk().hasPrefix("# Retried Unsaved My Title"), "the next edit saves again")

        // Closing with an unsaved edit saves it rather than asking.
        try await type("Closing ", intoFirst: "h1", page)
        try await until("edit reported") { document.isDocumentEdited }
        let answer = CloseAnswer()
        document.canClose(withDelegate: answer, shouldClose: #selector(CloseAnswer.document(_:shouldClose:contextInfo:)), contextInfo: nil)
        try await until("close answered") { answer.shouldClose != nil }
        check(answer.shouldClose == true && (try onDisk()).hasPrefix("# Closing Retried"), "closing saves unsaved edits")
        document.close()
    }

    /// Changes nobody reported go to the agent working in the file's folder,
    /// under a name the user can change.
    private mutating func agentProcesses(in folder: URL) async throws {
        let scratch = folder.appending(path: "selftest-agent")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let file = scratch.appending(path: "notes.md")
        try "One.\n\nTwo.\n".write(to: file, atomically: true, encoding: .utf8)

        // A stand-in agent: any process named claude working in the folder.
        // This binary, copied (copies of system ones are killed on launch),
        // waiting for a hook payload on a pipe that stays open.
        let agent = Process()
        try FileManager.default.copyItem(at: Bundle.main.executableURL!, to: scratch.appending(path: "claude"))
        agent.executableURL = scratch.appending(path: "claude")
        agent.arguments = ["--report-edit"]
        agent.currentDirectoryURL = scratch
        let input = Pipe()
        agent.standardInput = input
        try agent.run()
        defer { try? input.fileHandleForWriting.close() }

        let document = try await NSDocumentController.shared.openDocument(withContentsOf: file, display: false).0 as! Document
        document.makeWindowControllers()
        defer { document.close() }
        let page = (document.windowControllers.first as! EditorWindowController).bridge.webView
        let legend = { try await page.callAsyncJavaScript("return [...document.querySelectorAll('.agent-legend:not([hidden]) .agent-name')].map(e => e.firstChild.textContent).join('|')", contentWorld: .page) as? String ?? "" }
        try await until("editor rendered") { try await js(page, "return document.querySelector('.ProseMirror')?.textContent") as? String == "One.Two." }

        try "One, by the agent.\n\nTwo.\n".write(to: file, atomically: true, encoding: .utf8)
        try await until("unreported write shown") { try await legend() != "" }
        let guessed = try await legend()
        check(guessed == "Claude · selftest-agent", "an unreported change goes to the agent working in its folder (\(guessed))")

        guard let id = AgentEdits.shared.author(ofChangeTo: file)?.id else { return check(false, "the agent is found again") }
        AgentEdits.shared.rename(id: id, to: "Note taker")
        try await until("rename shown") { try await legend() == "Note taker" }
        try "One, by the agent.\n\nTwo, renamed.\n".write(to: file, atomically: true, encoding: .utf8)
        let count = { try await page.callAsyncJavaScript("return document.querySelectorAll('.agent-change').length", contentWorld: .page) as? Int ?? 0 }
        try await until("second write shown") { try await count() == 2 }
        let named = try await legend()
        check(named == "Note taker", "a renamed agent keeps its name in open windows and later changes (\(named))")
    }

    /// Files in other encodings and line endings, and files that aren't text.
    private mutating func fileFormats(in folder: URL) async throws {
        let file = folder.appending(path: "selftest-format.md")
        defer { try? FileManager.default.removeItem(at: file) }
        let onDisk = { try Data(contentsOf: file) }
        let windows1252 = { (text: String) in text.data(using: .windowsCP1252)! }
        let utf16 = { (text: String) in Data([0xFF, 0xFE]) + text.data(using: .utf16LittleEndian)! }

        try windows1252("# Café\r\n\r\nThé.\r\n").write(to: file)
        var (document, page) = try await openRendered(file)
        try await Self.save(document, to: file)
        check(try onDisk() == windows1252("# Café\r\n\r\nThé.\r\n"), "an untouched Windows-1252 file keeps its bytes")
        try await type("Le ", intoFirst: "h1", page)
        try await until("edit reported") { document.isDocumentEdited }
        try await Self.save(document, to: file)
        check(try onDisk() == windows1252("# Le Café\r\n\r\nThé.\r\n"), "an edited one stays Windows-1252 with CRLF")
        try await type("😀 ", intoFirst: "h1", page)
        try await until("edit reported") { document.isDocumentEdited }
        try await Self.save(document, to: file)
        check(try onDisk() == Data("# 😀 Le Café\r\n\r\nThé.\r\n".utf8) && document.conversionNotices.count == 1,
              "an edit Windows-1252 can't hold saves as UTF-8, and says so")
        try await type("Again ", intoFirst: "h1", page)
        try await until("edit reported") { document.isDocumentEdited }
        try await Self.save(document, to: file)
        check(try onDisk().starts(with: Data("# Again 😀".utf8)) && document.conversionNotices.count == 1, "and says so once")
        document.close()

        // UTF-16, mostly CRLF with one LF.
        try utf16("# Über\r\n\r\nText.\n").write(to: file)
        (document, page) = try await openRendered(file)
        try await Self.save(document, to: file)
        check(try onDisk() == utf16("# Über\r\n\r\nText.\n"), "an untouched UTF-16 file with mixed line endings keeps its bytes")
        // Another program changes only the line endings. The file presenter
        // misses a change made right after the document's own save, so wait.
        try await Task.sleep(for: .seconds(1))
        try utf16("# Über\n\nText.\n").write(to: file, options: .atomic)
        try await until("line endings picked up") { document.file.data == utf16("# Über\n\nText.\n") }
        check(!document.isDocumentEdited, "a change to line endings alone is picked up, and the document stays clean")
        try await type("New ", intoFirst: "h1", page)
        try await until("edit reported") { document.isDocumentEdited }
        try await Self.save(document, to: file)
        check(try onDisk() == utf16("# New Über\n\nText.\n"), "an edited UTF-16 file stays UTF-16 with its new line endings")
        document.close()

        // `open -a iamdee image.png` refuses rather than showing binary as text.
        let image = folder.appending(path: "selftest-image.png")
        defer { try? FileManager.default.removeItem(at: image) }
        try Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D]).write(to: image)
        do {
            let opened = try await NSDocumentController.shared.openDocument(withContentsOf: image, display: false).0
            opened.close()
            check(false, "a binary file is refused")
        } catch {
            check(error.localizedDescription.hasSuffix(TextFile.ReadError.binary.failureReason!),
                  "a binary file is refused: \(error.localizedDescription)")
        }
    }

    private mutating func export(in folder: URL) async throws {
        let scratch = folder.appending(path: "selftest-export")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let markdown = scratch.appending(path: "export.md")
        let source = """
        # Export test

        A formula: $x^2$.

        ![A local image](local.png)

        ```swift
        let shade = 42
        ```

        ```mermaid
        flowchart LR
          A --> B
        ```

        """ + (1...70).map { "Export row \($0).\n\n" }.joined()
        try source.write(to: markdown, atomically: true, encoding: .utf8)
        try PixelServer.png.write(to: scratch.appending(path: "local.png"))
        let (document, page) = try await openRendered(markdown)
        defer { document.close() }

        check(try await js(page, """
            const token = document.querySelector('.ProseMirror pre[data-language="swift"] .hljs-keyword');
            return token?.textContent === 'let' && getComputedStyle(token).color !== getComputedStyle(token.parentElement).color;
            """) as? Bool == true, "WebKit colors a Swift keyword in the editable code block")
        check(try await js(page, """
            await iamdee.settled();
            const enlarge = document.querySelector('.diagram-actions button');
            enlarge.click();
            const dialog = document.querySelector('.diagram-viewer[open]');
            const shown = !!dialog?.querySelector('.diagram-viewport svg');
            dialog?.querySelector('button:last-child').click();
            return shown && !dialog.open && !document.querySelector('.code-block.mermaid.editing');
            """) as? Bool == true, "enlarging the diagram leaves its source selection alone")
        let png = try await DiagramPNG().render(
            svg: """
                <svg viewBox="0 0 100 50" xmlns="http://www.w3.org/2000/svg">
                    <foreignObject width="100" height="50">
                        <div xmlns="http://www.w3.org/1999/xhtml" style="width:100%; height:100%; background:#ff0000"></div>
                    </foreignObject>
                </svg>
                """,
            size: CGSize(width: 100, height: 50), dark: false, baseURL: nil, allowRemoteImages: false
        )
        let bitmap = NSBitmapImageRep(data: png)
        let pixel = bitmap.flatMap { $0.colorAt(x: $0.pixelsWide / 2, y: $0.pixelsHigh / 2) }?.usingColorSpace(.deviceRGB)
        check(bitmap.map { $0.pixelsWide == $0.pixelsHigh * 2 } == true && pixel.map {
            $0.redComponent > 0.8 && $0.greenComponent < 0.2 && $0.blueComponent < 0.2
        } == true, "diagram PNG preserves aspect ratio and paints HTML labels")
        try await type("Unsaved ", intoFirst: "h1", page)
        let editor = document.windowControllers.first as! EditorWindowController
        let html = try await editor.bridge.exportHTML()
        check(html.contains("Unsaved Export test") && html.contains("<math") && html.contains("<svg"),
              "HTML export renders current edits, LaTeX and Mermaid")
        check(html.contains("data:image/png;base64,"), "HTML export embeds local image bytes")
        check(html.contains("<span class=\"hljs-keyword\">let</span>") && html.contains("--syntax-keyword:"),
              "HTML export includes code token colors")

        let previewResources = Bundle.main.builtInPlugInsURL!
            .appending(path: "IamdeeQuickLook.appex/Contents/Resources", directoryHint: .isDirectory)
        let preview = try await QuickLookMarkdownRenderer.render(source, resources: previewResources)
        check(preview.contains("<main id=\"editor\" class=\"markdown-body\">")
                && preview.contains("data-language=\"swift\"") && preview.contains("hljs-keyword")
                && preview.contains("<math"), "Quick Look uses the editor layout and syntax colors")
        check(preview.contains("<figure class=\"diagram\"><svg") && !preview.contains("<code class=\"language-mermaid\">"),
              "Quick Look renders Mermaid using the packaged WebKit renderer")

        let destination = scratch.appending(path: "export.pdf")
        try await MarkdownPDF().write(html, to: destination, printInfo: document.printInfo)
        let pdf = PDFDocument(url: destination)
        check((pdf?.pageCount ?? 0) > 1 && pdf?.string?.contains("Export row 70") == true,
              "PDF export paginates the document through its last paragraph")
    }

    /// Opens `file` with a window and waits for its heading to render.
    private func openRendered(_ file: URL) async throws -> (Document, WKWebView) {
        let document = try await NSDocumentController.shared.openDocument(withContentsOf: file, display: false).0 as! Document
        document.makeWindowControllers()
        let page = (document.windowControllers.first as! EditorWindowController).bridge.webView
        try await until("editor rendered") { try await js(page, "return !!document.querySelector('.ProseMirror h1')") as? Bool == true }
        return (document, page)
    }

    /// The page's web content process dies, after a save and with unsaved edits.
    private mutating func crashRecovery(in folder: URL) async throws {
        let scratch = folder.appending(path: "selftest-crash")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let file = scratch.appending(path: "crash.md")
        try "# Title\n\nBody.\n".write(to: file, atomically: true, encoding: .utf8)
        let document = try await NSDocumentController.shared.openDocument(withContentsOf: file, display: false).0 as! Document
        document.makeWindowControllers()
        let editor = document.windowControllers.first as! EditorWindowController
        let page = editor.bridge.webView
        let shown = { try await page.callAsyncJavaScript("return document.querySelector('.ProseMirror h1').textContent", contentWorld: .page) as? String ?? "" }
        let onDisk = { try String(contentsOf: file, encoding: .utf8) }
        try await until("editor rendered") { try await shown() == "Title" }

        // A crash after a save comes back with what was saved, clean.
        try await type("A ", intoFirst: "h1", page)
        try await until("edit autosaved") { try onDisk() == "# A Title\n\nBody.\n" && !document.isDocumentEdited }
        try await crash(page)
        try await until("page reloaded") { try await !shown().isEmpty }
        check(try await shown() == "A Title" && !document.isDocumentEdited, "after a crash the page shows the saved text, clean")
        check(editor.window?.attachedSheet == nil, "with nothing lost, nothing to report")
        try await type("B ", intoFirst: "h1", page)
        try await until("edit after crash saved") { try onDisk().hasPrefix("# B ") && !document.isDocumentEdited }
        check(try onDisk() == "# B A Title\n\nBody.\n", "the next save keeps what was saved before the crash")

        // A crash with unsaved edits says they were lost.
        try await type("Lost ", intoFirst: "h1", page)
        try await until("edit reported") { document.isDocumentEdited }
        try await crash(page)
        try await until("page reloaded") { try await !shown().isEmpty }
        check(try await shown() == "B A Title", "a crash with unsaved edits reloads the file")
        check(try !document.isDocumentEdited && onDisk() == "# B A Title\n\nBody.\n", "and leaves the file alone")
        if let sheet = editor.window?.attachedSheet {
            check(true, "and a sheet says the unsaved edits were lost")
            editor.window?.endSheet(sheet)
        } else {
            check(false, "and a sheet says the unsaved edits were lost")
        }

        // A save while the page reloads waits for it, and writes the file's text.
        try await crash(page)
        try await Self.save(document, to: file)
        check(try onDisk() == "# B A Title\n\nBody.\n", "a save during the reload writes the document, not stale text")
        document.close()
    }

    /// Kills the page's web content process, as a crash would.
    private func crash(_ page: WKWebView) async throws {
        guard let pid = (page.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value, pid > 0 else {
            throw CocoaError(.featureUnsupported, userInfo: [NSLocalizedDescriptionKey: "no web content process to kill"])
        }
        kill(pid, SIGKILL)
        try await until("page gone") { (page.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value != pid }
    }

    /// Every way a link leaves the page reaches `LinkPolicy` as the file or
    /// URL it names, so nothing it points at gets launched.
    private mutating func links(in folder: URL) async throws {
        let scratch = folder.appending(path: "selftest-links")
        let app = scratch.appending(path: "tools/Tool.app/Contents/MacOS")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let file = scratch.appending(path: "links.md")
        try """
            # Links

            [app](tools/Tool.app) [doc](other%20notes.md) [loc](x.fileloc) [web](https://example.com) [tel](tel:+15551234)

            """.write(to: file, atomically: true, encoding: .utf8)
        let document = try await NSDocumentController.shared.openDocument(withContentsOf: file, display: false).0 as! Document
        document.makeWindowControllers()
        let editor = document.windowControllers.first as! EditorWindowController
        let page = editor.bridge.webView
        var opened: [URL] = []
        editor.bridge.onOpenLink = { opened.append($0) }
        try await until("links rendered") { try await js(page, "return document.querySelectorAll('.ProseMirror a').length") as? Int == 5 }

        let clickAll = """
            for (const a of document.querySelectorAll('.ProseMirror a'))
              a.dispatchEvent(new MouseEvent('click', { bubbles: true, metaKey: true }));
            return true
            """
        try await js(page, clickAll)
        try await until("links opened") { opened.count == 5 }
        let root = scratch.resolvingSymlinksInPath().path
        check(opened.map(Self.decision) == [
            "reveal \(root)/tools/Tool.app",
            "edit \(root)/other notes.md",
            "reveal \(root)/x.fileloc",
            "open https://example.com/",
            "ask tel:+15551234",
        ], "cmd-clicked links reveal apps and other files, and ask about other schemes (\(opened))")

        // Links WebKit tries to follow itself go through the same policy.
        for (target, expected) in [
            ("iamdee://file/Applications/Calculator.app", "reveal /Applications/Calculator.app"),
            ("x-custom://do?thing=1", "ask x-custom://do?thing=1"),
        ] {
            opened = []
            try await js(page, "location.href = \(String(reflecting: target)); return true")
            try await until("navigation to \(target) caught") { !opened.isEmpty }
            check(opened.map(Self.decision) == [expected], "following \(target) is caught (\(opened))")
        }
        document.close()

        // An untitled document has no folder, so relative links lead nowhere.
        let untitled = EditorWindowController()
        opened = []
        untitled.bridge.onOpenLink = { opened.append($0) }
        try await untitled.bridge.loadAndWait("[app](tools/Tool.app)\n", directory: nil)
        try await js(untitled.bridge.webView, clickAll)
        try await until("untitled link opened") { !opened.isEmpty }
        check(opened.map(Self.decision) == ["ignore"], "relative links in an untitled document do nothing (\(opened))")
    }

    /// `LinkPolicy`'s action for `url`, with file paths resolved for comparison.
    private static func decision(_ url: URL) -> String {
        let path = { (url: URL) in url.resolvingSymlinksInPath().path }
        switch LinkPolicy.action(for: url) {
        case .openExternally(let url): return "open \(url.absoluteString)"
        case .openInEditor(let url): return "edit \(path(url))"
        case .reveal(let url): return "reveal \(path(url))"
        case .confirm(let url): return "ask \(url.absoluteString)"
        case .ignore: return "ignore"
        }
    }

    /// Nothing loads from the network until the window allows remote images,
    /// and allowing them loads them in place, keeping edits and undo.
    private mutating func remoteImages(in folder: URL) async throws {
        let server = try await PixelServer()
        defer { server.stop() }
        let scratch = folder.appending(path: "selftest-remote")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        try PixelServer.png.write(to: scratch.appending(path: "local.png"))
        let file = scratch.appending(path: "remote.md")
        try """
            # Remote

            ![pixel](\(server.url("image.png"))) and ![local](local.png)

            ```mermaid
            flowchart TD
              A@{ img: "\(server.url("diagram.png"))", label: "A", pos: "t", h: 40, constraint: "on" }
            ```

            """.write(to: file, atomically: true, encoding: .utf8)
        let document = try await NSDocumentController.shared.openDocument(withContentsOf: file, display: false).0 as! Document
        document.makeWindowControllers()
        let editor = document.windowControllers.first as! EditorWindowController
        let page = editor.bridge.webView
        let run = { (body: String) in try await page.callAsyncJavaScript(body, contentWorld: .page) }
        let loaded = { (selector: String) in
            try await run("return document.querySelector(\(String(reflecting: selector)))?.naturalWidth ?? 0") as? Int ?? 0 > 0
        }
        // An image the page asks for itself, bypassing its own placeholder.
        let probe = { (path: String) in
            try await run("""
                const image = new Image();
                image.src = \(String(reflecting: server.url(path)));
                return await new Promise((done) => { image.onload = () => done(true); image.onerror = () => done(false) })
                """) as? Bool ?? false
        }
        try await until("local image shown") { try await loaded(".image img") }
        // Mermaid waits for an image shape's image, so the diagram can't
        // render until remote images are allowed.
        try await until("diagram tried") { try await run("await iamdee.settled(); return document.querySelector('.diagram').childElementCount") as? Int ?? 0 > 0 }
        let probed = try await probe("probe.png")
        try await Task.sleep(for: .milliseconds(300))
        check(server.requests.isEmpty && !probed, "a document with remote images loads nothing from the network")
        check(
            try await js(page, "return document.querySelector('.remote-image')?.textContent") as? String == "pixel",
            "a blocked image shows its alt text"
        )

        try await type("Kept ", intoFirst: "h1", page)
        try await until("edit reported") { document.isDocumentEdited }
        let item = NSMenuItem(title: "", action: #selector(EditorWindowController.loadRemoteImages(_:)), keyEquivalent: "")
        check(editor.validateMenuItem(item), "Load Remote Images is offered")
        editor.loadRemoteImages(item)
        try await until("remote image shown") { try await loaded(".image img[src^='http']") }
        try await until("diagram rendered") { try await run("return !!document.querySelector('.diagram svg image')") as? Bool == true }
        check(server.requests.contains("/image.png") && server.requests.contains("/diagram.png"), "Load Remote Images fetches them")
        check(try await probe("probe.png"), "and lets the page load others")
        check(!editor.validateMenuItem(item), "and is then done for the window")
        let heading = { try await run("return document.querySelector('.ProseMirror h1').textContent") as? String }
        check(try await heading() == "Kept Remote" && document.isDocumentEdited, "loading them keeps unsaved edits")
        editor.undoEdit(nil)
        try await until("undo reported") { !document.isDocumentEdited }
        check(try await heading() == "Remote", "and undo history")
        document.close()
    }

    /// Undo in the front matter box takes back its edit, not the body's.
    private mutating func frontmatterUndo(_ document: Document, _ editor: EditorWindowController, _ page: WKWebView) async throws {
        let frontmatter = { try await page.callAsyncJavaScript("return document.querySelector('pre.frontmatter').textContent", contentWorld: .page) as? String ?? "" }
        let before = try await frontmatter()
        try await js(page, """
            const box = document.querySelector('pre.frontmatter');
            box.focus();
            getSelection().setBaseAndExtent(box.firstChild, 4, box.firstChild, 4);
            document.execCommand('insertText', false, 'my ');
            return true
            """)
        try await until("front matter edit reported") { document.isDocumentEdited }
        check(try await frontmatter() == before.replacingOccurrences(of: "---\ntitle", with: "---\nmy title"), "typing in the front matter marks the document edited")
        editor.undoEdit(nil)
        try await until("front matter undo reported") { !document.isDocumentEdited }
        check(try await frontmatter() == before, "Undo with the front matter focused takes back its edit")
        try await js(page, "document.querySelector('.ProseMirror').focus(); return true")
    }

    /// Image files dropped on a document are linked where they land; text
    /// files open in a window of their own.
    private mutating func droppingFiles(in folder: URL) async throws {
        let scratch = folder.appending(path: "selftest-drop")
        try FileManager.default.createDirectory(at: scratch.appending(path: "images"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let file = scratch.appending(path: "drop.md")
        try "# Title\n\nFirst.\n\nSecond.\n".write(to: file, atomically: true, encoding: .utf8)
        let image = scratch.appending(path: "images/my pic.png")
        let pixels = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        try pixels.representation(using: .png, properties: [:])!.write(to: image)
        let note = scratch.appending(path: "note.md")
        try "# Note\n".write(to: note, atomically: true, encoding: .utf8)

        let document = try await NSDocumentController.shared.openDocument(withContentsOf: file, display: false).0 as! Document
        document.makeWindowControllers()
        let bridge = (document.windowControllers.first as! EditorWindowController).bridge
        let page = bridge.webView
        let loaded = { try await page.callAsyncJavaScript("const img = document.querySelector('.ProseMirror img[src]'); return !!img && img.complete && img.naturalWidth > 0", contentWorld: .page) as? Bool == true }
        try await until("editor rendered") { try await js(page, "return document.querySelectorAll('.ProseMirror p').length") as? Int == 2 }

        // The drag passes over the start of the second paragraph, then drops there.
        try await js(page, """
            const r = document.querySelectorAll('.ProseMirror p')[1].getBoundingClientRect();
            window.dispatchEvent(new MouseEvent('dragover', { clientX: r.left + 1, clientY: r.top + r.height / 2 }));
            return true
            """)
        bridge.drop([image, note])
        try await until("image shown") { try await loaded() }
        check(try await loaded(), "a dropped image shows in the document")
        try await Self.save(document, to: file)
        let saved = try String(contentsOf: file, encoding: .utf8)
        check(saved == "# Title\n\nFirst.\n\n![my pic](images/my%20pic.png)Second.\n", "and is saved as a relative link where it was dropped")
        try await until("note opened") { NSDocumentController.shared.documents.contains { $0.fileURL?.lastPathComponent == "note.md" } }
        let opened = NSDocumentController.shared.documents.first { $0.fileURL?.lastPathComponent == "note.md" }
        check(opened is Document, "a dropped markdown file opens in iamdee")
        opened?.close()
        document.close()

        // A drop on a code block goes next to it rather than splitting it.
        let code = scratch.appending(path: "code.md")
        try "# T\n\n```js\nconst a = 1;\nconst b = 2;\n```\n\nAfter.\n".write(to: code, atomically: true, encoding: .utf8)
        let codeDocument = try await NSDocumentController.shared.openDocument(withContentsOf: code, display: false).0 as! Document
        codeDocument.makeWindowControllers()
        let codeEditor = codeDocument.windowControllers.first as! EditorWindowController
        try await until("code rendered") { try await js(codeEditor.bridge.webView, "return !!document.querySelector('.ProseMirror pre')") as? Bool == true }
        try await js(codeEditor.bridge.webView, """
            const r = document.querySelector('.ProseMirror pre').getBoundingClientRect();
            window.dispatchEvent(new MouseEvent('dragover', { clientX: r.left + 30, clientY: r.top + r.height / 2 }));
            return true
            """)
        codeEditor.bridge.drop([image])
        try await until("image beside code") { try await codeEditor.bridge.markdown().contains("![my pic]") }
        let beside = try await codeEditor.bridge.markdown()
        check(beside == "# T\n\n```js\nconst a = 1;\nconst b = 2;\n```\n\n![my pic](images/my%20pic.png)\n\nAfter.\n", "an image dropped on a code block goes after it, leaving the code whole")

        // In the source view it goes in at the drop, and undo takes it out.
        let source = codeEditor.bridge.webView
        _ = await codeEditor.bridge.toggleSource()
        try await js(source, """
            const ta = document.querySelector('textarea');
            ta.focus();
            ta.setSelectionRange(ta.value.length, ta.value.length);
            document.execCommand('insertText', false, 'More.');
            const r = ta.getBoundingClientRect();
            window.dispatchEvent(new MouseEvent('dragover', { clientX: r.left + 1, clientY: r.top + 5 }));
            return true
            """)
        let value = { try await source.callAsyncJavaScript("return document.querySelector('textarea').value", contentWorld: .page) as? String ?? "" }
        // AppKit groups undo by event, and the harness sends none: without a
        // pause the typing and the drop would undo as one.
        try await Task.sleep(for: .milliseconds(100))
        codeEditor.bridge.drop([image])
        try await until("image in source") { try await value().hasPrefix("![my pic]") }
        check(try await value().hasPrefix("![my pic](images/my%20pic.png)# T"), "an image dropped in the source view goes where it was dropped")
        codeEditor.undoEdit(nil)
        try await until("source undo") { try await !value().hasPrefix("![my pic]") }
        check(try await !value().hasPrefix("![my pic]"), "undo takes the dropped image out of the source view")
        check(try await value().hasSuffix("More."), "undoing the dropped image keeps the earlier typing")
        codeEditor.undoEdit(nil)
        try await until("source undo typing") { try await !value().contains("More.") }
        check(try await !value().contains("More."), "and then the typing before it")
        codeDocument.close()

        let untitled = try NSDocumentController.shared.makeUntitledDocument(ofType: document.fileType!) as! Document
        untitled.makeWindowControllers()
        let blank = (untitled.windowControllers.first as! EditorWindowController).bridge
        try await until("untitled rendered") { try await js(blank.webView, "return !!document.querySelector('.ProseMirror')") as? Bool == true }
        blank.drop([image])
        try await until("image shown untitled") { try await blank.webView.callAsyncJavaScript("const img = document.querySelector('.ProseMirror img[src]'); return !!img && img.complete && img.naturalWidth > 0", contentWorld: .page) as? Bool == true }
        let markdown = try await blank.markdown()
        let absolute = image.standardizedFileURL.path(percentEncoded: false).replacingOccurrences(of: " ", with: "%20")
        check(markdown.contains("![my pic](\(absolute))"), "an untitled document links an absolute path, and shows the image")
        untitled.close()
    }

    private func type(_ text: String, intoFirst selector: String, _ page: WKWebView) async throws {
        try await js(page, """
            const node = document.querySelector('.ProseMirror \(selector)').firstChild;
            document.querySelector('.ProseMirror').focus();
            getSelection().setBaseAndExtent(node, 0, node, 0);
            document.execCommand('insertText', false, \(String(reflecting: text)));
            return true
            """)
    }

    /// Runs `iamdee --report-edit` the way an agent's tool hook does.
    private func reportEdit(_ payload: String, as name: String) throws {
        let process = Process()
        process.executableURL = Bundle.main.executableURL
        process.arguments = ["--report-edit"]
        process.environment = ["IAMDEE_AGENT_NAME": name]
        let input = Pipe()
        process.standardInput = input
        try process.run()
        try input.fileHandleForWriting.write(contentsOf: Data(payload.utf8))
        try input.fileHandleForWriting.close()
        process.waitUntilExit()
    }

    private func menuItem(_ command: String) -> NSMenuItem {
        let item = NSMenuItem()
        item.representedObject = command
        return item
    }

    private func save(_ document: Document) async throws {
        try await Self.save(document, to: url)
    }

    private static func save(_ document: Document, to target: URL) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            document.save(to: target, ofType: document.fileType!, for: .saveOperation) { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }

    private mutating func check(_ condition: Bool, _ label: String) {
        print("\(condition ? "ok  " : "FAIL") \(label)")
        if !condition { failures += 1 }
    }

    @discardableResult
    private func js(_ page: WKWebView, _ body: String) async throws -> Any? {
        try await page.callAsyncJavaScript(body, contentWorld: .page)
    }

    private func until(_ what: String, _ condition: () async throws -> Bool) async throws {
        for _ in 0..<100 {
            if (try? await condition()) == true { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw CocoaError(.userCancelled, userInfo: [NSLocalizedDescriptionKey: "timed out waiting for \(what)"])
    }
}

/// Receives NSDocument's `canClose` answer.
private final class CloseAnswer: NSObject {
    var shouldClose: Bool?

    @objc func document(_ document: NSDocument, shouldClose: Bool, contextInfo: UnsafeMutableRawPointer?) {
        self.shouldClose = shouldClose
    }
}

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

        document.close()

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

        ```mermaid
        flowchart LR
          A --> B
        ```

        """ + (1...70).map { "Export row \($0).\n\n" }.joined()
        try source.write(to: markdown, atomically: true, encoding: .utf8)
        try PixelServer.png.write(to: scratch.appending(path: "local.png"))
        let (document, page) = try await openRendered(markdown)
        defer { document.close() }

        try await type("Unsaved ", intoFirst: "h1", page)
        let editor = document.windowControllers.first as! EditorWindowController
        let html = try await editor.bridge.exportHTML()
        check(html.contains("Unsaved Export test") && html.contains("<math") && html.contains("<svg"),
              "HTML export renders current edits, LaTeX and Mermaid")
        check(html.contains("data:image/png;base64,"), "HTML export embeds local image bytes")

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
        check(try await value().hasSuffix("More."), "undo takes the dropped image out of the source view")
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

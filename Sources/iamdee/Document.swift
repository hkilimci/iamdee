import AppKit
import IamdeeCore
import UniformTypeIdentifiers
import WebKit

/// A markdown file. NSDocument provides opening, Save As, revert, the edited
/// dot and the filename prompt when saving an untitled document; the editor page
/// provides the markdown to write.
///
/// Documents with a file save themselves shortly after each change, and pick
/// up changes other programs make to the file, merging them with any unsaved
/// edits. `Persistence` decides when; this class carries its decisions out.
///
/// The Objective-C name matches `NSDocumentClass` in Info.plist.
@objc(Document)
final class Document: NSDocument {
    /// The file's contents as last read from or written to disk.
    private(set) var file = TextFile()
    var text: String { file.text }
    /// What the user has been told about saves that changed the file's encoding.
    private(set) var conversionNotices: [String] = []

    private var persistence = Persistence()
    private var wakeTimer: Timer?
    private(set) var draftID = UUID()
    private var draftTask: Task<Void, Never>?
    private var hasStoredDraft = false
    var draftStoreOverride: DraftStore?
    private var draftStore: DraftStore? {
        draftStoreOverride ?? (NSApp.activationPolicy() == .prohibited ? nil : .standard)
    }
    /// The status the window shows, updated with every decision.
    private(set) var saveLabel: SaveLabel = .none {
        didSet { if saveLabel != oldValue { editor?.showSaveLabel(saveLabel) } }
    }

    private var editor: EditorWindowController? {
        windowControllers.first as? EditorWindowController
    }

    override init() {
        super.init()
        hasUndoManager = false  // the editor page keeps its own history
    }

    // Saving is handled here (autosave after edits, Cmd-S, saving on close),
    // so NSDocument's own autosave-in-place stays off.
    override class var autosavesInPlace: Bool { false }

    override func makeWindowControllers() {
        addWindowController(EditorWindowController())
    }

    override var fileURL: URL? {
        didSet {
            let directory = fileURL?.deletingLastPathComponent()
            let autosaves = fileURL != nil
            onMain {
                $0.editor?.bridge.setDirectory(directory)
                $0.send(.autosaves(autosaves))
            }
        }
    }

    // MARK: Reading and writing

    override func read(from data: Data, ofType typeName: String) throws {
        let file = try TextFile(data: data)
        self.file = file
        // On revert the window already exists and needs the new contents.
        let directory = fileURL?.deletingLastPathComponent()
        onMain { $0.editor?.bridge.load(file.text, directory: directory) }
    }

    override func data(ofType typeName: String) throws -> Data {
        file.data
    }

    /// Hide Finder tags in the save panel: NSDocument applies them through the
    /// metadata service when saving, which can stall the save indefinitely.
    override func prepareSavePanel(_ savePanel: NSSavePanel) -> Bool {
        savePanel.showsTagField = false
        return super.prepareSavePanel(savePanel)
    }

    /// Every save (autosave, Save, Save As, Save To, saving on close) comes
    /// through here. Merge in anything newer on disk, pull the markdown out of
    /// the page, then let NSDocument write it through `data(ofType:)`. If the
    /// file changes in between, the write refuses, and the save starts over.
    override func save(
        to url: URL,
        ofType typeName: String,
        for saveOperation: NSDocument.SaveOperationType,
        completionHandler: @escaping ((any Error)?) -> Void
    ) {
        guard let editor else {
            super.save(to: url, ofType: typeName, for: saveOperation, completionHandler: completionHandler)
            return
        }
        let tracked = saveOperation != .saveToOperation
        if tracked { send(.saveStarted) }
        Task { @MainActor in
            let error = await serially { [self] in
                var error: (any Error)?
                for _ in 1...3 {
                    error = await saveOnce(editor, to: url, ofType: typeName, for: saveOperation, markSaved: tracked)
                    if !(error is ChangedOnDisk) { break }
                }
                return error
            }
            if tracked { send(.saveFinished(error: error?.localizedDescription)) }
            completionHandler(error)
        }
    }

    private func saveOnce(
        _ editor: EditorWindowController,
        to url: URL,
        ofType typeName: String,
        for saveOperation: NSDocument.SaveOperationType,
        markSaved: Bool
    ) async -> (any Error)? {
        let inPlace = url == fileURL
        let markdown: String
        do {
            if inPlace { try await mergeFromDisk() }
            markdown = try await editor.bridge.markdown()
        } catch {
            return error
        }
        let previous = file
        file = previous.replacingText(markdown)
        expectedOnDisk = inPlace ? previous : nil
        let error = await withCheckedContinuation { continuation in
            super.save(to: url, ofType: typeName, for: saveOperation) { continuation.resume(returning: $0) }
        }
        expectedOnDisk = nil
        if error != nil {
            file = previous
        } else {
            if markSaved { editor.bridge.markSaved(markdown) }
            if markSaved, fileURL != nil, hasStoredDraft, let draftStore {
                do {
                    try draftStore.remove(draftID)
                    hasStoredDraft = false
                } catch { NSLog("iamdee: could not remove a saved draft: %@", error.localizedDescription) }
            }
            if let notice = file.conversionNotice(from: previous) {
                conversionNotices.append(notice)
                editor.showNotice(notice)
            }
        }
        return error
    }

    /// Saves and disk checks run one at a time, in order: each reads or
    /// writes the file and the page's baseline, and must find them settled.
    private var fileWork: Task<Void, Never>?

    private func serially<T>(_ operation: @escaping @MainActor () async -> T) async -> T {
        let previous = fileWork
        let task = Task { @MainActor in
            await previous?.value
            return await operation()
        }
        fileWork = Task { _ = await task.value }
        return await task.value
    }

    /// What the file held when the save in progress took its markdown.
    private var expectedOnDisk: TextFile?

    private struct ChangedOnDisk: LocalizedError {
        var errorDescription: String? { "The file kept changing on disk while saving." }
    }

    /// Runs inside NSDocument's coordinated write, just before the file is
    /// replaced: the last moment to notice that someone else wrote to it.
    override func write(to url: URL, ofType typeName: String, for saveOperation: NSDocument.SaveOperationType, originalContentsURL: URL?) throws {
        if let expected = expectedOnDisk, let originalContentsURL,
           let data = try? Data(contentsOf: originalContentsURL), data != expected.data {
            throw ChangedOnDisk()
        }
        try super.write(to: url, ofType: typeName, for: saveOperation, originalContentsURL: originalContentsURL)
    }

    /// Cmd-S saves in place without NSDocument's checks for changes on disk:
    /// those are merged instead.
    override func save(_ sender: Any?) {
        guard let fileURL, let fileType else { return super.save(sender) }
        save(to: fileURL, ofType: fileType, for: .saveOperation) { [weak self] error in
            guard let error, let self else { return }
            if let window = windowForSheet {
                presentError(error, modalFor: window, delegate: nil, didPresent: nil, contextInfo: nil)
            } else {
                presentError(error)
            }
        }
    }

    /// Closing (or quitting) saves unsaved edits instead of asking about them.
    override func canClose(withDelegate delegate: Any, shouldClose selector: Selector?, contextInfo: UnsafeMutableRawPointer?) {
        if fileURL == nil, draftStore != nil, editor != nil {
            draftTask?.cancel()
            draftTask = nil
            Task { @MainActor in
                do {
                    try await saveDraft()
                    Self.answer(delegate, selector, self, shouldClose: true, contextInfo)
                } catch {
                    askToClose(withDelegate: delegate, shouldClose: selector, contextInfo: contextInfo)
                }
            }
            return
        }
        guard let fileURL, let fileType, isDocumentEdited else {
            return super.canClose(withDelegate: delegate, shouldClose: selector, contextInfo: contextInfo)
        }
        save(to: fileURL, ofType: fileType, for: .saveOperation) { error in
            if error == nil {
                Self.answer(delegate, selector, self, shouldClose: true, contextInfo)
            } else {
                // Fall back to asking, so nothing is lost silently.
                self.askToClose(withDelegate: delegate, shouldClose: selector, contextInfo: contextInfo)
            }
        }
    }

    override func close() {
        draftTask?.cancel()
        draftTask = nil
        super.close()
    }

    func restoreDraft(_ markdown: String, id: UUID) {
        draftID = id
        hasStoredDraft = true
        file = TextFile(text: markdown)
    }

    func saveDraft() async throws {
        let result = await serially { [self] () async -> Result<Void, Error> in
            guard fileURL == nil, let draftStore, let editor else { return .success(()) }
            do {
                let markdown = try await editor.bridge.markdown()
                try draftStore.write(markdown, id: draftID)
                hasStoredDraft = !markdown.isEmpty
                file = file.replacingText(markdown)
                return .success(())
            } catch is EditorBridge.NotLoaded where !isDocumentEdited {
                return .success(())
            } catch {
                return .failure(error)
            }
        }
        try result.get()
    }

    private func askToClose(withDelegate delegate: Any, shouldClose selector: Selector?, contextInfo: UnsafeMutableRawPointer?) {
        super.canClose(withDelegate: delegate, shouldClose: selector, contextInfo: contextInfo)
    }

    /// Calls `-document:shouldClose:contextInfo:`-style delegate callbacks.
    private static func answer(_ delegate: Any, _ selector: Selector?, _ document: NSDocument, shouldClose: Bool, _ contextInfo: UnsafeMutableRawPointer?) {
        guard let selector, let target = delegate as? NSObject, let method = target.method(for: selector) else { return }
        typealias Callback = @convention(c) (NSObject, Selector, NSDocument, Bool, UnsafeMutableRawPointer?) -> Void
        unsafeBitCast(method, to: Callback.self)(target, selector, document, shouldClose, contextInfo)
    }

    // MARK: Changes on disk

    override func presentedItemDidChange() {
        // Not super: NSDocument would only note the change for its save-time warning.
        onMain { $0.send(.diskChanged) }
    }

    /// If the file holds something other than what was last read or written,
    /// fold it into the editor and take it as the new baseline.
    private func mergeFromDisk() async throws {
        guard let fileURL, let editor, let disk = try await Self.read(fileURL, presenter: self) else { return }
        guard disk.file != file else { return }
        try await editor.bridge.merge(disk.file.text, author: AgentEdits.shared.author(ofChangeTo: fileURL))
        file = disk.file
        fileModificationDate = disk.modified
    }

    /// Reads the file under coordination, off the main thread.
    private static func read(_ url: URL, presenter: NSFilePresenter) async throws -> (file: TextFile, modified: Date?)? {
        try await Task.detached {
            var coordinationError: NSError?
            var result: Result<(TextFile, Date?)?, Error> = .success(nil)
            NSFileCoordinator(filePresenter: presenter).coordinate(readingItemAt: url, options: [], error: &coordinationError) { url in
                result = Result {
                    guard let data = try? Data(contentsOf: url), let file = try? TextFile(data: data) else { return nil }
                    let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                    return (file, modified)
                }
            }
            if let coordinationError { throw coordinationError }
            return try result.get()
        }.value
    }

    func agentRenamed(id: String, name: String) {
        editor?.bridge.renameAgent(id: id, name: name)
    }

    // MARK: Editor crashes

    /// The editor page's process died and the page started over, empty. It
    /// gets the file as last read or written, queued behind any save or
    /// check in progress so it sees their result, and ahead of the next, so
    /// none of them takes markdown from a page without the document.
    func editorCrashed() {
        guard let editor else { return }
        if isDocumentEdited {
            // The unsaved edits went with the page. Say so, rather than show
            // the file as if nothing happened.
            contentChanged(dirty: false)
            editor.showLostEdits()
        }
        let directory = fileURL?.deletingLastPathComponent()
        Task { @MainActor in
            await serially { [self] in
                do { try await editor.bridge.loadAndWait(file.text, directory: directory) } catch { NSLog("iamdee: could not reload the editor: %@", String(describing: error)) }
            }
        }
    }

    // MARK: Persistence decisions

    /// The editor reports every content change, with whether it is unsaved.
    func contentChanged(dirty: Bool) {
        if dirty != isDocumentEdited { updateChangeCount(dirty ? .changeDone : .changeCleared) }
        send(.changed(dirty: dirty))
        if fileURL == nil, draftStore != nil, draftTask == nil, dirty || hasStoredDraft {
            draftTask = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self else { return }
                draftTask = nil
                do { try await saveDraft() }
                catch { NSLog("iamdee: could not save a draft: %@", error.localizedDescription) }
            }
        }
    }

    private func send(_ event: Persistence.Event) {
        let now = ProcessInfo.processInfo.systemUptime
        let decision = persistence.handle(event, at: now)
        saveLabel = decision.label
        wakeTimer?.invalidate()
        wakeTimer = decision.wake.map { at in
            let timer = Timer(timeInterval: max(at - now, 0), repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.send(.tick) }
            }
            // Common modes, so saving carries on during menu tracking and resizing.
            RunLoop.main.add(timer, forMode: .common)
            return timer
        }
        if decision.checkDisk {
            Task { @MainActor in
                await serially { [self] in
                    do { try await mergeFromDisk() } catch { NSLog("iamdee: could not merge changes from disk: %@", String(describing: error)) }
                }
                send(.diskChecked)
            }
        }
        if decision.save, let fileURL, let fileType {
            save(to: fileURL, ofType: fileType, for: .saveOperation) { _ in }
        }
    }

    /// NSDocument can call in from its file coordination queue (when the file
    /// moves, for example); the editor lives on the main actor.
    private func onMain(_ action: @escaping @MainActor (Document) -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { action(self) }
        } else {
            DispatchQueue.main.async { [self] in action(self) }
        }
    }

    // MARK: Export

    @objc func exportHTML(_ sender: Any?) {
        export(as: .html)
    }

    @objc func exportPDF(_ sender: Any?) {
        export(as: .pdf)
    }

    private func export(as type: UTType) {
        guard let editor, let window = editor.window, let fileExtension = type.preferredFilenameExtension else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.nameFieldStringValue = (fileURL?.deletingPathExtension().lastPathComponent ?? "Untitled") + ".\(fileExtension)"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let self, let url = panel.url else { return }
            Task {
                do {
                    let source = self.fileURL?.standardizedFileURL.resolvingSymlinksInPath()
                    guard url.standardizedFileURL.resolvingSymlinksInPath() != source else {
                        throw CocoaError(.fileWriteNoPermission)
                    }
                    let html = try await editor.bridge.exportHTML()
                    if type == .html {
                        try Data(html.utf8).write(to: url, options: .atomic)
                    } else {
                        try await MarkdownPDF().write(html, to: url, printInfo: self.printInfo)
                    }
                } catch {
                    self.presentError(error, modalFor: window, delegate: nil, didPresent: nil, contextInfo: nil)
                }
            }
        }
    }

    // MARK: Printing

    override func printOperation(withSettings printSettings: [NSPrintInfo.AttributeKey: Any]) throws -> NSPrintOperation {
        guard let webView = editor?.bridge.webView else { throw CocoaError(.featureUnsupported) }
        let info = printInfo.copy() as! NSPrintInfo
        info.dictionary().addEntries(from: printSettings)
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isVerticallyCentered = false
        let operation = webView.printOperation(with: info)
        // WKWebView prints blank pages unless its print view has a frame.
        operation.view?.frame = webView.bounds
        return operation
    }
}

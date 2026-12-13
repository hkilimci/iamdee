import AppKit
import IamdeeCore
import WebKit

/// One document window: the editor page, a find bar, and the menu actions
/// that drive them.
@MainActor
final class EditorWindowController: NSWindowController, NSMenuItemValidation {
    let bridge = EditorBridge()
    private let findBar = FindBar()
    private var findTask: Task<Void, Never>?
    private let saveStatus = SaveStatusView()
    private let lockButton = NSButton(frame: NSRect(x: 0, y: 0, width: 28, height: 22))
    private(set) lazy var formattingBar = FormattingBar(editor: self)
    private var tableCommands: Set<String> = []
    private var sourceMode = false {
        didSet { updateEditingControls() }
    }
    private var readOnly = false

    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 860, height: 940),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.minSize = NSSize(width: 420, height: 300)
        window.backgroundColor = .textBackgroundColor
        window.tabbingMode = .preferred

        super.init(window: window)

        let stack = NSStackView(views: [formattingBar, bridge.webView])
        stack.orientation = .vertical
        stack.spacing = 0
        stack.alignment = .width
        findBar.isHidden = true
        findBar.translatesAutoresizingMaskIntoConstraints = false
        stack.addSubview(findBar, positioned: .above, relativeTo: bridge.webView)
        NSLayoutConstraint.activate([
            findBar.centerXAnchor.constraint(equalTo: stack.centerXAnchor),
            findBar.topAnchor.constraint(equalTo: formattingBar.bottomAnchor, constant: 8),
            findBar.widthAnchor.constraint(equalToConstant: 360),
        ])
        window.contentView = stack

        shouldCascadeWindows = true
        window.titlebarSeparatorStyle = .none
        let accessory = NSTitlebarAccessoryViewController()
        accessory.view = saveStatus
        accessory.layoutAttribute = .trailing
        window.addTitlebarAccessoryViewController(accessory)
        lockButton.target = self
        lockButton.action = #selector(toggleDocumentLock(_:))
        lockButton.isBordered = false
        lockButton.imagePosition = .imageOnly
        lockButton.setButtonType(.pushOnPushOff)
        let lockAccessory = NSTitlebarAccessoryViewController()
        lockAccessory.view = lockButton
        lockAccessory.layoutAttribute = .trailing
        window.addTitlebarAccessoryViewController(lockAccessory)
        updateEditingControls()
        window.setFrame(Self.initialFrame(for: window), display: false)

        findBar.onFind = { [weak self] query, backwards, incremental in
            self?.find(query, backwards: backwards, incremental: incremental)
        }
        findBar.onClose = { [weak self] in self?.hideFindBar() }

        bridge.onChange = { [weak self] dirty in
            (self?.document as? Document)?.contentChanged(dirty: dirty)
        }
        bridge.onTableCommandsChanged = { [weak self] commands in self?.tableCommands = Set(commands) }
        bridge.onOutlineChanged = { [weak self] available, visible in
            self?.formattingBar.updateOutline(available: available, visible: visible)
        }
        bridge.onOpenLink = { [weak self] url in LinkOpener.open(url, from: self?.window) }
        bridge.onRenameAgent = { id, name in AgentEdits.shared.rename(id: id, to: name) }
        bridge.onCrash = { [weak self] in
            self?.sourceMode = false
            self?.tableCommands = []
            self?.formattingBar.updateOutline(available: false, visible: false)
            (self?.document as? Document)?.editorCrashed()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var document: AnyObject? {
        didSet {
            guard let document = document as? Document, document !== oldValue else { return }
            bridge.load(document.text, directory: document.fileURL?.deletingLastPathComponent())
            showSaveLabel(document.saveLabel)
        }
    }

    func showSaveLabel(_ label: SaveLabel) {
        saveStatus.show(label)
    }

    /// Tells the user something about a save that went through, on a sheet.
    /// Windows that were never shown (the self-test's) skip it.
    func showNotice(_ message: String) {
        guard let window, window.isVisible || window.isMiniaturized else { return }
        let alert = NSAlert()
        alert.messageText = "Saved in a Different Encoding"
        alert.informativeText = message
        alert.beginSheetModal(for: window)
    }

    /// The editor crashed and took unsaved edits with it.
    func showLostEdits() {
        guard let window else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "The editor stopped unexpectedly"
        alert.informativeText = "Changes that had not been saved yet were lost. The document now shows the file as it was last opened or saved."
        alert.beginSheetModal(for: window)
    }

    override func windowDidLoad() {
        super.windowDidLoad()
        window?.makeFirstResponder(bridge.webView)
    }

    private static func initialFrame(for window: NSWindow) -> NSRect {
        guard let screen = NSScreen.main?.visibleFrame else { return window.frame }
        let size = NSSize(width: min(860, screen.width - 80), height: min(940, screen.height - 60))
        return NSRect(
            x: screen.midX - size.width / 2,
            y: screen.maxY - size.height - (screen.height - size.height) / 4,
            width: size.width,
            height: size.height
        )
    }

    // MARK: Formatting

    /// Runs the editor command named by the menu item's `representedObject`;
    /// heading items carry their level in `tag`.
    @objc func formatSelection(_ sender: NSMenuItem) {
        guard !readOnly, !sourceMode, let command = sender.representedObject as? String else { return }
        bridge.run(command, command == "heading" ? sender.tag : nil)
    }

    @objc func editTable(_ sender: NSMenuItem) {
        guard validateMenuItem(sender), let command = sender.representedObject as? String else { return }
        bridge.run(command)
    }

    @objc func editLink(_ sender: Any?) {
        guard !readOnly, !sourceMode else { return }
        Task {
            let current = await bridge.selectedLink()
            guard let window else { return }
            let alert = NSAlert()
            alert.messageText = current == nil ? "Add Link" : "Edit Link"
            alert.informativeText = "Enter the URL for the selected text."
            let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
            field.placeholderString = "https://"
            field.stringValue = current ?? Self.urlFromPasteboard() ?? ""
            alert.accessoryView = field
            alert.addButton(withTitle: current == nil ? "Add" : "Update")
            alert.addButton(withTitle: "Cancel")
            if current != nil { alert.addButton(withTitle: "Remove Link") }
            alert.window.initialFirstResponder = field
            let response = await alert.beginSheetModal(for: window)
            switch response {
            case .alertFirstButtonReturn:
                let href = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                bridge.run("link", href)
            case .alertThirdButtonReturn:
                bridge.run("link", "")
            default:
                break
            }
            bridge.focus()
        }
    }

    private static func urlFromPasteboard() -> String? {
        guard let string = NSPasteboard.general.string(forType: .string),
              let url = URL(string: string.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme, ["http", "https", "mailto"].contains(scheme)
        else { return nil }
        return url.absoluteString
    }

    // MARK: Undo

    // The page owns undo history, so these replace NSResponder's undo:/redo:.
    // Cmd-Z itself usually never reaches the menu: the page handles the key.
    @objc func undoEdit(_ sender: Any?) { bridge.history("undo") }
    @objc func redoEdit(_ sender: Any?) { bridge.history("redo") }

    // MARK: View

    @objc func toggleDocumentLock(_ sender: Any?) {
        readOnly.toggle()
        bridge.setReadOnly(readOnly)
        updateEditingControls()
    }

    private func updateEditingControls() {
        formattingBar.enableFormatting(!sourceMode && !readOnly)
        lockButton.state = readOnly ? .on : .off
        let label = readOnly ? "Unlock Document (Read Only)" : "Lock Document"
        lockButton.image = NSImage(systemSymbolName: readOnly ? "lock.fill" : "lock.open", accessibilityDescription: label)
        lockButton.toolTip = label
        lockButton.setAccessibilityLabel(label)
        lockButton.contentTintColor = readOnly ? .controlAccentColor : nil
    }

    @objc func toggleSourceMode(_ sender: Any?) {
        Task { sourceMode = await bridge.toggleSource() }
    }

    @objc func toggleOutline(_ sender: Any?) { bridge.toggleOutline() }

    /// Remote images are blocked until asked for, one window at a time.
    @objc func loadRemoteImages(_ sender: Any?) { bridge.allowRemoteImages() }

    @objc func zoomIn(_ sender: Any?) { setZoom(bridge.webView.pageZoom * 1.1) }
    @objc func zoomOut(_ sender: Any?) { setZoom(bridge.webView.pageZoom / 1.1) }
    @objc func actualSize(_ sender: Any?) { setZoom(1) }

    private func setZoom(_ zoom: CGFloat) {
        bridge.webView.pageZoom = min(max(zoom, 0.5), 3)
    }

    // MARK: Find

    @objc func showFindBar(_ sender: Any?) {
        findBar.isHidden = false
        findBar.focus()
    }

    @objc func findNextMatch(_ sender: Any?) { findAgain(backwards: false) }
    @objc func findPreviousMatch(_ sender: Any?) { findAgain(backwards: true) }

    private func findAgain(backwards: Bool) {
        if findBar.query.isEmpty {
            showFindBar(nil)
        } else {
            find(findBar.query, backwards: backwards, incremental: false)
        }
    }

    private func hideFindBar() {
        findBar.isHidden = true
        window?.makeFirstResponder(bridge.webView)
    }

    private func find(_ query: String, backwards: Bool, incremental: Bool) {
        guard !query.isEmpty else {
            findBar.setResult(found: true)
            return
        }
        let previous = findTask
        findTask = Task { [weak self] in
            await previous?.value
            guard let self, findBar.query == query, !incremental || !findBar.isHidden else { return }
            // While typing, search again from the current match's start so
            // the match grows with the query instead of jumping ahead.
            if incremental { await bridge.collapseSelection() }
            guard findBar.query == query, !incremental || !findBar.isHidden else { return }
            let config = WKFindConfiguration()
            config.backwards = backwards
            config.caseSensitive = false
            config.wraps = true
            let result = try? await bridge.webView.find(query, configuration: config)
            if findBar.query == query { findBar.setResult(found: result?.matchFound ?? false) }
        }
    }

    // MARK: Validation

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(toggleDocumentLock(_:)):
            item.title = readOnly ? "Unlock Document" : "Lock Document"
            return true
        case #selector(toggleSourceMode(_:)):
            item.title = sourceMode ? "Show Rendered Markdown" : "Show Markdown Source"
            return true
        case #selector(formatSelection(_:)), #selector(editLink(_:)):
            return !sourceMode && !readOnly
        case #selector(editTable(_:)):
            guard !sourceMode, !readOnly, let command = item.representedObject as? String else { return false }
            return tableCommands.contains(command)
        case #selector(undoEdit(_:)), #selector(redoEdit(_:)):
            return !readOnly
        case #selector(loadRemoteImages(_:)):
            return !bridge.remoteImagesAllowed
        default:
            return true
        }
    }
}

/// A find panel that floats above the document.
@MainActor
final class FindBar: NSVisualEffectView, NSSearchFieldDelegate {
    var onFind: ((_ query: String, _ backwards: Bool, _ incremental: Bool) -> Void)?
    var onClose: (() -> Void)?

    private let field = NSSearchField()
    private let arrows = NSSegmentedControl()
    private let done = NSButton(title: "Done", target: nil, action: nil)

    var query: String { field.stringValue }

    init() {
        super.init(frame: .zero)
        material = .popover
        blendingMode = .withinWindow
        state = .followsWindowActiveState
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.separatorColor.cgColor
        field.placeholderString = "Find"
        field.delegate = self
        field.sendsSearchStringImmediately = false
        field.sendsWholeSearchString = true

        arrows.segmentCount = 2
        arrows.trackingMode = .momentary
        arrows.setImage(NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "Previous"), forSegment: 0)
        arrows.setImage(NSImage(systemSymbolName: "chevron.right", accessibilityDescription: "Next"), forSegment: 1)
        arrows.target = self
        arrows.action = #selector(step)

        done.bezelStyle = .push
        done.controlSize = .small
        done.target = self
        done.action = #selector(close)

        field.controlSize = .small
        arrows.controlSize = .small

        let row = NSStackView(views: [field, arrows, done])
        row.orientation = .horizontal
        row.spacing = 8
        row.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
        row.translatesAutoresizingMaskIntoConstraints = false

        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func focus() {
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }

    func setResult(found: Bool) {
        field.textColor = found ? .labelColor : .systemRed
    }

    func controlTextDidChange(_ notification: Notification) {
        onFind?(field.stringValue, false, true)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(cancelOperation(_:)):
            close()
            return true
        case #selector(insertNewline(_:)):
            let backwards = NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false
            onFind?(field.stringValue, backwards, false)
            return true
        default:
            return false
        }
    }

    @objc private func step() {
        onFind?(field.stringValue, arrows.selectedSegment == 0, false)
    }

    @objc private func close() {
        onClose?()
    }
}

/// The save status at the right of the title bar: "Saving…" while changes
/// are on their way to disk, "Saved" briefly once they are, and "Not Saved"
/// (with the reason as a tooltip) if saving failed.
@MainActor
final class SaveStatusView: NSView {
    private let field = NSTextField(labelWithString: "")

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 90, height: 22))
        field.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        field.alignment = .right
        field.translatesAutoresizingMaskIntoConstraints = false
        addSubview(field)
        NSLayoutConstraint.activate([
            field.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            field.leadingAnchor.constraint(equalTo: leadingAnchor),
            field.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        alphaValue = 0
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(_ label: SaveLabel) {
        if label != .none {
            field.stringValue = label.text
            if case .failed = label { field.textColor = .systemRed } else { field.textColor = .secondaryLabelColor }
        }
        field.toolTip = label.detail
        setAccessibilityLabel(label.text)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = label == .none ? 0.4 : 0.15
            animator().alphaValue = label == .none ? 0 : 1
        }
    }
}

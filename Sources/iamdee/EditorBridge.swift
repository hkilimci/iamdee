import AppKit
import IamdeeCore
import UniformTypeIdentifiers
import WebKit

/// The native half of the editor: a WKWebView running the bundled page, and
/// typed wrappers around the `window.iamdee` API it exposes.
@MainActor
final class EditorBridge: NSObject {
    let webView: EditorWebView

    /// Called after every content change with whether it is unsaved: `false`
    /// once it matches the last load or save again, for example after
    /// undoing every edit.
    var onChange: ((Bool) -> Void)?
    var onTableCommandsChanged: (([String]) -> Void)?
    var onOutlineChanged: ((_ available: Bool, _ visible: Bool) -> Void)?
    /// Called with every link the page asks to open or WebKit tries to
    /// follow, with `iamdee://file/` URLs turned back into file URLs.
    var onOpenLink: ((URL) -> Void)?
    /// Called when the user renames an agent in the legend.
    var onRenameAgent: ((_ id: String, _ name: String) -> Void)?
    /// Called when the page's web content process dies. The page reloads
    /// empty, and stays without a document until the owner loads one.
    var onCrash: (() -> Void)?

    /// The page's script is up and can take calls.
    private var ready = false
    /// A document has been sent to the page since it last started. Calls go
    /// to the page in order, so anything sent after this sees the document.
    private var loaded = false
    private var queued: [() -> Void] = []
    /// What relative paths resolve against.
    private var directory: URL?
    private var exportingDiagram = false
    private var readOnly = false
    /// Whether this window has been allowed to load remote images.
    private(set) var remoteImagesAllowed = false

    static var webRoot: URL {
        Bundle.main.resourceURL!.appending(path: "web")
    }

    private static let headlessDataStore = WKWebsiteDataStore.nonPersistent()

    override init() {
        let config = WKWebViewConfiguration()
        // The command-line checks share a temporary store for their editor windows.
        if NSApp.activationPolicy() == .prohibited { config.websiteDataStore = Self.headlessDataStore }
        config.setURLSchemeHandler(AssetSchemeHandler(webRoot: Self.webRoot), forURLScheme: AssetSchemeHandler.scheme)
        webView = EditorWebView(frame: .zero, configuration: config)
        super.init()
        webView.onDropFiles = { [weak self] files in self?.drop(files) }
        config.userContentController.add(WeakMessageHandler(self), name: "iamdee")
        webView.navigationDelegate = self
        webView.allowsMagnification = true
        webView.setValue(false, forKey: "drawsBackground")
        Task { [weak self] in
            guard let self else { return }
            let controller = webView.configuration.userContentController
            await RemoteContentBlocker.install(on: controller)
            // Allowed while the rules compiled: take them back off.
            if remoteImagesAllowed { RemoteContentBlocker.uninstall(from: controller) }
            webView.load(URLRequest(url: AssetSchemeHandler.pageURL))
        }
    }

    // MARK: API

    /// Show `text`, resolving relative paths against `directory`.
    func load(_ text: String, directory: URL?) {
        self.directory = directory
        whenReady { [self] in
            loaded = true
            call("await iamdee.load(text, base)", ["text": text, "base": baseArgument(directory)])
        }
    }

    func setDirectory(_ directory: URL?) {
        self.directory = directory
        whenReady { [self] in
            call("iamdee.setBase(base)", ["base": baseArgument(directory)])
        }
    }

    /// The document as markdown, ready to write to disk. Fails while the
    /// page has no document, rather than hand back text that may be stale.
    func markdown() async throws -> String {
        guard loaded else { throw NotLoaded() }
        return try await webView.callAsyncJavaScript("return await iamdee.getMarkdown()", contentWorld: .page) as? String ?? ""
    }

    func exportHTML() async throws -> String {
        let text = try await markdown()
        let base = URL(string: AssetSchemeHandler.baseURL(for: directory) ?? "iamdee://file/")!
        let sources = try await webView.callAsyncJavaScript(
            "return iamdee.exportImageSources(text)", arguments: ["text": text], contentWorld: .page
        ) as? [String] ?? []
        var images: [String: String] = [:]
        for source in sources {
            guard let url = URL(string: source, relativeTo: base)?.absoluteURL,
                  let file = AssetSchemeHandler.fileURL(for: url),
                  let type = UTType(filenameExtension: file.pathExtension), type.conforms(to: .image),
                  let mime = type.preferredMIMEType,
                  let data = try? Data(contentsOf: file) else { continue }
            images[source] = "data:\(mime);base64,\(data.base64EncodedString())"
        }
        let html = try await webView.callAsyncJavaScript(
            "return await iamdee.exportHTML(text, images)",
            arguments: ["text": text, "images": images], contentWorld: .page
        )
        guard let html = html as? String else { throw CocoaError(.fileWriteUnknown) }
        return html
    }

    /// Serialize the content even if it is unchanged (used for checks).
    func serialize() async throws -> String {
        try await webView.callAsyncJavaScript("return iamdee.serialize()", contentWorld: .page) as? String ?? ""
    }

    /// The file now holds `text`, written by someone else (`author`, if an
    /// agent reported it): merge it in.
    func merge(_ text: String, author: AgentAuthor?) async throws {
        // Before the page has a document there are no edits to keep: just show `text`.
        guard loaded else { return load(text, directory: directory) }
        let authorArgument: Any = author.map { ["id": $0.id, "name": $0.name] } ?? NSNull()
        _ = try await webView.callAsyncJavaScript(
            "await iamdee.merge(text, author)",
            arguments: ["text": text, "author": authorArgument],
            contentWorld: .page
        )
    }

    /// Show the agent with this id under `name`.
    func renameAgent(id: String, name: String) {
        whenReady { [self] in call("iamdee.renameAgent(id, name)", ["id": id, "name": name]) }
    }

    func markSaved(_ text: String) {
        call("await iamdee.markSaved(text)", ["text": text])
    }

    func run(_ command: String, _ argument: Any? = nil) {
        call("iamdee.run(name, arg)", ["name": command, "arg": argument ?? NSNull()])
    }

    func selectedText() async -> String? {
        try? await webView.callAsyncJavaScript("return iamdee.selectedText()", contentWorld: .page) as? String
    }

    func selectedLink() async -> String? {
        try? await webView.callAsyncJavaScript("return iamdee.selectedLink()", contentWorld: .page) as? String
    }

    /// Switch between the rendered and raw views. Returns true in source mode.
    func toggleSource() async -> Bool {
        (try? await webView.callAsyncJavaScript("return await iamdee.toggleSource()", contentWorld: .page) as? Bool) ?? false
    }

    func toggleOutline() { call("iamdee.toggleOutline()") }

    func setReadOnly(_ value: Bool) {
        readOnly = value
        if ready { call("iamdee.setReadOnly(value)", ["value": value]) }
    }

    /// Undo or redo in whichever view is active.
    func history(_ direction: String) {
        guard !readOnly else { return }
        call("iamdee.history(dir)", ["dir": direction])
    }

    func collapseSelection() async {
        _ = try? await webView.callAsyncJavaScript("iamdee.collapseSelection()", contentWorld: .page)
    }

    func focus() {
        call("iamdee.focus()")
    }

    /// Let this window load remote images, and show the ones it blocked
    /// without reloading the document.
    func allowRemoteImages() {
        remoteImagesAllowed = true
        RemoteContentBlocker.uninstall(from: webView.configuration.userContentController)
        whenReady { [self] in call("iamdee.allowRemoteImages()") }
    }

    /// Files dropped on the window: images are linked where they landed,
    /// anything else opens as a linked file would.
    func drop(_ files: [URL]) {
        var images: [[String: String]] = []
        for file in files {
            if let link = ImageLink(file: file, directory: directory) {
                images.append(["src": link.source, "alt": link.alt])
            } else {
                onOpenLink?(file)
            }
        }
        if !readOnly, !images.isEmpty { call("iamdee.insertImages(images)", ["images": images]) }
    }

    /// Load and wait until the page has rendered the document.
    func loadAndWait(_ text: String, directory: URL?) async throws {
        self.directory = directory
        // Check again on waking: the page may have crashed in between.
        while !ready {
            await withCheckedContinuation { continuation in whenReady { continuation.resume() } }
        }
        loaded = true
        _ = try await webView.callAsyncJavaScript(
            "await iamdee.load(text, base)",
            arguments: ["text": text, "base": baseArgument(directory)],
            contentWorld: .page
        )
    }

    struct NotLoaded: LocalizedError {
        var errorDescription: String? { "The editor is still loading the document." }
    }

    // MARK: Plumbing

    private func baseArgument(_ directory: URL?) -> Any {
        AssetSchemeHandler.baseURL(for: directory) ?? NSNull()
    }

    private func whenReady(_ action: @escaping () -> Void) {
        if ready { action() } else { queued.append(action) }
    }

    private func call(_ body: String, _ arguments: [String: Any] = [:]) {
        webView.callAsyncJavaScript(body, arguments: arguments, in: nil, in: .page) { result in
            if case .failure(let error) = result {
                NSLog("iamdee: script failed: %@ (%@)", String(describing: error), body)
            }
        }
    }

    fileprivate func receive(_ message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        switch type {
        case "ready":
            ready = true
            if readOnly { call("iamdee.setReadOnly(true)") }
            let actions = queued
            queued = []
            actions.forEach { $0() }
        case "changed":
            onChange?(body["dirty"] as? Bool ?? false)
        case "tableCommandsChanged":
            if let commands = body["commands"] as? [String] { onTableCommandsChanged?(commands) }
        case "outlineChanged":
            if let available = body["available"] as? Bool, let visible = body["visible"] as? Bool {
                onOutlineChanged?(available, visible)
            }
        case "renameAgent":
            if let id = body["id"] as? String, let name = body["name"] as? String { onRenameAgent?(id, name) }
        case "openLink":
            if let href = body["href"] as? String, let url = URL(string: href) { openLink(url) }
        case "saveDiagramPNG", "copyDiagramPNG":
            guard message.frameInfo.isMainFrame, let svg = body["svg"] as? String,
                  let width = body["width"] as? Double, let height = body["height"] as? Double else { return }
            exportDiagram(
                svg, size: CGSize(width: width, height: height),
                dark: body["dark"] as? Bool ?? false, copy: type == "copyDiagramPNG"
            )
        default:
            break
        }
    }

    private func openLink(_ url: URL) {
        onOpenLink?(AssetSchemeHandler.fileURL(for: url) ?? url)
    }

    private func exportDiagram(_ svg: String, size: CGSize, dark: Bool, copy: Bool) {
        guard !exportingDiagram, let window = webView.window else { return }
        exportingDiagram = true
        let base = URL(string: AssetSchemeHandler.baseURL(for: directory) ?? "iamdee://file/")
        Task {
            defer { exportingDiagram = false }
            do {
                let png = try await DiagramPNG().render(
                    svg: svg, size: size, dark: dark, baseURL: base, allowRemoteImages: remoteImagesAllowed
                )
                if copy {
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    guard pasteboard.setData(png, forType: .png) else {
                        throw CocoaError(.fileWriteUnknown)
                    }
                } else {
                    let panel = NSSavePanel()
                    panel.allowedContentTypes = [.png]
                    panel.nameFieldStringValue = "Diagram.png"
                    if await panel.beginSheetModal(for: window) == .OK, let url = panel.url {
                        try png.write(to: url, options: .atomic)
                    }
                }
            } catch {
                let alert = NSAlert(error: error)
                alert.messageText = copy ? "Could not copy the diagram" : "Could not save the diagram"
                _ = await alert.beginSheetModal(for: window)
            }
        }
    }
}

extension EditorBridge: WKNavigationDelegate {
    func webView(
        _ webView: WKWebView,
        decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        // The page never navigates. Anything else, such as a file dropped on
        // the window or a link WebKit follows itself, opens outside it.
        guard let url = action.request.url, url != AssetSchemeHandler.pageURL else {
            decisionHandler(.allow)
            return
        }
        decisionHandler(.cancel)
        openLink(url)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // Start the page again, so the window stays usable. Its content went
        // with the process; the owner knows what the file holds and loads it.
        ready = false
        loaded = false
        webView.load(URLRequest(url: AssetSchemeHandler.pageURL))
        if remoteImagesAllowed { allowRemoteImages() }
        onCrash?()
    }
}

/// WKUserContentController retains its handlers; this breaks the cycle.
private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: EditorBridge?

    init(_ target: EditorBridge) {
        self.target = target
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        MainActor.assumeIsolated { target?.receive(message) }
    }
}

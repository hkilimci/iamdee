import AppKit
import JavaScriptCore
import WebKit

/// Markdown compiles without a browser. Only Mermaid needs a WebKit layout pass.
@MainActor
enum QuickLookMarkdownRenderer {
    static func render(_ markdown: String, resources: URL) async throws -> String {
        let script = try String(contentsOf: resources.appending(path: "preview.js"), encoding: .utf8)
        guard let context = JSContext() else { throw CocoaError(.fileReadUnknown) }
        context.evaluateScript(script)
        let body = try call("renderFinderBody", markdown, in: context)
        guard body.contains("<code class=\"language-mermaid\">") else {
            return try call("finderPreviewDocument", body, in: context)
        }

        let shell = try call("finderPreviewDocument", "", in: context)
        let rendered: String
        do {
            let diagrams = try String(contentsOf: resources.appending(path: "preview-diagrams.js"), encoding: .utf8)
            rendered = try await PreviewBrowser().render(body, shell: shell, script: diagrams)
        } catch {
            try Task.checkCancellation()
            return try call("finderPreviewDocument", body, in: context)
        }
        try Task.checkCancellation()
        return try call("finderPreviewDocument", rendered, in: context)
    }

    private static func call(_ name: String, _ text: String, in context: JSContext) throws -> String {
        guard context.exception == nil,
              let function = context.objectForKeyedSubscript(name), !function.isUndefined,
              let result = function.call(withArguments: [text]), result.isString,
              let html = result.toString() else { throw CocoaError(.fileReadCorruptFile) }
        return html
    }
}

@MainActor
private final class PreviewBrowser: NSObject, WKNavigationDelegate {
    private var loading: CheckedContinuation<Void, Error>?

    private static let offlineRules = Task {
        try await WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "iamdee.quick-look.offline",
            encodedContentRuleList: """
            [
              {"trigger":{"url-filter":".*"},"action":{"type":"block"}},
              {"trigger":{"url-filter":"^about:"},"action":{"type":"ignore-previous-rules"}},
              {"trigger":{"url-filter":"^data:"},"action":{"type":"ignore-previous-rules"}}
            ]
            """
        )
    }

    func render(_ body: String, shell: String, script: String) async throws -> String {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        guard let rules = try await Self.offlineRules.value else { throw CocoaError(.fileReadUnknown) }
        configuration.userContentController.add(rules)
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 720), configuration: configuration)
        view.navigationDelegate = self
        try await withCheckedThrowingContinuation { continuation in
            loading = continuation
            if view.loadHTMLString(shell, baseURL: nil) == nil {
                finish(.failure(CocoaError(.fileReadUnknown)))
            }
        }
        try Task.checkCancellation()
        _ = try await view.evaluateJavaScript(script)
        let html = try await view.callAsyncJavaScript(
            "return await renderFinderDiagrams(body)", arguments: ["body": body], contentWorld: .page
        ) as? String
        guard let html else { throw CocoaError(.fileReadCorruptFile) }
        return html
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish(.success(())) }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish(.failure(error)) }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finish(.failure(error))
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { finish(.failure(CocoaError(.fileReadUnknown))) }

    private func finish(_ result: Result<Void, Error>) {
        let continuation = loading
        loading = nil
        continuation?.resume(with: result)
    }
}

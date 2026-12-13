import AppKit
import WebKit

/// Render the whole SVG in its own viewport so HTML labels and images are
/// painted by WebKit, even when the editor shows a smaller version.
@MainActor
final class DiagramPNG: NSObject, WKNavigationDelegate {
    private var loading: CheckedContinuation<Void, Error>?

    func render(
        svg: String, size: CGSize, dark: Bool, baseURL: URL?, allowRemoteImages: Bool
    ) async throws -> Data {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else {
            throw CocoaError(.fileWriteUnknown)
        }
        let scale = min(2, 3_000 / max(size.width, size.height))
        let width = ceil(size.width * scale)
        let height = ceil(size.height * scale)
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.setURLSchemeHandler(
            AssetSchemeHandler(webRoot: EditorBridge.webRoot), forURLScheme: AssetSchemeHandler.scheme
        )
        let browser = WKWebView(frame: .zero, configuration: configuration)
        browser.navigationDelegate = self
        browser.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let window = NSWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: width, height: height),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = browser
        window.orderBack(nil)
        defer { window.close() }

        let remoteSources = allowRemoteImages ? " https: http:" : ""
        let html = """
            <!doctype html>
            <meta charset="utf-8">
            <meta http-equiv="Content-Security-Policy"
                content="default-src 'none'; style-src 'unsafe-inline'; img-src iamdee: data:\(remoteSources)">
            <style>
              :root { color-scheme: \(dark ? "dark" : "light"); }
              body { margin: 0; background: \(dark ? "#1e1f22" : "#ffffff"); }
              body > svg { display: block; width: 100vw !important; height: 100vh !important; max-width: none !important; }
            </style>
            \(svg)
            """
        try await withCheckedThrowingContinuation { continuation in
            loading = continuation
            browser.loadHTMLString(html, baseURL: baseURL)
        }
        let snapshot = WKSnapshotConfiguration()
        snapshot.afterScreenUpdates = true
        let image = try await browser.takeSnapshot(configuration: snapshot)
        guard let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return png
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finish(.success(()))
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(.failure(error))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finish(.failure(error))
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finish(.failure(CocoaError(.fileReadUnknown)))
    }

    private func finish(_ result: Result<Void, Error>) {
        let continuation = loading
        loading = nil
        continuation?.resume(with: result)
    }
}

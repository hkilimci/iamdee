import AppKit
import WebKit

@MainActor
final class MarkdownPDF: NSObject, WKNavigationDelegate {
    private var loading: CheckedContinuation<Void, Error>?

    func write(_ html: String, to url: URL, printInfo: NSPrintInfo) async throws {
        let paper = printInfo.paperSize
        let margin: CGFloat = 36
        let width = floor(paper.width - 2 * margin)
        let pageHeight = floor(paper.height - 2 * margin)
        guard width > 0, pageHeight > 0 else { throw CocoaError(.fileWriteUnknown) }

        let browser = WKWebView(frame: .zero)
        browser.navigationDelegate = self
        browser.appearance = NSAppearance(named: .aqua)
        let window = NSWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: width, height: 1),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = browser
        window.orderBack(nil)
        defer { window.close() }

        try await withCheckedThrowingContinuation { continuation in
            loading = continuation
            browser.loadHTMLString(html, baseURL: nil)
        }
        let layout = try await browser.callAsyncJavaScript(
            """
            const style = document.createElement("style");
            style.textContent = `
              :root { color-scheme: light; }
              body { margin: 0; }
              main { max-width: none; padding: 0; }
              img, svg { max-height: ${pageHeight}px; object-fit: contain; }
            `;
            document.head.append(style);
            await document.fonts.ready;
            await Promise.all([...document.images].map(img => img.decode().catch(() => {})));

            // Find gaps between lines or rendered objects for page breaks.
            const bounds = [...document.querySelectorAll("img, svg, math[display=block]")]
              .map(node => node.getBoundingClientRect());
            const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
            const range = document.createRange();
            while (walker.nextNode()) {
              if (!walker.currentNode.textContent.trim()) continue;
              range.selectNodeContents(walker.currentNode);
              bounds.push(...range.getClientRects());
            }
            const breaks = [];
            let bottom = 0;
            bounds.sort((a, b) => a.top - b.top);
            for (const box of bounds) {
              if (box.height === 0) continue;
              if (Math.floor(box.top) > bottom) breaks.push(Math.floor(box.top));
              bottom = Math.max(bottom, box.bottom);
            }
            return { height: document.documentElement.scrollHeight, breaks };
            """,
            arguments: ["pageHeight": pageHeight], contentWorld: .page
        ) as? [String: Any]
        guard let height = layout?["height"] as? CGFloat, height.isFinite else {
            throw CocoaError(.fileWriteUnknown)
        }
        let breaks = layout?["breaks"] as? [CGFloat] ?? []
        window.setContentSize(NSSize(width: width, height: max(1, height)))

        let data = NSMutableData()
        var mediaBox = CGRect(origin: .zero, size: paper)
        guard let consumer = CGDataConsumer(data: data),
              let output = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        var top: CGFloat = 0
        repeat {
            let limit = min(top + pageHeight, max(1, height))
            let bottom = limit < height ? breaks.last { $0 > top && $0 <= limit } ?? limit : limit
            let config = WKPDFConfiguration()
            let sliceHeight = bottom - top
            config.rect = CGRect(x: 0, y: top, width: width, height: sliceHeight)
            let slice = try await browser.pdf(configuration: config)
            guard let provider = CGDataProvider(data: slice as CFData),
                  let page = CGPDFDocument(provider)?.page(at: 1) else {
                throw CocoaError(.fileWriteUnknown)
            }
            output.beginPDFPage(nil)
            output.saveGState()
            output.translateBy(x: margin, y: paper.height - margin - sliceHeight)
            output.drawPDFPage(page)
            output.restoreGState()
            output.endPDFPage()
            top = bottom
        } while top < height
        output.closePDF()
        try (data as Data).write(to: url, options: .atomic)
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
        let completion = loading
        loading = nil
        completion?.resume(with: result)
    }
}

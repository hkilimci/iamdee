import Foundation
import JavaScriptCore
import QuickLookUI
import UniformTypeIdentifiers

@objc(MarkdownPreviewProvider)
final class PreviewProvider: QLPreviewProvider, QLPreviewingController {
    func providePreview(for request: QLFilePreviewRequest) async throws -> QLPreviewReply {
        let url = request.fileURL
        return QLPreviewReply(dataOfContentType: .html, contentSize: CGSize(width: 800, height: 720)) { _ in
            let file = try TextFile(data: Data(contentsOf: url))
            guard let script = Bundle.main.url(forResource: "preview", withExtension: "js") else {
                throw CocoaError(.fileNoSuchFile)
            }
            let source = try String(contentsOf: script, encoding: .utf8)
            guard let context = JSContext() else { throw CocoaError(.fileReadUnknown) }
            context.evaluateScript(source)
            guard context.exception == nil,
                  let render = context.objectForKeyedSubscript("renderMarkdownPreview"),
                  !render.isUndefined,
                  let result = render.call(withArguments: [file.text]),
                  result.isString,
                  let html = result.toString() else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return Data(html.utf8)
        }
    }
}

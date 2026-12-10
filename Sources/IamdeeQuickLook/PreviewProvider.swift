import Foundation
import QuickLookUI
import UniformTypeIdentifiers

@objc(MarkdownPreviewProvider)
final class PreviewProvider: QLPreviewProvider, QLPreviewingController {
    func providePreview(for request: QLFilePreviewRequest) async throws -> QLPreviewReply {
        guard let resources = Bundle.main.resourceURL else { throw CocoaError(.fileNoSuchFile) }
        let file = try TextFile(data: Data(contentsOf: request.fileURL))
        let html = try await QuickLookMarkdownRenderer.render(file.text, resources: resources)
        let data = Data(html.utf8)
        return QLPreviewReply(dataOfContentType: .html, contentSize: CGSize(width: 800, height: 720)) { _ in data }
    }
}

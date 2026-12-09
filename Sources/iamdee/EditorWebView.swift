import AppKit
import WebKit

/// The editor's web view. Files dropped on it go to `onDropFiles` instead of
/// WebKit, which would navigate to the first of them. The page still sees the
/// drag go by, so it knows where the drop landed and draws its drop cursor.
final class EditorWebView: WKWebView {
    var onDropFiles: (([URL]) -> Void)?

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let operation = super.draggingEntered(sender)
        return Self.files(in: sender).isEmpty ? operation : .copy
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let operation = super.draggingUpdated(sender)
        return Self.files(in: sender).isEmpty ? operation : .copy
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let files = Self.files(in: sender)
        guard !files.isEmpty, let onDropFiles else { return super.performDragOperation(sender) }
        // Ends WebKit's side of the drag without dropping anything.
        super.draggingExited(sender)
        onDropFiles(files)
        return true
    }

    private static func files(in drag: any NSDraggingInfo) -> [URL] {
        drag.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }
}

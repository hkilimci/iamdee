import Foundation
import UniformTypeIdentifiers

/// What a link does when it is opened from a document. Markdown files come
/// from anywhere (a cloned repository has no quarantine flag, so Gatekeeper
/// never asks), so following a link must never launch anything: local files
/// either open in iamdee as text or are shown in Finder.
public enum LinkAction: Equatable, Sendable {
    /// A web page or mail address, for the default browser or mail app.
    case openExternally(URL)
    /// A local text file, opened as a document in iamdee.
    case openInEditor(URL)
    /// Any other local file, folder, package or bundle, selected in Finder.
    case reveal(URL)
    /// Another scheme, which could start any app: ask before opening it.
    case confirm(URL)
    /// Nothing to open, such as a relative link in a document with no folder.
    case ignore
}

/// What is known about a local file a link points at.
public struct LinkTarget: Equatable, Sendable {
    public var isDirectory: Bool
    public var isPackage: Bool
    public var contentType: UTType?

    public init(isDirectory: Bool = false, isPackage: Bool = false, contentType: UTType?) {
        self.isDirectory = isDirectory
        self.isPackage = isPackage
        self.contentType = contentType
    }

    /// Reads what is on disk at `url`, following symlinks so that a link
    /// named like a text file cannot stand in for an app. Nil if nothing is
    /// there.
    public static func onDisk(_ url: URL) -> LinkTarget? {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .contentTypeKey]
        guard let values = try? url.resolvingSymlinksInPath().resourceValues(forKeys: keys) else { return nil }
        return LinkTarget(
            isDirectory: values.isDirectory ?? false,
            isPackage: values.isPackage ?? false,
            contentType: values.contentType
        )
    }
}

public enum LinkPolicy {
    /// Schemes opened without asking.
    static let external: Set<String> = ["http", "https", "mailto"]
    /// Schemes that only mean something inside the page. `iamdee:` URLs
    /// other than files are the bundled page itself, which is what relative
    /// links resolve against in a document that has not been saved yet.
    static let pageOnly: Set<String> = ["iamdee", "about", "data", "blob", "javascript"]

    /// The action for `url`. File URLs are described by `describe`, which
    /// returns nil for a file that does not exist; such a file is judged by
    /// its extension.
    public static func action(for url: URL, describe: (URL) -> LinkTarget? = LinkTarget.onDisk) -> LinkAction {
        guard let scheme = url.scheme?.lowercased() else { return .ignore }
        if url.isFileURL {
            let target = describe(url) ?? LinkTarget(contentType: UTType(filenameExtension: url.pathExtension))
            return action(forFile: url, target)
        }
        if external.contains(scheme) { return .openExternally(url) }
        if pageOnly.contains(scheme) { return .ignore }
        return .confirm(url)
    }

    static func action(forFile url: URL, _ target: LinkTarget) -> LinkAction {
        if target.isDirectory || target.isPackage { return .reveal(url) }
        guard let type = target.contentType else { return .reveal(url) }
        return type.conforms(to: .text) || type.identifier == "net.daringfireball.markdown"
            ? .openInEditor(url)
            : .reveal(url)
    }
}

import Foundation
import UniformTypeIdentifiers

/// How an image file dropped on a document is written into it.
public struct ImageLink: Equatable, Sendable {
    /// The link destination: a path relative to the document's folder, or an
    /// absolute path for a document not yet saved, percent-encoded.
    public var source: String
    /// The alt text: the file's name without its extension.
    public var alt: String

    public init(source: String, alt: String) {
        self.source = source
        self.alt = alt
    }

    /// The link for `file`, or nil if it is not an image. `directory` is the
    /// document's folder, nil for an untitled document.
    public init?(file: URL, directory: URL?) {
        guard let type = UTType(filenameExtension: file.pathExtension), type.conforms(to: .image) else { return nil }
        let target = file.standardizedFileURL.pathComponents
        var components: [String]
        if let directory {
            let base = directory.standardizedFileURL.pathComponents
            var common = 0
            while common < min(base.count, target.count - 1), base[common] == target[common] { common += 1 }
            components = Array(repeating: "..", count: base.count - common) + target[common...]
        } else {
            components = [""] + target.dropFirst()
        }
        components = components.map { $0 == ".." ? $0 : Self.encode($0) }
        self.init(source: components.joined(separator: "/"), alt: file.deletingPathExtension().lastPathComponent.precomposedStringWithCanonicalMapping)
    }

    /// Only unreserved characters stay as they are. Spaces and parentheses
    /// would end a markdown link, `#` and `?` would start a fragment or query,
    /// and a `:` could make the path read as a URL scheme.
    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    /// In NFC, the form the web expects; macOS file names may come decomposed,
    /// and APFS finds the file either way.
    private static func encode(_ component: String) -> String {
        let name = component.precomposedStringWithCanonicalMapping
        return name.addingPercentEncoding(withAllowedCharacters: unreserved) ?? name
    }
}

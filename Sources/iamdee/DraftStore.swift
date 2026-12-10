import Foundation

/// Recovery copies of untitled documents. The UUID stays with a tab when it is reopened.
struct DraftStore {
    let folder: URL

    static let standard = DraftStore(folder: URL.applicationSupportDirectory
        .appending(path: Bundle.main.bundleIdentifier ?? "com.hkilimci.iamdee", directoryHint: .isDirectory)
        .appending(path: "Drafts", directoryHint: .isDirectory))

    func write(_ markdown: String, id: UUID) throws {
        if markdown.isEmpty {
            try remove(id)
            return
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try Data(markdown.utf8).write(to: path(id), options: .atomic)
    }

    func read(_ id: UUID) throws -> String {
        try String(contentsOf: path(id), encoding: .utf8)
    }

    func remove(_ id: UUID) throws {
        do { try FileManager.default.removeItem(at: path(id)) }
        catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile { }
    }

    /// Most recently saved first.
    func available() throws -> [UUID] {
        let urls: [URL]
        do {
            urls = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey],
                                                               options: .skipsHiddenFiles)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return []
        }
        return urls.compactMap { url -> (UUID, Date)? in
            guard url.pathExtension == "md", let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent) else { return nil }
            let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            return (id, date ?? .distantPast)
        }.sorted { $0.1 > $1.1 }.map(\.0)
    }

    private func path(_ id: UUID) -> URL { folder.appending(path: id.uuidString).appendingPathExtension("md") }
}

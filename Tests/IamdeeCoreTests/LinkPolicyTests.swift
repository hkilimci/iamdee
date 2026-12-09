import IamdeeCore
import Foundation
import Testing
import UniformTypeIdentifiers

@Suite struct LinkPolicyTests {
    private func action(_ string: String, _ target: LinkTarget? = nil) -> LinkAction {
        LinkPolicy.action(for: URL(string: string)!) { _ in target }
    }

    @Test func webAndMailOpenNormally() {
        for link in ["https://example.com/a?b#c", "http://example.com", "mailto:me@example.com", "HTTPS://EXAMPLE.COM"] {
            #expect(action(link) == .openExternally(URL(string: link)!))
        }
    }

    @Test func otherSchemesAskFirst() {
        for link in ["ftp://example.com/x", "vnc://host", "x-apple.systempreferences:com.apple.preference", "ssh://host", "slack://open"] {
            #expect(action(link) == .confirm(URL(string: link)!))
        }
    }

    @Test func pageInternalURLsDoNothing() {
        // A relative link in an untitled document resolves against the page.
        #expect(action("iamdee://app/tools/x.app") == .ignore)
        #expect(action("about:blank") == .ignore)
        #expect(action("data:text/html,hi") == .ignore)
        #expect(action("javascript:alert(1)") == .ignore)
        #expect(action("relative/path.md") == .ignore)
    }

    @Test func textFilesOpenInIamdee() {
        for name in ["notes.md", "notes.markdown", "readme.txt", "script.sh", "run.command", "page.html"] {
            let url = URL(filePath: "/tmp/\(name)")
            #expect(action(url.absoluteString) == .openInEditor(url), "\(name)")
        }
    }

    @Test func otherFilesAreRevealedNeverLaunched() {
        for name in ["x.app", "x.pkg", "x.fileloc", "x.webloc", "x.inetloc", "x.workflow", "x.dmg", "x.png", "x"] {
            let url = URL(filePath: "/tmp/\(name)")
            #expect(action(url.absoluteString) == .reveal(url), "\(name)")
        }
    }

    @Test func foldersAndPackagesAreRevealedWhateverTheirName() {
        let url = URL(filePath: "/tmp/looks-like.md")
        #expect(action(url.absoluteString, LinkTarget(isDirectory: true, contentType: .folder)) == .reveal(url))
        #expect(action(url.absoluteString, LinkTarget(isPackage: true, contentType: .markdownish)) == .reveal(url))
        #expect(action(url.absoluteString, LinkTarget(contentType: .applicationBundle)) == .reveal(url))
        #expect(action(url.absoluteString, LinkTarget(contentType: .markdownish)) == .openInEditor(url))
    }

    @Test func diskDescriptionFollowsSymlinks() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "iamdee-links-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = dir.appending(path: "Tool.app/Contents/MacOS")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        let note = dir.appending(path: "note.md")
        try Data("# hi\n".utf8).write(to: note)
        let disguised = dir.appending(path: "docs.md")
        try FileManager.default.createSymbolicLink(at: disguised, withDestinationURL: dir.appending(path: "Tool.app"))

        #expect(LinkPolicy.action(for: note) == .openInEditor(note))
        #expect(LinkPolicy.action(for: dir.appending(path: "Tool.app")) == .reveal(dir.appending(path: "Tool.app")))
        #expect(LinkPolicy.action(for: disguised) == .reveal(disguised))
        #expect(LinkPolicy.action(for: dir) == .reveal(dir))
        #expect(LinkTarget.onDisk(dir.appending(path: "missing.md")) == nil)
    }
}

private extension UTType {
    static let markdownish = UTType("net.daringfireball.markdown") ?? .plainText
}

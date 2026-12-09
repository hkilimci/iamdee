import IamdeeCore
import Foundation
import Testing

@Suite struct ImageLinkTests {
    let folder = URL(filePath: "/Users/me/notes/")

    @Test func imageBesideTheDocument() {
        #expect(ImageLink(file: URL(filePath: "/Users/me/notes/pic.png"), directory: folder) == ImageLink(source: "pic.png", alt: "pic"))
    }

    @Test func imageInASubfolderOrAbove() {
        #expect(ImageLink(file: URL(filePath: "/Users/me/notes/images/a.jpg"), directory: folder)?.source == "images/a.jpg")
        #expect(ImageLink(file: URL(filePath: "/Users/me/Pictures/a.gif"), directory: folder)?.source == "../Pictures/a.gif")
        #expect(ImageLink(file: URL(filePath: "/tmp/a.webp"), directory: folder)?.source == "../../../tmp/a.webp")
    }

    @Test func awkwardNamesArePercentEncoded() {
        let link = ImageLink(file: URL(filePath: "/Users/me/notes/my pic (1)#2?:é.png"), directory: folder)
        #expect(link?.source == "my%20pic%20%281%29%232%3F%3A%C3%A9.png")
        #expect(link?.alt == "my pic (1)#2?:é")
    }

    @Test func untitledDocumentsGetAnAbsolutePath() {
        #expect(ImageLink(file: URL(filePath: "/Users/me/My Pictures/a.png"), directory: nil)?.source == "/Users/me/My%20Pictures/a.png")
    }

    @Test func otherFilesAreNotImages() {
        #expect(ImageLink(file: URL(filePath: "/Users/me/notes/other.md"), directory: folder) == nil)
        #expect(ImageLink(file: URL(filePath: "/Users/me/notes/report.pdf"), directory: folder) == nil)
        #expect(ImageLink(file: URL(filePath: "/Users/me/notes/README"), directory: folder) == nil)
    }
}

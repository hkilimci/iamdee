import IamdeeCore
import Foundation
import Testing

/// Evaluates `RemoteContent.blockingRules` the way WebKit does: each rule
/// whose `url-filter` matches applies in order, and `ignore-previous-rules`
/// cancels the blocks before it.
private func blocked(_ url: String) throws -> Bool {
    let rules = try #require(
        JSONSerialization.jsonObject(with: Data(RemoteContent.blockingRules.utf8)) as? [[String: [String: String]]]
    )
    var block = false
    for rule in rules {
        let filter = try #require(rule["trigger"]?["url-filter"])
        let regex = try NSRegularExpression(pattern: filter)
        guard regex.firstMatch(in: url, range: NSRange(url.startIndex..., in: url)) != nil else { continue }
        switch rule["action"]?["type"] {
        case "block": block = true
        case "ignore-previous-rules": block = false
        default: Issue.record("unexpected action in \(rule)")
        }
    }
    return block
}

@Test(arguments: [
    "http://127.0.0.1:8765/p.png",
    "https://example.com/pixel.gif?id=1",
    "ftp://example.com/a.png",
    "file:///etc/passwd",
    "ws://example.com/socket",
    "https://example.com/iamdee:x",
])
func networkLoadsAreBlocked(url: String) throws {
    #expect(try blocked(url))
}

@Test(arguments: [
    "iamdee://app/index.html",
    "iamdee://app/chunk-abc.js",
    "iamdee://file/Users/me/notes/pic.png",
    "data:image/png;base64,iVBORw0KGgo=",
    "blob:iamdee://app/0b1c",
])
func localLoadsAreAllowed(url: String) throws {
    #expect(try !blocked(url))
}

@Test func contentRuleRegexesAvoidUnsupportedSyntax() throws {
    // WebKit's content rule regexes reject alternation and some groups.
    for scheme in RemoteContent.localSchemes {
        #expect(scheme.allSatisfy { $0.isLetter })
    }
    #expect(!RemoteContent.blockingRules.contains("|"))
}

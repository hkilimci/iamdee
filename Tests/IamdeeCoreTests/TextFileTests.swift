import IamdeeCore
import Foundation
import Testing

@Suite struct TextFileTests {
    typealias Encoding = TextFile.Encoding

    /// `text` in `encoding` as bytes, line endings untouched.
    static func bytes(_ text: String, _ encoding: Encoding) -> Data {
        switch encoding {
        case .utf8: Data(text.utf8)
        case .utf8BOM: Data([0xEF, 0xBB, 0xBF]) + Data(text.utf8)
        case .utf16LittleEndian: Data([0xFF, 0xFE]) + text.data(using: .utf16LittleEndian)!
        case .utf16BigEndian: Data([0xFE, 0xFF]) + text.data(using: .utf16BigEndian)!
        case .windows1252: text.data(using: .windowsCP1252)!
        }
    }

    /// Random text with any mix of line endings, in characters `encoding` can hold.
    static func randomText(_ encoding: Encoding, _ rng: inout SplitMix64) -> String {
        let alphabet = Array("ab \t\r\n\r\néü€#*-") + (encoding == .windows1252 ? [] : Array("😀日"))
        return String((0..<Int.random(in: 0...40, using: &rng)).map { _ in alphabet.randomElement(using: &rng)! })
    }

    @Test(arguments: [
        ([0x63, 0x61, 0x66, 0xC3, 0xA9], Encoding.utf8),
        ([0xEF, 0xBB, 0xBF, 0x63, 0x61, 0x66, 0xC3, 0xA9], .utf8BOM),
        ([0xFF, 0xFE, 0x63, 0x00, 0x61, 0x00, 0x66, 0x00, 0xE9, 0x00], .utf16LittleEndian),
        ([0xFE, 0xFF, 0x00, 0x63, 0x00, 0x61, 0x00, 0x66, 0x00, 0xE9], .utf16BigEndian),
        ([0x63, 0x61, 0x66, 0xE9], .windows1252),
    ] as [([UInt8], Encoding)])
    func detectsEncoding(bytes: [UInt8], encoding: Encoding) throws {
        let file = try TextFile(data: Data(bytes))
        #expect(file.text == "café")
        #expect(file.format.encoding == encoding)
    }

    @Test func keepsACharacterThatLooksLikeASecondBOM() throws {
        let file = try TextFile(data: Data([0xEF, 0xBB, 0xBF, 0xEF, 0xBB, 0xBF, 0x61]))
        #expect(file.text.unicodeScalars.first == "\u{FEFF}")
        #expect(file.replacingText(file.text + "b").data == Data([0xEF, 0xBB, 0xBF, 0xEF, 0xBB, 0xBF, 0x61, 0x62]))
    }

    @Test(arguments: [
        [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D],  // PNG header
        [0x61, 0x00, 0x62],  // NUL in UTF-8
        [0x01, 0x02, 0xFF, 0x80],  // control bytes, not UTF-8
        [0xFF, 0xFE, 0x61],  // odd-length UTF-16
        [0xFF, 0xFE, 0x00, 0xD8, 0x61, 0x00],  // unpaired surrogate
        [0xFF, 0xFE, 0x00, 0x00, 0x61, 0x00],  // NUL in UTF-16
    ] as [[UInt8]])
    func refusesBinary(bytes: [UInt8]) {
        #expect(throws: TextFile.ReadError.binary) { try TextFile(data: Data(bytes)) }
    }

    @Test func refusesEncodingsItCannotRead() {
        // Shift JIS: not UTF-8, and 0x81 is undefined in Windows-1252.
        #expect(throws: TextFile.ReadError.unknownEncoding) { try TextFile(data: Data([0x82, 0xA0, 0x81, 0x40])) }
        #expect(TextFile.ReadError.binary.errorDescription?.isEmpty == false)
    }

    @Test(arguments: Array(UInt64(1)...300)) func untouchedSavesKeepTheBytes(seed: UInt64) throws {
        var rng = SplitMix64(state: seed)
        let encoding = Encoding.allCases.randomElement(using: &rng)!
        let data = Self.bytes(Self.randomText(encoding, &rng), encoding)
        let file = try TextFile(data: data)
        #expect(!file.text.contains("\r"))
        #expect(file.replacingText(file.text).data == data)
    }

    @Test(arguments: Array(UInt64(1)...300)) func editsKeepTheFormat(seed: UInt64) throws {
        var rng = SplitMix64(state: seed)
        let encoding = Encoding.allCases.randomElement(using: &rng)!
        let file = try TextFile(data: Self.bytes(Self.randomText(encoding, &rng), encoding))
        let edited = file.replacingText(Self.randomText(encoding, &rng))
        #expect(edited.format.encoding == file.format.encoding)
        #expect(edited.conversionNotice(from: file) == nil)
        let reread = try TextFile(data: edited.data)
        #expect(reread.text == edited.text)
        // Windows-1252 that is all ASCII reads as UTF-8, which writes the same bytes.
        let ascii = edited.data.allSatisfy { $0 < 0x80 }
        #expect(reread.format.encoding == (ascii && edited.format.encoding == .windows1252 ? .utf8 : edited.format.encoding))
        if reread.text.contains("\n") { #expect(reread.format.lineEnding == file.format.lineEnding) }
    }

    @Test func lineEndingsComeOutAsLFAndGoBackIn() throws {
        let file = try TextFile(data: Data("a\r\nb\r\nc\n".utf8))
        #expect(file.text == "a\nb\nc\n")
        #expect(file.format.lineEnding == .crlf)
        #expect(file.replacingText("a\nB\nc\n").data == Data("a\r\nB\r\nc\r\n".utf8))

        let mac = try TextFile(data: Data("a\rb\r".utf8))
        #expect(mac.text == "a\nb\n")
        #expect(mac.format.lineEnding == .cr)
        #expect(mac.replacingText("a\nB\n").data == Data("a\rB\r".utf8))

        #expect(try TextFile(data: Data("a\nb\r\n".utf8)).format.lineEnding == .lf)
        #expect(try TextFile(data: Data("a\r\r\n".utf8)).text == "a\n\n")
        #expect(try TextFile(data: Data("no breaks".utf8)).format.lineEnding == .lf)
    }

    @Test func aChangeToLineEndingsAloneIsAChange() throws {
        let crlf = try TextFile(data: Data("a\r\nb\r\n".utf8))
        let lf = try TextFile(data: Data("a\nb\n".utf8))
        #expect(crlf.text == lf.text)
        #expect(crlf != lf)
    }

    @Test func textTheEncodingCannotHoldIsSavedAsUTF8() throws {
        let file = try TextFile(data: Data([0x63, 0x61, 0x66, 0xE9, 0x0D, 0x0A]))
        let edited = file.replacingText("café 😀\n")
        #expect(edited.format == TextFile.Format(encoding: .utf8, lineEnding: .crlf))
        #expect(edited.data == Data("café 😀\r\n".utf8))
        let notice = try #require(edited.conversionNotice(from: file))
        #expect(notice.contains("UTF-8") && notice.contains("Windows-1252"))
        // Once converted, later saves stay UTF-8 and say nothing.
        #expect(edited.replacingText("café\n").conversionNotice(from: edited) == nil)
        #expect(edited.replacingText("café\n").format.encoding == .utf8)
    }

    @Test func newFilesAreUTF8WithLF() {
        let file = TextFile(text: "a\r\nb\rc\n")
        #expect(file.text == "a\nb\nc\n")
        #expect(file.data == Data("a\nb\nc\n".utf8))
    }
}

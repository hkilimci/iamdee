import Foundation

/// A text file: its bytes, and the text they hold with LF line endings.
///
/// The file's format (encoding, byte order mark, line endings) belongs here,
/// not to the editor: the text handed out always uses LF, and new text is
/// written back in the format the file was read in. Text that equals what
/// was read is written back as the original bytes, so an untouched save
/// leaves the file exactly as it was.
public struct TextFile: Equatable, Sendable {
    public enum Encoding: Equatable, Sendable, CaseIterable {
        case utf8, utf8BOM, utf16LittleEndian, utf16BigEndian, windows1252

        public var name: String {
            switch self {
            case .utf8: "UTF-8"
            case .utf8BOM: "UTF-8 with a byte order mark"
            case .utf16LittleEndian: "UTF-16 (little endian)"
            case .utf16BigEndian: "UTF-16 (big endian)"
            case .windows1252: "Windows-1252"
            }
        }
    }

    public enum LineEnding: String, Equatable, Sendable, CaseIterable {
        case lf = "\n", crlf = "\r\n", cr = "\r"
    }

    public struct Format: Equatable, Sendable {
        public var encoding: Encoding
        public var lineEnding: LineEnding

        public init(encoding: Encoding = .utf8, lineEnding: LineEnding = .lf) {
            self.encoding = encoding
            self.lineEnding = lineEnding
        }
    }

    /// Why a file can't be opened as text. NSDocument shows the failure
    /// reason after its own "could not be opened" message.
    public enum ReadError: LocalizedError, Equatable {
        case binary, unknownEncoding

        public var errorDescription: String? {
            "The file can't be opened. " + failureReason!
        }

        public var failureReason: String? {
            switch self {
            case .binary: "It contains binary data, not text."
            case .unknownEncoding: "Its text encoding isn't one iamdee can read."
            }
        }

        public var recoverySuggestion: String? {
            switch self {
            case .binary: "iamdee opens markdown and other plain text files."
            case .unknownEncoding: "iamdee reads UTF-8, UTF-16 with a byte order mark, and Windows-1252."
            }
        }
    }

    /// The text, with LF line endings.
    public private(set) var text: String
    public private(set) var format: Format
    /// The bytes on disk.
    public private(set) var data: Data

    /// `text` written in `format`. If the encoding can't represent the text,
    /// it is written as UTF-8 instead, which `format` then says.
    public init(text: String = "", format: Format = Format()) {
        let text = Self.normalizingLineEndings(text)
        let lines = format.lineEnding == .lf ? text : text.replacingOccurrences(of: "\n", with: format.lineEnding.rawValue)
        var format = format
        let data = Self.encode(lines, format.encoding) ?? {
            format.encoding = .utf8
            return Self.encode(lines, .utf8)!
        }()
        self.text = text
        self.format = format
        self.data = data
    }

    /// Reads UTF-8 (with or without a byte order mark), UTF-16 with a byte
    /// order mark, and Windows-1252 for anything that isn't valid UTF-8.
    public init(data: Data) throws {
        let raw = try Self.decode(data)
        self.text = Self.normalizingLineEndings(raw.text)
        self.format = Format(encoding: raw.encoding, lineEnding: Self.dominantLineEnding(raw.text))
        self.data = data
    }

    /// The file with `text` as its contents, in the same format. Unchanged
    /// text keeps the original bytes.
    public func replacingText(_ text: String) -> TextFile {
        text == self.text ? self : TextFile(text: text, format: format)
    }

    /// What to tell the user when saving `self` over `previous` changed the
    /// file's encoding, which happens when an edit can't be represented in it.
    public func conversionNotice(from previous: TextFile) -> String? {
        guard format.encoding != previous.format.encoding else { return nil }
        return "The file was saved as \(format.encoding.name), because it now contains characters \(previous.format.encoding.name) can't represent."
    }

    // MARK: Encodings

    private static let utf8BOM: [UInt8] = [0xEF, 0xBB, 0xBF]
    private static let utf16LittleEndianBOM: [UInt8] = [0xFF, 0xFE]
    private static let utf16BigEndianBOM: [UInt8] = [0xFE, 0xFF]

    private static func decode(_ data: Data) throws -> (text: String, encoding: Encoding) {
        let bytes = [UInt8](data)
        if bytes.starts(with: utf16LittleEndianBOM) || bytes.starts(with: utf16BigEndianBOM) {
            let bigEndian = bytes[0] == 0xFE
            let body = bytes.dropFirst(2)
            guard body.count.isMultiple(of: 2) else { throw ReadError.binary }
            let units = stride(from: body.startIndex, to: body.endIndex, by: 2).map { i -> UInt16 in
                let (high, low) = bigEndian ? (body[i], body[i + 1]) : (body[i + 1], body[i])
                return UInt16(high) << 8 | UInt16(low)
            }
            let text = String(decoding: units, as: UTF16.self)
            // Unpaired surrogates decode to U+FFFD, so a mismatch means invalid UTF-16.
            guard Array(text.utf16) == units, !units.contains(0) else { throw ReadError.binary }
            return (text, bigEndian ? .utf16BigEndian : .utf16LittleEndian)
        }
        // NUL never appears in text outside UTF-16.
        guard !bytes.contains(0) else { throw ReadError.binary }
        let hasBOM = bytes.starts(with: utf8BOM)
        let body = hasBOM ? bytes.dropFirst(utf8BOM.count) : bytes[...]
        let utf8 = String(decoding: body, as: UTF8.self)
        if utf8.utf8.elementsEqual(body) { return (utf8, hasBOM ? .utf8BOM : .utf8) }
        // Not UTF-8. Control characters other than whitespace and escape
        // mean binary data rather than a legacy text file.
        guard !bytes.contains(where: { $0 < 0x20 && ![0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x1B].contains($0) }) else {
            throw ReadError.binary
        }
        guard let text = String(data: data, encoding: .windowsCP1252) else { throw ReadError.unknownEncoding }
        return (text, .windows1252)
    }

    private static func encode(_ text: String, _ encoding: Encoding) -> Data? {
        switch encoding {
        case .utf8: Data(text.utf8)
        case .utf8BOM: Data(utf8BOM) + Data(text.utf8)
        case .utf16LittleEndian: Data(utf16LittleEndianBOM) + Data(text.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] })
        case .utf16BigEndian: Data(utf16BigEndianBOM) + Data(text.utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] })
        case .windows1252: text.data(using: .windowsCP1252, allowLossyConversion: false)
        }
    }

    // MARK: Line endings

    /// `text` with every CRLF and lone CR turned into LF.
    static func normalizingLineEndings(_ text: String) -> String {
        guard text.utf8.contains(0x0D) else { return text }
        return text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    /// The most common line ending in `text`, LF if it has none. Ties go to
    /// LF, then CRLF.
    static func dominantLineEnding(_ text: String) -> LineEnding {
        var counts: [LineEnding: Int] = [:]
        var previousCR = false
        for byte in text.utf8 {
            if byte == 0x0A {
                counts[previousCR ? .crlf : .lf, default: 0] += 1
            } else if previousCR {
                counts[.cr, default: 0] += 1
            }
            previousCR = byte == 0x0D
        }
        if previousCR { counts[.cr, default: 0] += 1 }
        return LineEnding.allCases.max { counts[$0, default: 0] < counts[$1, default: 0] } ?? .lf
    }
}

import Foundation

/// One line of a config file, kept as the exact bytes it was read from.
public struct ConfigLine: Hashable, Sendable {
    public enum Ending: Hashable, Sendable {
        case none, lf, crlf

        var bytes: [UInt8] {
            switch self {
            case .none: []
            case .lf: [0x0A]
            case .crlf: [0x0D, 0x0A]
            }
        }
    }

    public var content: [UInt8]
    public var ending: Ending

    public init(content: [UInt8], ending: Ending = .lf) {
        self.content = content
        self.ending = ending
    }

    public init(_ text: String, ending: Ending = .lf) {
        self.init(content: Array(text.utf8), ending: ending)
    }

    public var text: String { String(decoding: content, as: UTF8.self) }

    public var isBlank: Bool { content.allSatisfy(\.isConfigSpace) }

    /// The leading spaces and tabs.
    public var indentation: [UInt8] { Array(content.prefix { $0 == 0x20 || $0 == 0x09 }) }

    /// The text after `#` when the line is a comment.
    public var comment: String? {
        let body = content.drop(while: \.isConfigSpace)
        guard body.first == UInt8(ascii: "#") else { return nil }
        return String(decoding: body.dropFirst(), as: UTF8.self)
    }

    public var directive: Directive? { Directive(content) }
}

extension UInt8 {
    /// The characters ssh treats as space at the ends of a line.
    var isConfigSpace: Bool { self == 0x20 || self == 0x09 || self == 0x0D || self == 0x0C }
    var isBlankSeparator: Bool { self == 0x20 || self == 0x09 }
}

/// A `Keyword value` line, split the way OpenSSH's `readconf.c` splits it.
public struct Directive: Hashable, Sendable {
    /// As written, such as `HostName`.
    public let keyword: String
    /// Lowercased, for comparing.
    public let key: String
    public let arguments: [String]
    /// Where the value is in the line's bytes, without surrounding space or a trailing comment.
    public let valueRange: Range<Int>
    public let hasUnclosedQuote: Bool

    /// These take the rest of the line as it is, `#` and quotes included.
    static let wholeLineKeys: Set<String> = ["proxycommand", "localcommand", "remotecommand", "knownhostscommand", "proxyjump"]

    init?(_ bytes: [UInt8]) {
        var end = bytes.count
        while end > 0, bytes[end - 1].isConfigSpace { end -= 1 }
        var i = 0
        while i < end, bytes[i].isConfigSpace { i += 1 }
        guard i < end, bytes[i] != UInt8(ascii: "#") else { return nil }
        let start = i
        while i < end, !bytes[i].isBlankSeparator, bytes[i] != UInt8(ascii: "="), bytes[i] != UInt8(ascii: "\"") { i += 1 }
        guard i > start else { return nil }
        keyword = String(decoding: bytes[start..<i], as: UTF8.self)
        key = keyword.lowercased()

        // Space, at most one "=", space.
        while i < end, bytes[i].isBlankSeparator { i += 1 }
        if i < end, bytes[i] == UInt8(ascii: "=") {
            i += 1
            while i < end, bytes[i].isBlankSeparator { i += 1 }
        }
        if Self.wholeLineKeys.contains(key) {
            valueRange = i..<end
            arguments = i < end ? [String(decoding: bytes[i..<end], as: UTF8.self)] : []
            hasUnclosedQuote = false
            return
        }
        let words = key == "match" ? Self.splitMatch(bytes, i, end) : Self.split(bytes, i, end)
        arguments = words.words
        valueRange = i..<max(i, words.end)
        hasUnclosedQuote = words.unclosed
    }

    /// OpenSSH's `argv_split` with comments ending the line.
    private static func split(_ b: [UInt8], _ from: Int, _ end: Int) -> (words: [String], end: Int, unclosed: Bool) {
        var words: [String] = [], i = from, last = from
        while i < end {
            if b[i].isBlankSeparator { i += 1; continue }
            if b[i] == UInt8(ascii: "#") { break }
            var word: [UInt8] = [], quote: UInt8 = 0
            while i < end {
                let c = b[i], next = i + 1 < end ? b[i + 1] : 0
                if c == UInt8(ascii: "\\"),
                   next == UInt8(ascii: "'") || next == UInt8(ascii: "\"") || next == UInt8(ascii: "\\") || (quote == 0 && next == 0x20) {
                    word.append(next)
                    i += 2
                    continue
                }
                if quote == 0, c.isBlankSeparator { break }
                if quote == 0, c == UInt8(ascii: "\"") || c == UInt8(ascii: "'") {
                    quote = c
                } else if quote != 0, c == quote {
                    quote = 0
                } else {
                    word.append(c)
                }
                i += 1
            }
            words.append(String(decoding: word, as: UTF8.self))
            last = i
            if quote != 0 { return (words, last, true) }
        }
        return (words, last, false)
    }

    /// `Match` lines use the older splitter: double quotes only, no escapes, and `key=value` allowed.
    private static func splitMatch(_ b: [UInt8], _ from: Int, _ end: Int) -> (words: [String], end: Int, unclosed: Bool) {
        var words: [String] = [], i = from, last = from
        while i < end {
            if b[i].isBlankSeparator { i += 1; continue }
            if b[i] == UInt8(ascii: "#") { break }
            if b[i] == UInt8(ascii: "\"") {
                guard let close = b[(i + 1)..<end].firstIndex(of: UInt8(ascii: "\"")) else {
                    words.append(String(decoding: b[(i + 1)..<end], as: UTF8.self))
                    return (words, end, true)
                }
                words.append(String(decoding: b[(i + 1)..<close], as: UTF8.self))
                i = close + 1
            } else {
                let start = i
                while i < end, !b[i].isBlankSeparator, b[i] != UInt8(ascii: "="), b[i] != UInt8(ascii: "\"") { i += 1 }
                words.append(String(decoding: b[start..<i], as: UTF8.self))
            }
            last = i
            while i < end, b[i].isBlankSeparator { i += 1 }
            if i < end, b[i] == UInt8(ascii: "=") { i += 1 }
        }
        return (words, last, false)
    }
}

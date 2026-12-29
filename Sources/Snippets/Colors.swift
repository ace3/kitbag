import Foundation

/// Finds what to color in code. Simple on purpose: it reads words, strings and comments, not grammar.
public enum Colors {
    public enum Kind: Sendable { case comment, string, number, keyword, key, variable, removed, fillIn }
    public struct Token: Sendable, Equatable {
        /// In UTF-16, as text views count.
        public let range: NSRange
        public let kind: Kind
    }

    /// Longer code stays plain, so typing stays quick.
    static let longest = 200_000

    /// Fill-ins come last, because they are inside of others.
    public static func tokens(_ code: String, _ name: String) -> [Token] {
        guard code.utf16.count <= longest else { return [] }
        var reader = Reader(Array(code.utf16))
        if let language = Language.named(name) {
            switch language.style {
            case .markup: reader.markup()
            case .diff: reader.lines { $0.hasPrefix("+") ? .string : $0.hasPrefix("-") ? .removed : $0.hasPrefix("@@") ? .keyword : nil }
            case .markdown: reader.lines { $0.hasPrefix("#") ? .keyword : $0.hasPrefix(">") ? .comment : $0.hasPrefix("```") ? .string : nil }
            case .code, .keys, .json: reader.code(language)
            }
        }
        return reader.tokens + FillIn.ranges(in: code, name).map { Token(range: $0, kind: .fillIn) }
    }

    private struct Reader {
        let text: [UInt16]
        var at = 0
        var tokens: [Token] = []

        init(_ text: [UInt16]) { self.text = text }

        static func isWord(_ c: UInt16) -> Bool { c >= 0x61 && c <= 0x7A || c >= 0x41 && c <= 0x5A || isDigit(c) || c == 0x5F || c > 0x7F }
        static func isDigit(_ c: UInt16) -> Bool { c >= 0x30 && c <= 0x39 }
        static func isSpace(_ c: UInt16) -> Bool { c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D }
        static let newline: UInt16 = 0x0A, backslash: UInt16 = 0x5C

        func has(_ part: [UInt16], at index: Int) -> Bool {
            guard !part.isEmpty, index + part.count <= text.count else { return false }
            for offset in part.indices where text[index + offset] != part[offset] { return false }
            return true
        }
        func end(of part: [UInt16], from index: Int) -> Int {
            var index = index
            while index < text.count { if has(part, at: index) { return index + part.count }; index += 1 }
            return text.count
        }
        func endOfLine(_ index: Int) -> Int { var index = index; while index < text.count, text[index] != Self.newline { index += 1 }; return index }
        mutating func add(_ kind: Kind, to end: Int) {
            if end > at { tokens.append(Token(range: NSRange(location: at, length: end - at), kind: kind)) }
            at = max(at + 1, end)
        }

        mutating func lines(_ kind: (String) -> Kind?) {
            while at < text.count {
                let end = endOfLine(at)
                if let kind = kind(String(decoding: text[at..<min(end, at + 3)], as: UTF16.self)) { add(kind, to: end) }
                at = end + 1
            }
        }

        mutating func code(_ language: Language) {
            let comments = language.comments.map { Array($0.utf16) }, blocks = language.blocks.map { (open: Array($0.open.utf16), close: Array($0.close.utf16)) }
            let long = language.longQuotes.map { Array($0.utf16) }, quotes = Array(language.quotes.utf16)
            let hasKeys = language.style == .keys
            // Whether only spaces and list dashes came before on this line.
            var isLineStart = true
            while at < text.count {
                let c = text[at], before = at > 0 ? text[at - 1] : Self.newline
                if c == Self.newline { isLineStart = true; at += 1; continue }
                if Self.isSpace(c) || (hasKeys && isLineStart && c == 0x2D) { at += 1; continue }
                if let block = blocks.first(where: { has($0.open, at: at) }) { add(.comment, to: end(of: block.close, from: at + block.open.count)); continue }
                // `$#`, `a#b` and `https://` are no comments.
                if comments.contains(where: { has($0, at: at) && ($0 != [0x23] && $0 != [0x3B] ? before != 0x3A : Self.isSpace(before)) }) { add(.comment, to: endOfLine(at)); continue }
                if hasKeys, isLineStart, let end = keyEnd() { isLineStart = false; add(.key, to: end); continue }
                isLineStart = false
                if let quote = long.first(where: { has($0, at: at) }) { if !hasKeys || !Self.isWord(before) { add(.string, to: string(quote, isLong: true)); continue } }
                if quotes.contains(c), !hasKeys || !Self.isWord(before) {
                    let end = string([c], isLong: false)
                    add(language.style == .json && isKey(end) ? .key : .string, to: end)
                    continue
                }
                if language.hasVariables, c == 0x24 {
                    var end = at + 1
                    if end < text.count, text[end] == 0x7B || text[end] == 0x28 { if text[end] == 0x7B { end = self.end(of: [0x7D], from: end) } else { end = at + 1 } } else {
                        while end < text.count, Self.isWord(text[end]) { end += 1 }
                        if end == at + 1, end < text.count, "@#?$!*-".utf16.contains(text[end]) { end += 1 }
                    }
                    if end > at + 1 { add(.variable, to: end) } else { at += 1 }
                    continue
                }
                if Self.isDigit(c), !Self.isWord(before) {
                    var end = at
                    while end < text.count, Self.isWord(text[end]) || (text[end] == 0x2E && end + 1 < text.count && Self.isDigit(text[end + 1])) { end += 1 }
                    add(.number, to: end)
                    continue
                }
                if Self.isWord(c) || "#@.<?".utf16.contains(c) {
                    var end = at + 1
                    while end < text.count, Self.isWord(text[end]) || (text[end] == 0x2D && c == 0x40) { end += 1 }
                    var word = String(decoding: text[at..<end], as: UTF16.self)
                    if language.ignoresCase { word = word.lowercased() }
                    // `--if` and `my-set` are no keywords.
                    if language.keywords.contains(word), before != 0x2D, before != 0x2E, end == text.count || text[end] != 0x2D { add(.keyword, to: end) } else { at = end }
                    continue
                }
                at += 1
            }
        }

        private func string(_ quote: [UInt16], isLong: Bool) -> Int {
            var index = at + quote.count
            while index < text.count {
                if text[index] == Self.backslash { index += 2; continue }
                if has(quote, at: index) { return index + quote.count }
                if !isLong, text[index] == Self.newline { return index }
                index += 1
            }
            return text.count
        }

        private func isKey(_ end: Int) -> Bool {
            var index = end
            while index < text.count, Self.isSpace(text[index]) { index += 1 }
            return index < text.count && text[index] == 0x3A
        }

        /// `name:` followed by a space, `name =`, or a `[section]`.
        private func keyEnd() -> Int? {
            if text[at] == 0x5B { let end = endOfLine(at); return text[at..<end].contains(0x5D) && !text[at..<end].contains(0x2C) ? end : nil }
            var index = at
            while index < text.count, Self.isWord(text[index]) || "-./ \"'".utf16.contains(text[index]) { index += 1 }
            guard index > at, index < text.count, text[index] == 0x3D || (text[index] == 0x3A && (index + 1 == text.count || Self.isSpace(text[index + 1]))) else { return nil }
            while index > at, text[index - 1] == 0x20 { index -= 1 }
            return index
        }

        mutating func markup() {
            let open = Array("<!--".utf16), close = Array("-->".utf16)
            while at < text.count {
                guard text[at] == 0x3C else { at += 1; continue }
                if has(open, at: at) { add(.comment, to: end(of: close, from: at)); continue }
                var end = at + 1
                while end < text.count, Self.isWord(text[end]) || "/!?:-".utf16.contains(text[end]) { end += 1 }
                guard end > at + 1 else { at += 1; continue }
                add(.keyword, to: end)
                while at < text.count, text[at] != 0x3E {
                    if text[at] == 0x22 || text[at] == 0x27 { add(.string, to: string([text[at]], isLong: true)); continue }
                    var end = at
                    while end < text.count, Self.isWord(text[end]) || text[end] == 0x2D || text[end] == 0x3A { end += 1 }
                    if end > at { add(.key, to: end) } else { at += 1 }
                }
                if at < text.count { add(.keyword, to: at + 1) }
            }
        }
    }
}

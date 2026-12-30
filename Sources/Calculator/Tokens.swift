import Foundation

/// Why a line has no answer, in words for the user.
struct Problem: Error, Equatable {
    let message: String
    /// The line was understood and still has no answer, as `1 / 0`. Leaving words out can't help.
    var isFinal = false
    init(_ message: String, isFinal: Bool = false) { (self.message, self.isFinal) = (message, isFinal) }
}

struct Token: Equatable {
    enum Kind: Equatable {
        case number(Decimal, Value.Style), word, symbol
        /// A name the user gave, with what it stands for.
        case value(Value)
        /// Nothing the calculator reads: `@`, a quoted part, a wallet address.
        case other
    }
    var kind: Kind
    /// A word is in small letters.
    var text: String
    /// As typed.
    var raw: String
    /// In UTF-16, as text views count.
    var range: NSRange
    /// Nothing between it and the one before.
    var isAttached: Bool

    var isWord: Bool { kind == .word }
    var isNumber: Bool { if case .number = kind { true } else { false } }
    var isValue: Bool { if case .value = kind { true } else { false } }
    func isSymbol(_ text: String) -> Bool { kind == .symbol && self.text == text }
}

enum Tokens {
    private static let posix = Locale(identifier: "en_US_POSIX")
    private static let same: [Character: String] = ["−": "-", "–": "-", "×": "*", "·": "*", "÷": "/", "≤": "<=", "≥": ">=", "≠": "!="]
    private static let pairs: [String: String] = ["**": "^", "+=": "+=", "-=": "-=", "*=": "*=", "/=": "/=", "==": "==", "!=": "!=", "<=": "<=", ">=": ">=", "<<": "<<", ">>": ">>", "&&": "&&", "||": "||"]
    private static let singles: Set<String> = ["+", "-", "*", "/", "^", "(", ")", "%", ",", "=", "<", ">", "<=", ">=", "!=", "&", "|", "!", "√"]
    private static let quotes: [Character: Character] = ["\"": "\"", "“": "”", "`": "`"]

    /// Never fails: what can't be read is a token of its own.
    static func read(_ text: String, from start: Int = 0) -> [Token] {
        let characters = Array(text)
        var result: [Token] = [], at = 0, offset = start
        // For each open parenthesis, whether it holds the values of a function, where commas separate.
        var functions: [Bool] = []
        func isDigit(_ index: Int) -> Bool { index < characters.count && characters[index].isASCII && characters[index].isNumber }
        func add(_ kind: Token.Kind, _ name: String?, _ end: Int) {
            let raw = String(characters[at..<end]), length = raw.utf16.count
            result.append(Token(kind: kind, text: name ?? raw, raw: raw, range: NSRange(location: offset, length: length), isAttached: at > 0 && !characters[at - 1].isWhitespace))
            offset += length
            at = end
        }

        while at < characters.count {
            let first = characters[at]
            var end = at + 1
            if first.isWhitespace { offset += first.utf16.count; at += 1; continue }
            if isDigit(at) || (first == "." && isDigit(at + 1)) {
                add(number(characters, at, &end, commasSeparate: functions.last == true), nil, end)
            } else if first.isLetter || first == "_" || (first == "$" && at + 1 < characters.count && characters[at + 1].isLetter) {
                while end < characters.count, characters[end].isLetter || characters[end].isNumber || characters[end] == "_" || characters[end] == "’" || characters[end] == "'" { end += 1 }
                // 3 x160
                if first == "x" || first == "X", end > at + 1, (at + 1..<end).allSatisfy(isDigit) { end = at + 1 }
                // Rp50000
                if first == "r" || first == "R", end > at + 2, characters[at + 1] == "p" || characters[at + 1] == "P", (at + 2..<end).allSatisfy(isDigit) { end = at + 2 }
                add(.word, String(characters[at..<end]).lowercased().replacing("’", with: "'"), end)
            } else if "$€£¥₹₿".contains(first), isDigit(at + 1) || (at + 2 < characters.count && (characters[at + 1] == "." || characters[at + 1] == " ") && isDigit(at + 2)) {
                // $5
                add(.word, String(first), end)
            } else if let close = quotes[first], let last = characters[(at + 1)...].firstIndex(of: close) {
                // "a note"
                add(.other, "\"", last + 1)
            } else if first == "°" {
                add(.word, "degrees", end)
            } else {
                var name = same[first] ?? String(first)
                if at + 1 < characters.count, let pair = pairs[name + (same[characters[at + 1]] ?? String(characters[at + 1]))] { name = pair; end += 1 }
                guard singles.contains(name) || pairs[name] != nil else { add(.other, nil, end); continue }
                if name == "(" { functions.append(result.last.map { $0.isWord && at > 0 && !characters[at - 1].isWhitespace && Functions.names.contains($0.text) } ?? false) } else if name == ")" { _ = functions.popLast() }
                add(.symbol, name, end)
            }
        }
        return result
    }

    private static func number(_ characters: [Character], _ start: Int, _ end: inout Int, commasSeparate: Bool) -> Token.Kind {
        func isDigit(_ index: Int) -> Bool { index < characters.count && characters[index].isASCII && characters[index].isNumber }
        func isDot(_ index: Int) -> Bool { index < characters.count && characters[index] == "." && isDigit(index + 1) }
        end = start
        if characters[start] == "0", start + 2 < characters.count, let (radix, style) = [("x", (16, Value.Style.hex)), ("b", (2, .binary)), ("o", (8, .octal))].first(where: { $0.0 == characters[start + 1].lowercased() })?.1, characters[start + 2].isHexDigit {
            end = start + 2
            while end < characters.count, characters[end].isLetter || characters[end].isNumber || characters[end] == "_" { end += 1 }
            // A wallet address is no number.
            guard let value = Int64(String(characters[(start + 2)..<end]).replacing("_", with: ""), radix: radix) else { return .other }
            return .number(Decimal(value), style)
        }
        func digitRun() -> String {
            var digits = ""
            while isDigit(end) || (end < characters.count && characters[end] == "_" && isDigit(end + 1)) { if characters[end] != "_" { digits.append(characters[end]) }; end += 1 }
            return digits
        }
        func groups(after separator: Character) -> (parts: [String], end: Int) {
            var parts: [String] = [], probe = end
            while probe < characters.count, characters[probe] == separator, isDigit(probe + 1) {
                var last = probe + 1
                while isDigit(last) { last += 1 }
                parts.append(String(characters[(probe + 1)..<last]))
                probe = last
            }
            return (parts, probe)
        }
        var digits = digitRun(), hasDecimals = false
        // 15:30 and 10:30:05 are times.
        if digits.count <= 2, end + 2 < characters.count, characters[end] == ":", isDigit(end + 1), isDigit(end + 2), !isDigit(end + 3) {
            end += 3
            if end + 2 < characters.count, characters[end] == ":", isDigit(end + 1), isDigit(end + 2), !isDigit(end + 3) { end += 3 }
            return .other
        }
        let isStart = !digits.isEmpty && digits.count <= 3 && (digits == "0" || digits.first != "0")
        let dots = groups(after: "."), commas = groups(after: ",")
        if isStart, digits != "0", !dots.parts.isEmpty, dots.parts.allSatisfy({ $0.count == 3 }), !commasSeparate, dots.end < characters.count, characters[dots.end] == ",", isDigit(dots.end + 1) {
            // 1.500.000,25
            end = dots.end
            let decimals = groups(after: ",")
            guard decimals.parts.count == 1 else { end = start + digits.count; return .number(Decimal(string: digits, locale: posix) ?? 0, .number) }
            (digits, end, hasDecimals) = (digits + dots.parts.joined() + "." + decimals.parts[0], decimals.end, true)
        } else if isStart, digits != "0", dots.parts.count >= 2, dots.parts.allSatisfy({ $0.count == 3 }) {
            // 1.500.000
            (digits, end, hasDecimals) = (digits + dots.parts.joined(), dots.end, true)
        } else if !commasSeparate, !commas.parts.isEmpty {
            if isStart, digits != "0", commas.parts.allSatisfy({ $0.count == 3 }) {
                (digits, end) = (digits + commas.parts.joined(), commas.end)
            } else if commas.parts.count == 1, !isDot(commas.end) {
                // 483,25 can only be a decimal comma.
                (digits, end, hasDecimals) = (digits + "." + commas.parts[0], commas.end, true)
            }
        }
        if !hasDecimals, isDot(end) {
            digits += digits.isEmpty ? "0." : "."
            end += 1
            digits += digitRun()
            // 192.168.0.1
            if isDot(end) {
                while isDigit(end) || isDot(end) { end += 1 }
                return .other
            }
        } else if !hasDecimals, end < characters.count, characters[end] == ".", !(end + 1 < characters.count && characters[end + 1].isLetter) { end += 1 }
        // 1.5e6, but not 5 euros.
        if end < characters.count, characters[end] == "e" || characters[end] == "E" {
            let sign = end + 1 < characters.count && "+-".contains(characters[end + 1]) ? 1 : 0
            if isDigit(end + 1 + sign) {
                digits += "e" + (sign == 1 ? String(characters[end + 1]) : "")
                end += 1 + sign
                digits += digitRun()
            }
        }
        guard let value = Decimal(string: digits, locale: posix), !value.isNaN else { return .other }
        return .number(value, .number)
    }
}

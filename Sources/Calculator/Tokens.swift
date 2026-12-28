import Foundation

/// Why a line has no answer, in words for the user.
struct Problem: Error, Equatable {
    let message: String
    /// The line may simply be a note.
    var isMaybeText = false
    init(_ message: String, isMaybeText: Bool = false) { (self.message, self.isMaybeText) = (message, isMaybeText) }
}

struct Token: Equatable {
    enum Kind: Equatable { case number(Decimal, Value.Style), word, symbol }
    let kind: Kind
    let text: String
    /// In UTF-16, as text views count.
    let range: NSRange
    /// Nothing between it and the one before.
    let isAttached: Bool

    var isWord: Bool { kind == .word }
    func isSymbol(_ text: String) -> Bool { kind == .symbol && self.text == text }
}

enum Tokens {
    private static let posix = Locale(identifier: "en_US_POSIX")
    private static let same: [Character: String] = ["−": "-", "–": "-", "×": "*", "·": "*", "÷": "/"]

    static func read(_ text: String, from start: Int = 0) throws(Problem) -> [Token] {
        let characters = Array(text)
        var result: [Token] = [], at = 0, offset = start
        // For each open parenthesis, whether it holds the values of a function, where commas separate.
        var functions: [Bool] = []
        func isDigit(_ index: Int) -> Bool { index < characters.count && characters[index].isASCII && characters[index].isNumber }

        while at < characters.count {
            let first = characters[at], isAttached = at > 0 && !characters[at - 1].isWhitespace
            var end = at + 1
            var kind = Token.Kind.symbol, name = String(first)
            if first.isWhitespace { offset += first.utf16.count; at += 1; continue }
            if isDigit(at) || (first == "." && isDigit(at + 1)) {
                kind = try number(characters, at, &end, commasSeparate: functions.last == true)
                name = String(characters[at..<end])
            } else if first.isLetter || first == "_" {
                while end < characters.count, characters[end].isLetter || characters[end].isNumber || characters[end] == "_" || characters[end] == "’" || characters[end] == "'" { end += 1 }
                kind = .word
                name = String(characters[at..<end]).lowercased().replacing("’", with: "'")
            } else {
                name = same[first] ?? name
                if at + 1 < characters.count, "+-*/".contains(name), characters[at + 1] == "=" { name += "="; end += 1 } else if name == "*", at + 1 < characters.count, characters[at + 1] == "*" { name = "^"; end += 1 }
                guard ["+", "-", "*", "/", "^", "(", ")", "%", ",", "=", "+=", "-=", "*=", "/="].contains(name) else { throw Problem("“\(first)” has no meaning here.", isMaybeText: true) }
                if name == "(" { functions.append(result.last.map { $0.isWord && isAttached && Functions.names.contains($0.text) } ?? false) } else if name == ")" { _ = functions.popLast() }
            }
            let length = characters[at..<end].reduce(0) { $0 + $1.utf16.count }
            result.append(Token(kind: kind, text: name, range: NSRange(location: offset, length: length), isAttached: isAttached))
            offset += length
            at = end
        }
        return result
    }

    private static func number(_ characters: [Character], _ start: Int, _ end: inout Int, commasSeparate: Bool) throws(Problem) -> Token.Kind {
        func isDigit(_ index: Int) -> Bool { index < characters.count && characters[index].isASCII && characters[index].isNumber }
        end = start
        if characters[start] == "0", start + 2 < characters.count, let (radix, style) = [("x", (16, Value.Style.hex)), ("b", (2, .binary)), ("o", (8, .octal))].first(where: { $0.0 == characters[start + 1].lowercased() })?.1, characters[start + 2].isHexDigit {
            end = start + 2
            while end < characters.count, characters[end].isLetter || characters[end].isNumber || characters[end] == "_" { end += 1 }
            let digits = String(characters[(start + 2)..<end]).replacing("_", with: "")
            guard let value = Int64(digits, radix: radix) else { throw Problem("“\(String(characters[start..<end]))” isn’t a number the calculator can read.") }
            return .number(Decimal(value), style)
        }
        var digits = ""
        func digitRun() { while isDigit(end) || (end < characters.count && characters[end] == "_" && isDigit(end + 1)) { if characters[end] != "_" { digits.append(characters[end]) }; end += 1 } }
        digitRun()
        if !commasSeparate, end < characters.count, characters[end] == ",", isDigit(end + 1) {
            guard end - start <= 3 else { throw Problem("Put commas after every three digits, as in 1,500,000.") }
            while end < characters.count, characters[end] == ",", isDigit(end + 1) {
                guard isDigit(end + 2), isDigit(end + 3), !isDigit(end + 4) else { throw Problem("Put commas after every three digits, as in 1,500,000. A decimal point is a dot.") }
                digits += String(characters[(end + 1)...(end + 3)])
                end += 4
            }
        }
        if end < characters.count, characters[end] == ".", isDigit(end + 1) {
            digits += digits.isEmpty ? "0." : "."
            end += 1
            digitRun()
            if end < characters.count, characters[end] == ".", isDigit(end + 1) { throw Problem("Write thousands with commas, as in 1,500,000.") }
        } else if end < characters.count, characters[end] == ".", !(end + 1 < characters.count && characters[end + 1].isLetter) { end += 1 }
        // 1.5e6, but not 5 euros.
        if end < characters.count, characters[end] == "e" || characters[end] == "E" {
            let sign = end + 1 < characters.count && "+-".contains(characters[end + 1]) ? 1 : 0
            if isDigit(end + 1 + sign) {
                digits += "e" + (sign == 1 ? String(characters[end + 1]) : "")
                end += 1 + sign
                digitRun()
            }
        }
        guard let value = Decimal(string: digits, locale: posix), !value.isNaN else { throw Problem("This number is too large.") }
        return .number(value, .number)
    }
}

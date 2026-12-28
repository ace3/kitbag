import Foundation

/// A text in which each line is calculated on its own, from what the lines above it say.
///
///     # Trip                  a heading
///     Hotel: 3 * 120          360    a label is also a name
///     Food: 45 + 10%          49.5
///     sum                     409.5  up to the last empty line or heading
///     tax = 11%               11%
///     Hotel + tax             399.6  // a comment
public struct Sheet: Sendable, Equatable {
    public struct Line: Sendable, Equatable {
        public var value: Value?
        /// Why there is no answer, if the line looks like it should have one.
        public var problem: String?
        /// Where the line starts, in UTF-16.
        public var start = 0
    }

    public enum Mark: Sendable { case heading, comment, label, name }

    /// One for each line of the text, also for empty ones.
    public private(set) var lines: [Line] = []
    /// What to color, in UTF-16.
    public private(set) var marks: [(range: NSRange, mark: Mark)] = []

    public static func == (a: Sheet, b: Sheet) -> Bool { a.lines == b.lines }

    static let longestLine = 2_000

    public init(_ text: String) {
        var scope = Scope(), offset = 0
        // As text views split paragraphs.
        for line in text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" || $0 == "\r" || $0 == "\u{2029}" }) {
            var result = read(String(line), offset, &scope)
            result.start = offset
            lines.append(result)
            offset += line.utf16.count
            if line.endIndex < text.endIndex { offset += text[line.endIndex].utf16.count }
        }
    }

    private mutating func read(_ line: String, _ start: Int, _ scope: inout Scope) -> Line {
        var text = line[...]
        func range(_ part: Substring) -> NSRange {
            NSRange(location: start + line[..<part.startIndex].utf16.count, length: part.utf16.count)
        }
        if text.allSatisfy(\.isWhitespace) || text.first(where: { !$0.isWhitespace }) == "#" {
            if text.contains("#") { marks.append((range(text), .heading)) }
            (scope.block, scope.part) = (.init(), .init())
            return Line()
        }
        guard line.utf16.count <= Self.longestLine else { return Line() }
        if let comment = text.firstRange(of: "//") {
            marks.append((range(text[comment.lowerBound...]), .comment))
            text = text[..<comment.lowerBound]
        }
        var label: String?
        if let colon = text.firstIndex(of: ":"), text.first(where: { !$0.isWhitespace })?.isLetter == true, !text[..<colon].contains("=") {
            marks.append((range(text[...colon]), .label))
            label = (try? Tokens.read(String(text[..<colon]))).flatMap { Self.name($0[...]) }
            text = text[text.index(after: colon)...]
        }
        guard !text.allSatisfy(\.isWhitespace) else { return Line() }

        do throws(Problem) {
            var tokens = try Tokens.read(String(text), from: range(text).location)
            var names = label.map { [$0] } ?? [], change: String?
            // 5 + 3 =
            if tokens.last?.isSymbol("=") == true { tokens.removeLast() }
            if let index = tokens.firstIndex(where: { $0.kind == .symbol && $0.text.hasSuffix("=") }) {
                guard let name = Self.name(tokens[..<index]) else { throw Problem("Left of = goes a name, which starts with a letter.") }
                names.append(name)
                marks += tokens[..<index].map { ($0.range, .name) }
                if tokens[index].text != "=" {
                    change = String(tokens[index].text.first!)
                    guard scope.names[name] != nil else { throw Problem("“\(name)” isn’t defined above.") }
                }
                tokens.removeFirst(index + 1)
            }
            guard !tokens.isEmpty else { throw Problem("Something is missing at the end.") }
            var parser = Parser(tokens, scope)
            var value = try parser.result()
            if let change, let name = names.last {
                // The same rules as if it were written out, such as price += 10%.
                var outer = Scope()
                (outer.names["a"], outer.names["b"]) = (scope.names[name], value)
                var whole = Parser(try Tokens.read("a \(change) b"), outer)
                value = try whole.result()
            }
            marks += parser.names.map { ($0, .name) }
            for name in names { scope.names[name] = value }
            scope.previous = value
            // A rate among amounts isn't one of them.
            if !value.isPercent, !parser.isTotal {
                scope.block.sum += value.amount
                scope.block.count += 1
                scope.part.sum += value.amount
                scope.part.count += 1
            }
            if parser.isSubtotal { scope.part = .init() }
            return Line(value: value)
        } catch {
            // Words without any calculation are a note.
            let isNote = error.isMaybeText && !text.contains { "+*/^=%()×÷".contains($0) }
            return Line(problem: isNote ? nil : error.message)
        }
    }

    /// `nil` if it can't be one.
    private static func name(_ tokens: ArraySlice<Token>) -> String? {
        guard let first = tokens.first, first.isWord, tokens.count <= 8, tokens.allSatisfy({ $0.kind != .symbol }), !(tokens.count == 1 && Parser.reserved.contains(first.text)) else { return nil }
        return tokens.map(\.text).joined(separator: " ")
    }
}

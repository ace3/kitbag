import Foundation

/// A text in which each line is calculated on its own, from what the lines above it say.
///
///     # Trip                  a heading
///     Hotel: 3 * 120          360    a label is also a name
///     Food: 45 + 10%          49.5
///     sum                     409.5  up to the last empty line or heading
///     tax = 11%               11%
///     Hotel + tax             399.6  // a comment
///     taxi about 25           25     words the calculator doesn't know are left out
///     line2 * 2               720    the answer of the second line
public struct Sheet: Sendable, Equatable {
    public struct Line: Sendable, Equatable {
        public var value: Value?
        /// Why there is no answer, if the line looks like it should have one.
        public var problem: String?
        /// Where the line starts, in UTF-16.
        public var start = 0
        /// Is part of the sheet's total: an amount that isn't a name's value, a total of other lines, or used by a later line.
        public var counts = false
    }

    /// `line3` in a line: the answer of the third line.
    public struct Reference: Sendable, Equatable {
        public var range: NSRange
        /// The line it points to, counted from 0. `nil` if there is no such line above.
        public var line: Int?
        public var value: Value?
    }

    /// What the answers of some lines come to. In their unit, if they have one that goes for all.
    public struct Summary: Sendable, Equatable {
        public var sum: Value
        public var count: Int
        public var average: Value
        public var median: Value
    }

    /// What every sheet can use: names, and what one currency is worth in another.
    public struct Shared: Sendable, Equatable {
        public var names: [String: Value] = [:]
        public var rates = Rates()
        public init() {}
    }

    public enum Mark: Sendable { case heading, comment, label, name, ignored }

    /// One for each line of the text, also for empty ones.
    public private(set) var lines: [Line] = []
    /// What to color, in UTF-16.
    public private(set) var marks: [(range: NSRange, mark: Mark)] = []
    public private(set) var references: [Reference] = []
    /// Where a name is used, and what it stands for there.
    public private(set) var uses: [(range: NSRange, value: Value)] = []
    /// Every name after the last line, with the ones it was given.
    public private(set) var names: [String: Value] = [:]
    /// The currencies the sheet named and their rates, with the ones it was given.
    public private(set) var rates = Rates()
    /// For other sheets to use.
    public var shared: Shared {
        var shared = Shared()
        (shared.names, shared.rates) = (names, rates)
        return shared
    }

    public static func == (a: Sheet, b: Sheet) -> Bool { a.lines == b.lines && a.references == b.references }

    static let longestLine = 2_000

    /// `names` are those from elsewhere, which every line can use.
    public init(_ text: String, names: [String: Value] = [:]) {
        var shared = Shared()
        shared.names = names
        self.init(text, shared: shared)
    }

    public init(_ text: String, shared: Shared) {
        var scope = Scope(names: shared.names, rates: shared.rates), offset = 0
        // As text views split paragraphs.
        for line in text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" || $0 == "\r" || $0 == "\u{2029}" }) {
            var result = read(String(line), offset, &scope)
            result.start = offset
            lines.append(result)
            offset += line.utf16.count
            if line.endIndex < text.endIndex { offset += text[line.endIndex].utf16.count }
        }
        (names, rates) = (scope.names, scope.rates)
    }

    /// Of the lines that count, or of every amount among `chosen`. `nil` if there is none, or if their units don't add up.
    public func summary(of chosen: Range<Int>? = nil) -> Summary? {
        let values: [Value] = (chosen.map { $0.clamped(to: 0..<lines.count) } ?? 0..<lines.count).compactMap { index in
            guard let value = lines[index].value, !value.isPercent, !value.isTruth, chosen != nil || lines[index].counts else { return nil }
            return value
        }
        guard !values.isEmpty else { return nil }
        // In the first unit there is. Grams and dollars come to nothing that can be said.
        let unit = values.lazy.compactMap(\.unit).first
        var amounts = values.map(\.amount)
        if let unit {
            for (index, value) in values.enumerated() {
                guard let own = value.unit, own != unit else { continue }
                guard let same = rates.convert(value.amount, from: own, to: unit) else { return nil }
                amounts[index] = same
            }
        }
        let sum = amounts.reduce(0, +)
        return Summary(sum: Value(amount: sum, unit: unit), count: amounts.count, average: Value(amount: sum / Decimal(amounts.count), unit: unit), median: Value(amount: Functions.median(amounts), unit: unit))
    }

    private mutating func read(_ line: String, _ start: Int, _ scope: inout Scope) -> Line {
        var text = line[...]
        func range(_ part: Substring) -> NSRange {
            NSRange(location: start + line[..<part.startIndex].utf16.count, length: part.utf16.count)
        }
        let isDivider = text.count(where: { !$0.isWhitespace }) > 1 && text.allSatisfy { $0.isWhitespace || "-−–—_=*~".contains($0) }
        if text.allSatisfy(\.isWhitespace) || text.first(where: { !$0.isWhitespace }) == "#" || isDivider {
            if text.contains("#") { marks.append((range(text), .heading)) } else if isDivider { marks.append((range(text), .comment)) }
            (scope.block, scope.part) = (.init(), .init())
            return Line()
        }
        guard line.utf16.count <= Self.longestLine else { return Line() }
        if let comment = Self.comment(in: text) {
            marks.append((range(text[comment...]), .comment))
            text = text[..<comment]
        }
        var label: String?
        if let colon = Self.labelEnd(in: text) {
            marks.append((range(text[...colon]), .label))
            label = Self.name(Tokens.read(String(text[..<colon]))[...])
            text = text[text.index(after: colon)...]
        }
        let tokens = Tokens.read(String(text), from: range(text).location)
        for token in tokens where token.kind == .other && token.text == "\"" { marks.append((token.range, .comment)) }
        return statement(tokens, label, &scope, canBranch: true)
    }

    /// Where a comment starts: at `//`, or at an arrow such as `<--` or `->`.
    private static func comment(in text: Substring) -> Substring.Index? {
        var dashes: Substring.Index?
        for index in text.indices {
            let character = text[index], next = text.index(after: index)
            let isDash = character == "-" || character == "−"
            if isDash, dashes == nil { dashes = index }
            if character == ">", let dashes { return dashes }
            if !isDash { dashes = nil }
            guard next < text.endIndex else { break }
            if character == "/", text[next] == "/" { return index }
            if character == "<", text[next] == "-" || text[next] == "−" { return index }
        }
        return nil
    }

    /// The colon of `Rent: 500`. Not the one of 15:30.
    private static func labelEnd(in text: Substring) -> Substring.Index? {
        guard text.first(where: { !$0.isWhitespace })?.isLetter == true, let colon = text.firstIndex(of: ":"), !text[..<colon].contains("=") else { return nil }
        let after = text.index(after: colon)
        if colon > text.startIndex, text[text.index(before: colon)].isNumber, after < text.endIndex, text[after].isNumber { return nil }
        return colon
    }

    /// `price = 20`, `price += 5`, `if price > 10 then fee = 2 else fee = 1`, or a calculation alone.
    private mutating func statement(_ all: [Token], _ label: String?, _ scope: inout Scope, canBranch: Bool) -> Line {
        var tokens = all
        if canBranch, tokens.first?.isWord == true, tokens[0].text == "if", let then = tokens.firstIndex(where: { $0.isWord && $0.text == "then" }) {
            let other = tokens.firstIndex { $0.isWord && $0.text == "else" } ?? tokens.count
            guard then < other else { return Line() }
            let asked = evaluate(Array(tokens[1..<then]), scope)
            note(asked)
            guard let condition = asked.value, condition.isTruth else { return Line(problem: asked.value == nil ? asked.problem : "After “if” goes a comparison, as in price > 100.") }
            (marks, uses) = (marks + asked.marks, uses + asked.uses)
            let chosen = Array(condition.amount != 0 ? tokens[(then + 1)..<other] : tokens[min(other + 1, tokens.count)...])
            return chosen.isEmpty ? Line() : statement(chosen, label, &scope, canBranch: false)
        }
        var names = label.map { [$0] } ?? [], change: String?, isDeclared = false
        /// `1 COIN = 1.25 USDC` says what a currency is worth.
        var priced: (amount: Decimal, word: Token)?
        // 5 + 3 =
        if tokens.last?.isSymbol("=") == true { tokens.removeLast() }
        let signs = tokens.indices.filter { tokens[$0].kind == .symbol && ["=", "+=", "-=", "*=", "/="].contains(tokens[$0].text) }
        if let first = signs.first, let last = signs.last {
            if let name = Self.name(tokens[..<first]) {
                if tokens[first].text != "=" {
                    guard scope.names[name] != nil else { return Line(problem: "“\(name)” isn’t defined above.") }
                    change = String(tokens[first].text.first!)
                }
                names.append(name)
                isDeclared = true
                marks.append((NSUnionRange(tokens[0].range, tokens[first - 1].range), .name))
            } else if first == 2, first == last, tokens[2].text == "=", case .number(let amount, _) = tokens[0].kind, amount > 0, tokens[1].isWord {
                // Of a currency the calculator knows, or of a word it doesn't know.
                let word = tokens[1]
                if scope.rates.unit(word.text).map({ $0.kind == .money }) ?? !Words.known.contains(word.text) { priced = (amount, word) }
            }
            // In a = b = c, the last part is the answer.
            tokens.removeFirst(last + 1)
        }
        guard !tokens.isEmpty else { return Line() }

        var found = evaluate(tokens, scope)
        note(found)
        if let change, let name = names.last, let old = scope.names[name], let value = found.value {
            // The same rules as if it were written out, such as price += 10%.
            let sign = Token(kind: .symbol, text: change, raw: change, range: NSRange(), isAttached: false)
            var whole = Parser([Token(kind: .value(old), text: "", raw: "", range: NSRange(), isAttached: false), sign, Token(kind: .value(value), text: "", raw: "", range: NSRange(), isAttached: false)], scope)
            do throws(Problem) { found.value = try whole.result() } catch { (found.value, found.problem) = (nil, error.message) }
        }
        guard let value = found.value else { return Line(problem: found.problem) }
        (marks, uses) = (marks + found.marks, uses + found.uses)
        for name in names { scope.names[name] = value }
        if let priced, let unit = value.unit, unit.kind == .money, value.amount > 0 {
            let own = scope.rates.unit(priced.word.text) ?? Unit(name: priced.word.raw, kind: .money)
            if own != unit {
                scope.rates.units[priced.word.text] = own
                scope.rates.set(priced.amount, own, as: value.amount, unit)
                isDeclared = true
                marks.append((NSUnionRange(all[0].range, priced.word.range), .name))
            }
        }
        scope.previous = value
        // A rate among amounts isn't one of them.
        let isAmount = !value.isPercent && !value.isTruth && !found.isTotal
        if isAmount {
            scope.block.add(value, scope.rates)
            scope.part.add(value, scope.rates)
        }
        if found.isSubtotal { scope.part = .init() }
        return Line(value: value, counts: isAmount && !isDeclared)
    }

    /// Keeps the references of a calculation, also if it has no answer. A line that another one uses isn't counted twice.
    private mutating func note(_ found: Found) {
        references += found.references
        for case let line? in found.references.map(\.line) { lines[line].counts = false }
    }

    /// `nil` if it can't be one.
    private static func name(_ tokens: ArraySlice<Token>) -> String? {
        guard let first = tokens.first, tokens.count <= 8, tokens.contains(where: \.isWord), let key = key(tokens) else { return nil }
        // 2400g, but not 100 grams
        guard first.isWord || (tokens.count == 2 && tokens.last!.isAttached) else { return nil }
        guard !(tokens.count == 1 && Words.reserved.contains(first.text)) else { return nil }
        return key
    }

    /// What these are called as a name: `monthly rent`, `eth-usd`. `nil` if they can't be one.
    private static func key(_ tokens: ArraySlice<Token>) -> String? {
        var key = "", isJoined = true
        for token in tokens {
            if token.isSymbol("-") {
                guard token.isAttached, !isJoined else { return nil }
                (key, isJoined) = (key + "-", true)
            } else {
                guard token.isWord || token.isNumber, !isJoined || key.isEmpty || token.isAttached else { return nil }
                (key, isJoined) = (key + (isJoined ? "" : " ") + token.text, false)
            }
        }
        return isJoined ? nil : key
    }

    // MARK: One calculation

    private struct Found {
        var value: Value?
        var problem: String?
        var isTotal = false
        var isSubtotal = false
        var marks: [(range: NSRange, mark: Mark)] = []
        var references: [Reference] = []
        var uses: [(range: NSRange, value: Value)] = []
    }

    /// Tries it as written, then without the words it doesn't know, then with the numbers alone.
    private func evaluate(_ tokens: [Token], _ scope: Scope) -> Found {
        let filled = Self.resolve(tokens, scope, lines)
        let (resolved, names) = (filled.tokens, filled.uses.map(\.range))
        if let problem = filled.problem { return Found(problem: problem, references: filled.references) }
        let hasValue = resolved.indices.contains { index in
            let token = resolved[index]
            guard token.isWord else { return token.isNumber || token.isValue }
            return Words.totals.contains(token.text) || Words.constants[token.text] != nil || token.text.hasPrefix("prev") || (Functions.names.contains(token.text) && index + 1 < resolved.count && resolved[index + 1].isSymbol("("))
        }
        func attempt(_ kept: [Token], _ left: [NSRange]) throws(Problem) -> Found {
            var parser = Parser(Self.tidied(kept), scope)
            let value = try parser.result()
            return Found(value: value, isTotal: parser.isTotal, isSubtotal: parser.isSubtotal, marks: (names + parser.names).map { ($0, .name) } + (left + parser.ignored).map { ($0, .ignored) },
                         references: filled.references, uses: filled.uses)
        }
        let known = Self.known(resolved, scope.rates)
        let isClean = known.kept.count == resolved.count
        // "Total so far" is a note, not the total.
        guard isClean || resolved.contains(where: { $0.isNumber || $0.isValue || ($0.isWord && ["true", "false"].contains($0.text)) }), !known.hasUnknownCall else { return Found(references: filled.references) }
        let problem: Problem
        do throws(Problem) { return try attempt(known.kept, known.left) } catch { problem = error }
        if !(isClean && problem.isFinal) {
            // Words that have a meaning, but not here: "3 on Monday".
            func hasUnit(_ index: Int) -> Bool { index < resolved.count && !resolved[index - 1].isWord && Units.unit(at: index, in: resolved, scope.rates) != nil }
            let bare = resolved.enumerated().filter { index, token in
                !token.isWord && token.kind != .other || (token.isWord && Functions.names.contains(token.text) && index + 1 < resolved.count && resolved[index + 1].isSymbol("("))
                    || (index > 0 && hasUnit(index)) || Units.sign(at: index, in: resolved) != nil
            }.map(\.element)
            let words = resolved.filter(\.isWord).map(\.range)
            if bare.count < known.kept.count, let found = try? attempt(bare, words) { return found }
            // A name before a number is its label: "rate 0.5".
            let numbers = bare.filter { !$0.isValue }
            if numbers.count < bare.count, let found = try? attempt(numbers, words) { return found }
            // Of several numbers that don't go together, the one with a unit: "day 3, got 0.5 BNB".
            let amounts = resolved.indices.filter { resolved[$0].isNumber && (hasUnit($0 + 1) || ($0 > 0 && Units.sign(at: $0 - 1, in: resolved) != nil)) }
            if !isClean, amounts.count == 1, let index = amounts.first {
                let part = Array(resolved[(hasUnit(index + 1) ? index : index - 1)...(hasUnit(index + 1) ? index + 1 : index)])
                if let found = try? attempt(part, words.filter { range in !part.contains { $0.range == range } }) { return found }
            }
        }
        return Found(problem: isClean && hasValue ? problem.message : nil, references: filled.references)
    }

    private struct Filled {
        var tokens: [Token]
        var uses: [(range: NSRange, value: Value)] = []
        var references: [Reference] = []
        /// Why a reference has nothing to give.
        var problem: String?
    }

    /// The number in `line3`, if this is such a word.
    static func lineNumber(_ word: String) -> Int? {
        guard word.hasPrefix("line"), word.count > 4, word.count <= 10, word.dropFirst(4).allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return Int(word.dropFirst(4))
    }

    /// Puts what a name or `line3` stands for in its place. The longest name that starts at a word wins, and it can have several words.
    private static func resolve(_ tokens: [Token], _ scope: Scope, _ above: [Line]) -> Filled {
        guard !scope.names.isEmpty || tokens.contains(where: { $0.isWord && $0.text.hasPrefix("line") }) else { return Filled(tokens: tokens) }
        var filled = Filled(tokens: []), at = 0
        filled.tokens.reserveCapacity(tokens.count)
        while at < tokens.count {
            var count = tokens[at].isWord || tokens[at].isNumber ? min(8, tokens.count - at) : 0
            while count > 0 {
                let part = tokens[at..<(at + count)]
                if count > 1 || tokens[at].isWord, let key = key(part), let value = scope.names[key] {
                    let range = NSUnionRange(part.first!.range, part.last!.range)
                    filled.tokens.append(Token(kind: .value(value), text: "", raw: part.map(\.raw).joined(separator: " "), range: range, isAttached: part.first!.isAttached))
                    filled.uses.append((range, value))
                    break
                }
                count -= 1
            }
            if count == 0, tokens[at].isWord, let number = lineNumber(tokens[at].text) {
                let token = tokens[at], value = number > 0 && number <= above.count ? above[number - 1].value : nil
                filled.references.append(Reference(range: token.range, line: value == nil ? nil : number - 1, value: value))
                if let value {
                    filled.tokens.append(Token(kind: .value(value), text: "", raw: token.raw, range: token.range, isAttached: token.isAttached))
                } else if filled.problem == nil {
                    filled.problem = number == 0 ? "The line it pointed to was deleted." : number > above.count ? "Line \(number) isn’t above this line." : "Line \(number) has no answer."
                }
            } else if count == 0 { filled.tokens.append(tokens[at]) }
            at += max(count, 1)
        }
        return filled
    }

    /// Without what the calculator doesn't read: unknown words, signs such as `@`, and comments in parentheses.
    private static func known(_ tokens: [Token], _ rates: Rates) -> (kept: [Token], left: [NSRange], hasUnknownCall: Bool) {
        func isUnknown(_ index: Int) -> Bool {
            let token = tokens[index]
            guard token.isWord else { return token.kind == .other }
            // 350 g, $5
            if Units.unit(at: index, in: tokens, rates) != nil || Units.sign(at: index, in: tokens) != nil { return false }
            if token.isAttached, index > 0, tokens[index - 1].isNumber, Words.shortScales[token.raw] != nil { return false }
            return !Words.known.contains(token.text)
        }
        var drop = tokens.indices.map(isUnknown)
        guard drop.contains(true) else { return (tokens, [], false) }
        // A function the calculator doesn't have: price(3).
        let hasUnknownCall = tokens.indices.dropFirst().contains { tokens[$0].isSymbol("(") && tokens[$0].isAttached && tokens[$0 - 1].isWord && drop[$0 - 1] }
        // (for the trip): parentheses that start with a word the calculator doesn't know, or hold no number, are a comment.
        func isComment(_ start: Int, _ end: Int) -> Bool {
            guard start < end, (start..<end).contains(where: { tokens[$0].isWord && drop[$0] }) else { return false }
            return (tokens[start].isWord && drop[start]) || !(start..<end).contains { tokens[$0].isNumber || tokens[$0].isValue }
        }
        var open: [Int] = [], at = 0
        while at < tokens.count {
            if tokens[at].isSymbol("(") { open.append(at) } else if tokens[at].isSymbol(")"), let start = open.popLast(), open.isEmpty {
                let isCall = start > 0 && tokens[start - 1].isWord && Functions.names.contains(tokens[start - 1].text)
                if !isCall, isComment(start + 1, at) { for index in start...at { drop[index] = true } }
            }
            at += 1
        }
        if let start = open.first, isComment(start + 1, tokens.count) { for index in start..<tokens.count { drop[index] = true } }
        // NT-1 is one word.
        for index in tokens.indices where drop[index] && tokens[index].isWord {
            var next = index + 1
            while next + 1 < tokens.count, tokens[next].isSymbol("-"), tokens[next].isAttached, tokens[next + 1].isAttached, tokens[next + 1].isWord || tokens[next + 1].isNumber {
                (drop[next], drop[next + 1]) = (true, true)
                next += 2
            }
        }
        // A sign between two words that are left out goes with them: "fish - chips 12".
        for index in tokens.indices.dropFirst().dropLast() where tokens[index].kind == .symbol && !drop[index] && !["(", ")"].contains(tokens[index].text) {
            if drop[index - 1], drop[index + 1], tokens[index - 1].kind != .symbol, tokens[index + 1].kind != .symbol { drop[index] = true }
        }
        return (tokens.indices.filter { !drop[$0] }.map { tokens[$0] }, tokens.indices.filter { drop[$0] && tokens[$0].isWord }.map { tokens[$0].range }, hasUnknownCall)
    }

    /// Forgives what is easy to guess: a `+` at the end, a `(` without its `)`.
    private static func tidied(_ tokens: [Token]) -> [Token] {
        var result: [Token] = [], depth = 0
        for token in tokens {
            if token.isSymbol("(") { depth += 1 } else if token.isSymbol(")") {
                guard depth > 0 else { continue }
                depth -= 1
            }
            result.append(token)
        }
        let leading: Set<String> = ["*", "/", "^", ",", "%", "!", "<", ">", "<=", ">=", "==", "!=", "&", "|", "&&", "||", "<<", ">>", "=", "+=", "-=", "*=", "/="]
        let trailing = leading.subtracting(["%", "!"]).union(["+", "-", "(", "√"])
        func isJoin(_ token: Token) -> Bool { token.isWord && Words.operators.contains(token.text) }
        var isChanged = true
        while isChanged, !result.isEmpty {
            isChanged = false
            let isQuestion = result.count > 1 && result.last!.text == "x" && ["as", "what"].contains(result[result.count - 2].text)
            if let last = result.last, (last.kind == .symbol && trailing.contains(last.text)) || (isJoin(last) && !isQuestion) {
                if last.isSymbol("(") { depth -= 1 }
                result.removeLast()
                isChanged = true
            } else if let first = result.first, (first.kind == .symbol && leading.contains(first.text)) || (isJoin(first) && first.text != "minus" && first.text != "plus") {
                result.removeFirst()
                isChanged = true
            } else if let index = result.indices.dropLast().first(where: { result[$0].isSymbol("(") && result[$0 + 1].isSymbol(")") && !($0 > 0 && result[$0 - 1].isWord && Functions.names.contains(result[$0 - 1].text)) }) {
                result.removeSubrange(index...(index + 1))
                isChanged = true
            }
        }
        guard depth > 0, let last = result.last else { return result }
        return result + Array(repeating: Token(kind: .symbol, text: ")", raw: ")", range: NSRange(location: last.range.upperBound, length: 0), isAttached: true), count: depth)
    }
}

extension Sheet {
    /// The line with `to 2 dp` or the like at its end, before a comment, in place of one that was there. `nil` takes it away.
    public static func line(_ line: String, written phrase: String?) -> String {
        let text = line[...], split = comment(in: text) ?? text.endIndex
        var body = String(text[..<split]), gap = ""
        while let last = body.last, last.isWhitespace { gap = String(last) + gap; body.removeLast() }
        body.replace(/\s+(to\s+\d+\s+(dp|digits|decimals)|as\s+sci(entific)?)$/.ignoresCase(), with: "")
        guard !body.allSatisfy(\.isWhitespace) else { return line }
        if let phrase { body += " " + phrase }
        return split == text.endIndex ? body : body + (gap.isEmpty ? " " : gap) + String(text[split...])
    }
}

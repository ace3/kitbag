import Foundation

/// The words the calculator reads. Any other word is left out, unless the user gave it as a name.
enum Words {
    static let totals: Set<String> = ["sum", "total", "subtotal", "average", "avg", "count"]
    /// Words with a job, which can't be names on their own.
    static let reserved: Set<String> = ["of", "off", "on", "as", "is", "what", "in", "to", "prev", "previous", "if", "then", "else", "unless", "and", "or", "true", "false"]
    static let pi = Decimal(string: "3.14159265358979323846264338327950288419")!
    static let constants: [String: Decimal] = ["pi": pi, "π": pi, "tau": pi * 2, "τ": pi * 2, "phi": Decimal(string: "1.61803398874989484820458683436563811772")!, "e": Decimal(string: "2.71828182845904523536028747135266249775")!]
    static let styles: [String: Value.Style] = ["hex": .hex, "hexadecimal": .hex, "binary": .binary, "octal": .octal, "decimal": .number, "dec": .number, "number": .number]
    /// Directly after a number, as typed: 5k, 2M.
    static let shortScales: [String: Decimal] = ["k": 1_000, "K": 1_000, "m": 1_000_000, "M": 1_000_000, "bn": 1_000_000_000, "B": 1_000_000_000, "G": 1_000_000_000, "T": 1_000_000_000_000, "tn": 1_000_000_000_000]
    static let scales: [String: Decimal] = ["ten": 10, "hundred": 100, "thousand": 1_000, "million": 1_000_000, "billion": 1_000_000_000, "trillion": 1_000_000_000_000]
    /// Between two values.
    static let operators: Set<String> = ["plus", "minus", "times", "x", "mod", "and", "or", "xor", "of", "off", "on"]
    private static let others: Set<String> = [
        "a", "an", "the", "x", "by", "divided", "multiplied", "power", "root", "square", "cube", "base", "between", "from", "half", "mean", "median", "standard", "deviation",
        "larger", "greater", "smaller", "lesser", "midpoint", "halfway", "clamp", "remainder", "permutation", "permutations", "combination", "combinations",
        "rounded", "up", "down", "nearest", "dp", "digits", "digit", "decimals", "places", "base", "sci", "scientific", "fraction", "multiplier", "multiple", "degrees", "degree", "deg",
    ]
    static let known = reserved.union(totals).union(operators).union(["percent"]).union(constants.keys).union(styles.keys).union(scales.keys).union(others).union(Functions.names)
}

/// What a line can use from the lines above it.
struct Scope {
    var names: [String: Value] = [:]
    /// The currencies the sheet named, and what one is worth in another.
    var rates = Rates()
    struct Total {
        var sum = Decimal(), count = 0
        /// What the answers in it are counted in: the first unit there is.
        var unit: Unit?
        /// The unit of an answer that can't be added to the others.
        var other: Unit?

        mutating func add(_ value: Value, _ rates: Rates) {
            var amount = value.amount
            if let own = unit, let new = value.unit, own != new {
                if let same = rates.convert(amount, from: new, to: own) { amount = same } else if other == nil { other = new }
            } else if unit == nil { unit = value.unit }
            sum += amount
            count += 1
        }
    }
    /// The answers since the last empty line or heading.
    var block = Total()
    /// Those since the last `subtotal`.
    var part = Total()
    var previous: Value?
}

/// Reads one calculation, already without its label and comment, and with the user's names filled in.
struct Parser {
    private let tokens: [Token]
    private let scope: Scope
    private var at = 0
    private var depth = 0
    /// Where the stack was when the calculation started.
    private var base: UInt = 0
    /// Uses `sum` or the like, so later totals leave it out.
    private(set) var isTotal = false
    private(set) var isSubtotal = false
    /// Words that stand for an answer above: `sum`, `prev`.
    private(set) var names: [NSRange] = []
    /// Words after the calculation, which were left out.
    private(set) var ignored: [NSRange] = []

    init(_ tokens: [Token], _ scope: Scope) { (self.tokens, self.scope) = (tokens, scope) }

    private var next: Token? { at < tokens.count ? tokens[at] : nil }
    private func word(_ offset: Int = 0) -> String? { at + offset < tokens.count && tokens[at + offset].isWord ? tokens[at + offset].text : nil }

    private mutating func take(_ symbol: String) -> Bool {
        guard next?.isSymbol(symbol) == true else { return false }
        at += 1
        return true
    }

    private mutating func takeWord(_ words: String...) -> Bool {
        guard let word = word(), words.contains(word) else { return false }
        at += 1
        return true
    }

    /// All of them, one after the other, or none.
    private mutating func takeWords(_ words: String...) -> Bool {
        guard words.indices.allSatisfy({ word($0) == words[$0] }) else { return false }
        at += words.count
        return true
    }

    private mutating func takePercent() -> Bool { take("%") || takeWord("percent") }
    private mutating func takeMultiplier() -> Bool { takeWord("x", "multiplier", "multiple") }
    private mutating func takeRelation() -> String? { ["of", "off", "on"].first { takeWord($0) } }

    static func startsValue(_ token: Token) -> Bool { token.isNumber || token.isValue || token.isSymbol("(") || token.isSymbol("-") }
    private var startsValue: Bool { next.map(Self.startsValue) ?? false }

    mutating func result() throws(Problem) -> Value {
        guard !tokens.isEmpty else { throw Problem("Something is missing at the end.") }
        base = Self.stack()
        var value = try logic()
        // true if income > expenses
        if word() == "if" || word() == "unless" {
            let isUnless = word() == "unless"
            at += 1
            let condition = try logic()
            guard condition.isTruth else { throw Problem("After “if” goes a comparison, as in price > 100.", isFinal: true) }
            if (condition.amount != 0) == isUnless {
                guard value.isTruth else { throw Problem("The condition isn’t met, so there is no answer.", isFinal: true) }
                value = .truth(value.amount == 0)
            }
        }
        while let changed = try converted(value) { value = changed }
        if let next {
            guard tokens[at...].allSatisfy(\.isWord) else {
                throw Problem(next.isSymbol(")") ? "There is a ) without its (." : "“\(next.raw)” doesn’t fit here.")
            }
            ignored = tokens[at...].map(\.range)
            at = tokens.count
        }
        return try checked(value)
    }

    private func checked(_ value: Value) throws(Problem) -> Value {
        guard !value.amount.isNaN else { throw Problem("This number is too large.", isFinal: true) }
        return value
    }

    /// Each level takes some of the stack, so there is an end. A thread that isn't the main one has 512 KB.
    private mutating func enter() throws(Problem) {
        guard depth < 40, base &- Self.stack() < 300_000 else { throw Self.tooDeep }
        depth += 1
    }

    private static let tooDeep = Problem("There are too many parts in each other.", isFinal: true)
    private static let noEnd = Problem("A ) is missing.")

    /// About where the stack is now.
    @inline(never) private static func stack() -> UInt {
        var marker = 0
        return withUnsafeMutablePointer(to: &marker) { UInt(bitPattern: $0) }
    }

    // MARK: Written another way

    /// `255 in hex`, `1/3 to 2 dp`, `5.5 rounded up`, `37 to nearest 10`. `nil` if nothing like it follows.
    private mutating func converted(_ value: Value) throws(Problem) -> Value? {
        let start = at
        if takeWord("in", "to", "as") {
            // 5 kg in g, 2 COIN to USDC
            if let unit = Units.unit(at: at, in: tokens, scope.rates), value.style == .number {
                at += 1
                guard let own = value.unit, own != unit else { return Value(amount: value.amount, places: value.places, unit: unit) }
                guard let amount = scope.rates.convert(value.amount, from: own, to: unit) else { throw Self.apart(own, unit) }
                return try checked(Value(amount: amount, unit: unit))
            }
            if word() == "a" || word() == "an" { at += 1 }
            if let style = word().flatMap({ Words.styles[$0] }) {
                at += 1
                return try styled(value, style)
            }
            if word() == "base", at + 1 < tokens.count, case .number(let base, _) = tokens[at + 1].kind, let style: Value.Style = [2: .binary, 8: .octal, 10: .number, 16: .hex][base] {
                at += 2
                return try styled(value, style)
            }
            if takePercent() { return Value(amount: value.plain * 100, style: .percent) }
            if takeWord("sci", "scientific") { return Value(amount: value.plain, style: .scientific) }
            if takeWord("fraction") { return Value(amount: value.plain, style: .fraction) }
            if takeMultiplier() { return Value(amount: value.plain, style: .multiplier) }
            // 1/3 to 2 dp
            if case .number(let count, _)? = next?.kind, let unit = word(1), ["dp", "digits", "digit", "decimals", "decimal"].contains(unit), count.isWhole, count <= Decimal(Format.mostPlaces) {
                at += 2
                if unit == "decimal" { _ = takeWord("places") }
                var result = value
                result.places = NSDecimalNumber(decimal: count).intValue
                result.amount = value.amount.rounded(result.places!)
                return result
            }
            at = start
        }
        var mode = NSDecimalNumber.RoundingMode.plain, isRounded = false
        if takeWord("rounded") {
            isRounded = true
            if takeWord("up") { mode = .up } else if takeWord("down") { mode = .down }
        }
        var result = value
        if takeWords("to", "nearest") {
            let step: Decimal
            if let word = word(), let scale = Words.scales[word] { (step, at) = (scale, at + 1) } else { step = try unary().plain }
            guard step > 0 else { throw Problem("Round to the nearest number above zero.", isFinal: true) }
            result.amount = (value.amount / step).rounded(0, mode) * step
        } else if isRounded { result.amount = value.amount.rounded(0, mode) } else { return nil }
        return try checked(result)
    }

    private func styled(_ value: Value, _ style: Value.Style) throws(Problem) -> Value {
        guard style == .number || value.plain.isWhole && abs(value.plain) <= Decimal(Int64.max) else { throw Problem("Only whole numbers can be written this way.", isFinal: true) }
        return Value(amount: value.plain, style: style)
    }

    // MARK: True or false

    // The functions that call each other for every parenthesis only look ahead and leave the work to another one,
    // so that each takes little of the stack.

    private mutating func logic() throws(Problem) -> Value {
        let value = try comparison()
        guard let next, next.isSymbol("&&") || next.isSymbol("||") || (next.isWord && (next.text == "and" || next.text == "or")) else { return value }
        return try joined(value)
    }

    private mutating func joined(_ first: Value) throws(Problem) -> Value {
        var value = first
        while true {
            // In capitals they work on bits, as & and | do.
            let isBits = next.map { $0.isWord && ["AND", "OR"].contains($0.raw) } ?? false
            let isAnd = take("&&") || takeWord("and")
            guard isAnd || take("||") || takeWord("or") else { return value }
            let right = try comparison()
            if isBits { value = try bitwise(value, right, isAnd ? "&" : "|") } else {
                guard value.isTruth, right.isTruth else { throw Problem("“and” and “or” go between comparisons, as in a > 1 and a < 5.") }
                value = .truth(isAnd ? value.amount != 0 && right.amount != 0 : value.amount != 0 || right.amount != 0)
            }
        }
    }

    private static let comparisons: Set<String> = ["<", ">", "<=", ">=", "==", "!="]

    private mutating func comparison() throws(Problem) -> Value {
        let value = try bits()
        guard let sign = next, sign.kind == .symbol, Self.comparisons.contains(sign.text) else { return value }
        return try weighed(value, sign.text)
    }

    private mutating func weighed(_ value: Value, _ sign: String) throws(Problem) -> Value {
        at += 1
        let (a, b) = (value.plain, try like(value, try bits()).plain)
        return .truth(sign == "<" ? a < b : sign == ">" ? a > b : sign == "<=" ? a <= b : sign == ">=" ? a >= b : (a == b) == (sign == "=="))
    }

    /// `&`, `|` and `xor`, and under them `<<` and `>>`.
    private mutating func bits() throws(Problem) -> Value {
        let value = try phrase()
        guard let next, next.kind == .symbol ? ["&", "|", "<<", ">>"].contains(next.text) : next.isWord && next.text == "xor" else { return value }
        return try mixed(value)
    }

    private mutating func mixed(_ first: Value) throws(Problem) -> Value {
        var value = try shifted(first)
        while true {
            guard let sign = take("&") ? "&" : take("|") ? "|" : takeWord("xor") ? "^" : nil else { return value }
            value = try bitwise(value, try shifted(try phrase()), sign)
        }
    }

    private mutating func shifted(_ first: Value) throws(Problem) -> Value {
        var value = first
        while true {
            guard let sign = take("<<") ? "<<" : take(">>") ? ">>" : nil else { return value }
            value = try bitwise(value, try phrase(), sign)
        }
    }

    private func bitwise(_ a: Value, _ b: Value, _ sign: String) throws(Problem) -> Value {
        let (left, right) = (try Functions.integer(a.plain), try Functions.integer(b.plain))
        let result: Int64
        switch sign {
        case "&": result = left & right
        case "|": result = left | right
        case "^": result = left ^ right
        default:
            guard right >= 0, right < 63 else { throw Problem("Shift by 0 to 62 places.", isFinal: true) }
            let (shifted, isTooLarge) = sign == "<<" ? left.multipliedReportingOverflow(by: 1 << right) : (left >> right, false)
            guard !isTooLarge else { throw Problem("This number is too large.", isFinal: true) }
            result = shifted
        }
        return Value(amount: Decimal(result), style: [.hex, .binary, .octal].contains(a.style) ? a.style : .number)
    }

    // MARK: Questions in words

    private mutating func phrase() throws(Problem) -> Value {
        try enter()
        defer { depth -= 1 }
        let value = try sum()
        guard next?.isWord == true else { return value }
        let start = at
        if let answer = try asked(value) { return answer }
        at = start
        return value
    }

    /// `20 as a % of 80`, `20 is 25% of what`, `50 to 75 is what %`, `6 is to 60 as 8 is to what`. `nil` if the words don't make one.
    private mutating func asked(_ value: Value) throws(Problem) -> Value? {
        switch word() {
        case "as":
            at += 1
            if word() == "a" { at += 1 }
            if takePercent() { return takeWord("of") ? try share(value, try sum()) : nil }
            if takeMultiplier(), let relation = takeRelation() { return try compared(value, try sum(), relation, .multiplier) }
            return nil
        case "to":
            at += 1
            guard startsValue, let other = try? sum(), (takeWord("is") && takeWord("what")) || takeWord("as") else { return nil }
            if takePercent() { return Value(amount: try divide(other.plain - value.plain, value.plain) * 100, style: .percent) }
            if takeMultiplier() { return Value(amount: try divide(other.plain, value.plain), style: .multiplier) }
            return nil
        case "in":
            // 3 in 20 is what %
            at += 1
            guard startsValue, let whole = try? sum(), takeWord("is"), takeWord("what"), takePercent() else { return nil }
            return try share(value, whole)
        case "is":
            at += 1
            if takeWord("what") {
                let style: Value.Style = takePercent() ? .percent : .multiplier
                guard style == .percent || takeMultiplier() else { return nil }
                // 3/20 is what %
                guard let relation = takeRelation() else { return style == .percent ? Value(amount: value.plain * 100, style: .percent) : nil }
                return try compared(value, try sum(), relation, style)
            }
            if takeWord("to") {
                let second = try sum()
                guard takeWord("as") else { return nil }
                if takeWord("what") {
                    guard takeWord("is"), takeWord("to") else { return nil }
                    return Value(amount: try divide(value.plain * (try sum().plain), second.plain))
                }
                let third = try sum()
                guard takeWord("is"), takeWord("to"), takeWord("what") else { return nil }
                return Value(amount: try divide(second.plain * third.plain, value.plain))
            }
            guard startsValue, var part = try? unary() else { return nil }
            // 50 is 1/5 of what
            if take("/") { part = Value(amount: try divide(part.plain, try unary().plain)) }
            if takeWord("to") {
                // 81 is 9 to what power
                _ = takeWord("the")
                guard takeWord("what"), takeWord("power") else { return nil }
                return Value(amount: try divide(try Functions.logarithm(value.plain, base: nil), try Functions.logarithm(part.plain, base: nil)).rounded(12))
            }
            guard let relation = takeRelation(), takeWord("what") else { return nil }
            return Value(amount: try divide(value.plain, relation == "of" ? part.plain : relation == "on" ? 1 + part.plain : 1 - part.plain))
        default: return nil
        }
    }

    private func share(_ part: Value, _ whole: Value) throws(Problem) -> Value { Value(amount: try divide(part.plain, whole.plain) * 100, style: .percent) }

    /// How `a` stands to `b`: as a part of it, or as what was put on it or taken off it.
    private func compared(_ a: Value, _ b: Value, _ relation: String, _ style: Value.Style) throws(Problem) -> Value {
        let part = relation == "of" ? a.plain : relation == "on" ? a.plain - b.plain : b.plain - a.plain
        return Value(amount: try divide(part, b.plain) * (style == .percent ? 100 : 1), style: style)
    }

    private func divide(_ a: Decimal, _ b: Decimal) throws(Problem) -> Decimal {
        guard b != 0 else { throw Problem("Dividing by zero has no answer.", isFinal: true) }
        return a / b
    }

    // MARK: Sums

    private mutating func sum() throws(Problem) -> Value {
        let value = try product()
        guard let next, next.isSymbol("+") || next.isSymbol("-") || (next.isWord && (next.text == "plus" || next.text == "minus")) else { return value }
        return try added(value)
    }

    private mutating func added(_ first: Value) throws(Problem) -> Value {
        var value = first
        while true {
            let isPlus = take("+") || takeWord("plus")
            guard isPlus || take("-") || takeWord("minus") else { return value }
            var right = try product()
            let sign: Decimal = isPlus ? 1 : -1
            // 200 + 10% is 220, and 30% + 0.4 is 70%.
            if right.isPercent, !value.isPercent { value.amount *= 1 + sign * right.plain } else if value.isPercent, !right.isPercent { value.amount += sign * right.amount * 100 } else {
                // 350 g + 1 kg is 1,350 g, and 5 + 2 BNB is 7 BNB.
                right = try like(value, right)
                value.unit = right.unit
                let size = max(abs(value.amount), abs(right.amount))
                value.amount += sign * right.amount
                // What is left of two numbers that are the same but for their last digits is nothing.
                if abs(value.amount) < size * Decimal(sign: .plus, exponent: -30, significand: 1) { value.amount = 0 }
            }
            value.places = nil
            value = try checked(value)
        }
    }

    private mutating func product() throws(Problem) -> Value {
        let value = try unary()
        guard let next, next.isWord || next.isValue || next.isSymbol("*") || next.isSymbol("/") || next.isSymbol("%") || next.isSymbol("(") else { return value }
        return try multiplied(value)
    }

    private mutating func multiplied(_ first: Value) throws(Problem) -> Value {
        var value = first
        while true {
            if let relation = word(), relation == "of" || (value.isPercent && (relation == "off" || relation == "on")) {
                at += 1
                if relation == "of", takeWord("what") {
                    // 25% of what is 20
                    guard takeWord("is") else { throw Problem("Write 25% of what is 20.") }
                    return Value(amount: try divide(try sum().plain, value.plain))
                }
                try enter()
                defer { depth -= 1 }
                var whole = try product()
                whole.amount *= relation == "of" ? value.plain : relation == "on" ? 1 + value.plain : 1 - value.plain
                whole.places = nil
                return try checked(whole)
            }
            if take("*") || takeWord("times", "x") || takeWords("multiplied", "by") { value = multiply(value, try unary()) } else if take("/") || takeWords("divided", "by") {
                var right = try unary()
                // 6 kg / 2 is 3 kg, 1/3 kg is a third of one, 6 kg / 500 g is 12, and $6 / 2 kg is $3.
                var unit = value.unit ?? right.unit
                if let own = value.unit, let other = right.unit, let same = scope.rates.convert(right.amount, from: other, to: own) { (right.amount, unit) = (same, nil) }
                value = Value(amount: try divide(value.isPercent && !right.isPercent ? value.amount : value.plain, right.plain), style: value.isPercent && !right.isPercent ? .percent : right.isPercent || value.isPercent ? .number : value.style, unit: unit)
            } else if takeWord("mod") || take("%") {
                value = Value(amount: try remainder(value.plain, try unary().plain))
            } else if let kind = word(), ["permutation", "permutations", "combination", "combinations"].contains(kind) {
                // 10 permutation 3, and 3 permutations of 10
                at += 1
                let isTurned = kind.hasSuffix("s") && takeWord("of"), other = try unary().plain
                value = Value(amount: try Functions.ways(isTurned ? other : value.plain, isTurned ? value.plain : other, ordered: kind.hasPrefix("p")))
            } else if canMultiplyWithoutSign { value = multiply(value, try power()) } else { return value }
            value = try checked(value)
        }
    }

    private func multiply(_ a: Value, _ b: Value) -> Value {
        if a.isPercent, b.isPercent { return Value(amount: a.plain * b.plain * 100, style: .percent) }
        // 3 × 350 g is 1,050 g. Of an amount and a price, the price: 2 kg × $5 is $10.
        let unit = a.unit == nil ? b.unit : b.unit == nil || (a.unit?.kind == .money && b.unit?.kind != .money) ? a.unit : b.unit
        return Value(amount: a.plain * b.plain, style: a.isPercent || b.isPercent ? .number : a.style, unit: unit)
    }

    /// `b` in the unit of `a`, if both have one. With the unit of the other one if only one has it.
    private func like(_ a: Value, _ b: Value) throws(Problem) -> Value {
        var result = b
        guard let own = a.unit else { return result }
        guard let other = b.unit else { result.unit = own; return result }
        guard let amount = scope.rates.convert(b.amount, from: other, to: own) else { throw Self.apart(other, own) }
        (result.amount, result.unit) = (amount, own)
        return result
    }

    /// Why one unit can't become another.
    private static func apart(_ own: Unit, _ unit: Unit) -> Problem {
        Problem(own.kind == .money && unit.kind == .money ? "Nothing says what 1 \(own.name) is in \(unit.name). Write it on a line above: 1 \(own.name) = … \(unit.name)." : "\(own.name) can’t become \(unit.name).", isFinal: true)
    }

    private func remainder(_ a: Decimal, _ b: Decimal) throws(Problem) -> Decimal {
        let whole = try divide(a, b)
        return a - whole.rounded(0, whole < 0 ? .up : .down) * b
    }

    /// `2(3 + 4)`, `2 pi` and `2 rent`
    private var canMultiplyWithoutSign: Bool {
        guard at > 0, let next else { return false }
        let before = tokens[at - 1]
        guard before.isSymbol(")") || before.isNumber || before.isValue else { return false }
        if next.isSymbol("(") { return true }
        if next.isValue { return !before.isValue }
        return next.isWord && (Words.constants[next.text] != nil || (Functions.names.contains(next.text) && at + 1 < tokens.count && tokens[at + 1].isSymbol("(")))
    }

    private mutating func unary() throws(Problem) -> Value {
        try enter()
        defer { depth -= 1 }
        if let next, next.kind == .symbol, next.text == "-" || next.text == "+" || next.text == "√" { return try signed() }
        return try power()
    }

    private mutating func signed() throws(Problem) -> Value {
        if take("-") {
            var value = try unary()
            value.amount.negate()
            return value
        }
        if take("+") { return try unary() }
        at += 1
        return Value(amount: try Functions.root(try unary().plain, 2))
    }

    private mutating func power() throws(Problem) -> Value {
        let value = try postfix()
        guard let next, next.isSymbol("^") || (next.isWord && next.text == "to") else { return value }
        return try raised(value)
    }

    private mutating func raised(_ value: Value) throws(Problem) -> Value {
        guard take("^") || takeWords("to", "the", "power", "of") || takeWords("to", "power", "of") else { return value }
        let exponent = try unary()
        return try checked(Value(amount: try Functions.power(value.plain, exponent.plain), style: [.hex, .binary, .octal].contains(value.style) ? value.style : .number))
    }

    private mutating func postfix() throws(Problem) -> Value {
        let value = try primary()
        guard let next, next.isSymbol("%") || next.isSymbol("!") || (next.isWord && next.text == "percent") else { return value }
        return try marked(value)
    }

    /// `11%`, `11 percent` and `5!`
    private mutating func marked(_ first: Value) throws(Problem) -> Value {
        var value = first
        while true {
            if next?.isSymbol("%") == true {
                // 10 % 3 is a remainder.
                if at + 1 < tokens.count, Self.startsValue(tokens[at + 1]), !tokens[at + 1].isSymbol("-"), !tokens[at].isAttached || tokens[at + 1].isAttached { return value }
            } else if word() != "percent" {
                guard take("!") else { return value }
                value = Value(amount: try Functions.factorial(value.plain))
                continue
            }
            at += 1
            guard !value.isPercent else { throw Problem("There are two % signs.", isFinal: true) }
            value = Value(amount: value.amount, style: .percent)
        }
    }

    private mutating func primary() throws(Problem) -> Value {
        if take("(") {
            let value = try logic()
            guard take(")") else { throw Self.noEnd }
            return united(value)
        }
        return try single()
    }

    /// With the unit that follows: `350 g`, `(2 + 3) kg`, `fee USD`.
    private mutating func united(_ value: Value) -> Value {
        guard value.unit == nil, value.style == .number, at < tokens.count, let unit = Units.unit(at: at, in: tokens, scope.rates) else { return value }
        at += 1
        var result = value
        result.unit = unit
        // 2 h 30 min, 5 ft 3 inches
        while unit.kind != .money, at + 1 < tokens.count, case .number(let amount, .number) = tokens[at].kind, amount >= 0, let next = Units.unit(at: at + 1, in: tokens, scope.rates), next.kind == unit.kind, next.factor < unit.factor,
              let more = scope.rates.convert(amount, from: next, to: unit) {
            result.amount += more
            at += 2
        }
        return result
    }

    /// A number, a name, or words that give a value.
    private mutating func single() throws(Problem) -> Value {
        guard let token = next else { throw Problem("Something is missing at the end.") }
        switch token.kind {
        case .number(let amount, let style):
            at += 1
            return united(Value(amount: try scaled(amount), style: style))
        case .value(let value):
            at += 1
            return united(value)
        case .symbol: throw Problem("Something is missing before “\(token.raw)”.")
        case .other: throw Problem("“\(token.raw)” has no meaning here.")
        case .word: break
        }
        let name = token.text
        // $5, Rp 50,000
        if let unit = Units.sign(at: at, in: tokens), case .number(let amount, _) = tokens[at + 1].kind {
            at += 2
            return Value(amount: try scaled(amount), unit: unit)
        }
        if Functions.names.contains(name), at + 1 < tokens.count, tokens[at + 1].isSymbol("(") {
            at += 2
            var values: [Value] = []
            while !take(")") {
                var value = try logic()
                // sin(90 degrees)
                if takeWord("degrees", "degree", "deg") {
                    guard Functions.turning.contains(name) else { throw Problem("Degrees go in sin, cos and tan.", isFinal: true) }
                    value = Value(amount: value.plain * Words.pi / 180)
                }
                values.append(value)
                guard take(",") || next?.isSymbol(")") == true else { throw Problem("A ) is missing.") }
            }
            return united(kept(try Functions.call(name, values), name, values))
        }
        if let value = try worded(name) { return value }
        if name == "prev" || name == "previous" {
            guard let previous = scope.previous else { throw Problem("There is no answer above.", isFinal: true) }
            at += 1
            names.append(token.range)
            return previous
        }
        if name == "true" || name == "false" {
            at += 1
            return .truth(name == "true")
        }
        if Words.totals.contains(name) {
            at += 1
            names.append(token.range)
            return try total(name)
        }
        if let constant = Words.constants[name] {
            at += 1
            return Value(amount: constant)
        }
        throw Problem("“\(token.raw)” doesn’t fit here.")
    }

    /// `half of 175`, `average of 3, 4 and 8`, `square root of 81`, `root 5 of 100`, `log 20 base 4`. `nil` if the words don't start one.
    private mutating func worded(_ name: String) throws(Problem) -> Value? {
        let functions = ["larger": "max", "greater": "max", "smaller": "min", "lesser": "min"]
        switch name {
        case "half" where word(1) == "of":
            at += 2
            return Value(amount: try product().plain / 2)
        case "larger", "greater", "smaller", "lesser", "gcd", "lcm", "total", "sum", "average", "avg", "mean", "median", "count":
            guard word(1) == "of" else { return nil }
            at += 2
            let values = try list()
            return kept(try Functions.call(functions[name] ?? name, values), functions[name] ?? name, values)
        case "standard" where word(1) == "deviation" && word(2) == "of":
            at += 3
            return try Functions.call("stdev", try list())
        case "midpoint", "halfway":
            guard word(1) == "between" else { return nil }
            at += 2
            let values = try list()
            guard values.count == 2 else { throw Problem("Write midpoint between 150 and 300.", isFinal: true) }
            return Value(amount: (values[0].plain + values[1].plain) / 2)
        case "clamp":
            at += 1
            let value = try sum()
            guard takeWord("between", "from") else { throw Problem("Write clamp 26 between 5 and 25.") }
            let low = try sum()
            guard takeWord("and", "to") else { throw Problem("Write clamp 26 between 5 and 25.") }
            return Value(amount: min(max(value.plain, low.plain), try sum().plain))
        case "remainder" where word(1) == "of":
            at += 2
            let value = try unary()
            guard takeWords("divided", "by") else { throw Problem("Write remainder of 21 divided by 5.") }
            return Value(amount: try remainder(value.plain, try unary().plain))
        case "square", "cube":
            guard word(1) == "root", word(2) == "of" else { return nil }
            at += 3
            return Value(amount: try Functions.root(try unary().plain, name == "square" ? 2 : 3))
        case "root":
            at += 1
            let degree = try unary()
            guard takeWord("of") else { throw Problem("Write root 5 of 100.") }
            return Value(amount: try Functions.root(try unary().plain, degree.plain))
        case "log":
            at += 1
            let value = try unary()
            guard takeWord("base") else { throw Problem("Write log 20 base 4, or log(20).") }
            return Value(amount: try Functions.logarithm(value.plain, base: try unary().plain))
        default: return nil
        }
    }

    /// What rounds, picks or adds up amounts gives an amount in their unit: `round(2.4 kg)`, `max(3 g, 5 g)`.
    private func kept(_ result: Value, _ name: String, _ values: [Value]) -> Value {
        guard ["round", "floor", "ceil", "abs", "int", "min", "max", "sum", "total", "average", "avg", "mean", "median"].contains(name), let unit = values.first?.unit else { return result }
        let others = name == "round" ? values.prefix(1) : values[...]
        guard others.allSatisfy({ $0.unit == unit }) else { return result }
        var result = result
        result.unit = unit
        return result
    }

    /// `3, 4, 7 and 9`
    private mutating func list() throws(Problem) -> [Value] {
        var values = [try sum()]
        while take(",") || takeWord("and") {
            _ = takeWord("and")
            values.append(try sum())
        }
        return values
    }

    private mutating func total(_ word: String) throws(Problem) -> Value {
        isTotal = true
        if word == "subtotal" { isSubtotal = true }
        let total = word == "subtotal" ? scope.part : scope.block
        if word == "count" { return Value(amount: Decimal(total.count)) }
        guard total.count > 0 else { throw Problem("There are no numbers above, up to the last empty line.", isFinal: true) }
        if let unit = total.unit, let other = total.other { throw Problem("The lines above are in \(unit.name) and in \(other.name), which don’t add up.", isFinal: true) }
        return Value(amount: word == "average" || word == "avg" ? total.sum / Decimal(total.count) : total.sum, unit: total.unit)
    }

    /// 5k, 2M, 3 million
    private mutating func scaled(_ amount: Decimal) throws(Problem) -> Decimal {
        guard let word = next, word.isWord, let factor = (word.isAttached ? Words.shortScales[word.raw] : nil) ?? (word.text == "ten" ? nil : Words.scales[word.text]) else { return amount }
        at += 1
        return amount * factor
    }
}

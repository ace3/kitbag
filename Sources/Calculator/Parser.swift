import Foundation

enum Functions {
    static let names: Set<String> = ["sqrt", "abs", "round", "floor", "ceil", "min", "max", "sum", "average", "avg", "ln", "log", "exp", "sin", "cos", "tan"]

    static func call(_ name: String, _ values: [Value]) throws(Problem) -> Value {
        let numbers = values.map(\.plain)
        func one() throws(Problem) -> Decimal {
            guard numbers.count == 1 else { throw Problem("\(name) takes one value. Inside its parentheses a comma separates values.") }
            return numbers[0]
        }
        func real(_ function: (Double) -> Double) throws(Problem) -> Value { try Value(amount: decimal(function(double(one())))) }
        guard !numbers.isEmpty else { throw Problem("\(name) needs a value.") }
        switch name {
        case "min": return Value(amount: numbers.min()!)
        case "max": return Value(amount: numbers.max()!)
        case "sum": return Value(amount: numbers.reduce(0, +))
        case "average", "avg": return Value(amount: numbers.reduce(0, +) / Decimal(numbers.count))
        case "abs": return try Value(amount: abs(one()))
        case "floor": return try Value(amount: one().rounded(0, .down))
        case "ceil": return try Value(amount: one().rounded(0, .up))
        case "round":
            if numbers.count == 1 { return Value(amount: numbers[0].rounded(0)) }
            guard numbers.count == 2, numbers[1].isWhole, numbers[1] >= 0, numbers[1] <= 30 else { throw Problem("Write round(12.345) or round(12.345, 2).") }
            return Value(amount: numbers[0].rounded(NSDecimalNumber(decimal: numbers[1]).intValue))
        case "sqrt":
            guard try one() >= 0 else { throw Problem("A negative number has no square root.") }
            return try real { $0.squareRoot() }
        case "ln", "log":
            guard try one() > 0 else { throw Problem("\(name) needs a number above zero.") }
            return try real(name == "ln" ? { log($0) } : { log10($0) })
        case "exp": return try real { exp($0) }
        case "sin": return try real { sin($0) }
        case "cos": return try real { cos($0) }
        default: return try real { tan($0) }
        }
    }

    static func double(_ value: Decimal) -> Double { NSDecimalNumber(decimal: value).doubleValue }

    /// Through its shortest text, so 0.1 stays 0.1. The last two digits of a calculation are noise.
    static func decimal(_ value: Double) throws(Problem) -> Decimal {
        guard value.isFinite else { throw Problem("This number is too large.") }
        guard let result = Decimal(string: String(format: "%.15g", value), locale: Locale(identifier: "en_US_POSIX")), !result.isNaN else { throw Problem("This number is too large.") }
        return result
    }

    static func power(_ base: Decimal, _ exponent: Decimal) throws(Problem) -> Decimal {
        let tooLarge = Problem("This number is too large.")
        if exponent.isWhole, abs(exponent) <= 100_000 {
            var count = abs(NSDecimalNumber(decimal: exponent).intValue), square = base, result = Decimal(1)
            while count > 0 {
                if count & 1 == 1 { result *= square }
                count >>= 1
                if count > 0 { square *= square }
                if result.isNaN || square.isNaN { throw tooLarge }
            }
            if exponent < 0 {
                guard result != 0 else { throw Problem("Dividing by zero has no answer.") }
                result = 1 / result
            }
            return result
        }
        guard base >= 0 else { throw Problem("A negative number has no root here.") }
        return try decimal(pow(double(base), double(exponent)))
    }
}

/// What a line can use from the lines above it.
struct Scope {
    var names: [String: Value] = [:]
    struct Total { var sum = Decimal(), count = 0 }
    /// The answers since the last empty line or heading.
    var block = Total()
    /// Those since the last `subtotal`.
    var part = Total()
    var previous: Value?
}

/// Reads one calculation, already without its label and comment.
struct Parser {
    private let tokens: [Token]
    private let scope: Scope
    private var at = 0
    private var depth = 0
    /// Uses `sum` or the like, so later totals leave it out.
    private(set) var isTotal = false
    private(set) var isSubtotal = false
    /// Tokens that are known names.
    private(set) var names: [NSRange] = []

    static let totals: Set<String> = ["sum", "total", "subtotal", "average", "avg", "count"]
    /// Words with a job, which can't be names on their own.
    static let reserved: Set<String> = ["of", "off", "on", "as", "is", "what", "in", "mod", "plus", "minus", "times", "prev", "previous", "percent"]
    private static let constants: [String: Decimal] = ["pi": Decimal(string: "3.14159265358979323846264338327950288419")!, "π": Decimal(string: "3.14159265358979323846264338327950288419")!, "e": Decimal(string: "2.71828182845904523536028747135266249775")!]

    init(_ tokens: [Token], _ scope: Scope) { (self.tokens, self.scope) = (tokens, scope) }

    private var next: Token? { at < tokens.count ? tokens[at] : nil }
    private func word(_ offset: Int = 0) -> String? { at + offset < tokens.count && tokens[at + offset].isWord ? tokens[at + offset].text : nil }

    private mutating func take(_ symbol: String) -> Bool {
        guard next?.isSymbol(symbol) == true else { return false }
        at += 1
        return true
    }

    /// Unless the word is a name the user gave.
    private mutating func takeWord(_ words: String...) -> Bool {
        guard let word = word(), words.contains(word), name() == nil else { return false }
        at += 1
        return true
    }

    mutating func result() throws(Problem) -> Value {
        var value = try phrase()
        // 255 in hex
        if let style = Self.style(word(1)), word() == "in" || word() == "as" {
            guard style == .number || value.plain.isWhole && abs(value.plain) <= Decimal(Int64.max) else { throw Problem("Only whole numbers can be written this way.") }
            value = Value(amount: value.plain, style: style)
            at += 2
        } else if word() == "as" || word() == "in", tokens.count == at + 2, tokens[at + 1].isSymbol("%") || word(1) == "percent" {
            value = Value(amount: value.plain * 100, style: .percent)
            at += 2
        }
        if let next {
            if next.isWord { throw Problem("“\(next.text)” isn’t defined above.", isMaybeText: true) }
            throw Problem(next.isSymbol(")") ? "There is a ) without its (." : next.isSymbol("%") ? "For a remainder, write 10 mod 3." : "“\(next.text)” doesn’t fit here.")
        }
        return try checked(value)
    }

    private static func style(_ word: String?) -> Value.Style? { word.flatMap { ["hex": .hex, "binary": .binary, "octal": .octal, "decimal": .number][$0] } }

    private func checked(_ value: Value) throws(Problem) -> Value {
        guard !value.amount.isNaN else { throw Problem("This number is too large.") }
        return value
    }

    /// Each level takes some of the stack, so there is an end.
    private mutating func enter() throws(Problem) {
        guard depth < 30 else { throw Problem("There are too many parts in each other.") }
        depth += 1
    }

    /// Percentages asked in words: `20 as a % of 80`, `20 is 25% of what`, `20 is what % of 80`.
    private mutating func phrase() throws(Problem) -> Value {
        try enter()
        defer { depth -= 1 }
        let value = try sum()
        if word() == "as", name() == nil {
            let start = at
            at += 1
            if word() == "a" { at += 1 }
            if next?.isSymbol("%") == true || word() == "percent" {
                at += 1
                if takeWord("of") { return try share(value, try sum()) }
            }
            at = start
        }
        if takeWord("is") {
            if takeWord("what") {
                guard take("%") || takeWord("percent"), takeWord("of") else { throw Problem("Write 20 is what % of 80.") }
                return try share(value, try sum())
            }
            let part = try unary()
            guard part.isPercent, takeWord("of"), takeWord("what") else { throw Problem("Write 20 is 25% of what.") }
            return Value(amount: try divide(value.plain, part.plain))
        }
        return value
    }

    private func share(_ part: Value, _ whole: Value) throws(Problem) -> Value { Value(amount: try divide(part.plain, whole.plain) * 100, style: .percent) }

    private func divide(_ a: Decimal, _ b: Decimal) throws(Problem) -> Decimal {
        guard b != 0 else { throw Problem("Dividing by zero has no answer.") }
        return a / b
    }

    private mutating func sum() throws(Problem) -> Value {
        var value = try product()
        while true {
            let isPlus = take("+") || takeWord("plus")
            guard isPlus || take("-") || takeWord("minus") else { return value }
            let right = try product(), sign: Decimal = isPlus ? 1 : -1
            // 200 + 10% is 220.
            if right.isPercent, !value.isPercent { value.amount *= 1 + sign * right.plain } else if right.isPercent == value.isPercent { value.amount += sign * right.amount } else { value = Value(amount: value.plain + sign * right.plain) }
            value = try checked(value)
        }
    }

    private mutating func product() throws(Problem) -> Value {
        var value = try unary()
        if value.isPercent, let relation = word(), ["of", "off", "on"].contains(relation), name() == nil {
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
            return try checked(whole)
        }
        while true {
            if take("*") || takeWord("times", "x") { value = multiply(value, try unary()) } else if take("/") {
                let right = try unary()
                value = Value(amount: try divide(value.isPercent && !right.isPercent ? value.amount : value.plain, right.plain), style: value.isPercent && !right.isPercent ? .percent : right.isPercent || value.isPercent ? .number : value.style)
            } else if takeWord("mod") {
                let right = try unary().plain, whole = try divide(value.plain, right)
                value = Value(amount: value.plain - whole.rounded(0, whole < 0 ? .up : .down) * right)
            } else if canMultiplyWithoutSign { value = multiply(value, try power()) } else { return value }
            value = try checked(value)
        }
    }

    private func multiply(_ a: Value, _ b: Value) -> Value {
        if a.isPercent, b.isPercent { return Value(amount: a.plain * b.plain * 100, style: .percent) }
        return Value(amount: a.plain * b.plain, style: a.isPercent || b.isPercent ? .number : a.style)
    }

    /// `2(3 + 4)` and `2 pi`
    private var canMultiplyWithoutSign: Bool {
        guard at > 0, let next else { return false }
        let before = tokens[at - 1]
        guard before.isSymbol(")") || { if case .number = before.kind { true } else { false } }() || before.isWord && !next.isSymbol("(") else { return false }
        if next.isSymbol("(") { return true }
        guard next.isWord, !before.isWord else { return false }
        return name() != nil || Self.constants[next.text] != nil || (Functions.names.contains(next.text) && at + 1 < tokens.count && tokens[at + 1].isSymbol("("))
    }

    private mutating func unary() throws(Problem) -> Value {
        try enter()
        defer { depth -= 1 }
        if take("-") {
            var value = try unary()
            value.amount.negate()
            return value
        }
        if take("+") { return try unary() }
        return try power()
    }

    private mutating func power() throws(Problem) -> Value {
        var value = try primary()
        while next?.isSymbol("%") == true || (word() == "percent" && name() == nil) {
            // 10 % 3
            if at + 1 < tokens.count, case .number = tokens[at + 1].kind { throw Problem("For a remainder, write 10 mod 3.") }
            at += 1
            guard !value.isPercent else { throw Problem("There are two % signs.") }
            value = Value(amount: value.amount, style: .percent)
        }
        if take("^") {
            let exponent = try unary()
            value = Value(amount: try Functions.power(value.plain, exponent.plain), style: value.isPercent ? .number : value.style)
        }
        return try checked(value)
    }

    private mutating func primary() throws(Problem) -> Value {
        guard let token = next else { throw Problem("Something is missing at the end.") }
        if case .number(let amount, let style) = token.kind {
            at += 1
            return Value(amount: try scaled(amount), style: style)
        }
        if take("(") {
            let value = try phrase()
            guard take(")") else { throw Problem("A ) is missing.") }
            return value
        }
        guard token.isWord else { throw Problem("Something is missing before “\(token.text)”.") }
        if let (count, value) = name() {
            for index in at..<(at + count) { names.append(tokens[index].range) }
            at += count
            return value
        }
        if Functions.names.contains(token.text), at + 1 < tokens.count, tokens[at + 1].isSymbol("(") {
            at += 2
            var values: [Value] = []
            while !take(")") {
                values.append(try phrase())
                guard take(",") || next?.isSymbol(")") == true else { throw Problem("A ) is missing.") }
            }
            return try Functions.call(token.text, values)
        }
        if token.text == "prev" || token.text == "previous" {
            guard let previous = scope.previous else { throw Problem("There is no answer above.") }
            at += 1
            names.append(token.range)
            return previous
        }
        if Self.totals.contains(token.text) {
            at += 1
            names.append(token.range)
            return try total(token.text)
        }
        if let constant = Self.constants[token.text] { at += 1; return Value(amount: constant) }
        throw Problem("“\(token.text)” isn’t defined above.", isMaybeText: true)
    }

    private mutating func total(_ word: String) throws(Problem) -> Value {
        isTotal = true
        if word == "subtotal" { isSubtotal = true }
        let total = word == "subtotal" ? scope.part : scope.block
        if word == "count" { return Value(amount: Decimal(total.count)) }
        guard total.count > 0 else { throw Problem("There are no numbers above, up to the last empty line.") }
        return Value(amount: word == "average" || word == "avg" ? total.sum / Decimal(total.count) : total.sum)
    }

    /// 5k, 2M, 3 million
    private mutating func scaled(_ amount: Decimal) throws(Problem) -> Decimal {
        guard let word = next, word.isWord, name() == nil else { return amount }
        let short: [String: Decimal] = word.isAttached ? ["k": 1_000, "m": 1_000_000, "bn": 1_000_000_000] : [:]
        let long: [String: Decimal] = ["thousand": 1_000, "million": 1_000_000, "billion": 1_000_000_000, "trillion": 1_000_000_000_000]
        guard let factor = short[word.text] ?? long[word.text] else { return amount }
        at += 1
        return amount * factor
    }

    /// The longest name the user gave that starts here, which can have several words.
    private func name() -> (count: Int, value: Value)? {
        guard next?.isWord == true else { return nil }
        for count in stride(from: min(8, tokens.count - at), through: 1, by: -1) {
            let part = tokens[at..<(at + count)]
            if part.allSatisfy({ $0.kind != .symbol }), let value = scope.names[part.map(\.text).joined(separator: " ")] { return (count, value) }
        }
        return nil
    }
}

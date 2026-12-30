import Foundation

enum Functions {
    private static let angles: Set<String> = ["sin", "cos", "tan", "asin", "acos", "atan", "sinh", "cosh", "tanh", "asinh", "acosh", "atanh"]
    /// `sind(90)` takes degrees, and `asind(1)` gives them.
    private static let degrees: Set<String> = ["sind", "cosd", "tand", "asind", "acosd", "atand"]
    static let names: Set<String> = angles.union(degrees).union(["sqrt", "cbrt", "root", "pow", "abs", "round", "floor", "ceil", "min", "max", "sum", "total", "average", "avg", "mean", "median", "count", "stdev", "ln", "log", "log2", "log10", "exp", "fact", "gcd", "lcm", "hex", "bin", "oct", "int"])
    /// Those that take an angle.
    static let turning: Set<String> = ["sin", "cos", "tan"]

    static func call(_ name: String, _ values: [Value]) throws(Problem) -> Value {
        let numbers = values.map(\.plain)
        func one() throws(Problem) -> Decimal {
            guard numbers.count == 1 else { throw Problem("\(name) takes one value. Inside its parentheses a comma separates values.", isFinal: true) }
            return numbers[0]
        }
        func two(_ example: String) throws(Problem) -> (Decimal, Decimal) {
            guard numbers.count == 2 else { throw Problem("Write \(example).", isFinal: true) }
            return (numbers[0], numbers[1])
        }
        func real(_ function: (Double) -> Double) throws(Problem) -> Value { try Value(amount: decimal(function(double(one())))) }
        guard !numbers.isEmpty else { throw Problem("\(name) needs a value.", isFinal: true) }
        switch name {
        case "min": return Value(amount: numbers.min()!)
        case "max": return Value(amount: numbers.max()!)
        case "sum", "total": return Value(amount: numbers.reduce(0, +))
        case "count": return Value(amount: Decimal(numbers.count))
        case "average", "avg", "mean": return Value(amount: numbers.reduce(0, +) / Decimal(numbers.count))
        case "median": return Value(amount: median(numbers))
        case "stdev":
            guard numbers.count > 1 else { throw Problem("A standard deviation needs at least two values.", isFinal: true) }
            let mean = numbers.reduce(0, +) / Decimal(numbers.count)
            return Value(amount: try root(numbers.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Decimal(numbers.count - 1), 2))
        case "abs": return try Value(amount: abs(one()))
        case "floor": return try Value(amount: one().rounded(0, .down))
        case "ceil": return try Value(amount: one().rounded(0, .up))
        case "round":
            if numbers.count == 1 { return Value(amount: numbers[0].rounded(0)) }
            guard numbers.count == 2, numbers[1].isWhole, numbers[1] >= 0, numbers[1] <= 30 else { throw Problem("Write round(12.345) or round(12.345, 2).", isFinal: true) }
            return Value(amount: numbers[0].rounded(NSDecimalNumber(decimal: numbers[1]).intValue))
        case "sqrt": return try Value(amount: root(one(), 2))
        case "cbrt": return try Value(amount: root(one(), 3))
        case "root":
            let (degree, value) = try two("root(3, 27)")
            return Value(amount: try root(value, degree))
        case "pow":
            let (base, exponent) = try two("pow(2, 10)")
            return Value(amount: try power(base, exponent))
        case "ln", "log", "log2", "log10":
            if name == "log", numbers.count == 2 { return Value(amount: try logarithm(numbers[0], base: numbers[1])) }
            return Value(amount: try logarithm(one(), base: name == "ln" ? nil : name == "log2" ? 2 : 10))
        case "exp": return try real { exp($0) }
        case "fact": return try Value(amount: factorial(one()))
        case "gcd", "lcm":
            var result: Int64 = 0
            for number in numbers {
                let whole = abs(try integer(number))
                guard whole != 0 else { throw Problem("\(name) takes whole numbers that aren’t zero.", isFinal: true) }
                if result == 0 { result = whole } else if name == "gcd" { result = gcd(result, whole) } else {
                    let (product, isTooLarge) = (result / gcd(result, whole)).multipliedReportingOverflow(by: whole)
                    guard !isTooLarge else { throw Problem("This number is too large.", isFinal: true) }
                    result = product
                }
            }
            return Value(amount: Decimal(result))
        case "hex", "bin", "oct":
            return Value(amount: Decimal(try integer(one())), style: name == "hex" ? .hex : name == "bin" ? .binary : .octal)
        case "int": return try Value(amount: one().rounded(0, one() < 0 ? .up : .down))
        default:
            let value = try one()
            if let angle = try turn(name, value) { return Value(amount: angle) }
            throw Problem("“\(name)” isn’t a function.", isFinal: true)
        }
    }

    /// Sines and their kin. `nil` if the name isn't one.
    private static func turn(_ name: String, _ value: Decimal) throws(Problem) -> Decimal? {
        let inDegrees = degrees.contains(name), plain = inDegrees ? String(name.dropLast()) : name
        guard angles.contains(plain) else { return nil }
        var number = double(value)
        let isInverse = plain.hasPrefix("a")
        if inDegrees, !isInverse { number *= .pi / 180 }
        var result: Double = switch plain {
        case "sin": sin(number)
        case "cos": cos(number)
        case "tan": tan(number)
        case "asin": asin(number)
        case "acos": acos(number)
        case "atan": atan(number)
        case "sinh": sinh(number)
        case "cosh": cosh(number)
        case "tanh": tanh(number)
        case "asinh": asinh(number)
        case "acosh": acosh(number)
        default: atanh(number)
        }
        guard result.isFinite else { throw Problem("\(name) has no answer for this number.", isFinal: true) }
        if inDegrees, isInverse { result *= 180 / .pi }
        // sin(pi) is 0, not 0.0000000000000001.
        if abs(result) < 1e-15 { result = 0 }
        // tan(90 degrees)
        guard abs(result) < 1e15 else { throw Problem("\(name) has no answer for this number.", isFinal: true) }
        return try decimal(result)
    }

    static func median(_ numbers: [Decimal]) -> Decimal {
        let sorted = numbers.sorted(), middle = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
    }

    static func double(_ value: Decimal) -> Double { NSDecimalNumber(decimal: value).doubleValue }

    /// Through its shortest text, so 0.1 stays 0.1. The last two digits of a calculation are noise.
    static func decimal(_ value: Double) throws(Problem) -> Decimal {
        guard value.isFinite, let result = Decimal(string: String(format: "%.15g", value), locale: Locale(identifier: "en_US_POSIX")), !result.isNaN else { throw Problem("This number is too large.", isFinal: true) }
        return result
    }

    static func integer(_ value: Decimal) throws(Problem) -> Int64 {
        guard value.isWhole, abs(value) <= Decimal(Int64.max), let number = Int64("\(value)") else { throw Problem("Only whole numbers work here.", isFinal: true) }
        return number
    }

    private static func gcd(_ a: Int64, _ b: Int64) -> Int64 { b == 0 ? a : gcd(b, a % b) }

    static func factorial(_ value: Decimal) throws(Problem) -> Decimal {
        guard value.isWhole, value >= 0, value <= 100 else { throw Problem("A factorial takes a whole number from 0 to 100.", isFinal: true) }
        return (1...max(1, NSDecimalNumber(decimal: value).intValue)).reduce(Decimal(1)) { $0 * Decimal($1) }
    }

    /// How many ways to pick `count` of `all`, in order or not.
    static func ways(_ all: Decimal, _ count: Decimal, ordered: Bool) throws(Problem) -> Decimal {
        guard all.isWhole, count.isWhole, count >= 0, all >= count, all <= 100 else { throw Problem("Write 10 permutation 3, with whole numbers up to 100.", isFinal: true) }
        let (all, count) = (NSDecimalNumber(decimal: all).intValue, NSDecimalNumber(decimal: count).intValue)
        var result = Decimal(1)
        for index in 0..<count { result *= Decimal(all - index) }
        if !ordered { for index in 0..<count { result /= Decimal(index + 1) } }
        guard !result.isNaN else { throw Problem("This number is too large.", isFinal: true) }
        return result.rounded(0)
    }

    static func logarithm(_ value: Decimal, base: Decimal?) throws(Problem) -> Decimal {
        guard value > 0, base ?? 2 > 0, base != 1 else { throw Problem("A logarithm needs numbers above zero.", isFinal: true) }
        guard let base else { return try decimal(log(double(value))) }
        return try decimal(base == 10 ? log10(double(value)) : base == 2 ? log2(double(value)) : log(double(value)) / log(double(base)))
    }

    /// Exact to the digits the calculator keeps, for square and cube roots.
    static func root(_ value: Decimal, _ degree: Decimal) throws(Problem) -> Decimal {
        guard degree != 0 else { throw Problem("There is no root 0.", isFinal: true) }
        guard value >= 0 || degree == 3 else { throw Problem(degree == 2 ? "A negative number has no square root." : "A negative number has no root here.", isFinal: true) }
        guard degree == 2 || degree == 3 else { return try decimal(pow(double(value), 1 / double(degree))) }
        let size = abs(value)
        guard size != 0 else { return 0 }
        var guess = try decimal(pow(double(size), degree == 2 ? 0.5 : 1.0 / 3))
        for _ in 0..<4 { guess = degree == 2 ? (guess + size / guess) / 2 : (2 * guess + size / (guess * guess)) / 3 }
        guard !guess.isNaN else { throw Problem("This number is too large.", isFinal: true) }
        // 4, not 3.99999…
        for places in [0, 12, 24] {
            let near = guess.rounded(places)
            if (degree == 2 ? near * near : near * near * near) == size { guess = near; break }
        }
        return value < 0 ? -guess : guess
    }

    static func power(_ base: Decimal, _ exponent: Decimal) throws(Problem) -> Decimal {
        let tooLarge = Problem("This number is too large.", isFinal: true)
        if exponent.isWhole, abs(exponent) <= 100_000 {
            var count = abs(NSDecimalNumber(decimal: exponent).intValue), square = base, result = Decimal(1)
            while count > 0 {
                if count & 1 == 1 { result *= square }
                count >>= 1
                if count > 0 { square *= square }
                if result.isNaN || square.isNaN { throw tooLarge }
            }
            if exponent < 0 {
                guard result != 0 else { throw Problem("Dividing by zero has no answer.", isFinal: true) }
                result = 1 / result
            }
            return result
        }
        guard base >= 0 else { throw Problem("A negative number has no root here.", isFinal: true) }
        if exponent * 2 == 1 { return try root(base, 2) }
        return try decimal(pow(double(base), double(exponent)))
    }
}

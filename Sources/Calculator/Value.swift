import Foundation

/// How answers are written.
public struct Format: Sendable, Equatable {
    public enum Large: String, Sendable, CaseIterable {
        /// 1,700,000
        case digits
        /// 1.7M
        case symbols
        /// 1.7e21, from 21 digits on
        case scientific
    }

    /// The most decimals.
    public var places: Int
    /// 1,234,567 rather than 1234567.
    public var groups: Bool
    public var large: Large

    public static let mostPlaces = 30
    public static let standard = Format()

    public init(places: Int = 6, groups: Bool = true, large: Large = .digits) {
        (self.places, self.groups, self.large) = (min(max(places, 0), Self.mostPlaces), groups, large)
    }
}

/// A number, or a percentage such as `11%`, which acts on what it is used with.
public struct Value: Sendable, Equatable {
    enum Style: Sendable, Equatable { case number, percent, hex, binary, octal, truth, fraction, multiplier, scientific }
    /// 11 for `11%`, and 1 for `true`.
    var amount: Decimal
    var style = Style.number
    /// Asked for on the line, as in `1/3 to 2 dp`.
    var places: Int?
    /// What it is counted in, as in `350 g`.
    var unit: Unit?

    var isPercent: Bool { style == .percent }
    var isTruth: Bool { style == .truth }
    /// 0.11 for `11%`.
    var plain: Decimal { isPercent ? amount / 100 : amount }

    static func truth(_ isTrue: Bool) -> Value { Value(amount: isTrue ? 1 : 0, style: .truth) }

    /// Rounded for reading.
    public var text: String { text(.standard) }
    /// For the clipboard: without separators, and with at least twelve decimals.
    public var copyText: String { copyText(.standard) }

    public func text(_ format: Format) -> String {
        let number = written(places: places ?? format.places, groups: format.groups, large: format.large, least: unit?.kind == .money && places == nil ? 2 : 0)
        return style == .number || style == .scientific ? unit?.written(number) ?? number : number
    }

    /// The number alone, also if it has a unit.
    public func copyText(_ format: Format) -> String { written(places: places ?? max(format.places, 12), groups: false, large: .digits, least: 0) }

    /// `least` decimals are always there, as in $5.00.
    private func written(places: Int, groups: Bool, large: Format.Large, least: Int) -> String {
        let size = abs(amount), sign = amount < 0 ? "-" : ""
        switch style {
        case .truth: return amount != 0 ? "true" : "false"
        case .hex: return radix(16, "0x")
        case .binary: return radix(2, "0b")
        case .octal: return radix(8, "0o")
        case .fraction: if let text = Self.fraction(amount) { return text }
        case .scientific: return size == 0 ? "0" : sign + Self.scientific(size, places: places)
        case .number, .percent, .multiplier: break
        }
        let end = isPercent ? "%" : style == .multiplier ? "x" : ""
        // Beyond the digits the calculator keeps, and too small to show.
        if size >= Self.power(38) || (large == .scientific && size >= Self.power(21)) || (size != 0 && places > 0 && self.places == nil && size < Self.power(-max(places, 6) - 3)) {
            return sign + Self.scientific(size, places: 9) + end
        }
        if large == .symbols, style == .number, self.places == nil, size >= 100_000, let (limit, symbol) = [(12, "T"), (9, "B"), (6, "M"), (3, "k")].first(where: { size >= Self.power($0.0) }) {
            return sign + Self.digits(size / Self.power(limit), places: min(places, 3), groups: groups) + symbol
        }
        // A very small number keeps up to six of its digits: 0.000123457, not 0.000123.
        var zeros = 0
        var limit = Decimal(sign: .plus, exponent: -1, significand: 1)
        if size != 0, self.places == nil { while size < limit, zeros < Format.mostPlaces + 8 { limit /= 10; zeros += 1 } }
        var text = Self.digits(size, places: max(places, zeros + min(places, 6), least), groups: groups)
        let isZero = text == "0"
        if least > 0, style == .number {
            let decimals = text.firstIndex(of: ".").map { text.distance(from: $0, to: text.endIndex) - 1 } ?? 0
            if decimals < least { text += (decimals == 0 ? "." : "") + String(repeating: "0", count: least - decimals) }
        }
        return (isZero ? "" : sign) + text + end
    }

    private static func power(_ exponent: Int) -> Decimal { Decimal(sign: .plus, exponent: exponent, significand: 1) }

    private static func digits(_ size: Decimal, places: Int, groups: Bool) -> String {
        let digits = "\(size.rounded(places))".split(separator: ".")
        var whole = String(digits[0])
        if groups {
            var parts: [Substring] = [], rest = whole[...]
            while rest.count > 3 { parts.insert(rest.suffix(3), at: 0); rest = rest.dropLast(3) }
            whole = ([rest] + parts).joined(separator: ",")
        }
        return digits.count > 1 ? "\(whole).\(digits[1])" : whole
    }

    private func radix(_ radix: Int, _ start: String) -> String {
        guard let number = Int64("\(amount)") else { return Value(amount: amount).text }
        return (number < 0 ? "-" : "") + start + String(number.magnitude, radix: radix, uppercase: true)
    }

    private static func scientific(_ size: Decimal, places: Int) -> String {
        let digits = "\(size.significand)", exponent = size.exponent + digits.count - 1
        var first = Decimal(sign: .plus, exponent: 1 - digits.count, significand: size.significand).rounded(places), power = exponent
        if first >= 10 { first /= 10; power += 1 }
        return "\(first)e\(power)"
    }

    /// 0.2 as 1/5. `nil` if no small fraction is that close.
    private static func fraction(_ amount: Decimal) -> String? {
        let target = Functions.double(abs(amount))
        guard target.isFinite, target < 1e9 else { return nil }
        // Continued fractions: the closest fraction for each size of denominator.
        var (before, top, beforeBelow, below, rest) = (0.0, 1.0, 1.0, 0.0, target)
        for _ in 0..<40 {
            let whole = rest.rounded(.down)
            (before, top) = (top, whole * top + before)
            (beforeBelow, below) = (below, whole * below + beforeBelow)
            guard below <= 1e9 else { return nil }
            if abs(top / below - target) <= 1e-12 * max(1, target) {
                let text = below == 1 ? String(format: "%.0f", top) : String(format: "%.0f/%.0f", top, below)
                return (amount < 0 ? "-" : "") + text
            }
            guard rest - whole > 1e-13 else { return nil }
            rest = 1 / (rest - whole)
        }
        return nil
    }
}

extension Decimal {
    func rounded(_ places: Int, _ mode: NSDecimalNumber.RoundingMode = .plain) -> Decimal {
        var value = self, result = Decimal()
        NSDecimalRound(&result, &value, places, mode)
        return result
    }

    var isWhole: Bool { self == rounded(0) }
}

extension Value {
    /// A plain number.
    public init(_ amount: Decimal) { self.init(amount: amount) }
}

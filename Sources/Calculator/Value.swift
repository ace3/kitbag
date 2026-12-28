import Foundation

/// A number, or a percentage such as `11%`, which acts on what it is used with.
public struct Value: Sendable, Equatable {
    enum Style: Sendable, Equatable { case number, percent, hex, binary, octal }
    /// 11 for `11%`.
    var amount: Decimal
    var style = Style.number

    var isPercent: Bool { style == .percent }
    /// 0.11 for `11%`.
    var plain: Decimal { isPercent ? amount / 100 : amount }

    /// Rounded for reading: up to six decimals, or six digits of a very small number.
    public var text: String { formatted(places: 6, groups: true) }
    /// For the clipboard, without separators and with more decimals.
    public var copyText: String { formatted(places: 12, groups: false) }

    private func formatted(places: Int, groups: Bool) -> String {
        switch style {
        case .hex: return radix(16, "0x")
        case .binary: return radix(2, "0b")
        case .octal: return radix(8, "0o")
        case .number, .percent: break
        }
        let size = abs(amount), sign = amount < 0 ? "-" : "", end = isPercent ? "%" : ""
        if size >= Decimal(sign: .plus, exponent: 21, significand: 1) || (size != 0 && size < Decimal(sign: .plus, exponent: -places - 3, significand: 1)) {
            return sign + Self.scientific(size) + end
        }
        // The digits after the zeros of 0.000123456 count.
        var scale = places
        var limit = Decimal(sign: .plus, exponent: -1, significand: 1)
        if size != 0 { while size < limit { limit /= 10; scale += 1 } }
        let digits = "\(size.rounded(scale))".split(separator: ".")
        var whole = String(digits[0])
        if groups {
            var parts: [Substring] = [], rest = whole[...]
            while rest.count > 3 { parts.insert(rest.suffix(3), at: 0); rest = rest.dropLast(3) }
            whole = ([rest] + parts).joined(separator: ",")
        }
        let text = digits.count > 1 ? "\(whole).\(digits[1])" : whole
        return (text == "0" ? "" : sign) + text + end
    }

    private func radix(_ radix: Int, _ start: String) -> String {
        guard let number = Int64("\(amount)") else { return Value(amount: amount).text }
        return (number < 0 ? "-" : "") + start + String(number.magnitude, radix: radix, uppercase: true)
    }

    private static func scientific(_ size: Decimal) -> String {
        let digits = "\(size.significand)", exponent = size.exponent + digits.count - 1
        var first = Decimal(sign: .plus, exponent: 1 - digits.count, significand: size.significand).rounded(9), power = exponent
        if first >= 10 { first /= 10; power += 1 }
        return "\(first)e\(power)"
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

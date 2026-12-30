import Foundation

/// What a number is counted in: grams, dollars, or a currency the sheet named.
/// A value holds only a reference to it, so a number with a unit takes no more of the stack than one without.
final class Unit: Sendable, Equatable {
    enum Kind: Sendable, Equatable { case mass, length, time, data, volume, money }
    /// As shown: `g`, `BNB`.
    let name: String
    let kind: Kind
    /// How many of the kind's smallest unit one is. Not for money: its rates come from the sheet.
    let factor: Decimal
    /// Goes before the number, as `$` and `Rp `.
    let sign: String?

    init(name: String, kind: Kind, factor: Decimal = 1, sign: String? = nil) { (self.name, self.kind, self.factor, self.sign) = (name, kind, factor, sign) }

    static func == (a: Unit, b: Unit) -> Bool { a.name == b.name && a.kind == b.kind }

    /// The number with its unit: `700 g`, `$5.00`, `-Rp 1,500.00`.
    func written(_ number: String) -> String {
        guard let sign else { return "\(number) \(name)" }
        return number.hasPrefix("-") ? "-\(sign)\(number.dropFirst())" : sign + number
    }
}

enum Units {
    /// By the word after a number, in small letters.
    static let words: [String: Unit] = {
        var words: [String: Unit] = [:]
        func add(_ kind: Unit.Kind, _ name: String, _ factor: Decimal, _ others: String...) {
            for word in [name.lowercased()] + others { words[word] = Unit(name: name, kind: kind, factor: factor) }
        }
        add(.mass, "mg", 1, "milligram", "milligrams")
        add(.mass, "g", 1_000, "gr", "gram", "grams")
        add(.mass, "kg", 1_000_000, "kilo", "kilos", "kilogram", "kilograms")
        add(.mass, "oz", Decimal(string: "28349.523125")!, "ounce", "ounces")
        add(.mass, "lb", Decimal(string: "453592.37")!, "lbs", "pound", "pounds")
        add(.length, "mm", 1, "millimeter", "millimeters", "millimetre", "millimetres")
        add(.length, "cm", 10, "centimeter", "centimeters", "centimetre", "centimetres")
        add(.length, "m", 1_000, "meter", "meters", "metre", "metres")
        add(.length, "km", 1_000_000, "kilometer", "kilometers", "kilometre", "kilometres")
        add(.length, "inches", Decimal(string: "25.4")!, "inch")
        add(.length, "ft", Decimal(string: "304.8")!, "foot", "feet")
        add(.length, "yd", Decimal(string: "914.4")!, "yard", "yards")
        add(.length, "mi", Decimal(string: "1609344")!, "mile", "miles")
        add(.time, "ms", 1, "millisecond", "milliseconds")
        add(.time, "s", 1_000, "sec", "secs", "second", "seconds")
        add(.time, "min", 60_000, "mins", "minute", "minutes")
        add(.time, "h", 3_600_000, "hr", "hrs", "hour", "hours")
        add(.time, "days", 86_400_000, "day")
        add(.time, "weeks", 604_800_000, "week")
        add(.data, "bytes", 1, "byte")
        add(.data, "KB", 1_000)
        add(.data, "MB", 1_000_000)
        add(.data, "GB", 1_000_000_000)
        add(.data, "TB", 1_000_000_000_000)
        add(.data, "KiB", 1_024)
        add(.data, "MiB", 1_048_576)
        add(.data, "GiB", 1_073_741_824)
        add(.data, "TiB", 1_099_511_627_776)
        add(.volume, "ml", 1, "milliliter", "milliliters", "millilitre", "millilitres")
        add(.volume, "L", 1_000, "liter", "liters", "litre", "litres")
        for (code, sign) in [("USD", "$"), ("EUR", "€"), ("GBP", "£"), ("JPY", "¥"), ("INR", "₹"), ("IDR", "Rp "), ("BTC", "₿")] { words[code.lowercased()] = Unit(name: code, kind: .money, sign: sign) }
        for code in ["SGD", "AUD", "CAD", "CHF", "CNY", "HKD", "MYR", "THB", "PHP", "VND", "KRW", "AED", "SAR", "ETH", "BNB", "ADA", "DASH", "USDC", "USDT", "DAI", "SOL", "XRP", "DOGE", "DOT", "LTC", "TRX", "MATIC", "AVAX", "LINK", "ATOM", "TON", "SUI"] {
            words[code.lowercased()] = Unit(name: code, kind: .money)
        }
        return words
    }()

    /// By the sign before a number.
    static let signs: [String: Unit] = ["$": words["usd"]!, "€": words["eur"]!, "£": words["gbp"]!, "¥": words["jpy"]!, "₹": words["inr"]!, "₿": words["btc"]!, "rp": words["idr"]!]

    /// The unit that the word at `index` gives to what is before it, or that it asks for after `in`, `to` or `as`.
    /// A word that stands anywhere else is a word like any other: `m` in `rent m` is nothing.
    static func unit(at index: Int, in tokens: [Token], _ rates: Rates) -> Unit? {
        guard index > 0, index < tokens.count, tokens[index].isWord, let unit = rates.unit(tokens[index].text) else { return nil }
        // min(3, 4)
        if index + 1 < tokens.count, tokens[index + 1].isSymbol("("), tokens[index + 1].isAttached, Functions.names.contains(tokens[index].text) { return nil }
        let before = tokens[index - 1]
        if before.isNumber || before.isSymbol(")") { return unit }
        guard before.isWord else { return before.isValue && unit.kind == .money ? unit : nil }
        if ["in", "to", "as"].contains(before.text) { return unit }
        // 5k USD, 3 million IDR
        let isScale = before.isAttached ? Words.shortScales[before.raw] != nil : Words.scales[before.text] != nil
        return isScale && index > 1 && tokens[index - 2].isNumber ? unit : nil
    }

    /// `$` or `Rp` before a number.
    static func sign(at index: Int, in tokens: [Token]) -> Unit? {
        guard index >= 0, index + 1 < tokens.count, tokens[index].isWord, tokens[index + 1].isNumber else { return nil }
        return signs[tokens[index].text]
    }
}

/// The currencies a sheet named, and what one is worth in another: `1 COIN = 1.25 USDC`.
public struct Rates: Sendable, Equatable {
    struct Rate: Sendable, Equatable { var from: String, to: String, factor: Decimal }
    /// By the word, in small letters.
    var units: [String: Unit] = [:]
    var rates: [Rate] = []

    public init() {}

    func unit(_ word: String) -> Unit? { units[word] ?? Units.words[word] }

    mutating func set(_ amount: Decimal, _ from: Unit, as value: Decimal, _ to: Unit) {
        guard amount != 0, value != 0, from != to else { return }
        rates.removeAll { ($0.from == from.name && $0.to == to.name) || ($0.from == to.name && $0.to == from.name) }
        rates.append(Rate(from: from.name, to: to.name, factor: value / amount))
    }

    /// `nil` if nothing says how one becomes the other.
    func convert(_ amount: Decimal, from: Unit, to: Unit) -> Decimal? {
        if from == to { return amount }
        guard from.kind == to.kind else { return nil }
        if from.kind != .money { return amount * from.factor / to.factor }
        // Through other currencies too: COIN to USDC to IDR.
        var seen: Set<String> = [from.name], reached = [(name: from.name, amount: amount)]
        while !reached.isEmpty {
            var next: [(name: String, amount: Decimal)] = []
            for place in reached {
                for rate in rates {
                    let step: (name: String, amount: Decimal)? = rate.from == place.name ? (rate.to, place.amount * rate.factor) : rate.to == place.name ? (rate.from, place.amount / rate.factor) : nil
                    guard let step, seen.insert(step.name).inserted else { continue }
                    if step.name == to.name { return step.amount }
                    next.append(step)
                }
            }
            reached = next
        }
        return nil
    }
}

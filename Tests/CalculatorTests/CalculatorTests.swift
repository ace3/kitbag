import Foundation
import Testing
@testable import Calculator

/// The answers of a sheet, with "-" for a line without one and "!" for a problem.
private func answers(_ text: String) -> [String] { Sheet(text).lines.map { $0.value?.text ?? ($0.problem == nil ? "-" : "!") } }
private func answer(_ text: String) -> String { answers(text).last! }

@Suite struct Sums {
    @Test(arguments: [
        ("1 + 2 * 3", "7"), ("(1 + 2) * 3", "9"), ("2^3^2", "512"), ("-2^2", "-4"), ("2 ** -1", "0.5"), ("10 / 4", "2.5"), ("7 − 2 × 3 ÷ 2", "4"),
        ("0.1 + 0.2", "0.3"), ("1/3", "0.333333"), ("1/3*3", "1"), ("2/3", "0.666667"), ("1,234.5 + 1", "1,235.5"), ("1_000_000 * 3", "3,000,000"), ("19.99 * 3", "59.97"),
        ("17 mod 5", "2"), ("-17 mod 5", "-2"), ("5k + 2M", "2,005,000"), ("3 million / 2", "1,500,000"), ("1.5e3", "1,500"), (".5 + 1.", "1.5"),
        ("2(3 + 4)", "14"), ("2 pi", "6.283185"), ("(1+1)(2+2)", "8"), ("3 x 4", "12"), ("3 plus 4 times 2 minus 1", "10"), ("5 + 3 =", "8"), ("--5", "5"),
        ("sqrt(16) + max(1,2, 3)", "7"), ("round(2.345, 2)", "2.35"), ("round(-2.5)", "-3"), ("floor(-1.5)", "-2"), ("ceil(1.2)", "2"), ("log(1000)", "3"), ("ln(e)", "1"), ("abs(-3)", "3"),
        ("average(1, 2, 6)", "3"), ("2^0.5", "1.414214"), ("0xFF + 1", "0x100"), ("255 in hex", "0xFF"), ("0b1010 in decimal", "10"), ("5 in binary", "0b101"), ("-0.0000001", "-0.0000001"),
        ("0.00012345678", "0.000123457"), ("10^21", "1e21"), ("2^100", "1.267650600e30".replacingOccurrences(of: "600e", with: "6e")), ("123456789012345678", "123,456,789,012,345,678"), ("0 * -1", "0"),
    ])
    func calculates(_ line: String, _ expected: String) { #expect(answer(line) == expected) }

    @Test(arguments: [
        ("200 + 10%", "220"), ("200 - 10%", "180"), ("200 * 10%", "20"), ("10% of 200", "20"), ("10% off 200", "180"), ("10% on 200", "220"), ("100 + 10% of 50", "105"), ("10% of 50 + 3", "8"),
        ("20 as a % of 80", "25%"), ("20 as % of 80", "25%"), ("20 is 25% of what", "80"), ("25% of what is 20", "80"), ("20 is what % of 80", "25%"), ("5% + 6%", "11%"), ("50% * 50%", "25%"),
        ("10% / 2", "5%"), ("5 / 10%", "50"), ("0.25 as %", "25%"), ("10 percent of 50", "5"), ("(10 + 5)% of 200", "30"), ("50%^2", "0.25"),
    ])
    func percentages(_ line: String, _ expected: String) { #expect(answer(line) == expected) }

    @Test(arguments: ["1 / 0", "5 +", "(1 + 2", "1 + 2)", "1.500.000", "1,50", "12,34,567", "10 % 3", "sqrt(-1)", "foo + 1", "10^400", "9^9^9", "sum", "prev", "2 = 3", "of = 3", "x += 1", "round(1,234.5)", "sqrt()", "1.5 in hex", "5 = 5 = 5", "0^-1", "exp(1000)", "0xZZ + 1", "0xFFFFFFFFFFFFFFFFFF"])
    func explains(_ line: String) { #expect(answer(line) == "!") }

    @Test(arguments: ["", "   ", "Buy milk", "Call 2 people", "https://example.com/a", "# 1 + 1", "// 1 + 1", "Rent:", "🐈 cats", "Note: ask Anna", "¿"])
    func notesStayNotes(_ line: String) { #expect(answer(line) == "-") }
}

@Suite struct Lines {
    @Test func namesAndLabels() {
        #expect(answers("price = 20\nMonthly rent: 500\nmonthly rent * 2 + Price\nprice += 10%\nprice\ncost of food = 5\n10% of cost of food\nyear 2 = 7\nyear 2 + 1")
            == ["20", "500", "1,020", "22", "22", "5", "0.5", "7", "8"])
        // A name wins over a word with a meaning of its own.
        #expect(answers("total = 50\nx = 3\n2 x\nx * 2\ntotal + 1\ne = 1\ne\na = 4\na + 1\nk = 2\n5 k") == ["50", "3", "6", "6", "51", "1", "1", "4", "5", "2", "10"])
        #expect(answers("a + 1\na = 1") == ["!", "1"])
        #expect(answers("tax = 11%\n200 + tax\nprev * 2") == ["11%", "222", "444"])
        #expect(answers("a’b = 2\na'b + 1\nprijs größe = 3\nPRIJS GRÖSSE") .prefix(3) == ["2", "3", "3"])
    }

    @Test func totals() {
        #expect(answers("# Trip\nHotel: 3 * 120\nFood: 50\nnot a sum\ntax = 10%\nsum\naverage\ncount\nsum + tax\n\n1\n2\nsum") == ["-", "360", "50", "-", "10%", "410", "205", "2", "451", "-", "1", "2", "3"])
        // A total isn't counted again.
        #expect(answers("1\n2\nsubtotal\n4\nsubtotal\ntotal") == ["1", "2", "3", "4", "4", "7"])
        #expect(answers("Food: 5\nAll food: sum\n\nTravel: 7\nAll travel: sum\n\nall food + all travel").last == "12")
        #expect(answers("1\nsum(2, 3)\nsum") == ["1", "5", "6"])
    }

    @Test func oneAnswerForEachLine() {
        #expect(answers("1\r\n2\r\r3\n").count == 5 && answers("1\r\n2\r\r3\n") == ["1", "2", "-", "3", "-"])
        #expect(answers("1 + 1 // two\n//\n") == ["2", "-", "-"])
        #expect(Sheet("1/3").lines[0].value?.copyText == "0.333333333333" && Sheet("1234567.5").lines[0].value?.copyText == "1234567.5")
    }

    @Test func marksFitTheText() {
        let text = "# 🐈 é\r\nCafé 🐈: 5 // x\nrent = 3\nrent * 2\nsum"
        let found = Sheet(text).marks.map { "\($0.mark):\((text as NSString).substring(with: $0.range))" }
        #expect(found == ["heading:# 🐈 é", "comment:// x", "label:Café 🐈:", "name:rent", "name:rent", "name:sum"])
    }

    /// Whatever is typed, there is an answer or a reason, and never a crash.
    @Test func anythingCanBeTyped() {
        let pieces = ["1", "1,000", "%", "(", ")", "+", "-", "*", "/", "^", "=", "+=", " ", "of", "is", "what", "as", "a", "in", "hex", "sum", "prev", "sqrt(", ",", ":", "//", "#", "x", "k", "0x", ".", "e", "🐈", "mod", "\n"]
        var seed: UInt64 = 7
        func random() -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int(seed >> 33) }
        for _ in 0..<20_000 {
            let text = (0..<(random() % 9 + 1)).map { _ in pieces[random() % pieces.count] }.joined(separator: random() % 2 == 0 ? " " : "")
            let sheet = Sheet(text), length = text.utf16.count
            #expect(sheet.marks.allSatisfy { $0.range.length >= 0 && $0.range.upperBound <= length }, "\(text)")
            for line in sheet.lines { if let value = line.value { #expect(!value.amount.isNaN && !value.text.isEmpty, "\(text)") } }
        }
        #expect(answer(String(repeating: "(", count: 1500) + "1") == "!" && answer(String(repeating: "-", count: 1500) + "1") == "!")
        #expect(answer(String(repeating: "2^", count: 900) + "1") == "!" && answer(String(repeating: "1% of ", count: 300) + "1") == "!")
        #expect(answer(String(repeating: "(", count: 12) + "1" + String(repeating: ")", count: 12)) == "1")
    }

    @Test func aLongSheetIsQuick() {
        let text = "a = 5\n" + String(repeating: "Item one: a * 3 + 10%\nsum\n", count: 5000), start = ContinuousClock.now
        let lines = Sheet(text).lines
        #expect(lines.count == 10_002 && lines.last?.start == text.utf16.count && lines[10_000].value?.text == "82,505")
        // Far more than it needs, for a busy Mac.
        #expect(start.duration(to: .now) < .seconds(15))
    }
}

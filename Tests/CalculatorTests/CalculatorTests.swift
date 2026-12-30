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
        ("17 mod 5", "2"), ("-17 mod 5", "-2"), ("10 % 3", "1"), ("10%3", "1"), ("5k + 2M", "2,005,000"), ("3 million / 2", "1,500,000"), ("2B + 1T", "1,002,000,000,000"), ("1.5e3", "1,500"), (".5 + 1.", "1.5"),
        ("2(3 + 4)", "14"), ("2 pi", "6.283185"), ("(1+1)(2+2)", "8"), ("3 x 4", "12"), ("3 x4", "12"), ("3 plus 4 times 2 minus 1", "10"), ("5 + 3 =", "8"), ("--5", "5"),
        ("1000 divided by 200", "5"), ("3 multiplied by 4", "12"), ("3 to the power of 2", "9"), ("remainder of 21 divided by 5", "1"),
        ("sqrt(16) + max(1,2, 3)", "7"), ("round(2.345, 2)", "2.35"), ("round(-2.5)", "-3"), ("floor(-1.5)", "-2"), ("ceil(1.2)", "2"), ("log(1000)", "3"), ("ln(e)", "1"), ("abs(-3)", "3"),
        ("average(1, 2, 6)", "3"), ("2^0.5", "1.414214"), ("0xFF + 1", "0x100"), ("255 in hex", "0xFF"), ("0b1010 in decimal", "10"), ("5 in binary", "0b101"), ("-0.0000001", "-0.0000001"),
        ("0x2F1A to decimal", "12,058"), ("0b101101 as base 8", "0o55"), ("hex(99)", "0x63"), ("bin(0x73)", "0b1110011"), ("int(0o55)", "45"), ("0xF0 & 0x3C", "0x30"), ("1 << 4", "16"), ("12 xor 5", "9"), ("6 | 1", "7"),
        ("0.00012345678", "0.000123457"), ("10^21", "1,000,000,000,000,000,000,000"), ("2^100", "1,267,650,600,228,229,401,496,703,205,376"), ("123456789012345678", "123,456,789,012,345,678"), ("0 * -1", "0"),
        ("cbrt(343)", "7"), ("square root of 81", "9"), ("cube root of 27", "3"), ("√16 + 1", "5"), ("root 5 of 100", "2.511886"), ("log2(8)", "3"), ("log 20 base 4", "2.160964"), ("81 is 9 to what power", "2"),
        ("5!", "120"), ("fact(5)", "120"), ("sind(30)", "0.5"), ("sin(90 degrees)", "1"), ("asind(0.5)", "30"), ("cos(pi)", "-1"), ("sin(pi)", "0"), ("tau / pi", "2"), ("phi", "1.618034"),
        ("total of 3, 4, 7 and 9", "23"), ("average of 36, 42, 19 and 81", "44.5"), ("count of 1, 2, 3, 4, 5", "5"), ("median of 10, 20 and 30", "20"), ("standard deviation of 20, 30 and 40", "10"),
        ("larger of 100 and 200", "200"), ("lesser of 5 and 10", "5"), ("half of 175", "87.5"), ("midpoint between 150 and 300", "225"), ("gcd of 20 and 30", "10"), ("lcm of 5 and 8", "40"),
        ("10 permutation 3", "720"), ("3 combinations of 25", "2,300"), ("clamp 26 between 5 and 25", "25"), ("clamp 4 from 5 to 25", "5"),
        ("6 is to 60 as 8 is to what", "80"), ("5 is to 10 as what is to 80", "40"),
        ("3 > 2", "true"), ("3 <= 2", "false"), ("2 == 2 and 3 != 3", "false"), ("1 > 2 || 2 > 1", "true"), ("true if 2 > 1", "true"), ("false unless 1 > 2", "false"),
    ])
    func calculates(_ line: String, _ expected: String) { #expect(answer(line) == expected) }

    @Test(arguments: [
        ("200 + 10%", "220"), ("200 - 10%", "180"), ("200 * 10%", "20"), ("10% of 200", "20"), ("10% off 200", "180"), ("10% on 200", "220"), ("100 + 10% of 50", "105"), ("10% of 50 + 3", "8"),
        ("20 as a % of 80", "25%"), ("20 as % of 80", "25%"), ("20 is 25% of what", "80"), ("25% of what is 20", "80"), ("20 is what % of 80", "25%"), ("5% + 6%", "11%"), ("50% * 50%", "25%"),
        ("10% / 2", "5%"), ("5 / 10%", "50"), ("0.25 as %", "25%"), ("10 percent of 50", "5"), ("(10 + 5)% of 200", "30"), ("50%^2", "0.25"), ("10 % of 50", "5"),
        ("180 is 10% off what", "200"), ("220 is 10% on what", "200"), ("180 is what % off 200", "10%"), ("180 is what % on 150", "20%"), ("50 to 75 is what %", "50%"), ("40 to 90 as %", "125%"),
        ("3/20 is what %", "15%"), ("3 in 20 is what %", "15%"), ("2/5 as percent", "40%"), ("30% + 0.4", "70%"), ("100% + 2 + 30%", "330%"), ("20% as dec", "0.2"), ("20% as number", "0.2"),
        ("2/3 of 600", "400"), ("50 is 1/5 of what", "250"), ("2/10 as fraction", "1/5"), ("50% as fraction", "1/2"), ("0.75 as fraction", "3/4"),
        ("20/5 as multiplier", "4x"), ("50 as x of 5", "10x"), ("2 as multiplier on 1", "1x"), ("1 as x off 2", "0.5x"), ("50 to 75 is what x", "1.5x"), ("20 to 40 as x", "2x"),
    ])
    func percentages(_ line: String, _ expected: String) { #expect(answer(line) == expected) }

    @Test(arguments: [
        ("1/3 to 2 dp", "0.33"), ("pi to 5 digits", "3.14159"), ("2/3 to 0 dp", "1"), ("1.5 to 3 decimals", "1.5"), ("5.5 rounded", "6"), ("5.5 rounded down", "5"), ("5.2 rounded up", "6"),
        ("37 to nearest 10", "40"), ("2,100 to nearest thousand", "2,000"), ("490 rounded to nearest hundred", "500"), ("21 rounded up to nearest 5", "25"), ("17 rounded down to nearest 3", "15"),
        ("1234567 as sci", "1.234567e6"), ("0.00012 as scientific", "1.2e-4"), ("12.5% to 0 dp", "13%"),
    ])
    func rounds(_ line: String, _ expected: String) { #expect(answer(line) == expected) }

    /// What is easy to guess is forgiven, and words the calculator doesn't know are left out.
    @Test(arguments: [
        ("5 +", "5"), ("(1 + 2", "3"), ("1 + 2)", "3"), ("20 + 400 +", "420"), ("45.5 * ", "45.5"), ("2 = 3", "3"), ("5 = 5 = 5", "5"), ("9900/1000 = 9.9", "9.9"),
        ("1.500.000", "1,500,000"), ("1.500.000,25", "1,500,000.25"), ("483,25", "483.25"), ("0,0087 * 1000", "8.7"), ("31407,518 + 1", "31,408.518"), ("65,000", "65,000"), ("1,50", "1.5"),
        ("Call 2 people", "2"), ("anna 200000", "200,000"), ("chicken satay 42,000", "42,000"), ("Paid 900 rupiah", "900"), ("day 28 − 1.2 left", "26.8"), ("1. first idea", "1"),
        ("foo + 1", "1"), ("12 apples * 3", "36"), ("fish - chips 12", "12"), ("Issue 5 XY-1", "5"), ("250gr = 3x 23300", "69,900"),
        ("999 (for the phone 16)", "999"), ("5 (gross)", "5"), ("(95000 m2) + (90500 m2)", "185,500"), ("12 \"inch\" * 2", "24"), ("29958 <-- what is left", "29,958"), ("7 -> 8", "7"),
        ("meet at 4. then 13:00/14:00", "4"), ("0.5 (see 192.168.0.1)", "0.5"), ("100 # + 20 #", "120"), ("3 on Monday", "3"), ("5 in the box", "5"),
    ])
    func forgives(_ line: String, _ expected: String) { #expect(answer(line) == expected) }

    @Test(arguments: ["1 / 0", "12,34,567", "sqrt(-1)", "10^400", "9^9^9", "sum", "prev", "x += 1", "round(1,234.5)", "sqrt()", "1.5 in hex", "0^-1", "exp(1000)", "5 5", "2 + * 3", "fact(2.5)", "1 << 80", "3 and 4", "tan(90 degrees)"])
    func explains(_ line: String) { #expect(answer(line) == "!") }

    @Test(arguments: [
        "", "   ", "Buy milk", "https://example.com/a", "# 1 + 1", "// 1 + 1", "Rent:", "🐈 cats", "Note: ask Anna", "¿", "---", "− − −", "=====", "Total so far", "the average of it all",
        "0x1234567890abcdef1234567890ABCDEF12345678", "at 15:00", "192.168.0.1", "price(3) * 2", "x =", "(see the notes)", "decision = keep (not now)", "return a.mul(b).div(c);", "0xFFFFFFFFFFFFFFFFFF",
    ])
    func notesStayNotes(_ line: String) { #expect(answer(line) == "-") }

    @Test func writesAnswersAsAsked() {
        let third = Sheet("1234567 / 3").lines[0].value!, small = Sheet("0.000004424357094407").lines[0].value!, large = Sheet("4 * 10^21 + 59").lines[0].value!
        #expect(third.text(Format(places: 15, groups: false)) == "411522.333333333333333" && third.text(Format(places: 2)) == "411,522.33" && third.text(Format(places: 0)) == "411,522")
        #expect(third.text(Format(places: Format.mostPlaces, groups: false)).hasPrefix("411522.33333333333333333333") && third.copyText(Format(places: 2)) == "411522.333333333333")
        // As many decimals as asked, and a very small number keeps six of its digits.
        #expect(small.text(Format(places: 15)) == "0.000004424357094" && small.text == "0.00000442436" && small.text(Format(places: 2)) == "0.0000044" && small.text(Format(places: 0)) == "0")
        #expect(large.text(Format(groups: false)) == "4000000000000000000059" && large.text(Format(large: .scientific)) == "4e21" && large.text(Format(large: .symbols)) == "4,000,000,000T")
        #expect(Sheet("1.7M").lines[0].value!.text(Format(large: .symbols)) == "1.7M" && Sheet("300000").lines[0].value!.text(Format(large: .symbols)) == "300k" && Sheet("99999").lines[0].value!.text(Format(large: .symbols)) == "99,999")
        // What the line asks for wins.
        #expect(Sheet("1/3 to 4 dp").lines[0].value!.text(Format(places: 1)) == "0.3333" && Sheet("1/3 to 4 dp").lines[0].value!.copyText == "0.3333")
        #expect(Sheet("10^40").lines[0].value!.text == "1e40" && Sheet("1/10^30").lines[0].value!.text == "1e-30")
        // What is left of two numbers that are the same but for their last digits.
        #expect(answers("a = 1.374826\nb = a / 3 * 3\nb - a").last == "0")
    }

    @Test func rewritesHowALineIsShown() {
        #expect(Sheet.line("1/3", written: "to 2 dp") == "1/3 to 2 dp" && Sheet.line("1/3 to 2 dp", written: "to 4 dp") == "1/3 to 4 dp" && Sheet.line("1/3 to 2 dp", written: nil) == "1/3")
        #expect(Sheet.line("cost = 1/3 as sci  // a guess", written: "to 0 dp") == "cost = 1/3 to 0 dp  // a guess" && Sheet.line("5 <-- left", written: "as sci") == "5 as sci <-- left")
        #expect(Sheet.line("", written: "to 2 dp") == "" && Sheet.line("// note", written: "to 2 dp") == "// note")
    }
}

@Suite struct Amounts {
    /// A number keeps what it is a number of.
    @Test(arguments: [
        ("350 g", "350 g"), ("350g × 2", "700 g"), ("3 * 1.5kg", "4.5 kg"), ("6 kg / 4", "1.5 kg"), ("1/3 kg", "0.333333 kg"), ("6 kg / 500 g", "12"), ("(1 + 2) kg", "3 kg"), ("5 kg + 3", "8 kg"), ("10 − 2 g", "8 g"),
        ("350 g + 1 kg", "1,350 g"), ("1 kg + 350 g", "1.35 kg"), ("2 h + 30 min", "2.5 h"), ("sum(1 g, 2 g)", "3 g"), ("round(2.345 kg, 1)", "2.3 kg"), ("max(3 km, 2 km)", "3 km"), ("20% of 50 kg", "10 kg"), ("50 kg + 10%", "55 kg"),
        ("$100 + $20", "$120.00"), ("$ 100 * 3", "$300.00"), ("$100 / 3", "$33.333333"), ("$100 / $20", "5"), ("$100 / 4 kg", "$25.00"), ("2 kg * $5", "$10.00"), ("$5 − $10", "-$5.00"), ("$1234567.891", "$1,234,567.891"),
        ("(95000 IDR) + (90500 IDR)", "Rp 185,500.00"), ("Rp50000", "Rp 50,000.00"), ("Rp 1.500.000", "Rp 1,500,000.00"), ("3 x Rp15000", "Rp 45,000.00"), ("5k IDR", "Rp 5,000.00"), ("2 million idr", "Rp 2,000,000.00"),
        ("0.12 BTC + 0.11 BTC", "₿0.23"), ("₿0.5 * 2", "₿1.00"), ("2 * 3bnb", "6.00 BNB"), ("(10/4)*2 DASH", "5.00 DASH"), ("0.1 eth", "0.10 ETH"), ("12.5 USDC", "12.50 USDC"), ("€5 + €7.5", "€12.50"), ("£3", "£3.00"), ("5 usd", "$5.00"),
        ("$5.678 rounded", "$6.00"), ("round($5.678, 2)", "$5.68"), ("$5.678 to 1 dp", "$5.7"), ("$50 − 10%", "$45.00"), ("1 kg > 500 g", "true"), ("$5 == 5 USD", "true"),
    ])
    func carries(_ line: String, _ expected: String) { #expect(answer(line) == expected) }

    @Test(arguments: [
        ("2 kg in g", "2,000 g"), ("5 kg to lb", "11.023113 lb"), ("12 oz in g", "340.194278 g"), ("1 mi in km", "1.609344 km"), ("12 inches in cm", "30.48 cm"), ("6 ft to m", "1.8288 m"), ("90 min in h", "1.5 h"),
        ("3 days in h", "72 h"), ("1 week in days", "7 days"), ("1 h in s", "3,600 s"), ("1.5 GB in MB", "1,500 MB"), ("1 GiB in MiB", "1,024 MiB"), ("500 ml in liters", "0.5 L"), ("2 l in ml", "2,000 ml"), ("2 h 30 min", "2.5 h"), ("5 ft 3 inches in cm", "160.02 cm"), ("1 h 30 min 15 s in s", "5,415 s"), ("2 kg 500 g × 2", "5 kg"), ("5 in kg", "5 kg"), ("(2 kg + 500 g) as g", "2,500 g"),
    ])
    func converts(_ line: String, _ expected: String) { #expect(answer(line) == expected) }

    /// A unit's word counts after a number. Anywhere else it is a word like any other.
    @Test(arguments: [
        ("5m", "5,000,000"), ("5 m", "5 m"), ("min(3, 4)", "3"), ("2400g = 10", "10"), ("Paid 900 rupiah", "900"), ("3 on Monday", "3"), ("5 in the box", "5"), ("5 in", "5"), ("3 km to", "3 km"), ("5 as $", "5"),
        ("week 2: got 0.5 bnb back", "0.50 BNB"), ("lunch on the 4th was $12.50", "$12.50"), ("7 kg as percent", "700%"), ("$255 in hex", "0xFF"),
    ])
    func readsUnitsWhereTheyFit(_ line: String, _ expected: String) { #expect(answer(line) == expected) }

    @Test(arguments: ["5 kg + 2 m", "5 kg in m", "5 USD + 3 EUR", "10 BTC in IDR", "3 kg > $2"])
    func explainsWhatCantBe(_ line: String) { #expect(answer(line) == "!") }

    @Test func ratesAreWritten() {
        // What one is worth is a line of the sheet. It works both ways, and through another currency.
        #expect(answers("1 COIN = 1.25 USDC\n8 COIN in USDC\n10 USDC to COIN\n4 COIN + 5 USDC\n1 USDC = 16000 IDR\n2 COIN as IDR\nRp 80000 in COIN")
            == ["1.25 USDC", "10.00 USDC", "8.00 COIN", "8.00 COIN", "Rp 16,000.00", "Rp 40,000.00", "4.00 COIN"])
        let sheet = Sheet("1 BTC = $50000\n0.5 BTC in USD\n1 BTC = $60000\n0.5 BTC in USD\nfee = 0.001 BTC\n2 − fee\nfee in USD")
        #expect(sheet.lines.map { $0.value?.text ?? "!" } == ["$50,000.00", "$25,000.00", "$60,000.00", "$30,000.00", "₿0.001", "₿1.999", "$60.00"])
        // A line that says what one is worth isn't an amount of the sheet.
        #expect(sheet.lines.map(\.counts) == [false, true, false, true, false, true, true])
        // Every sheet can use the rates and currencies of the names in Settings.
        #expect(Sheet("3 COIN in USDC\n2 COIN", shared: Sheet("1 COIN = 2 USDC").shared).lines.map { $0.value?.text ?? "!" } == ["6.00 USDC", "2.00 COIN"])
        #expect(answer("3 COIN in USDC") == "3.00 USDC" && answer("1 kg = 5 USDC\n2 kg in USDC") == "!")
    }

    @Test func totalsKeepTheUnit() {
        #expect(answers("Rent: $500\nFood: $40.50\nsum\n\n350 g\n1 kg\ntotal\naverage") == ["$500.00", "$40.50", "$540.50", "-", "350 g", "1 kg", "1,350 g", "675 g"])
        let sheet = Sheet("Rent: $500\nFood: $40.50\nnote")
        #expect(sheet.summary().map { [$0.sum.text, $0.average.text, $0.median.text] } == ["$540.50", "$270.25", "$270.25"] && sheet.summary()?.sum.copyText == "540.5")
        // A number without a unit is one of the others. Kilograms and dollars don't add up.
        #expect(Sheet("2 kg\n$3\n4").summary() == nil && Sheet("2 kg\n4").summary()?.sum.text == "6 kg" && answers("2 kg\n$3\nsum\n\n2 kg\n4\nsum").map { $0 == "!" ? $0 : "" + $0 }[2...] == ["!", "-", "2 kg", "4", "6 kg"])
        #expect(Sheet("1 USD = 16000 IDR\n$2\nRp 16000").summary()?.sum.text == "$3.00")
    }

    @Test func showsMoneyWithCents() {
        let value = Sheet("$1234.5").lines[0].value!
        #expect(value.text(Format(places: 2, groups: false)) == "$1234.50" && value.text(Format(places: 0, groups: true)) == "$1,234.50" && value.copyText == "1234.5")
        #expect(Sheet("0.5 BTC as sci").lines[0].value?.text == "5e-1" && Sheet("1/3 kg").lines[0].value?.text(Format(places: 2, groups: true)) == "0.33 kg")
    }
}

@Suite struct Lines {
    @Test func namesAndLabels() {
        #expect(answers("price = 20\nMonthly rent: 500\nmonthly rent * 2 + Price\nprice += 10%\nprice\ncost of food = 5\n10% of cost of food\nyear 2 = 7\nyear 2 + 1")
            == ["20", "500", "1,020", "22", "22", "5", "0.5", "7", "8"])
        // A name wins over a word with a meaning of its own.
        #expect(answers("total = 50\nx = 3\n2 x\nx * 2\ntotal + 1\ne = 1\ne\na = 4\na + 1\nk = 2\n5 k") == ["50", "3", "6", "6", "51", "1", "1", "4", "5", "2", "10"])
        // A name counts from its line on. Before that it is a word like any other.
        #expect(answers("a + 1\na = 1") == ["1", "1"])
        #expect(answers("$eth = 1600\n2 * $eth\neth-usd = 7\neth-usd * 2\n2400g = 10\n2400g * 3\npercent = 30\n(percent / 100) * 50\nplus = 5\nminus = 2\nplus - minus") == ["1,600", "3,200", "7", "14", "10", "30", "30", "15", "5", "2", "3"])
        // The first part of a = b = c names it, and the last part is its answer.
        #expect(answers("z = (70/200) * 48 = 16.8\nz + 1\nrate 0.5\nrate = 2\nrate 0.5") == ["16.8", "17.8", "0.5", "2", "0.5"])
        #expect(answers("price = 45\nif price > 30 then fee = 20% else fee = 5%\nprice * fee\nif price > 99 then fee = 1\nfee\nif fee then 1") == ["45", "20%", "9", "-", "20%", "!"])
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

    @Test func aLineCanUseTheAnswerOfAnother() {
        #expect(answers("Hotel: 3 * 120\nnote\nline1 / 2\nLINE3 + line1 to 1 dp\nline2 + 1\nline9\nline6\nline0 * 2\nabout line1") == ["360", "-", "180", "540", "!", "!", "!", "!", "360"])
        let text = "5\nline1 * 2 // twice\nline7\n(line2)"
        let sheet = Sheet(text)
        #expect(sheet.references.map { "\((text as NSString).substring(with: $0.range)):\($0.line.map(String.init) ?? "-"):\($0.value?.text ?? "-")" } == ["line1:0:5", "line7:-:-", "line2:1:10"])
        #expect(sheet.lines[2].problem == "Line 7 isn’t above this line." && Sheet("\nline1").lines[1].problem == "Line 1 has no answer." && Sheet("line0").lines[0].problem == "The line it pointed to was deleted.")
        // A name of the user's wins.
        #expect(answers("5\nline1 = 7\nline1 + 1") == ["5", "7", "8"] && Sheet("5\nline1 = 7\nline1 + 1").references.isEmpty)
        #expect(answers("4\nif line1 > 3 then line1 * 2 else 0\nsum") == ["4", "8", "12"])
    }

    @Test func namesFromElsewhere() {
        let names = Sheet("unit = 10^3\nrate: 2%\nnot one").names
        #expect(names.keys.sorted() == ["rate", "unit"])
        let sheet = Sheet("5 unit\nunit = 7\nunit + 1\n100 * rate", names: names)
        #expect(sheet.lines.map { $0.value?.text ?? "-" } == ["5,000", "7", "8", "2"])
        #expect(sheet.uses.map { "\($0.range.location):\($0.value.text)" } == ["2:1,000", "16:7", "31:2%"] && sheet.names["unit"]?.text == "7")
    }

    @Test func theTotalOfASheet() {
        // Not a name's value, a rate, a total of other lines, or a line that a later one uses.
        let sheet = Sheet("Rent: 500\nfee = 20\ntax = 10%\nFood: 40 + fee\nsum\n\n8\nline7 * 2\n1 > 0\nnote")
        #expect(sheet.lines.map(\.counts) == [true, false, false, true, false, false, false, true, false, false])
        #expect(sheet.summary() == Sheet.Summary(sum: Value(576), count: 3, average: Value(192), median: Value(60)))
        // Of chosen lines, every amount.
        #expect(sheet.summary(of: 1..<4) == Sheet.Summary(sum: Value(80), count: 2, average: Value(40), median: Value(40)) && sheet.summary(of: 5..<6) == nil && sheet.summary(of: 8..<99) == nil)
        #expect(Sheet("note\n10%").summary() == nil)
    }

    @Test(arguments: [
        // Return at the end of a line, at its start and in its middle.
        ("1\n2\nline1 + line2 + line3", 1, 0, "\n", "1\n\n2\nline1 + line3 + line4"),
        ("1\n2\nline1 + line2", 2, 0, "\n", "1\n\n2\nline1 + line3"),
        ("1\n22\nline1 + line2", 3, 0, "\n", "1\n2\n2\nline1 + line2"),
        // A line is deleted, with its line break after or before it.
        ("1\n2\n3\nline1 + line2 + line3", 2, 2, "", "1\n3\nline1 + line0 + line2"),
        ("1\n2\n3\nline1 + line2 + line3", 1, 2, "", "1\n3\nline1 + line1 + line2"),
        // Backspace at the start of a line, after an empty one and after a full one.
        ("1\n\n3\nline1 + line3", 1, 1, "", "1\n3\nline1 + line2"),
        ("1\n2\n3\nline2 + line3 + line4", 3, 1, "", "1\n23\nline2 + line2 + line3"),
        // Lines are pasted, and typed over.
        ("1\nline1\nline2", 0, 0, "7\nline1\n", "7\nline1\n1\nline3\nline4"),
        ("1\n2\n3\n4\nline1 + line2 + line3 + line4", 2, 4, "9\n", "1\n9\n4\nline1 + line0 + line0 + line3"),
        ("1\n2\nLine2 + line2x + $line2 + line12", 0, 2, "", "2\nLine1 + line2x + $line2 + line11"),
    ])
    func referencesFollowTheirLines(text: String, location: Int, length: Int, new: String, result: String) throws {
        let changed = (text as NSString).replacingCharacters(in: NSRange(location: location, length: length), with: new)
        var fixed = changed as NSString
        for edit in try #require(Renumbering(text, replacing: NSRange(location: location, length: length), with: new)).edits(in: changed) { fixed = fixed.replacingCharacters(in: edit.range, with: edit.text) as NSString }
        #expect(fixed as String == result)
    }

    @Test func referencesFollowMovedLines() {
        #expect(Renumbering("1\n2", replacing: NSRange(location: 0, length: 1), with: "5") == nil && Renumbering("1\n2", replacing: NSRange(location: 0, length: 2), with: "5\n") == nil)
        // The second and third line move down past the fourth.
        let move = Renumbering(moving: 1..<3, by: 1)
        #expect((1...5).map(move.number) == [1, 3, 4, 2, 5] && (1...5).map(Renumbering(moving: 2..<4, by: -2).number) == [3, 4, 1, 2, 5])
        #expect(move.edits(in: "line2 line4 line5").map(\.text) == ["2", "3"])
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
        let loose = "monthly rent = 5\nabout 2 monthly rent \"or so\" -> soon\n---"
        #expect(Sheet(loose).marks.map { "\($0.mark):\((loose as NSString).substring(with: $0.range))" } == ["name:monthly rent", "comment:-> soon", "comment:\"or so\"", "name:monthly rent", "ignored:about", "comment:---"])
    }

    /// Whatever is typed, there is an answer or a reason, and never a crash.
    @Test func anythingCanBeTyped() {
        let pieces = ["1", "1,000", "%", "(", ")", "+", "-", "*", "/", "^", "=", "+=", " ", "of", "is", "what", "as", "a", "in", "hex", "sum", "prev", "sqrt(", ",", ":", "//", "#", "x", "k", "0x", ".", "e", "🐈", "mod", "\n",
                      "to", "nearest", "dp", "rounded", "if", "then", "else", "and", "<", ">", "==", "!", "&", "|", "<<", "\"", "->", "total", "root", "log", "base", "half", "fraction", "true", "2.5", "1.000.000", "3,5", "12:30", "$", "foo", "line1", "line0", "line2", "the"]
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

@Suite struct FromSoulver {
    /// A sheetbook as Soulver 3 writes it, with made-up sheets.
    private static func book(_ folders: [(name: String, sheets: [[(text: String, answer: String?, sign: String?)]])], names: [(String, String)] = [], pinned: Bool = false) throws -> Data {
        func sheet(_ lines: [(text: String, answer: String?, sign: String?)]) throws -> [String: Any] {
            let content: [String: Any] = ["version": 4, "localeID": "en_US", "sections": [["lines": lines.map { line in
                var one: [String: Any] = ["expression": line.text]
                if let answer = line.answer { (one["rawResult"], one["formattedResult"]) = (answer, answer) }
                if let sign = line.sign { one["lineReference"] = ["UID": sign] }
                return one
            }]]]
            return ["content": try JSONSerialization.data(withJSONObject: content).base64EncodedString(), "isPinned": pinned, "modificationDate": 700_000_000.5, "creationDate": 600_000_000.0, "uniqueIdentifier": "x"]
        }
        let sheets = try folders.map { ["name": $0.name, "sheets": try $0.sheets.map(sheet) + [["uniqueIdentifier": "empty"]]] as [String: Any] }
        return try JSONSerialization.data(withJSONObject: ["store": ["folders": sheets, "version": 1], "customization": ["globalVariables": names.map { ["name": $0.0, "value": $0.1] }], "metadata": ["FileFormat": "7"]])
    }

    @Test func sheetsBecomeText() throws {
        let trip: [(text: String, answer: String?, sign: String?)] = [
            ("# Trip to the coast", nil, nil), ("Hotel: 3 * 120", "360", "\u{E000}"), ("Food: 50", "50", "\u{E001}"), ("\u{E000}+\u{E001}", "410", nil), ("2\u{E000}", "720", nil), ("\u{E000}\u{E001} left", nil, nil),
            ("\u{E007} * 2", "", nil), ("5 unit", "5000", nil), ("12 USD", "12 USD", nil), ("3 × 250 g", "750 g", nil), ("10% + 5%", "15%", nil), ("3 > 2", "true", nil), ("4 kg", "4", nil), ("today + 3 days", "2030-01-04 00:00:00 +0000", nil), ("1 / 3", "0.3333333333333333333", nil), ("7 * 6", "41", nil),
        ]
        let book = try SoulverBook(Self.book([("SV_GENERAL", [trip]), ("Work: a/b", [[("\u{E003}", nil, nil), ("", nil, nil), ("// rent", nil, nil)]]), ("SV_TRASH", [trip, trip])], names: [("unit", "10 ^ 3"), ("", "5")], pinned: true))
        #expect(book.pages.map(\.title) == ["Trip to the coast", "rent"] && book.pages.map(\.folder) == ["", "Work- a-b"] && book.trashed == 2 && book.names == ["unit = 10 ^ 3"])
        #expect(book.pages[0].text == "# Trip to the coast\nHotel: 3 * 120\nFood: 50\nline2+line3\n2 line2\nline2 line3 left\nline0 * 2\n5 unit\n12 USD\n3 × 250 g\n10% + 5%\n3 > 2\n4 kg\ntoday + 3 days\n1 / 3\n7 * 6")
        // Of the thirteen lines with an answer in Soulver, the one with another unit, the date and the wrong one differ.
        #expect("\(book.pages[0].answered) \(book.pages[0].same) \(book.answered) \(book.same)" == "13 10 13 10")
        #expect(book.pages[0].isPinned && book.pages[0].edited == Date(timeIntervalSinceReferenceDate: 700_000_000.5) && book.pages[0].made == Date(timeIntervalSinceReferenceDate: 600_000_000))
        #expect(book.pages[1].text == "line0\n\n// rent")
    }

    @Test func otherFilesAreRefused() {
        #expect(throws: SoulverBook.Problem.self) { try SoulverBook(Data("{\"sheets\": []}".utf8)) }
        #expect(throws: SoulverBook.Problem.self) { try SoulverBook(Data("not a book".utf8)) }
    }
}

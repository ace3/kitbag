import Testing
import SSHRuntime

@Suite struct TerminalNotices {
    @Test func aTitleAlonePassesAsText() {
        #expect(TerminalNotice(title: "Done", text: "") == TerminalNotice(title: "", text: "Done"))
        #expect(TerminalNotice(title: "make", text: "Done")?.title == "make")
    }

    @Test(arguments: ["", " ", "\n\t", "\u{1B}\u{7}", "\u{202E}\u{200B}"])
    func nothingReadableIsNothing(_ text: String) { #expect(TerminalNotice(title: text, text: text) == nil) }

    @Test func textIsOneLineWithoutTricks() {
        #expect(TerminalNotice(title: "", text: "a\r\n\nb\u{1B}[31m\u{2028}c")?.text == "a b [31m c")
        // Would show “exe.txt” backwards.
        #expect(TerminalNotice(title: "", text: "a\u{202E}txt.exe")?.text == "a txt.exe")
        #expect(TerminalNotice(title: "", text: "👩‍💻 é 完成")?.text == "👩‍💻 é 完成")
    }

    @Test func longTextIsCut() {
        let notice = TerminalNotice(title: String(repeating: "t", count: 500), text: String(repeating: "x", count: 5000))
        #expect(notice?.title.count == 60)
        #expect(notice?.text.count == 240)
        #expect(notice?.text.hasSuffix("…") == true)
    }

    @Test func onlyAFewInAMinute() {
        var limit = NoticeLimit()
        let start = ContinuousClock.now
        let answers = [0, 1, 2, 3, 4, 10, 59, 60, 60].map { limit.allows(at: start + .seconds($0)) }
        // At 60 the first one is a minute old. Those that were refused don't count.
        #expect(answers == [true, true, true, true, true, false, false, true, false])
    }
}

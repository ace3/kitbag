import Foundation

/// What happens to the numbers of the lines when a part of a text is replaced, so that `line3` keeps pointing to the same line.
public struct Renumbering: Sendable, Equatable {
    /// The line the change starts in, counted from 0.
    let first: Int
    let removed: Int
    let added: Int
    /// The first line goes too, or moves down.
    let firstIsGone: Bool
    let firstMovesDown: Bool
    /// What was put in, in the new text. References in it stay as they are.
    let inserted: NSRange

    /// `nil` if every line keeps its number.
    public init?(_ text: String, replacing range: NSRange, with new: String) {
        let old = text as NSString
        guard range.location >= 0, range.upperBound <= old.length else { return nil }
        let removed = Self.breaks(in: old.substring(with: range)), added = Self.breaks(in: new)
        guard removed != added else { return nil }
        let before = old.substring(to: range.location)
        let startsLine = before.isEmpty || before.last!.isNewline
        (first, self.removed, self.added) = (Self.breaks(in: before), removed, added)
        firstIsGone = removed > 0 && startsLine
        // Return at the start of a line, or lines pasted there.
        firstMovesDown = removed == 0 && startsLine && range.length == 0 && new.last?.isNewline == true
        inserted = NSRange(location: range.location, length: (new as NSString).length)
    }

    /// A custom order: these lines, counted from 0, change places. For moving lines up and down.
    public init(moving lines: Range<Int>, by offset: Int) {
        (first, removed, added, firstIsGone, firstMovesDown, inserted) = (lines.lowerBound, lines.count, offset, false, false, NSRange(location: 0, length: 0))
        isMove = true
    }

    private var isMove = false

    private static func breaks(in text: String) -> Int { text.count(where: \.isNewline) }

    /// The new number of the line that had this number, both counted from 1. 0 if the line is gone.
    public func number(_ old: Int) -> Int {
        let index = old - 1
        if isMove {
            // `removed` lines from `first` move by `added`; the lines they pass move the other way.
            let moved = first..<(first + removed), passed = added < 0 ? (first + added)..<first : moved.upperBound..<(moved.upperBound + added)
            if moved.contains(index) { return old + added }
            if passed.contains(index) { return old + (added < 0 ? removed : -removed) }
            return old
        }
        guard index >= first, old > 0 else { return old }
        if index == first, removed == 0 { return firstMovesDown ? old + added : old }
        if index == first { return firstIsGone ? 0 : old }
        if index < first + removed { return 0 }
        // The end of the last line that was touched stays.
        return old + added - removed
    }

    /// What to replace in the new text, from its end to its start.
    public func edits(in text: String) -> [(range: NSRange, text: String)] {
        let whole = text as NSString
        var result: [(range: NSRange, text: String)] = []
        Self.pattern.enumerateMatches(in: text, range: NSRange(location: 0, length: whole.length)) { match, _, _ in
            guard let match, isMove || NSIntersectionRange(match.range, inserted).length == 0, let old = Int(whole.substring(with: match.range(at: 1))) else { return }
            let new = number(old)
            if new != old { result.append((match.range(at: 1), String(new))) }
        }
        return result.reversed()
    }

    private static let pattern = try! NSRegularExpression(pattern: #"(?<![\p{L}\p{N}_$'’])line(\d{1,6})(?![\p{L}\p{N}_'’])"#, options: .caseInsensitive)
}

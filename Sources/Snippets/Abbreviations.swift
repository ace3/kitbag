import Foundation

/// Finds the abbreviation of a snippet in what is typed. Knows only the last few characters, and nothing after a click or a shortcut.
public struct Abbreviations: Sendable {
    public static let lengths = 2...40
    private var typed = ""

    public init() {}

    /// `nil` if it can't be one. Empty means none.
    public static func cleaned(_ text: String) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.isEmpty || lengths.contains(text.count), !text.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.union(.controlCharacters).contains($0) }) else { return nil }
        return text
    }

    /// Forgets what was typed, because the cursor may be somewhere else.
    public mutating func reset() { typed = "" }

    /// What a key typed. Returns the snippet whose abbreviation it completes.
    public mutating func type(_ characters: String, among snippets: [Snippet]) -> Snippet? {
        for character in characters {
            guard let scalar = character.unicodeScalars.first else { continue }
            switch scalar.value {
            case 0x08, 0x7F: _ = typed.popLast()
            // Return, Tab and Escape, and what macOS uses for arrows and other keys.
            case ..<0x20, 0xF700...0xF8FF: reset()
            default: typed.append(character)
            }
        }
        typed = String(typed.suffix(Self.lengths.upperBound + 1))
        guard let found = match(among: snippets) else { return nil }
        reset()
        return found
    }

    /// The longest one that was just typed.
    private func match(among snippets: [Snippet]) -> Snippet? {
        var found: Snippet?
        for snippet in snippets where !snippet.typedName.isEmpty && snippet.typedName.count > found?.abbreviation.count ?? 0 && typed.hasSuffix(snippet.typedName) && snippet.expansion != nil {
            // `ls;` isn't meant at the end of `tools;`.
            if let first = snippet.typedName.first, isWord(first), let before = typed.dropLast(snippet.typedName.count).last, isWord(before) { continue }
            found = snippet
        }
        return found
    }

    private func isWord(_ character: Character) -> Bool { character.isLetter || character.isNumber }

    /// Another snippet that comes up when the abbreviation of this one is typed.
    public static func conflict(of snippet: Snippet, among snippets: [Snippet]) -> Snippet? {
        guard !snippet.typedName.isEmpty else { return nil }
        let others = snippets.filter { $0.path != snippet.path }
        var watch = Abbreviations()
        for character in snippet.typedName { if let other = watch.type(String(character), among: others) { return other } }
        return nil
    }
}

extension Snippet {
    /// What brings it up when it is typed: its abbreviation or, as in Dash, a title such as `gssh;`. Empty for none.
    /// Only with a sign that hardly any other title ends in, unlike `C++`.
    public var typedName: String {
        if !abbreviation.isEmpty { return abbreviation }
        guard let last = title.last, ";`".contains(last), Abbreviations.cleaned(title) == title else { return "" }
        return title
    }

    /// What its abbreviation stands for: the first part with code.
    public var expansion: Part? { parts.first { !TerminalInput.visible($0.code).isEmpty } }
}

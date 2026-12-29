import Foundation

/// A gap in a snippet, such as `{{host}}`, `{{port:8080}}` or, as in Dash, `__HOST__`, to fill in before it is used.
/// `{{ name }}` with spaces belongs to Jinja, Helm and others, and stays as it is.
public struct FillIn: Sendable, Hashable, Identifiable {
    public let name: String
    /// What it is unless the user says something else.
    public let preset: String
    public var id: String { name }

    private nonisolated(unsafe) static let pattern = #/\{\{([A-Za-z][A-Za-z0-9_-]*)(?::([^{}\n]*))?\}\}|__([A-Za-z][A-Za-z0-9]*(?:[_-][A-Za-z0-9]+)*)__/#

    /// Languages with names like `__FILE__` of their own. Only `{{name}}` is a gap there.
    private static let ownNames: Set = ["c", "cpp", "objectivec", "perl", "php", "ruby"]
    /// Languages where `__name__` means something, but hardly ever in capitals.
    private static let ownSmallNames: Set = ["javascript", "markdown", "python", "typescript"]

    private static func found(in code: String, _ language: String) -> [(range: Range<String.Index>, fillIn: FillIn)] {
        let language = Language.named(language)?.id ?? ""
        return code.matches(of: pattern).compactMap { match in
            let before = match.range.lowerBound > code.startIndex ? code[code.index(before: match.range.lowerBound)] : " ", after = match.range.upperBound < code.endIndex ? code[match.range.upperBound] : " "
            if let name = match.3 {
                // `a__b__c` is one word.
                func isWord(_ character: Character) -> Bool { character.isLetter || character.isNumber || character == "_" }
                guard !isWord(before), !isWord(after), !ownNames.contains(language), !ownSmallNames.contains(language) || name == name.uppercased() else { return nil }
                return (match.range, FillIn(name: String(name), preset: ""))
            }
            // `${{…}}` is GitHub's, and `{{{…}}}` Mustache's.
            guard let name = match.1, before != "$", before != "{", after != "}" else { return nil }
            return (match.range, FillIn(name: String(name), preset: match.2.map(String.init) ?? ""))
        }
    }

    static func ranges(in code: String, _ language: String) -> [NSRange] { found(in: code, language).map { NSRange($0.range, in: code) } }

    /// Each name once, in the order of the code.
    public static func all(in code: String, _ language: String) -> [FillIn] {
        var result: [FillIn] = []
        for (_, new) in found(in: code, language) {
            if let index = result.firstIndex(where: { $0.name == new.name }) { if result[index].preset.isEmpty { result[index] = new } } else { result.append(new) }
        }
        return result
    }

    /// What a value contains is not looked at again.
    public static func fill(_ code: String, _ language: String, with values: [String: String]) -> String {
        var result = "", end = code.startIndex
        for (range, fillIn) in found(in: code, language) {
            result += code[end..<range.lowerBound]
            result += values[fillIn.name] ?? fillIn.preset
            end = range.upperBound
        }
        return result + code[end...]
    }
}

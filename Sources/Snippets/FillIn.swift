import Foundation

/// A gap in a snippet, such as `{{host}}` or `{{port:8080}}`, to fill in before it is used.
/// `{{ name }}` with spaces belongs to Jinja, Helm and others, and stays as it is.
public struct FillIn: Sendable, Hashable, Identifiable {
    public let name: String
    /// What it is unless the user says something else.
    public let preset: String
    public var id: String { name }

    private nonisolated(unsafe) static let pattern = #/\{\{([A-Za-z][A-Za-z0-9_-]*)(?::([^{}\n]*))?\}\}/#

    private static func found(in code: String) -> [(range: Range<String.Index>, fillIn: FillIn)] {
        code.matches(of: pattern).filter { match in
            // `${{…}}` is GitHub's, and `{{{…}}}` Mustache's.
            let before = match.range.lowerBound > code.startIndex ? code[code.index(before: match.range.lowerBound)] : " ", after = match.range.upperBound < code.endIndex ? code[match.range.upperBound] : " "
            return before != "$" && before != "{" && after != "}"
        }.map { ($0.range, FillIn(name: String($0.1), preset: $0.2.map(String.init) ?? "")) }
    }

    static func ranges(in code: String) -> [NSRange] { found(in: code).map { NSRange($0.range, in: code) } }

    /// Each name once, in the order of the code.
    public static func all(in code: String) -> [FillIn] {
        var result: [FillIn] = []
        for (_, new) in found(in: code) {
            if let index = result.firstIndex(where: { $0.name == new.name }) { if result[index].preset.isEmpty { result[index] = new } } else { result.append(new) }
        }
        return result
    }

    /// What a value contains is not looked at again.
    public static func fill(_ code: String, with values: [String: String]) -> String {
        var result = "", end = code.startIndex
        for (range, fillIn) in found(in: code) {
            result += code[end..<range.lowerBound]
            result += values[fillIn.name] ?? fillIn.preset
            end = range.upperBound
        }
        return result + code[end...]
    }
}

import Foundation

/// One Markdown file: a title, tags, and blocks of code with notes. Any editor can read and change it.
public struct Snippet: Sendable, Hashable, Identifiable {
    public struct Part: Sendable, Hashable, Identifiable {
        public var id = UUID()
        /// The heading above it. Empty for a snippet with one part.
        public var title: String
        /// Markdown before the code.
        public var note: String
        /// As Markdown names it, such as `bash`. Empty for plain text.
        public var language: String
        /// What else the file says after the language.
        var info = ""
        public var code: String

        public init(title: String = "", note: String = "", language: String = "", code: String = "") {
            (self.title, self.note, self.language, self.code) = (title, note, language, code)
        }

        public static func == (a: Part, b: Part) -> Bool { (a.title, a.note, a.language, a.info, a.code) == (b.title, b.note, b.language, b.info, b.code) }
        public func hash(into hasher: inout Hasher) { hasher.combine(title); hasher.combine(note); hasher.combine(language); hasher.combine(code) }
    }

    /// Below the folder of all snippets, such as `Servers/Restart nginx.md`.
    public internal(set) var path: String
    public var title: String
    public var tags: [String]
    public var isPinned = false
    /// What to type to get the code, such as `gssh;`. Empty for none, or for a title that is one. See `typedName`.
    public var abbreviation = ""
    public var created: Date?
    /// Never empty.
    public var parts: [Part]
    /// Lines at the top that belong to other apps.
    var others: [String] = []
    /// Markdown after the last code.
    var ending = ""

    public var id: String { path }
    public var folder: String { (path as NSString).deletingLastPathComponent }

    public init(path: String = "", title: String, tags: [String] = [], parts: [Part] = [Part()]) {
        (self.path, self.title, self.tags, self.parts) = (path, title, tags, parts)
    }

    // MARK: Reading

    /// `path` gives the title where the file has none.
    public init(text: String, path: String) {
        self.init(path: path, title: Self.title(of: path), parts: [])
        var lines = text.replacing("\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)[...]
        if lines.last == "" { lines.removeLast() }
        if lines.first == "---", let end = lines.dropFirst().firstIndex(where: { $0 == "---" || $0 == "..." }) {
            readTop(Array(lines[1..<end]))
            lines = lines[(end + 1)...]
        }

        var before: [String] = [], code: [String] = []
        var fence: (mark: Character, count: Int, info: String, isOurs: Bool)?
        for line in lines {
            if let open = fence {
                let mark = line.drop { $0 == " " }
                if mark.count >= open.count, mark.trimmingCharacters(in: .whitespaces).allSatisfy({ $0 == open.mark }), open.isOurs ? line.first == open.mark : true {
                    if open.isOurs { add(before, code, open.info); before = [] } else { before.append(line) }
                    (fence, code) = (nil, [])
                } else if open.isOurs { code.append(line) } else { before.append(line) }
            } else if let open = Self.fence(line) {
                fence = open
                // Inside a list, for example. It stays part of the note.
                if !open.isOurs { before.append(line) }
            } else { before.append(line) }
        }
        // Never closed, which Markdown allows.
        if let open = fence, open.isOurs { add(before, code, open.info); before = [] }
        let rest = Self.trimmed(before)
        if parts.isEmpty { parts = [Part(note: rest)] } else { ending = rest }
    }

    private mutating func add(_ before: [String], _ code: [String], _ info: String) {
        var before = before.drop { $0.allSatisfy(\.isWhitespace) }
        var part = Part(code: code.joined(separator: "\n"))
        if let first = before.first, let match = first.wholeMatch(of: #/## +(.+?) *#*/#) {
            part.title = String(match.1)
            before.removeFirst()
        }
        part.note = Self.trimmed(Array(before))
        let words = info.split(separator: " ", maxSplits: 1)
        part.language = words.first.map(String.init) ?? ""
        part.info = words.count > 1 ? String(words[1]) : ""
        parts.append(part)
    }

    private static func fence(_ line: String) -> (mark: Character, count: Int, info: String, isOurs: Bool)? {
        let text = line.drop { $0 == " " }
        guard let mark = text.first, mark == "`" || mark == "~" else { return nil }
        let count = text.prefix { $0 == mark }.count, info = text.dropFirst(count).trimmingCharacters(in: .whitespaces)
        guard count >= 3, mark == "~" || !info.contains("`") else { return nil }
        return (mark, count, info, line.first == mark)
    }

    private static func trimmed(_ lines: [String]) -> String {
        func isBlank(_ line: String) -> Bool { line.allSatisfy(\.isWhitespace) }
        var lines = lines.drop(while: isBlank)
        while let last = lines.last, isBlank(last) { lines.removeLast() }
        return lines.joined(separator: "\n")
    }

    private mutating func readTop(_ lines: [String]) {
        var index = 0
        while index < lines.count {
            let line = lines[index]
            index += 1
            // What belongs to the line above it: more of a list or of another app's value.
            var more: [String] = []
            while index < lines.count, lines[index].first.map({ $0 == " " || $0 == "\t" || $0 == "-" }) == true { more.append(lines[index]); index += 1 }
            let pair = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false), value = pair.count == 2 ? pair[1].trimmingCharacters(in: .whitespaces) : ""
            switch pair.first {
            case "title" where !value.isEmpty && more.isEmpty: title = Self.unquoted(value)
            case "tags" where pair.count == 2:
                let items = value.isEmpty ? more.map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.hasPrefix("-") }.map { String($0.dropFirst()) } : Self.items(value)
                tags = Self.tags(items.map { Self.unquoted($0.trimmingCharacters(in: .whitespaces)) })
            case "pinned" where value == "true" || value == "false": isPinned = value == "true"
            case "abbreviation" where more.isEmpty && !value.isEmpty && Abbreviations.cleaned(Self.unquoted(value)) != nil: abbreviation = Self.unquoted(value)
            case "created" where Self.date(value) != nil: created = Self.date(value)
            default: others += [line] + more
            }
        }
    }

    /// `[a, "b, c"]` or `a, b`.
    private static func items(_ text: String) -> [String] {
        var text = text[...]
        if text.hasPrefix("["), text.hasSuffix("]") { text = text.dropFirst().dropLast() }
        var items = [""], quote: Character?, isEscaped = false
        for character in text {
            if quote == nil, character == "," { items.append(""); continue }
            items[items.count - 1].append(character)
            if isEscaped { isEscaped = false; continue }
            if character == "\\", quote == "\"" { isEscaped = true } else if character == quote { quote = nil } else if quote == nil, character == "\"" || character == "'", items.last!.trimmingCharacters(in: .whitespaces).count == 1 { quote = character }
        }
        return items
    }

    private static func unquoted(_ text: String) -> String {
        if text.count > 1, text.hasPrefix("\""), text.hasSuffix("\"") { return (try? JSONDecoder().decode(String.self, from: Data(text.utf8))) ?? String(text.dropFirst().dropLast()) }
        if text.count > 1, text.hasPrefix("'"), text.hasSuffix("'") { return String(text.dropFirst().dropLast()).replacing("''", with: "'") }
        return text
    }

    private static func date(_ text: String) -> Date? { try? Date(unquoted(text), strategy: .iso8601) }

    /// Without empty ones, `#` signs and repetitions.
    public static func tags(_ names: [String]) -> [String] {
        var seen: Set<String> = []
        return names.map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).drop { $0 == "#" }) }.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    public static func title(of path: String) -> String { ((path as NSString).lastPathComponent as NSString).deletingPathExtension }

    // MARK: Writing

    public var text: String {
        var top: [String] = []
        if title != Self.title(of: path) { top.append("title: \(Self.quoted(title))") }
        if !tags.isEmpty { top.append("tags: [\(tags.map(Self.quoted).joined(separator: ", "))]") }
        if isPinned { top.append("pinned: true") }
        if !abbreviation.isEmpty { top.append("abbreviation: \(Self.quoted(abbreviation))") }
        if let created { top.append("created: \(created.formatted(.iso8601))") }
        top += others

        var blocks = top.isEmpty ? [] : [(["---"] + top + ["---"]).joined(separator: "\n")]
        for part in parts {
            let title = part.title.split(whereSeparator: \.isNewline).joined(separator: " ")
            if !title.isEmpty { blocks.append("## \(title)") }
            if !part.note.isEmpty { blocks.append(part.note) }
            if part.code.isEmpty, part.language.isEmpty, parts.count == 1 { continue }
            // Longer than any row of these in the code.
            let marks = String(repeating: "`", count: max(3, (part.code.matches(of: #/`+/#).map(\.output.count).max() ?? 0) + 1))
            let info = [part.language.filter { !$0.isWhitespace && $0 != "`" }, part.info].filter { !$0.isEmpty }.joined(separator: " ")
            blocks.append("\(marks)\(info)\n\(part.code.isEmpty ? "" : part.code + "\n")\(marks)")
        }
        if !ending.isEmpty { blocks.append(ending) }
        return blocks.joined(separator: "\n\n") + "\n"
    }

    private static func quoted(_ text: String) -> String {
        let isPlain = text.wholeMatch(of: #/[\p{L}\p{N}_][\p{L}\p{N}_ .+\/()-]*/#) != nil && text.last != " " && Double(text) == nil && !["true", "false", "yes", "no", "null", "on", "off"].contains(text.lowercased())
        guard !isPlain, let data = try? JSONEncoder().encode(text) else { return text }
        return String(decoding: data, as: UTF8.self).replacing("\\/", with: "/")
    }

    // MARK: Finding

    /// Those that match, pinned ones first if asked, then those with the words in their title, then by title.
    public static func matching(_ query: String, in snippets: [Snippet], pinnedFirst: Bool = false) -> [Snippet] {
        let words = query.split(separator: " ")
        var found: [(rank: Int, snippet: Snippet)] = []
        for snippet in snippets where snippet.matches(query) {
            var rank = words.allSatisfy { snippet.title.localizedCaseInsensitiveContains($0) } ? 0 : 1
            if pinnedFirst, !snippet.isPinned { rank += 2 }
            found.append((rank, snippet))
        }
        found.sort { a, b in
            if a.rank != b.rank { return a.rank < b.rank }
            return a.snippet.title.localizedStandardCompare(b.snippet.title) == .orderedAscending
        }
        return found.map(\.snippet)
    }

    /// Words match anywhere. A word that starts with `#` has to be a whole tag.
    public func matches(_ query: String) -> Bool {
        query.lowercased().split(separator: " ").allSatisfy { word in
            if word.hasPrefix("#"), word.count > 1 { return tags.contains { $0.lowercased().replacing(" ", with: "-") == word.dropFirst() } }
            return path.localizedCaseInsensitiveContains(word) || abbreviation.localizedCaseInsensitiveContains(word) || title.localizedCaseInsensitiveContains(word) || tags.contains { $0.localizedCaseInsensitiveContains(word) }
                || parts.contains { $0.code.localizedCaseInsensitiveContains(word) || $0.note.localizedCaseInsensitiveContains(word) || $0.title.localizedCaseInsensitiveContains(word) || $0.language.lowercased() == word }
        }
    }
}

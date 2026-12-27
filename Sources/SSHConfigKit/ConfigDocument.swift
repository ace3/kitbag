import Foundation

public enum ConfigEditError: Error, Equatable {
    /// The block came from an earlier state of the document.
    case staleBlock
    case notFound(String)
    case invalidValue(String)
    case notAHost
    /// Another host already has this name.
    case nameInUse(String)
    /// The file was added by an `Include` that isn't saved yet, so it was never read as part of the config.
    case notLoaded(String)
}

/// A `Host` or `Match` section, or the options before the first one.
public struct ConfigBlock: Hashable, Sendable, Identifiable {
    public enum Kind: Hashable, Sendable { case global, host, match }

    public let kind: Kind
    /// Patterns of a `Host` line, or the words of a `Match` line.
    public let arguments: [String]
    /// The `Host` or `Match` line; `nil` for the global section.
    public let headerLine: Int?
    /// Comments sitting directly above the header, then the header, options and their comments.
    public let lines: Range<Int>
    /// Lines ssh applies this section to: everything up to the next header.
    public let scope: Range<Int>
    let revision: Int

    public var id: Int { headerLine ?? -1 }

    /// The names that can be typed after `ssh`: no wildcards or exclusions.
    public var aliases: [String] {
        kind == .host ? arguments.filter { !$0.hasPrefix("!") && !$0.contains("*") && !$0.contains("?") } : []
    }
}

public struct ConfigOption: Hashable, Sendable {
    public let line: Int
    public let keyword: String
    public let key: String
    public let arguments: [String]
    /// The value as typed, quotes included.
    public let rawValue: String
}

/// How a value is written to the file.
public enum ConfigValue: Hashable, Sendable {
    /// One value; quoted if it needs to be.
    case single(String)
    /// Several values; each quoted if it needs to be.
    case list([String])
    /// Written exactly as given.
    case raw(String)

    func encoded(for key: String) throws -> [UInt8] {
        let text: String
        switch self {
        case .single(let value): text = Directive.wholeLineKeys.contains(key) ? value : Self.quote(value)
        case .list(let values):
            guard !values.isEmpty else { throw ConfigEditError.invalidValue("") }
            text = values.map(Self.quote).joined(separator: " ")
        case .raw(let value): text = value
        }
        // A line break here would let a value add options of its own.
        guard !text.utf8.contains(where: { $0 == 0x0A || $0 == 0x0D || $0 == 0 }),
              !text.trimmingCharacters(in: .whitespaces).isEmpty
        else { throw ConfigEditError.invalidValue(text) }
        return Array(text.utf8)
    }

    static func quote(_ value: String) -> String {
        let needsQuotes = value.isEmpty || value.hasPrefix("#") || value.contains { " \t\"'\\".contains($0) }
        guard needsQuotes else { return value }
        return "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}

/// A config file as its exact lines. Reading and writing it back gives the same bytes; an edit touches
/// only the lines it names.
public struct ConfigDocument: Hashable, Sendable {
    public private(set) var lines: [ConfigLine]
    private var revision = 0

    public init(data: Data) {
        var lines: [ConfigLine] = [], start = data.startIndex
        while start < data.endIndex {
            guard let newline = data[start...].firstIndex(of: 0x0A) else {
                lines.append(ConfigLine(content: Array(data[start...]), ending: .none))
                break
            }
            if newline > start, data[newline - 1] == 0x0D {
                lines.append(ConfigLine(content: Array(data[start..<(newline - 1)]), ending: .crlf))
            } else {
                lines.append(ConfigLine(content: Array(data[start..<newline]), ending: .lf))
            }
            start = newline + 1
        }
        self.lines = lines
    }

    public init(_ text: String) { self.init(data: Data(text.utf8)) }

    init(lines: [ConfigLine]) { self.lines = lines }

    public var data: Data {
        var bytes: [UInt8] = []
        for line in lines {
            bytes += line.content
            bytes += line.ending.bytes
        }
        return Data(bytes)
    }

    public var text: String { String(decoding: data, as: UTF8.self) }

    public static func == (a: Self, b: Self) -> Bool { a.lines == b.lines }
    public func hash(into hasher: inout Hasher) { hasher.combine(lines) }

    // MARK: Reading

    /// The global section, then every `Host` and `Match` in file order.
    public var blocks: [ConfigBlock] {
        let directives = lines.map(\.directive)
        let headers = directives.indices.filter { directives[$0]?.key == "host" || directives[$0]?.key == "match" }

        // Comments directly above a header go with it, unless they are indented like the block before.
        func leadingStart(of header: Int) -> Int {
            var start = header
            while start > 0, lines[start - 1].comment != nil, lines[start - 1].indentation.isEmpty,
                  !Markers.isAny(lines[start - 1]), !DisabledHost.contains(lines[start - 1]) { start -= 1 }
            return start
        }

        var blocks: [ConfigBlock] = []
        let globalEnd = headers.first ?? lines.count
        blocks.append(ConfigBlock(kind: .global, arguments: [], headerLine: nil,
                                  lines: 0..<(headers.first.map(leadingStart) ?? lines.count), scope: 0..<globalEnd, revision: revision))
        for (index, header) in headers.enumerated() {
            let scopeEnd = index + 1 < headers.count ? headers[index + 1] : lines.count
            let limit = index + 1 < headers.count ? leadingStart(of: scopeEnd) : lines.count
            var end = header + 1
            // Up to the last option or marker, then whatever touches it without a blank line.
            for i in (header + 1)..<max(limit, header + 1) where directives[i] != nil || Markers.isHostMarker(lines[i]) { end = i + 1 }
            while end < limit, !lines[end].isBlank, !Markers.isGroupDefinition(lines[end]), !DisabledHost.contains(lines[end]) { end += 1 }
            let directive = directives[header]!
            blocks.append(ConfigBlock(kind: directive.key == "host" ? .host : .match, arguments: directive.arguments, headerLine: header,
                                      lines: leadingStart(of: header)..<end, scope: header..<scopeEnd, revision: revision))
        }
        return blocks
    }

    public func host(_ alias: String) -> ConfigBlock? {
        blocks.first { $0.kind == .host && $0.arguments.contains(alias) }
    }

    public func options(in block: ConfigBlock) -> [ConfigOption] {
        guard block.revision == revision else { return [] }
        return block.scope.compactMap { index in
            guard index != block.headerLine, let directive = lines[index].directive else { return nil }
            return ConfigOption(line: index, keyword: directive.keyword, key: directive.key, arguments: directive.arguments,
                                rawValue: String(decoding: lines[index].content[directive.valueRange], as: UTF8.self))
        }
    }

    public func text(of block: ConfigBlock) -> String {
        guard block.revision == revision else { return "" }
        return String(decoding: ConfigDocument.bytes(lines[block.lines]), as: UTF8.self)
    }

    private static func bytes(_ lines: ArraySlice<ConfigLine>) -> [UInt8] {
        lines.flatMap { $0.content + $0.ending.bytes }
    }

    // MARK: Editing options

    /// Changes the value on one line, keeping its indentation, keyword, separator and trailing comment.
    public mutating func setValue(_ value: ConfigValue, atLine index: Int) throws {
        guard lines.indices.contains(index), let directive = lines[index].directive else { throw ConfigEditError.notFound("line \(index + 1)") }
        let bytes = try value.encoded(for: directive.key)
        if directive.valueRange.isEmpty, directive.valueRange.lowerBound == directive.keyword.utf8.count + lines[index].indentation.count {
            lines[index].content.insert(contentsOf: [0x20] + bytes, at: directive.valueRange.lowerBound)
        } else {
            lines[index].content.replaceSubrange(directive.valueRange, with: bytes)
        }
        revision += 1
    }

    /// Sets an option: changes its first line in the block, or adds one after the last option.
    public mutating func setOption(_ keyword: String, to value: ConfigValue, in block: ConfigBlock) throws {
        try check(block)
        if let existing = options(in: block).first(where: { $0.key == keyword.lowercased() }) {
            try setValue(value, atLine: existing.line)
        } else {
            try addOption(keyword, value, to: block)
        }
    }

    /// Adds another line for the option, such as a second `IdentityFile`.
    public mutating func addOption(_ keyword: String, _ value: ConfigValue, to block: ConfigBlock) throws {
        try check(block)
        guard !keyword.isEmpty, keyword.utf8.allSatisfy({ ($0 | 0x20) >= 0x61 && ($0 | 0x20) <= 0x7A || (0x30...0x39).contains($0) }) else {
            throw ConfigEditError.invalidValue(keyword)
        }
        guard !["host", "match"].contains(keyword.lowercased()) else { throw ConfigEditError.invalidValue(keyword) }
        let options = options(in: block)
        // After the last line of the same option, so repeated options stay together.
        let sibling = options.last { $0.key == keyword.lowercased() }
        let after = sibling ?? options.last
        let index = after.map { $0.line + 1 } ?? block.headerLine.map { $0 + 1 } ?? 0
        let indentation = after.map { lines[$0.line].indentation } ?? (block.kind == .global ? [] : typicalIndentation)
        insert([ConfigLine(content: indentation + Array(keyword.utf8) + [0x20] + (try value.encoded(for: keyword.lowercased())), ending: typicalEnding)], at: index)
    }

    public mutating func removeLine(_ index: Int) throws {
        guard lines.indices.contains(index), lines[index].directive != nil || Markers.isAny(lines[index]) else {
            throw ConfigEditError.notFound("line \(index + 1)")
        }
        remove(index..<(index + 1))
    }

    public mutating func removeOption(_ keyword: String, from block: ConfigBlock) throws {
        try check(block)
        for option in options(in: block).reversed() where option.key == keyword.lowercased() {
            remove(option.line..<(option.line + 1))
        }
    }

    // MARK: Editing hosts

    public mutating func setPatterns(_ patterns: [String], of block: ConfigBlock) throws {
        try check(block)
        guard block.kind == .host, let header = block.headerLine else { throw ConfigEditError.notAHost }
        for pattern in patterns { try Self.validate(pattern: pattern) }
        try setValue(.list(patterns), atLine: header)
    }

    static func validate(pattern: String) throws {
        guard !pattern.isEmpty, !pattern.hasPrefix("-"), !pattern.contains(where: { $0.isWhitespace || "\"'#\\".contains($0) }) else {
            throw ConfigEditError.invalidValue(pattern)
        }
    }

    /// Adds a host at the end of the file, or right after `block`.
    public mutating func addHost(_ patterns: [String], options: [(String, ConfigValue)], after block: ConfigBlock? = nil) throws {
        if let block { try check(block) }
        guard !patterns.isEmpty else { throw ConfigEditError.invalidValue("") }
        for pattern in patterns { try Self.validate(pattern: pattern) }
        let ending = typicalEnding, indentation = typicalIndentation
        var new = [ConfigLine("Host " + patterns.joined(separator: " "), ending: ending)]
        for (keyword, value) in options {
            new.append(ConfigLine(content: indentation + Array(keyword.utf8) + [0x20] + (try value.encoded(for: keyword.lowercased())), ending: ending))
        }
        insertBlock(new, at: block?.lines.upperBound ?? lines.count)
    }

    /// Adds a `Match` section right above a block.
    mutating func addMatch(_ condition: String, options: [(String, ConfigValue)], before block: ConfigBlock) throws {
        try check(block)
        let ending = typicalEnding, indentation = typicalIndentation
        let new = [ConfigLine("Match " + condition, ending: ending)]
            + (try options.map { ConfigLine(content: indentation + Array($0.0.utf8) + [0x20] + (try $0.1.encoded(for: $0.0.lowercased())), ending: ending) })
        insertBlock(new, at: block.lines.lowerBound)
    }

    public mutating func removeBlock(_ block: ConfigBlock) throws {
        try check(block)
        guard block.headerLine != nil else { throw ConfigEditError.notAHost }
        var range = block.lines
        // One of the blank lines around it goes too, so no double gap is left.
        if range.upperBound < lines.count, lines[range.upperBound].isBlank, range.lowerBound == 0 || lines[range.lowerBound - 1].isBlank {
            range = range.lowerBound..<(range.upperBound + 1)
        }
        remove(range)
    }

    /// Copies a host, from its `Host` line on, to right after itself under new names.
    public mutating func duplicateBlock(_ block: ConfigBlock, as patterns: [String]) throws {
        try check(block)
        guard block.kind == .host, let header = block.headerLine else { throw ConfigEditError.notAHost }
        for pattern in patterns { try Self.validate(pattern: pattern) }
        guard !patterns.isEmpty else { throw ConfigEditError.invalidValue("") }
        var new = ConfigDocument("")
        new.lines = Array(lines[header..<block.lines.upperBound])
        for i in new.lines.indices where new.lines[i].ending == .none { new.lines[i].ending = typicalEnding }
        try new.setValue(.list(patterns), atLine: 0)
        insertBlock(new.lines, at: block.lines.upperBound)
    }

    /// Moves a block before another, or to the end when `target` is `nil`. Order matters to ssh, so the
    /// save step reports any host this changes.
    public mutating func moveBlock(_ block: ConfigBlock, before target: ConfigBlock?) throws {
        try check(block)
        if let target { try check(target) }
        guard block.headerLine != nil, target?.kind != .global else { throw ConfigEditError.notAHost }
        guard target != block else { return }
        var moved = Array(lines[block.lines])
        for i in moved.indices where moved[i].ending == .none { moved[i].ending = typicalEnding }
        var copy = self
        let targetStart = target?.lines.lowerBound
        let before = copy.lines.count
        try copy.removeBlock(block)
        let removed = before - copy.lines.count
        let index = targetStart.map { $0 > block.lines.lowerBound ? $0 - removed : $0 } ?? copy.lines.count
        copy.insertBlock(moved, at: index)
        self = copy
    }

    /// Replaces a block with text typed by hand. It must still be a single block of the same kind.
    public mutating func replaceBlock(_ block: ConfigBlock, with text: String) throws {
        try check(block)
        var new = ConfigDocument(text).lines
        guard ConfigDocument(text).blocks.filter({ $0.kind != .global }).map(\.kind) == [block.kind] else { throw ConfigEditError.invalidValue(text) }
        if block.lines.upperBound < lines.count, new.last?.ending == ConfigLine.Ending.none { new[new.count - 1].ending = typicalEnding }
        lines.replaceSubrange(block.lines, with: new)
        revision += 1
    }

    /// Adds an `Include` as the first option of the file. Lower down it could end up inside a `Host`
    /// section and apply only there.
    public mutating func addInclude(_ pattern: String) throws { try addInclude(.single(pattern)) }

    public mutating func addInclude(_ value: ConfigValue) throws {
        let ending = typicalEnding
        let line = ConfigLine(content: Array("Include ".utf8) + (try value.encoded(for: "include")), ending: ending)
        // With the other global includes, if the file starts with some.
        if let last = blocks[0].scope.last(where: { lines[$0].directive?.key == "include" }) {
            insert([line], at: last + 1)
        } else {
            insert(lines.first?.isBlank == false ? [line, ConfigLine("", ending: ending)] : [line], at: 0)
        }
    }

    // MARK: Lines

    /// For `Markers`: adds and changes whole comment lines.
    mutating func replaceLines(_ range: Range<Int>, with new: [ConfigLine]) {
        lines.replaceSubrange(range, with: new)
        revision += 1
    }
    mutating func insertLines(_ new: [ConfigLine], at index: Int) { insert(new, at: index) }
    mutating func replaceLine(_ index: Int, with text: String) {
        lines[index].content = Array(text.utf8)
        revision += 1
    }

    mutating func check(_ block: ConfigBlock) throws {
        guard block.revision == revision else { throw ConfigEditError.staleBlock }
    }

    var typicalEnding: ConfigLine.Ending {
        lines.count { $0.ending == .crlf } > lines.count { $0.ending == .lf } ? .crlf : .lf
    }

    /// The indentation most options in the file use; four spaces in a file without any.
    var typicalIndentation: [UInt8] {
        var counts: [[UInt8]: Int] = [:]
        for line in lines where !line.indentation.isEmpty && line.directive != nil { counts[line.indentation, default: 0] += 1 }
        return counts.max { ($0.value, $1.key.count) < ($1.value, $0.key.count) }?.key ?? Array("    ".utf8)
    }

    private mutating func insert(_ new: [ConfigLine], at index: Int) {
        // The old last line may have no line break; it needs one before anything can follow it.
        if index == lines.count, index > 0, lines[index - 1].ending == .none { lines[index - 1].ending = typicalEnding }
        lines.insert(contentsOf: new, at: index)
        revision += 1
    }

    private mutating func insertBlock(_ new: [ConfigLine], at index: Int) {
        let blank = ConfigLine("", ending: typicalEnding)
        var new = new
        if index > 0, !lines[index - 1].isBlank { new.insert(blank, at: 0) }
        if index < lines.count, !lines[index].isBlank { new.append(blank) }
        insert(new, at: index)
    }

    private mutating func remove(_ range: Range<Int>) {
        lines.removeSubrange(range)
        revision += 1
    }
}

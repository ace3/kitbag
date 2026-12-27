import Foundation

/// A group as SSH Config Editor stores it: `#SCE_GROUP:<id>:<parent id>:<field>:<name>`.
public struct HostGroup: Hashable, Sendable, Identifiable {
    public let id: String
    public var parentID: String?
    /// Empty in every file seen so far. Kept as found.
    var extra: String
    public var name: String
    public let line: Int
}

/// The `#SCE` comments that hold groups and icons. Markers this app doesn't use are left alone.
enum Markers {
    static func isAny(_ line: ConfigLine) -> Bool { line.comment?.uppercased().hasPrefix("SCE") == true }

    static func isGroupDefinition(_ line: ConfigLine) -> Bool { line.comment?.uppercased().hasPrefix("SCE_GROUP:") == true }

    static func isHostMarker(_ line: ConfigLine) -> Bool { isAny(line) && !isGroupDefinition(line) }

    static func group(_ line: ConfigLine, at index: Int) -> HostGroup? {
        guard isGroupDefinition(line), let comment = line.comment else { return nil }
        let parts = comment.split(separator: ":", maxSplits: 4, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 5, !parts[1].isEmpty else { return nil }
        return HostGroup(id: parts[1], parentID: parts[2].isEmpty ? nil : parts[2], extra: parts[3],
                         name: parts[4].trimmingCharacters(in: .whitespaces), line: index)
    }

    static func definition(id: String, parentID: String?, extra: String = "", name: String) -> String {
        "#SCE_GROUP:\(id):\(parentID ?? ""):\(extra):\(name)"
    }

    /// The value of a host marker such as `#SCEGroup <id>`.
    static func value(_ name: String, in line: ConfigLine) -> String? {
        guard let words = line.comment?.split(maxSplits: 1, whereSeparator: \.isWhitespace), words.count == 2,
              words[0].lowercased() == name.lowercased() else { return nil }
        return words[1].trimmingCharacters(in: .whitespaces)
    }
}

extension ConfigDocument {
    public var groups: [HostGroup] { lines.indices.compactMap { Markers.group(lines[$0], at: $0) } }

    public func groupID(of block: ConfigBlock) -> String? { marker("SCEGroup", in: block)?.value }
    public func icon(of block: ConfigBlock) -> String? { marker("SCEIcon", in: block)?.value }

    /// `known` are the groups of the whole config, for a host in another file than its group.
    public mutating func setGroup(_ id: String?, of block: ConfigBlock, known: [HostGroup]? = nil) throws {
        if let id, !(known ?? groups).contains(where: { $0.id == id }) { throw ConfigEditError.notFound(id) }
        try setMarker("SCEGroup", id, in: block)
    }

    public mutating func setIcon(_ name: String?, of block: ConfigBlock) throws { try setMarker("SCEIcon", name, in: block) }

    @discardableResult
    public mutating func addGroup(_ name: String, parentID: String? = nil, id: String = UUID().uuidString) throws -> String {
        try Self.validate(groupName: name)
        if let parentID, !groups.contains(where: { $0.id == parentID }) { throw ConfigEditError.notFound(parentID) }
        let ending = typicalEnding
        var new = [ConfigLine(Markers.definition(id: id, parentID: parentID, name: name), ending: ending)]
        if lines.last?.isBlank == false { new.insert(ConfigLine("", ending: ending), at: 0) }
        insertLines(new, at: lines.count)
        return id
    }

    public mutating func renameGroup(_ id: String, to name: String) throws {
        try Self.validate(groupName: name)
        guard let group = groups.first(where: { $0.id == id }) else { throw ConfigEditError.notFound(id) }
        replaceLine(group.line, with: Markers.definition(id: id, parentID: group.parentID, extra: group.extra, name: name))
    }

    /// Deletes a group. Its hosts and subgroups move up to its parent.
    public mutating func removeGroup(_ id: String) throws {
        guard let group = groups.first(where: { $0.id == id }) else { throw ConfigEditError.notFound(id) }
        for child in groups where child.parentID == id {
            replaceLine(child.line, with: Markers.definition(id: child.id, parentID: group.parentID, extra: child.extra, name: child.name))
        }
        try moveHosts(from: id, to: group.parentID)
        if let line = groups.first(where: { $0.id == id })?.line { try removeLine(line) }
    }

    /// Gives every host of one group to another. The new group may be defined in another file.
    mutating func moveHosts(from id: String, to newID: String?) throws {
        for index in blocks.indices.reversed() where groupID(of: blocks[index]) == id { try setMarker("SCEGroup", newID, in: blocks[index]) }
        // Hosts that are turned off keep their marker in their commented lines.
        for host in disabledHosts.reversed() where host.document.host.flatMap({ host.document.groupID(of: $0) }) == id {
            var inner = host.document
            try inner.moveHosts(from: id, to: newID)
            replaceLines(host.lines, with: DisabledHost.commented(inner.lines))
        }
    }

    private static func validate(groupName name: String) throws {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty, !name.contains(where: \.isNewline) else { throw ConfigEditError.invalidValue(name) }
    }

    private func marker(_ name: String, in block: ConfigBlock) -> (line: Int, value: String)? {
        for index in block.lines { if let value = Markers.value(name, in: lines[index]) { return (index, value) } }
        return nil
    }

    private mutating func setMarker(_ name: String, _ value: String?, in block: ConfigBlock) throws {
        try check(block)
        guard block.kind == .host, let header = block.headerLine else { throw ConfigEditError.notAHost }
        if let value, value.isEmpty || value.contains(where: \.isNewline) { throw ConfigEditError.invalidValue(value) }
        let existing = marker(name, in: block)
        switch (existing, value) {
        case (let existing?, let value?):
            let indentation = String(decoding: lines[existing.line].indentation, as: UTF8.self)
            replaceLine(existing.line, with: "\(indentation)#\(name) \(value)")
        case (let existing?, nil): try removeLine(existing.line)
        case (nil, let value?):
            let indentation = options(in: block).last.map { lines[$0.line].indentation } ?? typicalIndentation
            let line = ConfigLine(content: indentation + Array("#\(name) \(value)".utf8), ending: typicalEnding)
            insertLines([line], at: max(header + 1, block.lines.upperBound))
        case (nil, nil): break
        }
    }
}

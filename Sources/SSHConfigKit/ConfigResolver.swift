import Foundation

/// A value that applies to a host, and the line it comes from.
public struct ResolvedValue: Hashable, Sendable {
    public let arguments: [String]
    public let file: String
    public let line: Int
    /// The `Host` or `Match` line it sits under; `nil` for a global option.
    public let headerLine: Int?
    /// When ssh reads it, counted over all files.
    public let order: Int

    public var value: String { arguments.joined(separator: " ") }
}

/// Explains where a host's settings come from. `ssh -G` stays the authority on the values themselves.
public struct ConfigResolution: Sendable {
    /// By lowercased option name. The first value is the one ssh uses, except for options that add up.
    public internal(set) var values: [String: [ResolvedValue]] = [:]
    /// Lines that set an option an earlier line had already set.
    public internal(set) var overridden: [ResolvedValue] = []
    /// `Match` lines that could not be decided here, such as `exec` or `final`.
    public internal(set) var undecided: [(file: String, line: Int)] = []

    public subscript(_ keyword: String) -> ResolvedValue? { values[keyword.lowercased()]?.first }
}

extension ConfigSet {
    /// These collect values from every matching section. For everything else the first value wins.
    static let accumulating: Set<String> = ["identityfile", "certificatefile", "localforward", "remoteforward", "dynamicforward", "sendenv"]

    /// Whether the config sets this option for `ssh <alias>`, or may: a `Match` section that can't be decided here counts if it names the option
    /// or reads other files.
    public func decides(_ option: String, for alias: String) -> Bool {
        let key = option.lowercased(), found = resolve(alias)
        return found[key] != nil || found.undecided.contains { place in
            guard let document = files[place.file]?.document, let block = document.blocks.first(where: { $0.headerLine == place.line }) else { return true }
            return document.lines[block.scope].contains { [key, "include"].contains($0.directive?.key) }
        }
    }

    /// Reads the files the way ssh does for `ssh <alias>`. `commandResult` says whether a `Match exec`
    /// command would succeed; `nil` leaves that section undecided.
    public func resolve(_ alias: String, user: String? = nil, localUser: String = NSUserName(), commandResult: @escaping (String) -> Bool? = { _ in nil }) -> ConfigResolution {
        var walk = Walk(alias: alias, user: user, localUser: localUser, commandResult: commandResult)
        visit(rootPath, isActive: true, depth: 0, &walk)
        return walk.resolution
    }

    private struct Walk {
        let alias: String
        let user: String?
        let localUser: String
        let commandResult: (String) -> Bool?
        var resolution = ConfigResolution()
        var count = 0
    }

    private func visit(_ path: String, isActive parentActive: Bool, depth: Int, _ walk: inout Walk) {
        guard depth <= Self.maxDepth, let document = files[path]?.document else { return }
        var isActive = parentActive, header: Int?
        for (index, line) in document.lines.enumerated() {
            guard let directive = line.directive else { continue }
            switch directive.key {
            case "host":
                header = index
                isActive = parentActive && Self.matches(walk.alias, patterns: directive.arguments)
            case "match":
                header = index
                isActive = false
                guard parentActive else { continue }
                if let result = matches(directive.arguments, walk) { isActive = result } else { walk.resolution.undecided.append((path, index)) }
            case "include":
                guard isActive, let include = includes.first(where: { $0.file == path && $0.line == index }) else { continue }
                for included in include.paths { visit(included, isActive: isActive, depth: depth + 1, &walk) }
            default:
                guard isActive else { continue }
                let value = ResolvedValue(arguments: directive.arguments, file: path, line: index, headerLine: header, order: walk.count)
                walk.count += 1
                if walk.resolution.values[directive.key] == nil || Self.accumulating.contains(directive.key) {
                    walk.resolution.values[directive.key, default: []].append(value)
                } else {
                    walk.resolution.overridden.append(value)
                }
            }
        }
    }

    private func matches(_ words: [String], _ walk: Walk) -> Bool? {
        var i = 0, result: Bool? = true
        func combine(_ next: Bool?) {
            if result == false || next == false { result = false } else if next == nil { result = nil }
        }
        while i < words.count {
            var name = words[i].lowercased()
            let negated = name.hasPrefix("!")
            if negated { name.removeFirst() }
            func decided(_ value: Bool?) -> Bool? { value.map { $0 != negated } }
            i += 1
            if name == "all" { combine(decided(true)); continue }
            if name == "canonical" || name == "final" { combine(nil); continue }
            guard i < words.count else { return nil }
            let argument = words[i]
            i += 1
            let list = argument.split(separator: ",").map(String.init)
            switch name {
            case "host":
                let host = walk.resolution["hostname"]?.value.replacingOccurrences(of: "%h", with: walk.alias) ?? walk.alias
                combine(decided(Self.matches(host.lowercased(), patterns: list.map { $0.lowercased() })))
            case "originalhost": combine(decided(Self.matches(walk.alias.lowercased(), patterns: list.map { $0.lowercased() })))
            case "user": combine(decided(Self.matches(walk.user ?? walk.resolution["user"]?.value ?? walk.localUser, patterns: list)))
            case "localuser": combine(decided(Self.matches(walk.localUser, patterns: list)))
            // ssh skips the command when an earlier condition already failed.
            case "exec": combine(result == false ? false : decided(walk.commandResult(argument)))
            default: combine(nil)
            }
        }
        return result
    }

    /// True when a pattern matches and no `!pattern` does.
    static func matches(_ name: String, patterns: [String]) -> Bool {
        var found = false
        for pattern in patterns {
            if pattern.hasPrefix("!") {
                if matchesWildcard(name, String(pattern.dropFirst())) { return false }
            } else if matchesWildcard(name, pattern) {
                found = true
            }
        }
        return found
    }

    /// `*` and `?`, the only wildcards ssh knows.
    static func matchesWildcard(_ name: String, _ pattern: String) -> Bool {
        let s = Array(name.utf8), p = Array(pattern.utf8)
        var i = 0, j = 0, star = -1, mark = 0
        while i < s.count {
            if j < p.count, p[j] == UInt8(ascii: "*") {
                star = j
                mark = i
                j += 1
            } else if j < p.count, p[j] == UInt8(ascii: "?") || p[j] == s[i] {
                i += 1
                j += 1
            } else if star >= 0 {
                j = star + 1
                mark += 1
                i = mark
            } else {
                return false
            }
        }
        return p[j...].allSatisfy { $0 == UInt8(ascii: "*") }
    }
}

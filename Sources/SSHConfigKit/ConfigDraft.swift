import Foundation

/// How a host should be reached, as chosen in the editor.
public enum RouteChoice: Hashable, Sendable {
    case direct
    /// Through the given `cloudflared` program.
    case cloudflare(program: String)
    case jump(String)
    case command(String)
}

/// Edits that aren't saved yet: changed copies of the config's files. Hosts are passed as entries of an
/// inventory made from this draft's current state.
public struct ConfigDraft: Sendable {
    public private(set) var base: ConfigSet
    /// Only the files that differ from the base.
    public private(set) var documents: [String: ConfigDocument] = [:]
    /// Files that belong to a script; they can't be edited here.
    public var managedFolders: [String]

    public init(_ base: ConfigSet, managedFolders: [String] = []) {
        self.base = base
        self.managedFolders = managedFolders
    }

    public var isEmpty: Bool { documents.isEmpty }

    public func document(at path: String) -> ConfigDocument? { documents[path] ?? base.document(at: path) }

    public func config() throws -> ConfigSet { isEmpty ? base : try base.replacing(documents) }

    public func isManaged(_ path: String) -> Bool { managedFolders.contains { path.hasPrefix($0 + "/") } }

    /// The same edits on a newer read of the config, or `nil` if a file with edits is not the same in it.
    public func rebased(onto new: ConfigSet) -> ConfigDraft? {
        guard documents.keys.allSatisfy({ base.document(at: $0) == new.document(at: $0) }) else { return nil }
        var draft = self
        draft.base = new
        return draft
    }

    /// Replaces whole files, for restoring a backup.
    public mutating func replace(_ files: [String: ConfigDocument]) throws {
        for (path, document) in files {
            guard !isManaged(path) else { throw ConfigSaveError.managed([path]) }
            documents[path] = document == base.document(at: path) ? nil : document
        }
    }

    private mutating func edit(_ path: String, _ change: (inout ConfigDocument) throws -> Void) throws {
        guard !isManaged(path) else { throw ConfigSaveError.managed([path]) }
        guard var document = document(at: path) ?? (path == base.rootPath ? ConfigDocument("") : nil) else { throw ConfigEditError.notLoaded(path) }
        try change(&document)
        documents[path] = document == base.document(at: path) ? nil : document
    }

    private mutating func edit(_ host: HostEntry, _ change: (inout ConfigDocument, ConfigBlock) throws -> Void) throws {
        try edit(host.file) { document in try change(&document, try Self.block(of: host, in: document)) }
    }

    private static func block(of host: HostEntry, in document: ConfigDocument) throws -> ConfigBlock {
        guard !host.isDisabled, let block = document.blocks.first(where: { $0.headerLine == host.headerLine && $0.aliases.first == host.alias }) else {
            throw ConfigEditError.notFound(host.alias)
        }
        return block
    }

    // MARK: Options

    /// Options whose value is several words, each with its own meaning. Their text is written as typed.
    static let wordLists: Set<String> = [
        "addkeystoagent", "canonicaldomains", "canonicalizepermittedcnames", "channeltimeout", "globalknownhostsfile", "ipqos", "localforward",
        "permitremoteopen", "rekeylimit", "remoteforward", "sendenv", "setenv", "userknownhostsfile",
    ]

    static func value(_ text: String, for key: String) -> ConfigValue {
        let text = text.trimmingCharacters(in: .whitespaces)
        return wordLists.contains(key) ? .raw(text) : .single(text)
    }

    /// An option set in the host's own section, with the text to show in a field.
    public struct OwnOption: Hashable, Sendable, Identifiable {
        public let key: String
        public let keyword: String
        /// Counts lines with the same option, from 0.
        public let index: Int
        public let text: String

        public var id: String { "\(key)#\(index)" }
    }

    public func ownOptions(of host: HostEntry) -> [OwnOption] {
        guard let document = document(at: host.file), let block = try? Self.block(of: host, in: document) else { return [] }
        var counts: [String: Int] = [:]
        return document.options(in: block).map { option in
            defer { counts[option.key, default: 0] += 1 }
            let text = Self.wordLists.contains(option.key) || option.arguments.count > 1 ? option.rawValue : option.arguments.first ?? ""
            return OwnOption(key: option.key, keyword: option.keyword, index: counts[option.key] ?? 0, text: text)
        }
    }

    /// Sets the option, or takes the line out when the text is empty.
    public mutating func setOption(_ keyword: String, index: Int = 0, to text: String, of host: HostEntry) throws {
        let key = keyword.lowercased()
        if ownOptions(of: host).first(where: { $0.key == key && $0.index == index })?.text == text { return }
        try edit(host) { document, block in
            let lines = document.options(in: block).filter { $0.key == key }
            if text.trimmingCharacters(in: .whitespaces).isEmpty {
                if lines.indices.contains(index) { try document.removeLine(lines[index].line) }
            } else if lines.indices.contains(index) {
                try document.setValue(Self.value(text, for: key), atLine: lines[index].line)
            } else {
                try document.addOption(keyword, Self.value(text, for: key), to: block)
            }
        }
    }

    public mutating func setRoute(_ route: RouteChoice, of host: HostEntry) throws {
        func write(_ keyword: String?, _ value: String, removing: [String]) throws {
            try edit(host) { document, block in
                func current() throws -> ConfigBlock { try Self.block(of: host, in: document) }
                for old in removing { try document.removeOption(old, from: current()) }
                if let keyword { try document.setOption(keyword, to: .single(value), in: current()) }
            }
        }
        switch route {
        case .cloudflare(let program): try write("ProxyCommand", "\(program) access ssh --hostname %h", removing: ["ProxyJump"])
        case .command(let command): try write("ProxyCommand", command, removing: ["ProxyJump"])
        case .jump(let name): try write("ProxyJump", name, removing: ["ProxyCommand"])
        case .direct:
            try write(nil, "", removing: ["ProxyJump", "ProxyCommand"])
            // A route from another section would still apply.
            let remaining = try config().resolve(host.alias)
            if HostInventory.route(remaining, alias: host.alias) != .direct { try write("ProxyCommand", "none", removing: []) }
        }
    }

    // MARK: Auto route

    /// A direct address for a host that is otherwise reached through a proxy, used while it answers.
    public struct AutoRoute: Hashable, Sendable {
        public let address: String
        /// Where its `Match` line is.
        public let line: Int
    }

    private static let autoCheck = "/usr/bin/nc -z -G 1 "

    private static func autoBlock(of alias: String, in document: ConfigDocument) -> ConfigBlock? {
        document.blocks.first { block in
            block.kind == .match && block.arguments.count == 4 && block.arguments[0].lowercased() == "originalhost" && block.arguments[2].lowercased() == "exec"
                && block.arguments[1].split(separator: ",").contains(Substring(alias)) && block.arguments[3].hasPrefix(autoCheck)
        }
    }

    public func autoRoute(of host: HostEntry) -> AutoRoute? {
        guard !host.isDisabled, let document = document(at: host.file), let block = Self.autoBlock(of: host.alias, in: document),
              let address = document.options(in: block).first(where: { $0.key == "hostname" })?.arguments.first else { return nil }
        return AutoRoute(address: address, line: block.headerLine!)
    }

    /// Writes a `Match` above the host that checks the address, with a one-second limit, each time ssh
    /// connects. This works in every program that uses ssh. An empty address takes it out.
    public mutating func setAutoRoute(_ address: String, of host: HostEntry) throws {
        let address = address.trimmingCharacters(in: .whitespaces)
        // It ends up in a shell command.
        guard address.isEmpty || (!address.hasPrefix("-") && address.utf8.allSatisfy { ($0 | 0x20) >= 0x61 && ($0 | 0x20) <= 0x7A || (0x30...0x3A).contains($0) || $0 == 0x2D || $0 == 0x2E }) else {
            throw ConfigEditError.invalidValue(address)
        }
        guard autoRoute(of: host)?.address ?? "" != address else { return }
        let resolution = try config().resolve(host.alias)
        let port = resolution["port"]?.value ?? "22"
        guard UInt16(port) != nil else { throw ConfigEditError.invalidValue(port) }
        try edit(host) { document, _ in
            func current() throws -> ConfigBlock {
                guard let block = document.blocks.first(where: { $0.kind == .host && $0.aliases.first == host.alias }) else { throw ConfigEditError.notFound(host.alias) }
                return block
            }
            if let old = Self.autoBlock(of: host.alias, in: document) { try document.removeBlock(old) }
            guard !address.isEmpty else { return }
            // Both ways lead to the same machine, so its key is kept under one name. Without a name of its
            // own, that is the one already used away from home.
            if resolution["hostkeyalias"] == nil {
                try document.setOption("HostKeyAlias", to: .single(resolution["hostname"]?.value.replacingOccurrences(of: "%h", with: host.alias) ?? host.alias), in: current())
            }
            let names = try current().aliases.filter { !$0.contains(",") }.joined(separator: ",")
            try document.addMatch("originalhost \(names) exec \"\(Self.autoCheck)\(address) \(port) >/dev/null 2>&1\"",
                                  options: [("HostName", .single(address)), ("ProxyCommand", .single("none"))], before: current())
        }
    }

    /// Keeps a host's `Match` in step with its names, and above it.
    private static func updateAutoRoute(from alias: String, to names: [String], in document: inout ConfigDocument) throws {
        guard let block = autoBlock(of: alias, in: document) else { return }
        guard let first = names.first else { return try document.removeBlock(block) }
        let command = block.arguments[3]
        if block.arguments[1] != names.joined(separator: ",") {
            try document.setValue(.raw("originalhost \(names.joined(separator: ",")) exec \"\(command)\""), atLine: block.headerLine!)
        }
        guard let match = autoBlock(of: first, in: document), let host = document.blocks.first(where: { $0.kind == .host && $0.aliases.first == first }) else { return }
        if match.headerLine! > host.headerLine! { try document.moveBlock(match, before: host) }
    }

    // MARK: Hosts

    private func checkUnused(_ names: [String]) throws {
        let used = Set(try config().aliases)
        if let name = names.first(where: used.contains) { throw ConfigEditError.nameInUse(name) }
    }

    public mutating func setNames(_ names: [String], of host: HostEntry) throws {
        try checkUnused(names.filter { $0 != host.alias && !host.otherNames.contains($0) })
        try edit(host) { document, block in
            guard block.arguments != names else { return }
            guard names.contains(where: { !$0.contains { "*?!".contains($0) } }) else { throw ConfigEditError.invalidValue(names.joined(separator: " ")) }
            try document.setPatterns(names, of: block)
            try Self.updateAutoRoute(from: host.alias, to: names.filter { !$0.contains { "*?!".contains($0) } }, in: &document)
        }
    }

    /// Adds a host to the main file: after the last one of its group, but above a section such as
    /// `Host *`, whose values would otherwise win.
    public mutating func addHost(_ name: String, options: [(String, String)], group: String?) throws {
        let groups = try allGroups()
        try ConfigDocument.validate(pattern: name)
        try checkUnused([name])
        guard !name.contains(where: { "*?!".contains($0) }) else { throw ConfigEditError.invalidValue(name) }
        try edit(base.rootPath) { document in
            let blocks = document.blocks
            let general = blocks.firstIndex { $0.kind == .host && $0.aliases.isEmpty || $0.kind == .match && $0.arguments.map { $0.lowercased() } == ["all"] } ?? blocks.count
            let neighbor = blocks[..<general].last { $0.kind == .host && group != nil && document.groupID(of: $0) == group }
            let after = neighbor ?? (general < blocks.count ? blocks[general - 1] : nil)
            let written = options.filter { !$0.1.trimmingCharacters(in: .whitespaces).isEmpty }.map { ($0.0, Self.value($0.1, for: $0.0.lowercased())) }
            try document.addHost([name], options: written, after: after)
            if let group, let block = document.blocks.last(where: { $0.arguments == [name] }) { try document.setGroup(group, of: block, known: groups) }
        }
    }

    public mutating func duplicate(_ host: HostEntry, as name: String) throws {
        try checkUnused([name])
        try edit(host) { document, block in try document.duplicateBlock(block, as: [name]) }
    }

    public mutating func remove(_ host: HostEntry) throws {
        if host.isDisabled {
            try edit(host.file) { document in
                let off = try Self.disabled(host, in: document)
                document.enable(off)
                guard let block = document.blocks.first(where: { $0.kind == .host && off.lines.contains($0.headerLine!) }) else { throw ConfigEditError.notFound(host.alias) }
                try document.removeBlock(block)
            }
        } else {
            try edit(host) { document, block in
                try document.removeBlock(block)
                // Unless the name is defined again further down.
                if document.host(host.alias) == nil { try Self.updateAutoRoute(from: host.alias, to: [], in: &document) }
            }
        }
    }

    public mutating func setDisabled(_ isDisabled: Bool, _ host: HostEntry) throws {
        guard isDisabled != host.isDisabled else { return }
        if isDisabled {
            try edit(host) { document, block in try document.disable(block) }
        } else {
            try edit(host.file) { document in document.enable(try Self.disabled(host, in: document)) }
        }
    }

    private static func disabled(_ host: HostEntry, in document: ConfigDocument) throws -> DisabledHost {
        guard let found = document.disabledHosts.first(where: { $0.lines.lowerBound == host.headerLine }) else { throw ConfigEditError.notFound(host.alias) }
        return found
    }

    /// The host's lines as they are in the file.
    public func text(of host: HostEntry) -> String {
        guard let document = document(at: host.file) else { return "" }
        if host.isDisabled { return (try? Self.disabled(host, in: document))?.document.text ?? "" }
        return (try? Self.block(of: host, in: document)).map(document.text(of:)) ?? ""
    }

    public mutating func setText(_ text: String, of host: HostEntry) throws {
        try edit(host) { document, block in
            guard document.text(of: block) != text else { return }
            try document.replaceBlock(block, with: text)
        }
    }

    /// Puts a host in another group, and before another host if that one is in the same file.
    public mutating func move(_ host: HostEntry, toGroup group: String?, before other: HostEntry? = nil) throws {
        let known = try allGroups()
        try edit(host) { document, block in
            let count = document.lines.count
            if document.groupID(of: block) != group { try document.setGroup(group, of: block, known: known) }
            guard let other, other.file == host.file, !other.isDisabled, other.id != host.id else { return }
            // The marker goes under the header, so only what comes after this host has shifted.
            let line = other.headerLine + (other.headerLine > host.headerLine ? document.lines.count - count : 0)
            guard let target = document.blocks.first(where: { $0.headerLine == line }) else { throw ConfigEditError.notFound(other.alias) }
            try document.moveBlock(try Self.block(of: host, in: document), before: target)
            try Self.updateAutoRoute(from: host.alias, to: [host.alias] + host.otherNames.filter { !$0.contains { "*?!".contains($0) } }, in: &document)
        }
    }

    // MARK: Groups

    @discardableResult
    public mutating func addGroup(_ name: String, parent: String?) throws -> String {
        // Next to its parent's definition, or in the main file.
        let path = parent.flatMap(file(ofGroup:)) ?? base.rootPath
        var id = ""
        try edit(path) { id = try $0.addGroup(name, parentID: parent) }
        return id
    }

    public mutating func renameGroup(_ id: String, to name: String) throws {
        guard let path = file(ofGroup: id) else { throw ConfigEditError.notFound(id) }
        try edit(path) { document in
            guard document.groups.first(where: { $0.id == id })?.name != name else { return }
            try document.renameGroup(id, to: name)
        }
    }

    /// Hosts and groups inside it move up one level.
    public mutating func removeGroup(_ id: String) throws {
        guard let path = file(ofGroup: id) else { throw ConfigEditError.notFound(id) }
        let parent = document(at: path)!.groups.first { $0.id == id }?.parentID
        for other in base.paths where other != path && !isManaged(other) { try edit(other) { try $0.moveHosts(from: id, to: parent) } }
        try edit(path) { try $0.removeGroup(id) }
    }

    private func allGroups() throws -> [HostGroup] {
        let config = try config()
        return config.paths.flatMap { config.document(at: $0)!.groups }
    }

    private func file(ofGroup id: String) -> String? { base.paths.first { document(at: $0)!.groups.contains { $0.id == id } } }

    // MARK: Fixes

    public mutating func addInclude(_ pattern: String) throws { try edit(base.rootPath) { try $0.addInclude(pattern) } }

    /// Moves an `Include` out of a `Host` section to the top of its file.
    public mutating func liftInclude(file: String, line: Int) throws {
        try edit(file) { document in
            guard let directive = document.lines.indices.contains(line) ? document.lines[line].directive : nil, directive.key == "include" else { throw ConfigEditError.notFound("Include") }
            let value = String(decoding: document.lines[line].content[directive.valueRange], as: UTF8.self)
            try document.removeLine(line)
            try document.addInclude(.raw(value))
        }
    }

    public mutating func removeLine(file: String, line: Int) throws { try edit(file) { try $0.removeLine(line) } }
}

extension ConfigSet {
    /// Hosts whose own lines were edited, added or removed. Anything else a save changes is a side effect,
    /// and so are the hosts of a whole file that an `Include` brings in or drops.
    public static func editedHosts(from old: ConfigSet, to new: ConfigSet) -> Set<String> {
        func options(_ set: ConfigSet) -> [String: [String]] {
            var result: [String: [String]] = [:]
            for path in set.paths where old.document(at: path) != nil && new.document(at: path) != nil {
                let document = set.document(at: path)!
                for block in document.blocks {
                    let lines = document.options(in: block).map { "\($0.key) \($0.rawValue)" }
                    for alias in Set(block.aliases) { result[alias, default: []] += lines }
                }
            }
            return result
        }
        let before = options(old), after = options(new)
        return Set(before.keys).union(after.keys).filter { before[$0] != after[$0] }
    }
}

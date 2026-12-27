import Foundation

/// How a connection gets to the host.
public enum HostRoute: Hashable, Sendable {
    case direct
    /// Through `cloudflared access`, to this public hostname.
    case cloudflare(String)
    /// Through these hosts, first hop first.
    case jump([String])
    case command(String)
}

/// One `Host` section with at least one name that can be typed after `ssh`.
public struct HostEntry: Identifiable, Hashable, Sendable {
    /// Its name, with a number when a name is defined again. Stays the same when lines above it change.
    public let id: String
    public let alias: String
    public let otherNames: [String]
    public let file: String
    public let headerLine: Int
    /// The group it is shown in. A host without one of its own is shown with its jump host.
    public let groupID: String?
    /// The host it is listed under.
    public let parentID: String?
    public let address: String
    public let user: String?
    public let port: String?
    public let keyFiles: [String]
    public let route: HostRoute
    /// A `Match` line can change these settings, depending on something only known when connecting.
    public let isConditional: Bool
    /// Turned off: its lines are commented out, and ssh doesn't know it.
    public let isDisabled: Bool
}

/// The config as groups and hosts, for showing.
public struct HostInventory: Sendable {
    public let config: ConfigSet
    public let groups: [HostGroup]
    public let hosts: [HostEntry]

    public init(_ config: ConfigSet) {
        self.config = config
        var seen = Set<String>()
        let groups = config.paths.flatMap { config.document(at: $0)!.groups }.filter { seen.insert($0.id).inserted }
        let groupIDs = Set(groups.map(\.id))

        struct Found {
            let block: ConfigBlock
            let file: String
            let group: String?
            let resolution: ConfigResolution
            let route: HostRoute
            let id: String
            /// Where its first line is in the file, for one that is turned off.
            var disabledLine: Int?
        }
        var found: [Found] = [], uses: [String: Int] = [:]
        func nextID(_ alias: String) -> String {
            uses[alias, default: 0] += 1
            return uses[alias] == 1 ? alias : "\(alias)#\(uses[alias]!)"
        }
        for path in config.paths {
            let document = config.document(at: path)!
            for block in document.blocks {
                guard let alias = block.aliases.first else { continue }
                let resolution = config.resolve(alias)
                found.append(Found(block: block, file: path, group: document.groupID(of: block).flatMap { groupIDs.contains($0) ? $0 : nil },
                                   resolution: resolution, route: Self.route(resolution, alias: alias), id: nextID(alias)))
            }
            for host in document.disabledHosts {
                guard let block = host.document.host, let alias = block.aliases.first,
                      let own = try? ConfigSet(rootPath: "/disabled", home: config.home, read: { _ in host.document.data }) else { continue }
                let resolution = own.resolve(alias)
                found.append(Found(block: block, file: path, group: host.document.groupID(of: block).flatMap { groupIDs.contains($0) ? $0 : nil },
                                   resolution: resolution, route: Self.route(resolution, alias: alias), id: nextID("off:" + alias), disabledLine: host.lines.lowerBound))
            }
        }

        // A host without a group sits under its last jump host, which may itself sit under another.
        func parent(of item: Found) -> Found? {
            guard item.group == nil, case .jump(let hops) = item.route, let hop = hops.last else { return nil }
            return found.first { $0.block.aliases.contains(hop) && $0.id != item.id && $0.disabledLine == nil }
        }
        func group(of item: Found) -> String? {
            var item = item, visited = Set<String>()
            while item.group == nil, visited.insert(item.id).inserted, let next = parent(of: item) { item = next }
            return item.group
        }
        func isInLoop(_ item: Found) -> Bool {
            var next = parent(of: item), visited = Set<String>()
            while let current = next, visited.insert(current.id).inserted {
                if current.id == item.id { return true }
                next = parent(of: current)
            }
            return false
        }

        self.groups = groups
        hosts = found.map { item in
            let alias = item.block.aliases[0], values = item.resolution
            return HostEntry(
                id: item.id, alias: alias, otherNames: Array(item.block.arguments.dropFirst(item.block.arguments.first == alias ? 1 : 0)).filter { $0 != alias },
                file: item.file, headerLine: item.disabledLine ?? item.block.headerLine!, groupID: group(of: item),
                parentID: isInLoop(item) ? nil : parent(of: item)?.id,
                address: (values["hostname"]?.value ?? alias).replacingOccurrences(of: "%h", with: alias),
                user: values["user"]?.value, port: values["port"]?.value,
                keyFiles: values.values["identityfile"]?.map(\.value) ?? [], route: item.route, isConditional: !values.undecided.isEmpty,
                isDisabled: item.disabledLine != nil
            )
        }
    }

    public func host(id: String) -> HostEntry? { hosts.first { $0.id == id } }

    public func group(id: String) -> HostGroup? { groups.first { $0.id == id } }

    /// Groups without a parent, or whose parent doesn't exist.
    public var topLevelGroups: [HostGroup] {
        let ids = Set(groups.map(\.id))
        return groups.filter { $0.parentID == nil || !ids.contains($0.parentID!) }
    }

    public func subgroups(of id: String) -> [HostGroup] { groups.filter { $0.parentID == id && $0.id != id } }

    /// From the top-level group down to this one.
    public func path(toGroup id: String) -> [HostGroup] {
        var path: [HostGroup] = [], next: String? = id
        while let current = next.flatMap(group(id:)), !path.contains(where: { $0.id == current.id }) {
            path.insert(current, at: 0)
            next = current.parentID
        }
        return path
    }

    /// The hosts of a group in file order, each followed by the hosts behind it.
    public func hosts(inGroup id: String?) -> [(host: HostEntry, depth: Int)] {
        let members = hosts.filter { $0.groupID == id }
        var rows: [(host: HostEntry, depth: Int)] = []
        func add(_ host: HostEntry, depth: Int) {
            rows.append((host, depth))
            for child in members where child.parentID == host.id { add(child, depth: depth + 1) }
        }
        for host in members where host.parentID == nil { add(host, depth: 0) }
        return rows
    }

    /// Hosts where every word of the query appears in the name, address, user or group; names first.
    public func search(_ query: String) -> [HostEntry] {
        let words = query.lowercased().split(separator: " ").map(String.init)
        guard !words.isEmpty else { return hosts }
        func rank(_ host: HostEntry) -> Int? {
            let names = ([host.alias] + host.otherNames).map { $0.lowercased() }
            let rest = [host.address, host.user ?? ""].map { $0.lowercased() } + (host.groupID.map { path(toGroup: $0).map { $0.name.lowercased() } } ?? [])
            guard words.allSatisfy({ word in (names + rest).contains { $0.contains(word) } }) else { return nil }
            if names.contains(where: { $0 == words[0] }) { return 0 }
            if names.contains(where: { $0.hasPrefix(words[0]) }) { return 1 }
            return names.contains { $0.contains(words[0]) } ? 2 : 3
        }
        return hosts.enumerated().compactMap { index, host in rank(host).map { ($0, index, host) } }
            .sorted { ($0.0, $0.1) < ($1.0, $1.1) }.map(\.2)
    }

    // MARK: Routes

    /// ssh uses `ProxyJump` or `ProxyCommand`, whichever it reads first.
    static func route(_ resolution: ConfigResolution, alias: String) -> HostRoute {
        let jump = resolution["proxyjump"], command = resolution["proxycommand"]
        guard let first = [jump, command].compactMap({ $0 }).min(by: { $0.order < $1.order }), first.value.lowercased() != "none" else { return .direct }
        if first == jump { return .jump(jumpHosts(first.value)) }
        let address = (resolution["hostname"]?.value ?? alias).replacingOccurrences(of: "%h", with: alias)
        return cloudflareHostname(in: first.value, address: address).map(HostRoute.cloudflare) ?? .command(first.value)
    }

    /// The hostname a `cloudflared access` command goes to; `nil` for any other command.
    public static func cloudflareHostname(in command: String, address: String) -> String? {
        let words = command.split(separator: " ").map(String.init)
        guard let program = words.first, (program as NSString).lastPathComponent == "cloudflared", words.contains("access") else { return nil }
        let named = words.firstIndex(of: "--hostname").flatMap { $0 + 1 < words.count ? words[$0 + 1] : nil }
            ?? words.first { $0.hasPrefix("--hostname=") }.map { String($0.dropFirst("--hostname=".count)) }
        return (named ?? "%h").replacingOccurrences(of: "%h", with: address)
    }

    /// The names in a `ProxyJump` value, without user and port.
    public static func jumpHosts(_ value: String) -> [String] {
        value.split(separator: ",").map { part in
            var hop = part.trimmingCharacters(in: .whitespaces)
            if hop.lowercased().hasPrefix("ssh://") { hop = String(hop.dropFirst(6)) }
            if let at = hop.lastIndex(of: "@") { hop = String(hop[hop.index(after: at)...]) }
            if hop.hasPrefix("["), let close = hop.firstIndex(of: "]") { return String(hop[hop.index(after: hop.startIndex)..<close]) }
            // More than one colon is an IPv6 address without a port.
            if hop.count(where: { $0 == ":" }) == 1, let colon = hop.firstIndex(of: ":") { hop = String(hop[..<colon]) }
            return hop
        }
    }
}

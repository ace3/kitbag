import Foundation

/// A `cloudflared tunnel` on this Mac: a running process, or a launch service that isn't running.
public struct Tunnel: Identifiable, Hashable, Sendable {
    public struct Route: Hashable, Sendable {
        public let hostname: String
        public let service: String
    }

    public let id: String
    public let name: String
    public let processID: Int32?
    /// The `cloudflared` it runs, by its full path if known.
    public let program: String?
    /// The launch service that starts it.
    public let service: String?
    /// Its hostnames are kept in Cloudflare's dashboard, because it runs with a token.
    public let usesToken: Bool
    public let configPath: String?
    public let routes: [Route]
    /// Live connections to Cloudflare; `nil` when it doesn't say.
    public let connections: Int?
    /// Nothing says which tunnel it is.
    public let isUnidentified: Bool
}

/// Finds this Mac's tunnels. It only looks; nothing here starts, stops or changes one.
public enum TunnelList {
    /// What matters of a command line. The token itself is dropped here, right after reading.
    struct Command: Hashable, Sendable {
        var program: String
        var name: String?
        var usesToken = false
        var configPath: String?

        /// `nil` if it isn't a running tunnel.
        init?(_ words: [String]) {
            guard let program = words.first, (program as NSString).lastPathComponent == "cloudflared", let start = words.firstIndex(of: "tunnel") else { return nil }
            self.program = program
            // Options that take a value, so that value isn't mistaken for the tunnel's name.
            let flags: Set<String> = ["--no-autoupdate", "--no-tls-verify", "--hello-world", "--bastion", "--http2-origin", "--post-quantum", "--is-autoupdated"]
            // `--config` may also come before the word `tunnel`.
            if let place = words[..<start].firstIndex(where: { $0 == "--config" || $0.hasPrefix("--config=") }) {
                configPath = words[place] == "--config" ? words[place + 1] : String(words[place].dropFirst("--config=".count))
            }
            var index = start + 1, sawRun = false
            while index < words.count {
                let word = words[index], parts = word.split(separator: "=", maxSplits: 1).map(String.init)
                if word.hasPrefix("-") {
                    let value = parts.count > 1 ? parts[1] : index + 1 < words.count ? words[index + 1] : nil
                    switch parts[0] {
                    case "--token", "--token-file": usesToken = true
                    case "--config": configPath = value
                    case "--name": name = value
                    default: break
                    }
                    if parts.count == 1, !flags.contains(parts[0]) { index += 1 }
                } else if word == "run" {
                    sawRun = true
                } else if sawRun {
                    name = word
                } else {
                    // Another subcommand, such as `tunnel list`.
                    return nil
                }
                index += 1
            }
        }
    }

    /// The parts of a cloudflared config file this app shows.
    static func parse(config text: String) -> (tunnel: String?, routes: [Tunnel.Route]) {
        var tunnel: String?, routes: [Tunnel.Route] = [], hostname: String?, service: String?, isIngress = false
        func value(_ line: String) -> String {
            String(line[line.index(after: line.firstIndex(of: ":")!)...]).trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        }
        func finish() {
            if let hostname, let service { routes.append(.init(hostname: hostname, service: service)) }
            hostname = nil
            service = nil
        }
        for raw in text.split(whereSeparator: \.isNewline).map(String.init) {
            let isTop = raw.first?.isWhitespace == false && !raw.hasPrefix("-")
            var line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            if isTop {
                finish()
                isIngress = line.hasPrefix("ingress:")
                if line.hasPrefix("tunnel:") { tunnel = value(line) }
                continue
            }
            guard isIngress else { continue }
            if line.hasPrefix("-") {
                finish()
                line = line.dropFirst().trimmingCharacters(in: .whitespaces)
            }
            if line.hasPrefix("hostname:") { hostname = value(line) }
            if line.hasPrefix("service:") { service = Secrets.removed(from: value(line)) }
        }
        finish()
        return (tunnel, routes)
    }

    /// `connectorId` and the rest of the answer aren't needed.
    static func connections(readyAnswer text: String) -> Int? {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])?["readyConnections"] as? Int
    }

    public static func find(home: String = NSHomeDirectory()) async -> [Tunnel] {
        async let processes = Self.processes()
        async let installed = Self.services(home: home)
        async let running = runningServices()
        let found = await processes, plists = await installed, byProcess = await running
        var services = found.map { byProcess[$0.pid] }
        // A system-wide service can't be asked for its process. Match it by its command, if only one is left.
        for index in found.indices where services[index] == nil {
            let same = plists.filter { $0.command == found[index].command && !services.contains($0.label) }
            let others = found.indices.filter { $0 != index && services[$0] == nil && found[$0].command == found[index].command }
            if same.count == 1, others.isEmpty { services[index] = same[0].label }
        }

        var health = await withTaskGroup(of: (Int, Health?).self) { group in
            for (index, item) in found.enumerated() { group.addTask { (index, await connections(ports: await ports(of: item.pid))) } }
            return await group.reduce(into: [Int: Health]()) { $0[$1.0] = $1.1 }
        }
        // Another user's process hides its ports. If only one is left, it is the one on a usual port.
        let silent = found.indices.filter { health[$0] == nil }
        if silent.count == 1, let answer = await connections(ports: Array(Set(20241...20245).subtracting(health.values.map(\.port))).sorted()) { health[silent[0]] = answer }

        let tunnels = found.enumerated().map { index, item in
            tunnel(id: "\(item.pid)", item.command, pid: item.pid, service: services[index], health: health[index], home: home)
        } + plists.filter { !services.contains($0.label) }.filter { plist in
            // Several equal commands: only as many are missing as there are more services than processes.
            found.count { $0.command == plist.command } < plists.count { $0.command == plist.command }
        }.map { tunnel(id: $0.label, $0.command, pid: nil, service: $0.label, health: nil, home: home) }

        // The usual config file may describe a tunnel that isn't running. Say so only if no process could be it.
        guard let path = standardConfig(home), let config = try? String(contentsOfFile: path, encoding: .utf8), let name = parse(config: config).tunnel,
              !tunnels.contains(where: { $0.configPath == path || ($0.processID != nil && $0.isUnidentified) }) else { return tunnels }
        return tunnels + [Tunnel(id: path, name: name, processID: nil, program: nil, service: nil, usesToken: false, configPath: path, routes: parse(config: config).routes, connections: nil, isUnidentified: false)]
    }

    private struct Health {
        let port: Int
        let count: Int
        /// The tunnel's ID, which newer versions tell.
        let tunnelID: String?
    }

    private static func standardConfig(_ home: String) -> String? {
        ["config.yml", "config.yaml"].map { "\(home)/.cloudflared/\($0)" }.first { FileManager.default.fileExists(atPath: $0) }
    }

    /// Whether a config file describes a running tunnel. Without a name, only its ID can tell: the process
    /// may have got a token some other way and then ignores the file.
    static func applies(_ config: String, to command: Command, tunnelID: String?) -> Bool {
        if command.usesToken { return false }
        if command.configPath != nil { return true }
        if let name = command.name, name == parse(config: config).tunnel { return true }
        return tunnelID.map { !$0.isEmpty && config.contains($0) } ?? false
    }

    private static func tunnel(id: String, _ command: Command, pid: Int32?, service: String?, health: Health?, home: String) -> Tunnel {
        let path = command.configPath ?? standardConfig(home)
        let text = path.flatMap { try? String(contentsOfFile: $0, encoding: .utf8) }
        let applies = text.map { Self.applies($0, to: command, tunnelID: health?.tunnelID) } ?? false
        let config = applies ? text.map(parse(config:)) : nil
        return Tunnel(id: id, name: command.name ?? config?.tunnel ?? service ?? "Tunnel", processID: pid, program: command.program.hasPrefix("/") ? command.program : nil, service: service,
                      usesToken: command.usesToken, configPath: applies ? path : nil, routes: config?.routes ?? [], connections: health?.count,
                      isUnidentified: !command.usesToken && command.name == nil && !applies && health?.tunnelID == nil)
    }

    private static func processes() async -> [(pid: Int32, command: Command)] {
        guard let output = try? await CommandRunner.run("/bin/ps", ["-axo", "pid=,args="]).output else { return [] }
        return output.split(separator: "\n").compactMap { line in
            guard line.contains("cloudflared") else { return nil }
            let words = line.split(separator: " ").map(String.init)
            guard let pid = Int32(words[0]), let command = Command(Array(words.dropFirst())) else { return nil }
            return (pid, command)
        }
    }

    private static func services(home: String) async -> [(label: String, command: Command)] {
        ["\(home)/Library/LaunchAgents", "/Library/LaunchAgents", "/Library/LaunchDaemons"].flatMap { folder in
            ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).sorted().compactMap { name -> (String, Command)? in
                guard name.hasSuffix(".plist"), let data = FileManager.default.contents(atPath: "\(folder)/\(name)"),
                      let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                      let words = plist["ProgramArguments"] as? [String], let command = Command(words) else { return nil }
                return (plist["Label"] as? String ?? (name as NSString).deletingPathExtension, command)
            }
        }
    }

    /// The user's own launch services by process.
    private static func runningServices() async -> [Int32: String] {
        guard let output = try? await CommandRunner.run("/bin/launchctl", ["list"]).output else { return [:] }
        return Dictionary(output.split(separator: "\n").compactMap { line in
            let columns = line.split(separator: "\t").map(String.init)
            return columns.count == 3 ? Int32(columns[0]).map { ($0, columns[2]) } : nil
        }, uniquingKeysWith: { a, _ in a })
    }

    private static func ports(of pid: Int32) async -> [Int] {
        guard let output = try? await CommandRunner.run("/usr/sbin/lsof", ["-nP", "-a", "-p", "\(pid)", "-iTCP", "-sTCP:LISTEN", "-Fn"]).output else { return [] }
        return output.split(separator: "\n").filter { $0.hasPrefix("n") }.compactMap { $0.split(separator: ":").last.flatMap { Int($0) } }
    }

    /// Asks the tunnel itself, on the local port it listens on. The port can be random.
    private static func connections(ports: [Int]) async -> Health? {
        func ask(_ port: Int, _ page: String) async -> String? {
            try? await CommandRunner.run("/usr/bin/curl", ["-s", "--noproxy", "*", "--max-time", "2", "http://127.0.0.1:\(port)/\(page)"], timeout: .seconds(4)).output
        }
        for port in ports {
            guard let count = await ask(port, "ready").flatMap(connections(readyAnswer:)) else { continue }
            let details = await ask(port, "diag/tunnel").flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
            return Health(port: port, count: count, tunnelID: details?["tunnelID"] as? String)
        }
        return nil
    }
}

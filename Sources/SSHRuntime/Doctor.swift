import Darwin
import Foundation
import SSHConfigKit

/// Something in the SSH setup worth looking at.
public struct Finding: Identifiable, Hashable, Sendable {
    public enum Severity: Int, Comparable, Sendable {
        /// Something doesn't work.
        case problem
        /// It works, but is less safe or not what it looks like.
        case warning
        case note

        public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    }

    public let id: String
    public let severity: Severity
    public let title: String
    public let detail: String
    public let advice: String
    /// The names of the hosts it concerns.
    public var hosts: [String] = []
    public var file: String?
    /// Counted from 0.
    public var line: Int?
    public var fix: Fix?

    /// A change to the config that solves it, made as an unsaved edit.
    public enum Fix: Hashable, Sendable {
        case liftInclude(file: String, line: Int)
        case addInclude(String)
        case removeLine(file: String, line: Int)
        /// For these host IDs.
        case acceptNewKeys([String])
    }

    public init(id: String, severity: Severity, title: String, detail: String, advice: String, hosts: [String] = [], file: String? = nil, line: Int? = nil, fix: Fix? = nil) {
        self.fix = fix
        self.id = id
        self.severity = severity
        self.title = title
        self.detail = detail
        self.advice = advice
        self.hosts = hosts
        self.file = file
        self.line = line
    }
}

/// Looks for known problems. It only reads; nothing here changes a file.
public struct Doctor: Sendable {
    let inventory: HostInventory
    /// Without the ones that are turned off.
    let hosts: [HostEntry]
    let home: String

    public init(_ inventory: HostInventory) {
        self.inventory = inventory
        hosts = inventory.hosts.filter { !$0.isDisabled }
        home = inventory.config.home
    }

    /// Checks that need no network.
    public func localFindings() -> [Finding] {
        (includes() + jumpHosts() + programs() + keys() + ignoredOptions() + repeatedNames() + hostKeyChecking() + shellAliases())
            .sorted { $0.severity < $1.severity }
    }

    func short(_ path: String) -> String { path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path }

    private func place(_ file: String, _ line: Int) -> String { "\(short(file)):\(line + 1)" }

    // MARK: Files

    private func includes() -> [Finding] {
        let config = inventory.config
        var findings: [Finding] = []
        for include in config.includes {
            let document = config.document(at: include.file)!
            if let header = include.enclosingHeader {
                findings.append(Finding(
                    id: "include-inside-\(include.file)-\(include.line)", severity: .problem, title: "An Include applies to one host only",
                    detail: "It sits under “\(document.lines[header].text.trimmingCharacters(in: .whitespaces))”, so ssh reads the included files only for that section.",
                    advice: "Move the Include line to the top of the file.", file: include.file, line: include.line,
                    fix: .liftInclude(file: include.file, line: include.line)))
            }
            if include.paths.isEmpty {
                findings.append(Finding(
                    id: "include-empty-\(include.file)-\(include.line)", severity: .note, title: "An Include finds no files",
                    detail: "“\(document.lines[include.line].text.trimmingCharacters(in: .whitespaces))” matches nothing right now. ssh ignores it without a message.",
                    advice: "Check the path, or remove the line if it is no longer needed.", file: include.file, line: include.line,
                    fix: .removeLine(file: include.file, line: include.line)))
            }
        }

        // Folders next to the config with .conf files that nothing includes.
        let folder = home + "/.ssh"
        for name in ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).sorted() where !name.hasPrefix(".") {
            let path = "\(folder)/\(name)"
            let files = ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).filter { $0.hasSuffix(".conf") }
            guard !files.isEmpty, !files.contains(where: { config.document(at: "\(path)/\($0)") != nil }) else { continue }
            findings.append(Finding(
                id: "not-included-\(path)", severity: .problem, title: "Config files that ssh never reads",
                detail: "\(short(path)) has \(files.count) .conf \(files.count == 1 ? "file" : "files"), but no Include line brings \(files.count == 1 ? "it" : "them") in. Hosts defined there don’t work.",
                advice: "Add “Include \(short(path))/*.conf” at the top of \(short(config.rootPath)).", file: path,
                fix: path.contains(" ") ? nil : .addInclude("\(short(path))/*.conf")))
        }
        return findings
    }

    // MARK: Routes

    private func jumpHosts() -> [Finding] {
        var missing: [String: [HostEntry]] = [:]
        for host in hosts {
            guard case .jump(let hops) = host.route else { continue }
            for hop in hops where !isDefined(hop) { missing[hop, default: []].append(host) }
        }
        return missing.sorted { $0.key < $1.key }.map { hop, hosts in
            Finding(id: "jump-\(hop)", severity: .problem, title: "Jump host “\(hop)” is not defined",
                    detail: "\(Self.list(hosts.map(\.alias))) \(hosts.count == 1 ? "connects" : "connect") through it, but no Host section has that name.",
                    advice: "Add a host named “\(hop)”, or change ProxyJump to a name that exists.",
                    hosts: hosts.map(\.alias), file: hosts[0].file, line: hosts[0].headerLine)
        }
    }

    /// A name with a dot or colon, or `localhost`, can be reached without a section of its own.
    private func isDefined(_ name: String) -> Bool {
        name.contains(".") || name.contains(":") || name == "localhost" || !inventory.config.resolve(name).values.isEmpty
            || hosts.contains { $0.alias == name || $0.otherNames.contains(name) }
    }

    /// Programs named by full path in a `ProxyCommand`.
    private func programs() -> [Finding] {
        var missing: [String: [String]] = [:]
        for host in hosts {
            guard let command = inventory.config.resolve(host.alias)["proxycommand"]?.value, let program = command.split(separator: " ").first.map(String.init),
                  program.hasPrefix("/"), access(program, X_OK) != 0 else { continue }
            missing[program, default: []].append(host.alias)
        }
        return missing.sorted { $0.key < $1.key }.map { program, hosts in
            Finding(id: "program-\(program)", severity: .problem, title: "\((program as NSString).lastPathComponent) is missing",
                    detail: "\(Self.list(hosts)) \(hosts.count == 1 ? "needs" : "need") \(program), which isn’t there or can’t be run.",
                    advice: "Install it, or correct the path in ProxyCommand.", hosts: hosts)
        }
    }

    // MARK: Keys

    private func keys() -> [Finding] {
        var hosts: [String: [String]] = [:]
        for host in self.hosts {
            for key in host.keyFiles {
                // Other % codes depend on the connection.
                let path = (key.hasPrefix("~/") ? home + key.dropFirst() : key).replacingOccurrences(of: "%d", with: home)
                guard path.hasPrefix("/"), !path.contains("%"), hosts[path]?.contains(host.alias) != true else { continue }
                hosts[path, default: []].append(host.alias)
            }
        }
        var findings: [Finding] = []
        let loose = ["Downloads", "Desktop"].map { "\(home)/\($0)/" }
        let exposed = hosts.keys.filter { key in loose.contains { key.hasPrefix($0) } }.sorted()
        if !exposed.isEmpty {
            let users = Set(exposed.flatMap { hosts[$0]! })
            findings.append(Finding(
                id: "keys-in-downloads", severity: .warning, title: "\(exposed.count) private \(exposed.count == 1 ? "key is" : "keys are") in Downloads or Desktop",
                detail: "\(Self.list(exposed.map(short), limit: 6)). These folders are easy to clean out or share by accident, and \(users.count) \(users.count == 1 ? "host depends" : "hosts depend") on \(exposed.count == 1 ? "this key" : "these keys").",
                advice: "Move \(exposed.count == 1 ? "it" : "them") to ~/.ssh with permissions 600, then update IdentityFile.",
                hosts: self.hosts.map(\.alias).filter(users.contains)))
        }
        // macOS asks for permission before an app may look into these folders, so keys there aren't opened.
        let guarded = loose + ["\(home)/Documents/"]
        for (path, names) in hosts.sorted(by: { $0.key < $1.key }) where !guarded.contains(where: path.hasPrefix) {
            var info = stat()
            if stat(path, &info) != 0 {
                findings.append(Finding(
                    id: "key-missing-\(path)", severity: .problem, title: "Key file not found", detail: "\(short(path)) doesn’t exist. \(Self.list(names)) \(names.count == 1 ? "uses" : "use") it.",
                    advice: "Restore the key, or point IdentityFile at the right one.", hosts: names))
            } else if info.st_mode & 0o077 != 0, info.st_uid == getuid() {
                findings.append(Finding(
                    id: "key-open-\(path)", severity: .problem, title: "Key file is readable by others",
                    detail: "\(short(path)) has permissions \(String(info.st_mode & 0o777, radix: 8)). ssh refuses to use it.",
                    advice: "Run: chmod 600 \(short(path))", hosts: names))
            }
        }
        return findings
    }

    // MARK: Options

    /// Lines in a host's own section that an earlier line already decided.
    private func ignoredOptions() -> [Finding] {
        var findings: [Finding] = []
        for host in hosts {
            let resolution = inventory.config.resolve(host.alias)
            for lost in resolution.overridden where lost.file == host.file && lost.headerLine == host.headerLine {
                let key = inventory.config.document(at: lost.file)!.lines[lost.line].directive!
                guard let winner = resolution.values[key.key]?.first, winner.arguments != lost.arguments else { continue }
                findings.append(Finding(
                    id: "ignored-\(lost.file)-\(lost.line)", severity: .warning, title: "\(key.keyword) for \(host.alias) is ignored",
                    detail: "“\(lost.value)” never applies, because \(place(winner.file, winner.line)) already set “\(winner.value)”. ssh keeps the first value it reads.",
                    advice: "Remove one of the two lines, or move the one you want above the other.", hosts: [host.alias], file: lost.file, line: lost.line,
                    fix: .removeLine(file: lost.file, line: lost.line)))
            }
        }
        return findings
    }

    private func repeatedNames() -> [Finding] {
        var places: [String: [HostEntry]] = [:]
        for host in hosts { for name in Set([host.alias] + host.otherNames) where !name.contains(where: { "*?!".contains($0) }) { places[name, default: []].append(host) } }
        return places.filter { $0.value.count > 1 }.sorted { $0.key < $1.key }.map { name, hosts in
            Finding(id: "repeated-\(name)", severity: .warning, title: "“\(name)” is defined \(hosts.count) times",
                    detail: "It appears at \(Self.list(hosts.map { place($0.file, $0.headerLine) })). ssh combines them, and the first value of each option wins.",
                    advice: "Merge them into one section, or rename one.", hosts: [name], file: hosts[1].file, line: hosts[1].headerLine)
        }
    }

    private func hostKeyChecking() -> [Finding] {
        let found = hosts.filter { ["no", "off"].contains(inventory.config.resolve($0.alias)["stricthostkeychecking"]?.value.lowercased()) }
        guard !found.isEmpty else { return [] }
        let hosts = found.map(\.alias)
        // Only hosts that set it themselves can be fixed one by one.
        let own = found.filter { host in
            let value = inventory.config.resolve(host.alias)["stricthostkeychecking"]
            return value?.file == host.file && value?.headerLine == host.headerLine
        }
        return [Finding(id: "host-key-checking", severity: .warning, title: "Host-key checking is off",
                        detail: "\(Self.list(hosts)) \(hosts.count == 1 ? "sets" : "set") StrictHostKeyChecking to no. ssh then accepts new keys without asking and still connects when a key has changed.",
                        advice: "Use “accept-new” to accept first-time keys only.", hosts: hosts, fix: own.isEmpty ? nil : .acceptNewKeys(own.map(\.id)))]
    }

    // MARK: Shell

    private func shellAliases() -> [Finding] {
        [".zshrc", ".zprofile", ".zshenv", ".zsh_aliases", ".aliases", ".bashrc", ".bash_profile", ".bash_aliases", ".profile"].flatMap { name -> [Finding] in
            let path = "\(home)/\(name)"
            guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
            return text.split(separator: "\n", omittingEmptySubsequences: false).enumerated().compactMap { index, line in
                guard line.range(of: #"^\s*alias\s+ssh="#, options: .regularExpression) != nil,
                      line.range(of: #"StrictHostKeyChecking[=\s]+(no|off)\b"#, options: [.regularExpression, .caseInsensitive]) != nil else { return nil }
                return Finding(id: "alias-\(path)-\(index)", severity: .warning, title: "Your shell turns off host-key checking",
                               detail: "\(place(path, index)) replaces ssh with a version that sets StrictHostKeyChecking=no. In that shell this overrides your config, including hosts set to “yes”.",
                               advice: "Remove the alias. Connect in this app runs /usr/bin/ssh, so it isn’t affected.", file: path, line: index)
            }
        }
    }

    // MARK: Cloudflare

    /// Asks cloudflared whether each Cloudflare host has an Access application. Uses the network, but
    /// doesn't sign in.
    public func cloudflareFindings() async -> [Finding] {
        var hosts: [String: [String]] = [:], programs: [String: String] = [:]
        for host in self.hosts {
            guard case .cloudflare(let name) = host.route, !name.contains("%"),
                  let program = inventory.config.resolve(host.alias)["proxycommand"]?.value.split(separator: " ").first.map(String.init) else { continue }
            hosts[name, default: []].append(host.alias)
            programs[name] = program
        }
        var findings: [Finding] = []
        for (name, aliases) in hosts.sorted(by: { $0.key < $1.key }) {
            guard let program = Self.cloudflaredPath(programs[name]!) else { continue }
            // Prints an access token when signed in, so its output is never read.
            let result = try? await CommandRunner.run(program, ["access", "token", "--app=https://\(name)"], timeout: .seconds(15), keepsOutput: false)
            if result?.errorOutput.localizedCaseInsensitiveContains("failed to find Access application") == true {
                findings.append(Finding(
                    id: "cloudflare-open-\(name)", severity: .warning, title: "\(name) has no Cloudflare login",
                    detail: "Cloudflare reports no Access application for it, so anyone can reach its SSH server through the tunnel. Only the SSH server’s own sign-in protects it.",
                    advice: "Add an Access application for this hostname in the Cloudflare dashboard, if you want a sign-in before SSH.", hosts: aliases))
            }
        }
        return findings
    }

    /// The configured path, or the usual places for a bare name.
    static func cloudflaredPath(_ program: String) -> String? {
        guard (program as NSString).lastPathComponent == "cloudflared" else { return nil }
        let candidates = program.hasPrefix("/") ? [program] : ["/opt/homebrew/bin/cloudflared", "/usr/local/bin/cloudflared"]
        return candidates.first { access($0, X_OK) == 0 }
    }

    /// "a", "a and b", "a, b and 3 more".
    static func list(_ names: [String], limit: Int = 4) -> String {
        if names.count > limit { return names.prefix(limit - 1).joined(separator: ", ") + " and \(names.count - limit + 1) more" }
        guard names.count > 1 else { return names.first ?? "" }
        return names.dropLast().joined(separator: ", ") + " and " + names.last!
    }
}

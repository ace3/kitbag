import CryptoKit
import Foundation
import SSHConfigKit

/// Where ssh would go for a name right now, and how, so that a person can see it before anything runs there.
public struct RemoteTarget: Sendable, Equatable {
    public let alias: String
    /// Such as `deploy@10.0.0.5:22`.
    public let address: String
    /// The hosts it goes through, in order.
    public let hops: [String]
    /// Commands ssh starts on this Mac to get there, from `ProxyCommand`.
    public let programs: [String]
    /// Where Cloudflare may want a sign-in in the browser first.
    public let cloudflare: [CloudflareSignIn]
    /// Full paths, for the host and those on the way.
    public let keyFiles: [String]
    /// Differs when any setting of the host or of one on the way does.
    public let digest: String
    let configPath: String?

    /// Runs the config's `Match exec` commands, so callers check those first.
    public static func find(_ alias: String, configPath: String?, home: String) async throws -> RemoteTarget {
        let test = ConnectionTest(configPath: configPath)
        var all: [(name: String, settings: EffectiveSettings)] = [], cloudflare: [CloudflareSignIn] = []
        for target in try await test.chain(to: alias) {
            defer {
                // One that is reached through another doesn't use a command of its own.
                if target.through == nil, let hop = all.last, let command = hop.settings["proxycommand"]?.first, let program = command.split(separator: " ").first,
                   let hostname = HostInventory.cloudflareHostname(in: command, address: hop.settings["hostname"]?.first ?? hop.name) { cloudflare.append(.init(program: String(program), hostname: hostname)) }
            }
            if let settings = target.settings { all.append((target.name, settings)) } else { all.append((target.name, try await test.settings(ConnectionTest.destination(target.name)))) }
        }
        func values(_ key: String) -> [String] { all.flatMap { $0.settings[key] ?? [] }.filter { $0.lowercased() != "none" } }
        let own = all.last!.settings
        func first(_ key: String) -> String { own[key]?.first ?? "" }
        let text = all.map { hop in ([hop.name] + hop.settings.sorted { $0.key < $1.key }.flatMap { key, values in values.map { "\(key) \($0)" } }).joined(separator: "\n") }.joined(separator: "\n\n")
        var seen: Set<String> = []
        return RemoteTarget(alias: alias, address: "\(first("user"))@\(first("hostname")):\(first("port"))", hops: all.dropLast().map(\.name), programs: values("proxycommand"), cloudflare: cloudflare,
                            keyFiles: values("identityfile").map { $0.hasPrefix("~/") ? home + $0.dropFirst() : $0.replacingOccurrences(of: "%d", with: home) }.filter { seen.insert($0).inserted },
                            digest: SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined(), configPath: configPath)
    }

    /// Runs one command there without a terminal. It opens nothing else, changes no known host, and asks nothing.
    /// With `agent`, the socket of an ssh-agent to ask instead of the user's own. `keepsAlive` notices a dead connection.
    public func arguments(running command: String, agent: String? = nil, keepsAlive: Bool = false) -> [String] {
        sshArguments(["StdinNull=yes"] + (keepsAlive ? ["ServerAliveInterval=15", "ServerAliveCountMax=3"] : []), command: command, agent: agent)
    }

    /// The first value of an option wins, so `special` comes before the usual ones.
    public func sshArguments(_ special: [String], command: String?, agent: String?) -> [String] {
        let options = special + ConnectionTest.quietOptions + ["LogLevel=ERROR", "KnownHostsCommand=none", "ForkAfterAuthentication=no", "Tunnel=no"]
        return LoginShell.arguments(["/usr/bin/ssh"] + (configPath.map { ["-F", $0] } ?? []) + options.flatMap { ["-o", $0] } + ["--", alias] + (command.map { [$0] } ?? []), agent: agent)
    }
}

public struct CloudflareSignIn: Hashable, Sendable {
    /// `cloudflared`, as the config names it.
    public let program: String
    public let hostname: String
}

/// Starts a program as a terminal would. An app opened from the Finder doesn't know the user's PATH, which
/// a `ProxyCommand` such as `cloudflared …` needs.
public enum LoginShell {
    public static let script = "exec \"$0\" \"$@\""

    /// The program and its arguments stay separate words, so nothing in them is read as shell code.
    public static func arguments(_ command: [String], agent: String? = nil) -> [String] {
        // Set last, because the user's shell files may name an agent of their own.
        ["/bin/zsh", "-l", "-c", script] + ["/usr/bin/env"] + (agent.map { ["SSH_AUTH_SOCK=\($0)"] } ?? []) + command
    }
}

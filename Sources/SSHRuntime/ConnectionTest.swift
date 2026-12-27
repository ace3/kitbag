import Foundation
import SSHConfigKit

/// Signs in to a host and each host on the way there, one at a time, so a failure can be pinned to one of
/// them. It runs `true` on the server and accepts no new host key.
public struct ConnectionTest: Sendable {
    public enum Outcome: Sendable, Hashable { case passed, warning, failed, skipped }

    public struct Step: Sendable, Hashable, Identifiable {
        public let title: String
        public let outcome: Outcome
        public let detail: String
        public var id: String { title }
    }

    public struct Hop: Sendable, Hashable, Identifiable {
        public let name: String
        public var steps: [Step]
        /// How long signing in took.
        public var duration: Duration?
        /// The hostname to sign in to with Cloudflare first.
        public var signIn: String?

        public var id: String { name }
        public var isFailed: Bool { steps.contains { $0.outcome == .failed } }
    }

    let configPath: String?
    let ssh: String
    let reader: SSHSettingsReader
    /// Added to ssh's own, such as an agent that has the key.
    public var environment: [String: String] = [:]

    /// Without a path, ssh uses the user's own config as always.
    public init(configPath: String? = nil) { self.init(configPath: configPath, ssh: "/usr/bin/ssh") }

    /// With another ssh program, for tests.
    public init(configPath: String?, ssh: String) {
        self.configPath = configPath
        self.ssh = ssh
        reader = SSHSettingsReader()
    }

    func settings(_ name: String) async throws -> EffectiveSettings {
        if let configPath { try await reader.settings(for: name, configPath: configPath) } else { try await reader.currentSettings(for: name) }
    }

    /// One host to sign in to, and what it is reached through when that isn't its own setting.
    struct Target: Hashable {
        let name: String
        var through: String?
        /// Asked for once: `ssh -G` runs the config's `Match exec` commands. An Auto route's check connects
        /// without signing in, and new OpenSSH servers refuse an address that does that too often.
        var settings: EffectiveSettings?
    }

    /// The hosts to test in order, ending with the host itself.
    func chain(to name: String, visited: Set<String> = []) async throws -> [Target] {
        guard visited.count < 8, !visited.contains(name) else { throw ConfigRejected(message: "The jump hosts lead back to “\(name)”.") }
        let settings = try await settings(name)
        guard let jump = settings["proxyjump"]?.first, jump.lowercased() != "none" else { return [Target(name: name, settings: settings)] }
        let hops = jump.split(separator: ",").map(String.init)
        var chain = try await self.chain(to: hops[0], visited: visited.union([name]))
        // Later hops go through the ones before them, whatever their own settings say.
        for index in hops.indices.dropFirst() { chain.append(Target(name: hops[index], through: hops[..<index].joined(separator: ","))) }
        return chain + [Target(name: name, settings: settings)]
    }

    /// Calls `update` with everything known so far after each step.
    public func run(_ name: String, update: @Sendable ([Hop]) async -> Void) async {
        var hops: [Hop] = []
        let chain: [Target]
        do {
            chain = try await self.chain(to: name)
        } catch {
            await update([Hop(name: name, steps: [Step(title: "Config", outcome: .failed, detail: (error as? ConfigRejected)?.message ?? error.localizedDescription)])])
            return
        }
        for target in chain {
            if let failed = hops.first(where: \.isFailed) {
                hops.append(Hop(name: target.name, steps: [Step(title: "Not tested", outcome: .skipped, detail: "It is reached through \(failed.name), which failed.")]))
            } else {
                await test(target, &hops, update)
            }
            await update(hops)
            if Task.isCancelled { return }
        }
    }

    private func test(_ target: Target, _ hops: inout [Hop], _ update: ([Hop]) async -> Void) async {
        hops.append(Hop(name: target.name, steps: []))
        let index = hops.count - 1
        var known = target.settings
        if known == nil { known = try? await settings(target.name) }
        guard let settings = known else {
            hops[index].steps.append(Step(title: "Config", outcome: .failed, detail: "ssh can’t read the settings of this host."))
            return
        }
        var isCloudflare = false
        if target.through == nil, let command = settings["proxycommand"]?.first,
           let hostname = HostInventory.cloudflareHostname(in: command, address: settings["hostname"]?.first ?? target.name) {
            isCloudflare = true
            let words = command.split(separator: " ").map(String.init)
            guard let access = CloudflareAccess(program: words[0]) else {
                hops[index].steps.append(Step(title: "cloudflared", outcome: .failed, detail: "\(words[0]) isn’t there. Install it with: brew install cloudflared"))
                return
            }
            hops[index].steps.append(Step(title: "cloudflared", outcome: .passed, detail: await access.version().map { "Version \($0)" } ?? "Installed"))
            await update(hops)
            let (step, signIn) = Self.accessStep(await access.status(of: hostname), hostname)
            hops[index].steps.append(step)
            hops[index].signIn = signIn
            // Going on would open a browser, or fail with a less clear message.
            if step.outcome == .failed { return }
            await update(hops)
        }

        let start = ContinuousClock.now
        do {
            let result = try await CommandRunner.run(ssh, arguments(target), timeout: .seconds(30), environment: environment)
            hops[index].steps += Self.steps(result, through: isCloudflare ? "cloudflared" : target.through ?? settings["proxyjump"]?.first)
            if !hops[index].isFailed { hops[index].duration = ContinuousClock.now - start }
        } catch CommandError.timedOut {
            hops[index].steps.append(Step(title: "SSH server", outcome: .failed, detail: "No answer within 30 seconds."))
        } catch {
            hops[index].steps.append(Step(title: "ssh", outcome: .failed, detail: error.localizedDescription))
        }
    }

    /// Asks nothing, accepts no new host key, and opens nothing besides the session.
    static let quietOptions = [
        "BatchMode=yes", "StrictHostKeyChecking=yes", "UpdateHostKeys=no", "ConnectTimeout=10", "ConnectionAttempts=1",
        "ClearAllForwardings=yes", "ForwardAgent=no", "ForwardX11=no", "PermitLocalCommand=no", "RemoteCommand=none", "RequestTTY=no",
        "ControlMaster=no", "ControlPath=none", "SessionType=default",
    ]

    /// A port is only understood in the URL form.
    static func destination(_ name: String) -> String { name.contains(":") && !name.hasPrefix("ssh://") ? "ssh://\(name)" : name }

    func arguments(_ target: Target) -> [String] {
        // The first value wins, so these come before anything the config says. `LogLevel` instead of `-v`,
        // which would also make the jump hosts' ssh talk.
        let options = ["LogLevel=DEBUG1"] + Self.quietOptions
        var arguments = (configPath.map { ["-F", $0] } ?? []) + options.flatMap { ["-o", $0] }
        if let through = target.through { arguments += ["-J", through] }
        return arguments + ["--", Self.destination(target.name), "true"]
    }

    static func accessStep(_ status: AccessStatus, _ hostname: String) -> (Step, signIn: String?) {
        let title = "Cloudflare sign-in"
        switch status {
        case .signedIn: return (Step(title: title, outcome: .passed, detail: "Signed in to \(hostname)"), nil)
        case .signInNeeded: return (Step(title: title, outcome: .failed, detail: "\(hostname) needs a sign-in in the browser."), hostname)
        case .notProtected: return (Step(title: title, outcome: .warning, detail: "\(hostname) has no Access application, so Cloudflare asks for no sign-in."), nil)
        case .missingProgram: return (Step(title: title, outcome: .failed, detail: "cloudflared isn’t installed."), nil)
        case .unreachable(let reason): return (Step(title: title, outcome: .failed, detail: reason), nil)
        case .unknown(let text): return (Step(title: title, outcome: .failed, detail: "Unknown: \(text)"), nil)
        }
    }

    /// What ssh's own messages say about how far it got.
    static func steps(_ result: CommandResult, through: String?) -> [Step] {
        let lines = result.errorOutput.split(whereSeparator: \.isNewline).map(String.init)
        func line(_ text: String) -> String? { lines.last { $0.localizedCaseInsensitiveContains(text) } }
        func quoted(_ line: String, _ mark: Character) -> String? {
            let parts = line.split(separator: mark, omittingEmptySubsequences: false)
            return parts.count > 1 ? String(parts[1]) : nil
        }
        /// The last lines that aren't ssh's running commentary.
        var complaint = Secrets.removed(from: lines.filter { !$0.hasPrefix("debug1:") && !$0.hasPrefix("OpenSSH_") && !$0.hasPrefix("Authenticated to") && !$0.hasPrefix("@")
            && !$0.hasPrefix("Transferred:") && !$0.hasPrefix("Bytes per second") && !$0.contains(" INF ") && !$0.trimmingCharacters(in: .whitespaces).isEmpty }.suffix(2).joined(separator: "\n"))

        if let through, through != "cloudflared", complaint.contains("UNKNOWN port") {
            if let reason = line("open failed: ") {
                // The host before it answered, tried, and got nowhere.
                complaint = "\(through) can’t reach it (\(reason.components(separatedBy: "failed: ").last ?? "no reason given")). The machine or its SSH server may be off, or the address or port is wrong."
            } else {
                complaint = "The connection through \(through) was cut before it got here, so this host may be fine. Test again in a minute."
            }
        } else if complaint.contains("kex_exchange_identification") {
            complaint = "It hung up before saying anything. Servers do this after many connections in a short time. Test again in a minute."
        }

        var steps: [Step] = []
        guard line("Remote protocol version") != nil else {
            return [Step(title: "SSH server", outcome: .failed, detail: complaint.isEmpty ? "It didn’t answer." : complaint)]
        }
        steps.append(Step(title: "SSH server", outcome: .passed, detail: through.map { "Reached through \($0)" } ?? "Reached directly"))

        if let known = line("is known and matches the") {
            steps.append(Step(title: "Host key", outcome: .passed, detail: "Matches “\(quoted(known, "'") ?? "")” in known_hosts"))
        } else if line("REMOTE HOST IDENTIFICATION HAS CHANGED") != nil || line("POSSIBLE DNS SPOOFING") != nil {
            steps.append(Step(title: "Host key", outcome: .failed, detail: "It is not the key in known_hosts. The server was reinstalled, or this is another server."))
            return steps
        } else if line("host key is known for") != nil || line("Host key verification failed") != nil {
            steps.append(Step(title: "Host key", outcome: .failed, detail: "Not in known_hosts yet. Connect once in the terminal and check the fingerprint."))
            return steps
        } else if line("Host certificate") == nil {
            steps.append(Step(title: "Host key", outcome: .failed, detail: complaint.isEmpty ? "ssh gave no result." : complaint))
            return steps
        }

        if let login = line("Authenticated to ") {
            steps.append(Step(title: "Login", outcome: .passed, detail: "Signed in with \(quoted(login, "\"") ?? "an unknown method")"))
        } else {
            steps.append(Step(title: "Login", outcome: .failed, detail: complaint.isEmpty ? "The server refused." : complaint))
        }
        return steps
    }
}

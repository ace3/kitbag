import Foundation
import SSHRuntime
import SSHVault

/// What a person is asked to allow.
public struct Approval: Sendable, Identifiable {
    public enum Kind: Sendable {
        case run(AgentRequest.Command)
        case read(SecretReference)
        case add(path: String, given: [String], random: [String])
        /// `keys`: the vault's keys it signs in with.
        case runOnHost(RemoteTarget, line: String, keys: [String])
    }

    public let id = UUID()
    public let client: String
    public let kind: Kind
}

public enum Decision: Sendable, Equatable {
    /// `remember`: also the same command again, for a while.
    case allowed(remember: Bool)
    case denied
    case unanswered
}

public enum VaultAccess: Sendable {
    case locked
    case open(secrets: [Secret], sharedFolders: [String])
}

/// What the service needs from the app.
public protocol AgentHost: Sendable {
    func vault() async -> VaultAccess
    /// Returns when the person has decided. When the task is cancelled, the question goes away.
    func ask(_ approval: Approval) async -> Decision
    /// Throws an `AgentError` if the vault can't take it.
    func add(path: String, value: JSONValue) async throws
    /// An agent found the vault locked.
    func wantsUnlock(client: String) async
    /// The shared ones that are in the config.
    func hosts() async throws -> [String]
    /// Where ssh would go now, and the vault's keys it needs. Throws an `AgentError` if the user has to look at something first.
    func target(of host: String) async throws -> (RemoteTarget, keys: [VaultItem])
    func log(_ entry: AgentLog.Entry) async
}

/// Answers agents. Every use of a value needs a person's approval; what can be seen without one is only names in shared folders.
public actor AgentService {
    public static let commandTimeout = Duration.seconds(600)
    static let rememberedFor = Duration.seconds(3600)
    static let deniedFor = Duration.seconds(300)
    /// Questions at a time, so that nobody is buried in windows.
    static let maximumWaiting = 5
    /// Characters of output that are passed on.
    static let shownOutput = 60_000

    public struct Answer: Sendable, Equatable {
        public let text: String
        public let isError: Bool
        public init(text: String, isError: Bool) { (self.text, self.isError) = (text, isError) }
    }

    private let host: any AgentHost
    private let home: String
    private let clock = ContinuousClock()
    /// What was approved, exactly.
    private enum Remembered: Hashable {
        case command(AgentRequest.Command)
        case onHost(String, line: String, digest: String, keys: [String])
    }
    private var remembered: [Remembered: ContinuousClock.Instant] = [:]
    private var denied: [String: ContinuousClock.Instant] = [:]
    private var waiting = 0

    public init(host: any AgentHost, home: String) {
        self.host = host
        self.home = home
    }

    /// When the vault locks or access is turned off.
    public func forget() {
        remembered = [:]
        denied = [:]
    }

    public func answer(client: String, tool: String, arguments: JSONValue) async -> Answer {
        let client = Shown.name(client)
        var entry = AgentLog.Entry(client: client, tool: Shown.name(tool), outcome: .refused)
        do {
            let request = try AgentRequest(tool: tool, arguments: arguments)
            entry.describe(request)
            let text = try await answer(request, client, &entry)
            await host.log(entry)
            return Answer(text: text, isError: false)
        } catch {
            let message = (error as? AgentError)?.message ?? "SSH Editor couldn’t do this: \(error.localizedDescription)"
            if [.refused, .approved, .remembered].contains(entry.outcome), entry.detail == nil { entry.detail = message }
            await host.log(entry)
            return Answer(text: message, isError: true)
        }
    }

    private func answer(_ request: AgentRequest, _ client: String, _ entry: inout AgentLog.Entry) async throws -> String {
        switch request {
        case .list:
            let shared = try await sharedSecrets(client, &entry)
            entry.outcome = .answered
            let list = shared.map { secret in
                JSONValue.object([.init("path", .string(secret.path)), .init("fields", .array(secret.value.fieldNames.map(JSONValue.string))), .init("can_be_read", .bool(secret.isReadableByAgents))])
            }
            return list.isEmpty ? "No secrets are shared with agents. The user can share a folder or a login in SSH Editor, on the Agents page." : JSONValue.object([.init("secrets", .array(list))]).pretty

        case .read(let reference):
            func find(_ entry: inout AgentLog.Entry) async throws -> String {
                let secret = try secret(at: reference.path, in: await sharedSecrets(client, &entry))
                guard secret.isReadableByAgents else { throw AgentError("Agents can’t read this secret. Use it with run_command instead, which puts it in an environment variable.") }
                return try value(reference, of: secret).plainText
            }
            _ = try await find(&entry)
            try await ask(.read(reference), client, key: "read \(reference)", &entry)
            // It may have been locked, changed or no longer be shared while the question was open.
            entry.outcome = .refused
            let text = try await find(&entry)
            entry.outcome = .approved
            return text

        case .add(let path, let given, let random):
            func check(_ entry: inout AgentLog.Entry) async throws {
                let access = try await openVault(client, &entry)
                guard Self.isShared(path, access.folders) else { throw AgentError("“\(path)” isn’t in a folder that is shared with agents.") }
                guard !access.secrets.contains(where: { $0.path == path }) else { throw AgentError("“\(path)” is already there. Agents can only add new secrets; the user can change it in SSH Editor.") }
            }
            try await check(&entry)
            try await ask(.add(path: path, given: given.fields!.map(\.name), random: random), client, key: "add \(path)", &entry)
            entry.outcome = .refused
            try await check(&entry)
            try await host.add(path: path, value: .object(given.fields! + random.map { .init($0, .string(Self.randomValue())) }))
            entry.outcome = .approved
            return "Added “\(path)”. Use it with run_command, for example as \(path)#\((given.fields!.map(\.name) + random)[0])."

        case .run(let command):
            func values(_ entry: inout AgentLog.Entry) async throws -> [(name: String, value: JSONValue)] {
                let shared = try await sharedSecrets(client, &entry)
                return try command.variables.map { ($0.name, try value($0.secret, of: secret(at: $0.secret.path, in: shared))) }
            }
            _ = try await values(&entry)
            let answer = try await askUnlessRemembered(.command(command), .run(command), client, key: "run \(command.folder)\n\(command.line)\n\(command.variables)", &entry)
            let current = try await values(&entry)
            keep(answer, .command(command), &entry)
            var environment = ShellRunner.baseEnvironment(home: home)
            for (name, value) in current { environment[name] = value.plainText }
            return try await run(["/bin/zsh", "-l", "-c", command.line], in: command.folder, environment, hiding: current.map(\.value), &entry)

        case .listHosts:
            _ = try await openVault(client, &entry)
            let hosts = try await host.hosts()
            entry.outcome = .answered
            return hosts.isEmpty ? "No servers are shared with agents. The user can share one in SSH Editor, on the Agents page." : JSONValue.object([.init("hosts", .array(hosts.map(JSONValue.string)))]).pretty

        case .runOnHost(let name, let line):
            func find(_ entry: inout AgentLog.Entry) async throws -> (RemoteTarget, keys: [VaultItem]) {
                _ = try await openVault(client, &entry)
                guard try await host.hosts().contains(name) else { throw AgentError("No server called “\(Shown.name(name))” is shared with agents. list_hosts shows those that are.") }
                return try await host.target(of: name)
            }
            let (target, keys) = try await find(&entry), names = keys.map(\.name)
            let request = Remembered.onHost(name, line: line, digest: target.digest, keys: names)
            let answer = try await askUnlessRemembered(request, .runOnHost(target, line: line, keys: names), client, key: "host \(name)\n\(line)", &entry)
            let (current, currentKeys) = try await find(&entry)
            // What the person saw has to be what happens.
            guard current == target, currentKeys.map(\.name) == names else { throw AgentError("How ssh reaches “\(name)” changed while the user was asked. Try again.") }
            keep(answer, request, &entry)
            return try await run(on: current, line, currentKeys, &entry)
        }
    }

    /// Returns what goes in the log, and whether to remember the approval.
    private func askUnlessRemembered(_ request: Remembered, _ kind: Approval.Kind, _ client: String, key: String, _ entry: inout AgentLog.Entry) async throws -> (outcome: AgentLog.Outcome, isToRemember: Bool) {
        if let until = remembered[request], until > clock.now { return (.remembered, false) }
        var isToRemember = false
        try await ask(kind, client, key: key, &entry) { isToRemember = true }
        entry.outcome = .refused
        return (.approved, isToRemember)
    }

    /// After looking everything up again: if the vault was locked while the question was open, that ended the approval.
    private func keep(_ answer: (outcome: AgentLog.Outcome, isToRemember: Bool), _ request: Remembered, _ entry: inout AgentLog.Entry) {
        if answer.isToRemember { remembered[request] = clock.now + Self.rememberedFor }
        entry.outcome = answer.outcome
    }

    private func run(on target: RemoteTarget, _ line: String, _ keys: [VaultItem], _ entry: inout AgentLog.Entry) async throws -> String {
        var environment = ShellRunner.baseEnvironment(home: home)
        // Nobody is there to answer a window that asks for a passphrase.
        environment["SSH_ASKPASS_REQUIRE"] = "never"
        let agent = keys.isEmpty ? nil : try await PrivateAgent(with: keys, lifetime: Self.commandTimeout + .seconds(60))
        let result: Result<String, Error>
        do { result = .success(try await run(target.arguments(running: line, agent: agent?.socket), in: home, environment, hiding: [], &entry)) } catch { result = .failure(error) }
        await agent?.stop()
        return try result.get()
    }

    private func run(_ arguments: [String], in folder: String, _ environment: [String: String], hiding values: [JSONValue], _ entry: inout AgentLog.Entry) async throws -> String {
        var started = entry
        started.detail = "Started"
        await host.log(started)
        let result = try await ShellRunner.run(arguments, in: folder, environment: environment, timeout: Self.commandTimeout)
        let end = switch result.end {
        case .exited(let code): "Exit code \(code)"
        case .signal(let number): "Ended by signal \(number)"
        case .timedOut: "Stopped after \(Self.commandTimeout.components.seconds / 60) minutes"
        case .cancelled: "Cancelled by the agent"
        }
        entry.detail = end
        // Hidden before anything is cut, so that no half of a value is left at the edge.
        let output = Redactor(values).hide(in: String(decoding: result.output, as: UTF8.self))
        return "\(end)\n\n\(Self.shortened(output, isCut: result.isCut))"
    }

    /// The beginning and, because errors come last, more of the end.
    static func shortened(_ text: String, isCut: Bool) -> String {
        if text.isEmpty { return "(no output)" }
        let end = isCut ? "\n[The output was longer than SSH Editor keeps. The rest is missing.]" : ""
        guard text.count > shownOutput else { return text + end }
        let first = text.prefix(shownOutput / 4), last = text.suffix(shownOutput - shownOutput / 4)
        return "\(first)\n[\(text.count - shownOutput) characters left out]\n\(last)\(end)"
    }

    // MARK: Asking

    private func ask(_ kind: Approval.Kind, _ client: String, key: String, _ entry: inout AgentLog.Entry, remember: () -> Void = {}) async throws {
        denied = denied.filter { $0.value > clock.now }
        guard denied[key] == nil else {
            entry.outcome = .denied
            throw AgentError("The user has just denied this. Don’t ask again; ask them what to do instead.")
        }
        guard waiting < Self.maximumWaiting else { throw AgentError("Too many requests are waiting for the user already.") }
        waiting += 1
        let decision = await host.ask(Approval(client: client, kind: kind))
        waiting -= 1
        switch decision {
        case .allowed(let isRemembered): if isRemembered { remember() }
        case .denied:
            entry.outcome = .denied
            denied[key] = clock.now + Self.deniedFor
            throw AgentError("The user denied this.")
        case .unanswered:
            entry.outcome = .unanswered
            throw AgentError("The user didn’t answer in time. Ask them before trying again.")
        }
    }

    // MARK: Looking up

    private func openVault(_ client: String, _ entry: inout AgentLog.Entry) async throws -> (secrets: [Secret], folders: [String]) {
        guard case .open(let secrets, let folders) = await host.vault() else {
            entry.outcome = .locked
            await host.wantsUnlock(client: client)
            throw AgentError("The vault is locked. Ask the user to unlock it in SSH Editor, then try again.")
        }
        return (secrets, folders)
    }

    private func sharedSecrets(_ client: String, _ entry: inout AgentLog.Entry) async throws -> [Secret] {
        let vault = try await openVault(client, &entry)
        return vault.secrets.filter { Self.isShared($0.path, vault.folders) }
    }

    /// The app passes on only those logins that are shared.
    public static func isShared(_ path: String, _ folders: [String]) -> Bool { path.hasPrefix(Login.agentPrefix) || folders.contains { path.hasPrefix($0 + "/") } }

    /// The same words whether it isn't there or isn't shared, so that asking reveals nothing.
    private func secret(at path: String, in shared: [Secret]) throws -> Secret {
        guard let secret = shared.first(where: { $0.path == path }) else { throw AgentError("No secret called “\(path)” is shared with agents. list_secrets shows those that are.") }
        return secret
    }

    private func value(_ reference: SecretReference, of secret: Secret) throws -> JSONValue {
        guard let value = reference.value(in: secret.value) else { throw AgentError("“\(secret.path)” has no field “\(reference.field ?? "")”.") }
        guard value != .null else { throw AgentError("“\(reference)” is empty.") }
        // An environment variable ends there, so the program would get only a part.
        guard !value.plainText.utf8.contains(0) else { throw AgentError("“\(reference)” has a character that can’t be passed on.") }
        return value
    }

    static func randomValue() -> String {
        let characters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
        var random = SystemRandomNumberGenerator()
        return String((0..<32).map { _ in characters.randomElement(using: &random)! })
    }
}

extension AgentLog.Entry {
    mutating func describe(_ request: AgentRequest) {
        switch request {
        case .list, .listHosts: break
        case .runOnHost(let name, let line): (host, command) = (Shown.name(name), line)
        case .run(let run): (command, folder, secrets) = (run.line, run.folder, run.variables.map { "\($0.name) ← \($0.secret)" })
        case .read(let reference): secrets = [reference.description]
        case .add(let path, _, _): secrets = [path]
        }
    }
}

import Foundation

/// Google Cloud's machines, through the `gcloud` that the user installed and signed in to. Such a machine becomes an
/// ordinary host: `gcloud compute ssh` itself only builds an ssh command, and these are its options.
public struct GoogleCloud: Sendable {
    public struct Machine: Sendable, Hashable, Identifiable {
        public let id: String, name: String, zone: String
        public let isRunning: Bool
        /// Without one, gcloud goes through Google's tunnel.
        public let address: String?
    }

    public struct Failure: Error, Equatable { public let message: String }

    public let program: String
    public init(program: String) { self.program = program }

    /// Written in full, because apps started from the Dock don't get Homebrew's `PATH`.
    public static func find(home: String) -> GoogleCloud? {
        ["/opt/homebrew/bin/gcloud", "/usr/local/bin/gcloud", "\(home)/google-cloud-sdk/bin/gcloud", "/opt/homebrew/share/google-cloud-sdk/bin/gcloud", "/usr/local/share/google-cloud-sdk/bin/gcloud"]
            .first(where: FileManager.default.isExecutableFile).map(GoogleCloud.init)
    }

    private func run(_ arguments: [String], timeout: Duration = .seconds(60)) async throws -> String {
        let result: CommandResult
        do { result = try await CommandRunner.run(program, arguments + ["--quiet"], timeout: timeout) } catch CommandError.timedOut { throw Failure(message: "gcloud didn’t answer in time.") }
        guard result.status == 0 else { throw Failure(message: Self.reason(result.errorOutput)) }
        return result.output
    }

    /// The part after “ERROR:”, which gcloud puts before pages of advice.
    static func reason(_ text: String) -> String {
        let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let start = lines.firstIndex { $0.hasPrefix("ERROR:") } ?? max(0, lines.count - 3)
        let text = lines[start...].prefix(4).joined(separator: "\n")
        return text.isEmpty ? "gcloud failed without saying why." : text
    }

    /// The project that gcloud uses now.
    public func currentProject() async -> String? {
        let text = try? await run(["config", "get-value", "project"]).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.flatMap { Self.isProject($0) ? $0 : nil }
    }

    public func machines(in project: String) async throws -> [Machine] {
        guard Self.isProject(project) else { throw Failure(message: "“\(project)” isn’t a project ID.") }
        // Only what is needed: a machine's metadata can have secrets in it.
        return try Self.machines(await run(["compute", "instances", "list", "--project=\(project)", "--format=json(name,id,zone.basename(),status,networkInterfaces[].accessConfigs[].natIP)"]))
    }

    static func machines(_ json: String) throws -> [Machine] {
        struct Item: Decodable {
            struct Interface: Decodable { struct Access: Decodable { let natIP: String? }; let accessConfigs: [Access]? }
            let id: String, name: String, zone: String, status: String, networkInterfaces: [Interface]?
        }
        guard let items = try? JSONDecoder().decode([Item].self, from: Data(json.utf8)) else { throw Failure(message: "gcloud’s list couldn’t be read.") }
        // These end up in a command, so nothing unusual gets through.
        return items.filter { isName($0.name) && isName($0.zone) && !$0.id.isEmpty && $0.id.allSatisfy { "0"..."9" ~= $0 } }.map { item in
            Machine(id: item.id, name: item.name, zone: item.zone, isRunning: item.status == "RUNNING", address: item.networkInterfaces?.first?.accessConfigs?.first?.natIP)
        }.sorted { $0.name < $1.name }
    }

    private static func isName(_ text: String) -> Bool { !text.isEmpty && !text.hasPrefix("-") && text.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "-") } }
    /// Old ones can have a domain in front, such as `example.com:web`.
    static func isProject(_ text: String) -> Bool { text.first?.isLetter == true && text.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber || "-.:".contains($0)) } }

    /// What puts the user's key on the machine and remembers the machine's key: signing in once with gcloud.
    public static func setUpArguments(_ machine: Machine, project: String) -> [String] {
        ["compute", "ssh", machine.name, "--project=\(project)", "--zone=\(machine.zone)", "--command=true"]
    }

    /// A new key can take a minute to arrive on the machine; gcloud waits for it.
    public func setUp(_ machine: Machine, project: String) async throws { _ = try await run(Self.setUpArguments(machine, project: project), timeout: .seconds(180)) }

    /// The options of a host for the machine.
    public func options(for machine: Machine, project: String) async throws -> [(String, String)] {
        let command = try await run(["compute", "ssh", machine.name, "--project=\(project)", "--zone=\(machine.zone)", "--dry-run"])
        return try Self.options(fromDryRun: command, machine, project: project, program: program)
    }

    /// gcloud decides on the user, which can come from OS Login, and on the way there.
    static func options(fromDryRun text: String, _ machine: Machine, project: String, program: String) throws -> [(String, String)] {
        guard isProject(project), let line = text.split(separator: "\n").last(where: { $0.contains("ssh") }) else { throw Failure(message: "gcloud didn’t say how it would connect.") }
        guard !line.contains("CertificateFile=") else { throw Failure(message: "This machine wants a new certificate for each sign-in, which only gcloud compute ssh can get.") }
        let parts = line.split(separator: " ").last?.split(separator: "@", maxSplits: 1).map(String.init) ?? []
        let isPlain = { (text: String) in !text.hasPrefix("-") && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-:".contains($0)) } }
        guard parts.count == 2, parts.allSatisfy(isPlain) else { throw Failure(message: "gcloud’s ssh command couldn’t be understood.") }
        let name = "compute.\(machine.id)", isTunnel = parts[1] == name
        var options = [
            ("HostName", parts[1]), ("User", parts[0]), ("IdentityFile", "~/.ssh/google_compute_engine"), ("IdentitiesOnly", "yes"),
            // An address can belong to another machine tomorrow, the number can't.
            ("HostKeyAlias", name), ("CheckHostIP", "no"), ("UserKnownHostsFile", "~/.ssh/google_compute_known_hosts"),
        ]
        if isTunnel { options.append(("ProxyCommand", "\(program.contains(" ") ? "\"\(program)\"" : program) compute start-iap-tunnel \(machine.name) %p --listen-on-stdin --project=\(project) --zone=\(machine.zone) --verbosity=warning")) }
        return options
    }
}

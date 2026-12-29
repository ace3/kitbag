import Foundation

/// The devices of the user's Tailscale network, through the `tailscale` that they installed and signed in to.
public struct Tailscale: Sendable {
    public struct Device: Sendable, Hashable, Identifiable {
        /// Such as `web-1`.
        public let name: String
        /// What the host's `HostName` becomes.
        public let address: String
        public let system: String
        /// Connected to Tailscale. That doesn't say whether ssh answers.
        public let isOnline: Bool
        public var id: String { address }
    }

    public struct Failure: Error, Equatable { public let message: String }

    public let program: String
    public init(program: String) { self.program = program }

    public static func find() -> Tailscale? {
        #if DEBUG
        // Tests of the app use one of their own.
        if let program = ProcessInfo.processInfo.environment["KITBAG_TAILSCALE"] { return Tailscale(program: program) }
        #endif
        return ["/Applications/Tailscale.app/Contents/MacOS/Tailscale", "/opt/homebrew/bin/tailscale", "/usr/local/bin/tailscale"].first(where: FileManager.default.isExecutableFile).map(Tailscale.init)
    }

    public func devices() async throws -> [Device] {
        let result: CommandResult
        // The app's own program is also the command, if it is told so.
        do { result = try await CommandRunner.run(program, ["status", "--json"], timeout: .seconds(15), environment: ["TAILSCALE_BE_CLI": "1"]) } catch CommandError.timedOut { throw Failure(message: "Tailscale didn’t answer in time. Is it running?") }
        guard result.status == 0 else { throw Failure(message: result.errorOutput.split(whereSeparator: \.isNewline).first.map(String.init) ?? "Tailscale isn’t running.") }
        return try Self.devices(result.output)
    }

    /// Tailscale may change the format, so only a few fields are read and none has to be there.
    static func devices(_ json: String) throws -> [Device] {
        struct Status: Decodable {
            struct Network: Decodable { let MagicDNSEnabled: Bool? }
            struct Peer: Decodable { let HostName: String?, DNSName: String?, OS: String?, TailscaleIPs: [String]?, Online: Bool?, Tags: [String]? }
            let BackendState: String?, CurrentTailnet: Network?, Peer: [String: Peer]?
        }
        guard let start = json.firstIndex(of: "{"), let status = try? JSONDecoder().decode(Status.self, from: Data(json[start...].utf8)) else { throw Failure(message: "Tailscale’s list couldn’t be read.") }
        if let state = status.BackendState, state != "Running" { throw Failure(message: state == "NeedsLogin" ? "You aren’t signed in to Tailscale." : "Tailscale is turned off.") }
        return (status.Peer ?? [:]).values.compactMap { peer -> Device? in
            let system = peer.OS ?? "", dns = peer.DNSName.map { $0.hasSuffix(".") ? String($0.dropLast()) : $0 } ?? ""
            // Phones, and the exits of a VPN company, take no ssh.
            guard !["iOS", "android", "tvOS"].contains(system), !dns.hasSuffix(".mullvad.ts.net"), peer.Tags?.contains("tag:mullvad-exit-node") != true else { return nil }
            // Its names only work with Tailscale's own DNS.
            guard let address = status.CurrentTailnet?.MagicDNSEnabled != false && !dns.isEmpty ? dns : peer.TailscaleIPs?.first, isPlain(address) else { return nil }
            let name = dns.split(separator: ".").first.map(String.init) ?? peer.HostName ?? address
            return isPlain(name) ? Device(name: name, address: address, system: system, isOnline: peer.Online ?? false) : nil
        }.sorted { ($0.isOnline ? 0 : 1, $0.name, $0.address) < ($1.isOnline ? 0 : 1, $1.name, $1.address) }
    }

    /// These go into the config.
    private static func isPlain(_ text: String) -> Bool { !text.isEmpty && !text.hasPrefix("-") && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || ".-_:".contains($0)) } }
}

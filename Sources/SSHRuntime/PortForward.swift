import Foundation
import SSHConfigKit

/// A port that leads through a server.
public struct PortForward: Hashable, Codable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        /// A port on this Mac that leads to an address the server can reach.
        case local
        /// A port on the server that leads to an address this Mac can reach.
        case remote
        /// A SOCKS proxy on this Mac.
        case dynamic
    }

    public let kind: Kind
    /// The address the port opens on; `nil` is the machine itself. `*` is every address it has.
    public let bind: String?
    public let port: Int
    /// Where it leads. A proxy has none.
    public let host: String?
    public let hostPort: Int?

    /// `nil` for a port or an address that can't be.
    public init?(_ kind: Kind, bind: String? = nil, port: Int, host: String? = nil, hostPort: Int? = nil) {
        func isAddress(_ text: String) -> Bool { !text.isEmpty && !text.hasPrefix("-") && !text.contains { $0.isWhitespace || "/[]%$\"'".contains($0) } }
        let ports = 1...65535
        guard ports.contains(port), bind.map(isAddress) ?? true, (host == nil) == (hostPort == nil), host.map(isAddress) ?? true, hostPort.map(ports.contains) ?? true,
              kind == .dynamic ? host == nil : kind == .remote || host != nil else { return nil }
        (self.kind, self.port, self.host, self.hostPort) = (kind, port, host, hostPort)
        self.bind = bind?.lowercased() == "localhost" ? nil : bind
    }

    /// From the words after `LocalForward`, `RemoteForward` or `DynamicForward`. `nil` for a form this app doesn't open, such as a socket file.
    public init?(_ kind: Kind, words: [String], opensToAll: Bool = false) {
        guard let first = words.first, words.count <= 2, let (bind, port) = Self.split(first) else { return nil }
        // `:8080` and `*:8080` are the same to ssh.
        let place = bind.map { $0.isEmpty ? "*" : $0 } ?? (opensToAll && kind != .remote ? "*" : nil)
        guard words.count == 2 else { self.init(kind, bind: place, port: port); return }
        guard let (host, hostPort) = Self.split(words[1]), let host else { return nil }
        self.init(kind, bind: place, port: port, host: host, hostPort: hostPort)
    }

    /// `db:5432`, `[::1]:80` or `80`.
    public static func split(_ text: String) -> (host: String?, port: Int)? {
        guard let colon = text.lastIndex(of: ":") else { return port(text).map { (nil, $0) } }
        guard let port = port(text[text.index(after: colon)...]) else { return nil }
        var host = String(text[..<colon])
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) } else if host.contains(":") { return nil }
        return (host, port)
    }

    private static func port(_ text: some StringProtocol) -> Int? { text.allSatisfy(\.isASCII) && !text.hasPrefix("+") ? Int(text) : nil }

    static func joined(_ host: String, _ port: Int) -> String { host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)" }

    static func isLoopback(_ address: String) -> Bool { address == "::1" || address.lowercased() == "localhost" || address.hasPrefix("127.") }

    /// Whether other computers may reach the port.
    public var isOpenToOthers: Bool { bind.map { !Self.isLoopback($0) } ?? false }

    /// Where programs find the port, on this Mac or on the server.
    public var entrance: String { Self.joined(bind.map { ["*", "0.0.0.0", "::", "127.0.0.1"].contains($0) ? "localhost" : $0 } ?? "localhost", port) }

    /// Where it leads; `nil` for a proxy.
    public var exit: String? { host.flatMap { host in hostPort.map { Self.joined(host, $0) } } }

    /// As in an SSH config. The machine itself is ssh's own default there.
    public var configLine: (keyword: String, value: String) {
        let keyword = switch kind { case .local: "LocalForward"; case .remote: "RemoteForward"; case .dynamic: "DynamicForward" }
        return (keyword, ([bind.map { Self.joined($0, port) } ?? "\(port)"] + (exit.map { [$0] } ?? [])).joined(separator: " "))
    }

    /// For the command line of ssh. The address is always named: with `localhost`, ssh is content with one of
    /// its two addresses, and another program may have the other.
    var arguments: [String] {
        let option = switch kind { case .local: "-L"; case .remote: "-R"; case .dynamic: "-D" }
        return [option, Self.joined(bind ?? "127.0.0.1", port) + (exit.map { ":\($0)" } ?? "")]
    }

    public func with(port: Int) -> PortForward? { PortForward(kind, bind: bind, port: port, host: host, hostPort: hostPort) }

    /// The forwards in a host's own section, so not those that a section such as `Host *` gives to every host.
    public static func own(of host: HostEntry, in config: ConfigSet) -> [PortForward] {
        let values = config.resolve(host.alias), opensToAll = values["gatewayports"]?.value.lowercased() == "yes"
        var seen: Set<PortForward> = []
        return [(Kind.local, "localforward"), (.remote, "remoteforward"), (.dynamic, "dynamicforward")].flatMap { kind, key in
            (values.values[key] ?? []).filter { $0.file == host.file && $0.headerLine == host.headerLine }
                .compactMap { PortForward(kind, words: $0.arguments, opensToAll: opensToAll) }
        }.filter { seen.insert($0).inserted }
    }
}

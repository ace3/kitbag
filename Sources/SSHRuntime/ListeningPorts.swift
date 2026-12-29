import Foundation

/// A port on which a program waits for connections.
public struct ListeningPort: Hashable, Identifiable, Sendable {
    public let port: Int
    /// `*` is every address of the machine.
    public var addresses: [String]
    /// `nil` when it belongs to another user, whose programs only an administrator sees.
    public let program: String?
    public let processID: Int32?

    public var id: String { "\(port) \(processID ?? 0)" }
    /// Other computers can't reach it.
    public var isPrivate: Bool { addresses.allSatisfy(PortForward.isLoopback) }

    /// What usually has this port. Only a hint.
    public var usualUse: String? {
        [22: "SSH", 25: "mail", 53: "DNS", 80: "a website", 443: "a website", 631: "printing", 2375: "Docker", 3000: "a web app", 3306: "MySQL", 5000: "a web app", 5432: "PostgreSQL", 5672: "RabbitMQ",
         6379: "Redis", 8080: "a web app", 9000: "a web app", 9090: "Prometheus", 9200: "Elasticsearch", 11211: "Memcached", 15672: "RabbitMQ", 27017: "MongoDB"][port]
    }

    /// The address to lead to from the machine itself.
    public var target: String {
        if addresses.contains(where: { ["*", "127.0.0.1", "::1"].contains($0) }) { return "localhost" }
        return addresses.first ?? "localhost"
    }
}

/// Lists the open ports of this Mac or a server. It only looks.
public enum ListeningPorts {
    /// Works in any `sh` and has no single quote, so it can be put in one. Each part starts with a line that says what it is.
    static let script = """
    PATH="$PATH:/usr/sbin:/sbin"; if [ "$(uname -s)" = Linux ]; then \
    if command -v ss >/dev/null 2>&1; then echo "#ss"; ss -tlnp 2>/dev/null; \
    else echo "#proc"; cat /proc/net/tcp /proc/net/tcp6 2>/dev/null; fi; \
    else echo "#netstat"; netstat -anvp tcp 2>/dev/null || netstat -an -p tcp 2>/dev/null; \
    echo "#lsof"; lsof -nP -iTCP -sTCP:LISTEN -FpcLn 2>/dev/null; echo "#ps"; ps -axww -o pid=,comm= 2>/dev/null; fi; echo "#end"
    """

    public static func onThisMac() async throws -> [ListeningPort] {
        parse(try await CommandRunner.run("/bin/sh", ["-c", script]).output) ?? []
    }

    /// With `agent`, the socket of an ssh-agent to ask instead of the user's own.
    public static func on(_ target: RemoteTarget, agent: String? = nil) async throws -> [ListeningPort] {
        let words = target.arguments(running: "/bin/sh -c '\(script)'", agent: agent), result: CommandResult
        do { result = try await CommandRunner.run(words[0], Array(words.dropFirst()), timeout: .seconds(60)) } catch CommandError.timedOut { throw ForwardFailure(message: "The server didn’t answer in time.", isTemporary: true) }
        guard let ports = parse(result.output) else { throw result.status == 255 ? ForwardFailure(result.errorOutput) : ForwardFailure(message: "The server can’t list its ports.", isTemporary: false) }
        return ports
    }

    /// `nil` if the list isn't complete.
    static func parse(_ text: String) -> [ListeningPort]? {
        var part = "", found: [(address: String, port: Int, pid: Int32?, program: String?)] = [], names: [Int32: String] = [:], isOver = false
        // Of the lsof part, and of the header of netstat.
        var pid: Int32?, command: String?, pidColumn: Int?
        for line in text.split(whereSeparator: \.isNewline).map(String.init) {
            if ["#ss", "#proc", "#netstat", "#lsof", "#ps", "#end"].contains(line) {
                part = line
                isOver = line == "#end"
                continue
            }
            let words = line.split(separator: " ").map(String.init)
            switch part {
            case "#ss":
                guard words.count >= 5, words[0] == "LISTEN", let place = split(words[3], at: ":") else { continue }
                let user = words.dropFirst(5).joined(separator: " ").wholeMatch(of: /users:\(\("(.*?)",pid=(\d+).*/)
                found.append((place.0, place.1, user.flatMap { Int32($0.2) }, user.map { String($0.1) }))
            case "#proc":
                guard words.count > 3, words[3] == "0A", let place = hexadecimal(words[1]) else { continue }
                found.append((place.0, place.1, nil, nil))
            case "#netstat":
                // “Local Address” and “Foreign Address” are one column each below.
                if words.first == "Proto" { pidColumn = words.firstIndex(of: "pid").map { $0 - 2 } }
                guard words.count >= 6, words[0].hasPrefix("tcp"), words[5] == "LISTEN", let place = split(words[3], at: ".") else { continue }
                found.append((place.0, place.1, pidColumn.flatMap { words.indices.contains($0) ? Int32(words[$0]) : nil }, nil))
            case "#lsof":
                switch line.first {
                case "p": (pid, command) = (Int32(line.dropFirst()), nil)
                case "c": command = String(line.dropFirst())
                case "n": if let place = split(String(line.dropFirst()), at: ":") { found.append((place.0, place.1, pid, command)) }
                default: continue
                }
            case "#ps":
                guard let id = Int32(words.first ?? "") else { continue }
                names[id] = program(line.trimmingCharacters(in: .whitespaces).dropFirst(words[0].count).trimmingCharacters(in: .whitespaces))
            default: continue
            }
        }
        guard isOver else { return nil }
        var ports: [ListeningPort] = []
        // Those with a known process first, so that the same port without one adds nothing.
        for item in found.filter({ $0.pid != nil }) + found.filter({ $0.pid == nil }) {
            if let index = ports.firstIndex(where: { $0.port == item.port && ($0.processID == item.pid || (item.pid == nil && $0.addresses.contains(item.address))) }) {
                if !ports[index].addresses.contains(item.address) { ports[index].addresses.append(item.address) }
            } else {
                ports.append(ListeningPort(port: item.port, addresses: [item.address], program: item.pid.flatMap { names[$0] } ?? item.program, processID: item.pid))
            }
        }
        return ports.map { port in
            var port = port
            port.addresses.sort()
            return port
        }.sorted { ($0.port, $0.processID ?? 0) < ($1.port, $1.processID ?? 0) }
    }

    /// `/Applications/Some App.app/Contents/…` is Some App. Some programs change it, such as to `sshd: /usr/sbin/sshd …`.
    private static func program(_ path: String) -> String {
        if !path.hasPrefix("/"), let title = path.split(separator: ":").first { return String(title) }
        let parts = path.split(separator: "/").map(String.init)
        return parts.first { $0.hasSuffix(".app") }.map { String($0.dropLast(4)) } ?? parts.last ?? path
    }

    private static func split(_ text: String, at mark: Character) -> (String, Int)? {
        guard let index = text.lastIndex(of: mark), let port = Int(text[text.index(after: index)...]) else { return nil }
        // Without brackets, and without the interface in `127.0.0.53%lo`.
        let address = text[..<index].trimmingCharacters(in: CharacterSet(charactersIn: "[]")).split(separator: "%").first.map(String.init) ?? ""
        return (isAll(address) ? "*" : address, port)
    }

    private static func isAll(_ address: String) -> Bool { ["", "*", "0.0.0.0", "::"].contains(address) }

    /// `0100007F:1538` is 127.0.0.1, port 5432. Each group of eight digits is a number of the machine, so its bytes are turned around.
    private static func hexadecimal(_ text: String) -> (String, Int)? {
        let parts = text.split(separator: ":").map(String.init)
        guard parts.count == 2, let port = Int(parts[1], radix: 16), [8, 32].contains(parts[0].count) else { return nil }
        let digits = Array(parts[0])
        var bytes: [UInt8] = []
        for start in stride(from: 0, to: digits.count, by: 8) {
            for pair in stride(from: start + 6, through: start, by: -2) {
                guard let byte = UInt8(String(digits[pair...pair + 1]), radix: 16) else { return nil }
                bytes.append(byte)
            }
        }
        // An IPv4 address in the form of an IPv6 one.
        if bytes.count == 16, bytes[..<10].allSatisfy({ $0 == 0 }), bytes[10] == 255, bytes[11] == 255 { bytes = Array(bytes[12...]) }
        var name = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        guard inet_ntop(bytes.count == 4 ? AF_INET : AF_INET6, bytes, &name, socklen_t(name.count)) != nil else { return nil }
        let address = String(decoding: name.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
        return (isAll(address) ? "*" : address, port)
    }
}

extension [ListeningPort] {
    /// What keeps a forward's port on this Mac from opening. ssh itself would open it next to a program that waits on
    /// other addresses, and `localhost` could then lead to either of them.
    public func blocking(_ forward: PortForward) -> ListeningPort? {
        guard forward.kind != .remote else { return nil }
        return first { other in
            guard other.port == forward.port else { return false }
            let own = forward.bind ?? "127.0.0.1"
            if ["*", "0.0.0.0", "::"].contains(own) || other.addresses.contains("*") || other.addresses.contains(own) { return true }
            return PortForward.isLoopback(own) && other.addresses.contains(where: PortForward.isLoopback)
        }
    }

    /// The same port on this Mac if it is free, or one after it. Below 1024 macOS wants an administrator.
    public func freePort(like port: Int, except used: Set<Int> = []) -> Int {
        let taken = used.union(map(\.port)), start = port < 1024 ? port + 8000 : port
        return [start...65535, 1024...start].joined().first { !taken.contains($0) } ?? start
    }
}

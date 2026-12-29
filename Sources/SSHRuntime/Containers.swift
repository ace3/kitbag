import Foundation

/// A Docker or Podman container on a server.
public struct Container: Sendable, Equatable, Identifiable {
    public enum Phase: String, Sendable { case running, paused, restarting, exited, created, other }

    public let id: String
    public let name: String
    public let image: String
    public let phase: Phase
    /// In Docker's own words, such as “Up 3 days (healthy)”.
    public let status: String
    /// Such as `0.0.0.0:8080->80/tcp`.
    public let ports: String
    /// The Compose project it belongs to.
    public let project: String?

    public var isUp: Bool { [.running, .paused, .restarting].contains(phase) }
    public var isUnhealthy: Bool { phase == .restarting || status.contains("(unhealthy)") }
}

/// The containers of a server, through the `docker` or `podman` there. Nothing has to be installed on this Mac.
public struct ContainerList: Sendable, Equatable {
    public enum Tool: String, Sendable { case docker, podman }
    public enum Change: String, Sendable, CaseIterable { case start, stop, restart }

    public let tool: Tool
    public let containers: [Container]

    /// ssh runs commands with a short PATH.
    private static let path = #"PATH="$PATH:/usr/local/bin:/snap/bin:/opt/homebrew/bin""#
    static let script = path + #"""

    if command -v docker >/dev/null 2>&1; then echo "#docker"; docker ps -a --format "{{json .}}" 2>&1; echo "#status $?"
    elif command -v podman >/dev/null 2>&1; then echo "#podman"; podman ps -a --format json 2>&1; echo "#status $?"
    else echo "#none"; echo "#status 0"; fi
    """#

    /// `nil` if the server has neither.
    public static func on(_ connection: ServerConnection) async throws -> ContainerList? {
        let result = try await connection.run("/bin/sh -s", input: Data((script + "\n").utf8))
        return try parse(result.output, orFail: ServerFailure(result.errorOutput))
    }

    static func parse(_ text: String, orFail failure: ServerFailure) throws -> ContainerList? {
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
        guard let start = lines.firstIndex(where: { ["#docker", "#podman", "#none"].contains($0) }), let end = lines.lastIndex(where: { $0.hasPrefix("#status ") }), start < end else { throw failure }
        guard let tool = Tool(rawValue: String(lines[start].dropFirst())) else { return nil }
        let body = lines[(start + 1)..<end]
        guard lines[end] == "#status 0" else { throw ServerFailure(message: reason(body.joined(separator: "\n"), tool), isTemporary: false) }
        // Docker writes one object on each line and Podman one list, with other names for some fields.
        let whole = body.drop { !$0.hasPrefix("[") && !$0.hasPrefix("{") }.joined(separator: "\n"), objects: [[String: Any]]
        if whole.hasPrefix("[") { objects = (try? JSONSerialization.jsonObject(with: Data(whole.utf8))) as? [[String: Any]] ?? [] } else { objects = body.compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] } }
        return ContainerList(tool: tool, containers: objects.compactMap(container).sorted { ($0.project ?? "~", $0.name) < ($1.project ?? "~", $1.name) })
    }

    private static func container(_ object: [String: Any]) -> Container? {
        // The id ends up in a command, so nothing unusual gets through.
        guard let id = (object["ID"] ?? object["Id"]) as? String, isID(id) else { return nil }
        let names = object["Names"] as? [String] ?? (object["Names"] as? String)?.split(separator: ",").map(String.init) ?? [], status = object["Status"] as? String ?? ""
        let labels = object["Labels"] as? [String: String] ?? Dictionary((object["Labels"] as? String ?? "").split(separator: ",").compactMap { part in
            let pair = part.split(separator: "=", maxSplits: 1).map(String.init)
            return pair.count == 2 ? (pair[0], pair[1]) : nil
        }) { first, _ in first }
        let ports = object["Ports"] as? String ?? (object["Ports"] as? [[String: Any]] ?? []).compactMap { port in
            guard let inside = port["container_port"] as? Int else { return nil }
            let outside = port["host_port"] as? Int ?? 0, address = port["host_ip"] as? String ?? ""
            return (outside > 0 ? "\(address.isEmpty ? "0.0.0.0" : address):\(outside)->" : "") + "\(inside)/\(port["protocol"] as? String ?? "tcp")"
        }.joined(separator: ", ")
        // Docker before 20.10 has no state.
        let state = (object["State"] as? String)?.lowercased() ?? (status.contains("(Paused)") ? "paused" : status.hasPrefix("Up") ? "running" : status.hasPrefix("Restarting") ? "restarting" : status.hasPrefix("Created") ? "created" : "exited")
        // Without links, which are names like `other/alias`.
        let name = names.first { !$0.dropFirst().contains("/") } ?? names.first ?? String(id.prefix(12))
        return Container(id: id, name: name.hasPrefix("/") ? String(name.dropFirst()) : name, image: object["Image"] as? String ?? "", phase: state == "stopped" ? .exited : .init(rawValue: state) ?? .other, status: status, ports: ports,
                         project: labels["com.docker.compose.project"] ?? labels["io.podman.compose.project"])
    }

    static func isID(_ text: String) -> Bool { text.wholeMatch(of: /[0-9a-f]{12,64}/) != nil }

    private static func reason(_ text: String, _ tool: Tool) -> String {
        if text.localizedCaseInsensitiveContains("permission denied") { return "The user you sign in as may not use \(tool.rawValue) on this server." }
        if text.contains("Cannot connect to the Docker daemon") || text.contains("Is the docker daemon running") { return "Docker is installed on this server, but it isn’t running." }
        let line = Secrets.removed(from: text).split(whereSeparator: \.isNewline).last.map(String.init)
        return line.map { String($0.prefix(300)) } ?? "\(tool.rawValue) failed without saying why."
    }

    // MARK: Changing and looking inside

    /// `nil` for something that isn't a container's id.
    private func command(_ words: String, _ container: Container, _ rest: String = "") -> String? {
        Self.isID(container.id) ? "/bin/sh -c '\(Self.path); exec \(tool.rawValue) \(words) \(container.id)\(rest)'" : nil
    }

    public func change(_ container: Container, _ change: Change, on connection: ServerConnection) async throws {
        guard let command = command(change.rawValue, container) else { return }
        // A program gets ten seconds to end before Docker kills it.
        let result = try await connection.run(command + " 2>&1", timeout: .seconds(90))
        guard result.status == 0 else { throw result.status == 255 ? ServerFailure(result.errorOutput) : ServerFailure(message: Self.reason(result.output, tool), isTemporary: false) }
    }

    /// For a terminal: what the container writes, from the last 200 lines on.
    public func logCommand(of container: Container) -> String? { command("logs -f --tail 200", container) }

    /// For a terminal: a shell in the container. Not every image has one.
    public func shellCommand(in container: Container) -> String? { command("exec -it", container, #" sh -c "if command -v bash >/dev/null 2>&1; then exec bash; else exec sh; fi""#) }
}

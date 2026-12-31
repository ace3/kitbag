import Foundation

/// A program on the server that keeps a session going when the connection drops.
public struct SessionKeeper: Equatable, Sendable {
    public enum Program: String, CaseIterable, Identifiable, Sendable {
        case tmux, screen
        public var id: Self { self }
    }

    public let program: Program
    public let name: String

    /// `nil` if the name has characters a shell, tmux or screen could take for something else.
    public init?(_ program: Program, name: String) {
        guard !name.isEmpty, name.utf8.count <= 64, !name.hasPrefix("-"), name.utf8.allSatisfy({ c in
            (0x30...0x39).contains(c) || (0x41...0x5A).contains(c) || (0x61...0x7A).contains(c) || c == 0x2D || c == 0x5F
        }) else { return nil }
        (self.program, self.name) = (program, name)
    }

    /// Such as `tmux:main`, for the app's settings.
    public init?(_ text: String) {
        let parts = text.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2, let program = Program(rawValue: parts[0]) else { return nil }
        self.init(program, name: parts[1])
    }

    public var text: String { "\(program.rawValue):\(name)" }

    /// Joins the session, or starts it. Goes through a login shell, because tmux is often in a folder only that knows,
    /// and through `sh`, because the login shell can be fish.
    var command: String {
        let join = switch program {
        case .tmux: "tmux new-session -A -s \(name)"
        case .screen: "screen -xRR \(name)"
        }
        return "exec $SHELL -l -c 'exec /bin/sh -c \"command -v \(program) >/dev/null 2>&1 && exec \(join); echo \(program) is not installed on this server.; exec \\$SHELL -l\"'"
    }
}

/// What the app's own terminal runs.
public enum TerminalCommand {
    /// `command` runs there instead of a shell. `agent` is the socket of a private ssh-agent, for keys that ask before each use. Nothing else may borrow such a
    /// key then: not the server through agent forwarding, and no other program through a shared connection.
    /// With `endsWhenSilent`, ssh asks the server now and then whether it is still there, and ends when it gets no answer for about 45 seconds.
    /// It would wait forever otherwise. These take the place of what the config says, so that is only for a host whose config says nothing.
    public static func arguments(for alias: String, configPath: String?, keeper: SessionKeeper?, command: String? = nil, agent: String?, endsWhenSilent: Bool = false) -> [String] {
        let command = command ?? keeper?.command
        var options: [String] = endsWhenSilent ? ["ServerAliveInterval=15", "ServerAliveCountMax=3"] : []
        if agent != nil { options += ["ForwardAgent=no", "ControlMaster=no", "ControlPath=none"] }
        // ssh refuses a command of its own next to one from the config.
        if command != nil { options += ["RemoteCommand=none", "RequestTTY=force"] }
        return LoginShell.arguments(["/usr/bin/ssh"] + (configPath.map { ["-F", $0] } ?? []) + options.flatMap { ["-o", $0] } + ["--", alias] + (command.map { [$0] } ?? []), agent: agent)
    }
}

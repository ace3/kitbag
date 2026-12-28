import SSHRuntime

extension RemoteTarget {
    /// Connects to the server's SFTP. It opens nothing else, changes no known host, and asks nothing.
    /// With `agent`, the socket of an ssh-agent to ask instead of the user's own.
    public func sftpArguments(agent: String? = nil) -> [String] {
        // Notices a dead connection within a minute.
        CleanOutput.arguments(sshArguments(["ServerAliveInterval=15", "ServerAliveCountMax=3", "SessionType=subsystem"], command: "sftp", agent: agent))
    }
}

/// Keeps what the shell's startup files print out of a program's output, where it would break SFTP.
enum CleanOutput {
    /// `arguments` starts a login shell as `LoginShell` does. The real output waits as file 3 until the program itself runs.
    static func arguments(_ arguments: [String]) -> [String] {
        var arguments = arguments
        if let index = arguments.firstIndex(of: LoginShell.script) { arguments[index] += " >&3 3>&-" }
        return ["/bin/sh", "-c", "exec 3>&1 1>&2; exec \"$@\"", "sh"] + arguments
    }
}

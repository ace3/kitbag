import Foundation
import Testing
@testable import SSHRuntime

@Suite struct TerminalCommands {
    @Test func plainConnection() {
        let arguments = TerminalCommand.arguments(for: "web1", configPath: nil, keeper: nil, agent: nil)
        #expect(arguments == ["/bin/zsh", "-l", "-c", "exec \"$0\" \"$@\"", "/usr/bin/env", "/usr/bin/ssh", "--", "web1"])
    }

    @Test func aConnectionThatEndsWhenTheServerIsSilent() {
        let arguments = TerminalCommand.arguments(for: "web1", configPath: nil, keeper: nil, agent: nil, endsWhenSilent: true)
        #expect(arguments.suffix(7) == ["/usr/bin/ssh", "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=3", "--", "web1"])
    }

    @Test func aKeyThatAsksFirstIsNotPassedOn() {
        let arguments = TerminalCommand.arguments(for: "web1", configPath: "/c", keeper: nil, agent: "/a/agent")
        #expect(arguments.contains("SSH_AUTH_SOCK=/a/agent"))
        for option in ["ForwardAgent=no", "ControlMaster=no", "ControlPath=none"] { #expect(arguments.contains(option)) }
        #expect(arguments.suffix(2) == ["--", "web1"])
    }

    @Test(arguments: ["", "-x", "a b", "a;b", "a:b", "a.b", "$x", "é", String(repeating: "a", count: 65)])
    func sessionNamesThatMeanSomethingElse(_ name: String) { #expect(SessionKeeper(.tmux, name: name) == nil) }

    @Test func keepersAreStoredAsText() {
        #expect(SessionKeeper("tmux:main") == SessionKeeper(.tmux, name: "main"))
        #expect(SessionKeeper(.screen, name: "a_b-1")?.text == "screen:a_b-1")
        #expect(SessionKeeper("zellij:main") == nil && SessionKeeper("tmux") == nil)
    }

    /// Runs what the server would, with a program of that name that only the login shell can find.
    @Test(arguments: SessionKeeper.Program.allCases, ["/bin/sh", "/bin/zsh", "/bin/bash"])
    func theServersShellFindsTheProgram(_ program: SessionKeeper.Program, _ shell: String) async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "kitbag-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: home.appending(path: "bin"), withIntermediateDirectories: true)
        let command = try #require(SessionKeeper(program, name: "main")).command
        func run() async throws -> String {
            try await CommandRunner.run(shell, ["-c", command], timeout: .seconds(20), environment: ["HOME": home.path, "ZDOTDIR": home.path, "SHELL": shell, "PATH": "/usr/bin:/bin"]).output
        }
        for name in [".profile", ".zprofile", ".bash_profile"] { try Data("PATH=/bin:\(home.path)/bin\n".utf8).write(to: home.appending(path: name)) }
        #expect(try await run() == "\(program) is not installed on this server.\n")

        let fake = home.appending(path: "bin/\(program)")
        try Data("#!/bin/sh\necho \"$@\"\n".utf8).write(to: fake)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        #expect(try await run() == (program == .tmux ? "new-session -A -s main\n" : "-xRR main\n"))
    }
}

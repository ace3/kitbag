import Foundation
import SSHConfigKit
import Testing
@testable import SSHRuntime

/// A throwaway home folder.
final class Home {
    let url = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: "ssheditor-home-\(UUID().uuidString)")

    init(_ config: String) throws {
        try FileManager.default.createDirectory(at: url.appending(path: ".ssh"), withIntermediateDirectories: true)
        try write(config, ".ssh/config")
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    func write(_ text: String, _ path: String, mode: Int = 0o600) throws {
        let file = url.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: file.path)
    }

    func doctor() throws -> Doctor {
        Doctor(HostInventory(try ConfigSet(rootPath: url.appending(path: ".ssh/config").path, home: url.path)))
    }
    func findings() throws -> [Finding] { try doctor().localFindings() }
}

@Suite struct DoctorChecks {
    @Test func aHealthySetupHasNoFindings() throws {
        let home = try Home("Include ~/.ssh/work.d/*.conf\nHost box\n  IdentityFile ~/.ssh/id\n  ProxyJump gate\nHost gate\n  HostName 192.0.2.1\n")
        try home.write("key", ".ssh/id")
        try home.write("Host vm\n  ProxyJump box\n", ".ssh/work.d/vm.conf")
        try home.write("alias ll='ls -l'\nalias ssh='ssh -v'\n# alias ssh=\"ssh -o StrictHostKeyChecking=no\"\n", ".zshrc")
        #expect(try home.findings().isEmpty)
    }

    /// The two faults that cut off the workspace VMs.
    @Test func filesNothingIncludes() throws {
        let home = try Home("Host box\n")
        try home.write("Host vm\n", ".ssh/work.d/vm.conf")
        let finding = try #require(try home.findings().first)
        #expect(finding.severity == .problem)
        #expect(finding.advice.contains("Include ~/.ssh/work.d/*.conf"))
    }

    @Test func aMissingJumpHost() throws {
        let findings = try Home("Host a b\n  ProxyJump gone\nHost c\n  ProxyJump gone,outside.example.com\nHost d\n  ProxyJump wild1\nHost wild*\n  User x\n").findings()
        #expect(findings.map(\.id) == ["jump-gone"])
        #expect(findings[0].hosts == ["a", "c"])
    }

    @Test func includesInTheWrongPlace() throws {
        let home = try Home("Host box\n  Port 1\nInclude ~/.ssh/work.d/*.conf\n")
        #expect(try home.findings().map(\.severity) == [.problem, .note])
    }

    @Test func keys() throws {
        let home = try Home("Host a\n  IdentityFile ~/Downloads/a.pem\nHost b\n  IdentityFile ~/Downloads/a.pem\n  IdentityFile ~/.ssh/open\nHost c\n  IdentityFile ~/.ssh/gone\n  IdentityFile ~/.ssh/%h\n")
        try home.write("key", ".ssh/open", mode: 0o644)
        let findings = try home.findings()
        #expect(findings.map(\.severity) == [.problem, .problem, .warning])
        #expect(findings.first { $0.id == "keys-in-downloads" }?.hosts == ["a", "b"])
        #expect(findings.first { $0.id.hasPrefix("key-open") }?.advice == "Run: chmod 600 ~/.ssh/open")
        #expect(findings.first { $0.id.hasPrefix("key-missing") }?.hosts == ["c"])
    }

    @Test func optionsThatNeverApply() throws {
        let findings = try Home("Host *\n  User first\nHost a\n  User second\n  Port 1\n  Port 1\nHost a\n  Port 2\n").findings()
        #expect(Set(findings.map(\.id.localizedLowercase).map { $0.hasPrefix("ignored") ? "ignored" : $0 }) == ["ignored", "repeated-a"])
        #expect(findings.first { $0.title == "User for a is ignored" }?.line == 3)
    }

    @Test func hostKeyCheckingTurnedOff() throws {
        let home = try Home("Host a\n  StrictHostKeyChecking no\nHost b\n  StrictHostKeyChecking accept-new\n")
        try home.write("export A=1\nalias ssh=\"ssh -o StrictHostKeyChecking=no \"\n", ".zshrc")
        let findings = try home.findings()
        #expect(findings.count == 2)
        #expect(findings.first { $0.id == "host-key-checking" }?.hosts == ["a"])
        #expect(findings.first { $0.id.hasPrefix("alias") }?.line == 1)
    }

    @Test func aMissingProxyProgram() throws {
        #expect(try Home("Host a\n  ProxyCommand /nowhere/cloudflared access ssh --hostname %h\nHost b\n  ProxyCommand /usr/bin/nc %h %p\n").findings().map(\.id) == ["program-/nowhere/cloudflared"])
    }

    /// A stand-in for cloudflared: what each hostname answers, and a token that must never come through.
    @Test func cloudflareHostsWithoutALogin() async throws {
        let home = try Home("")
        let program = home.url.appending(path: "cloudflared").path
        try home.write("#!/bin/sh\necho SECRET-TOKEN\ncase \"$3\" in *open*) echo 'failed to find Access application at that URL' >&2; exit 1;; *down*) echo 'no such host' >&2; exit 1;; esac\n", "cloudflared", mode: 0o755)
        try home.write("Host a\n  HostName open.example.com\n  ProxyCommand \(program) access ssh --hostname %h\nHost b\n  HostName ok.example.com\n  ProxyCommand \(program) access ssh --hostname %h\nHost c\n  HostName down.example.com\n  ProxyCommand \(program) access ssh --hostname %h\n", ".ssh/config")
        let findings = try await home.doctor().cloudflareFindings()
        #expect(findings.map(\.id) == ["cloudflare-open-open.example.com"])
        #expect(findings[0].hosts == ["a"])
        #expect(try await CommandRunner.run(program, ["access", "token", "ok"], keepsOutput: false).output.isEmpty)
    }
}

@Suite struct Connecting {
    @Test func theCommand() throws {
        #expect(try Connector.command(for: "web-1.example.com") == "/usr/bin/ssh web-1.example.com")
    }

    @Test(arguments: ["", "-oProxyCommand=x", "a;ls", "a b", "$(id)", "a`id`", "a\nb", "a'b", "a|b", "~root", "*"])
    func namesAShellCouldActOn(_ name: String) {
        #expect(throws: ConnectError.unsafeName(name)) { try Connector.command(for: name) }
    }

    /// Checks the scripts against each app's own commands, without opening the apps.
    @Test(arguments: [TerminalApp.iTerm, .terminal])
    func scriptsCompile(_ app: TerminalApp) async throws {
        let output = FileManager.default.temporaryDirectory.appending(path: "ssheditor-\(UUID().uuidString).scpt")
        defer { try? FileManager.default.removeItem(at: output) }
        let result = try await CommandRunner.run("/usr/bin/osacompile", ["-e", try #require(app.script), "-o", output.path], timeout: .seconds(20))
        #expect(result.status == 0, "\(result.errorOutput)")
    }
}

@Suite struct Watching {
    @Test func changesInTheFolderAreReported() async throws {
        let home = try Home("Host a\n")
        try home.write("x", ".ssh/deep/er/file")
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
        let watcher = FolderWatcher([home.url.appending(path: ".ssh").path]) { continuation.yield() }
        try await Task.sleep(for: .milliseconds(600))
        try home.write("Host b\n", ".ssh/config")
        let timeout = Task { try await Task.sleep(for: .seconds(5)); continuation.finish() }
        var changed = false
        for await _ in stream { changed = true; break }
        timeout.cancel()
        #expect(changed)
        withExtendedLifetime(watcher) {}
    }
}

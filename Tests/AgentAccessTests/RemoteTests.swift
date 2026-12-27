import Foundation
import SSHRuntime
import Testing
@testable import AgentAccess
@testable import SSHVault

/// A server on this Mac that knows one key, and a config that names it.
private final class TestServer: @unchecked Sendable {
    let folder: TestFolder, config: String, port = Int.random(in: 30_000..<60_000)
    private let process = Process()

    init(_ item: VaultItem) async throws {
        folder = try TestFolder()
        config = folder.path + "/config"
        let path = folder.path
        try PublicKeyFiles.write([item], to: URL(fileURLWithPath: path + "/pub"))
        #expect(try await CommandRunner.run("/usr/bin/ssh-keygen", ["-q", "-t", "ed25519", "-N", "", "-f", path + "/host"]).status == 0)
        try Data((item.publicKey + "\n").utf8).write(to: URL(fileURLWithPath: path + "/allowed"))
        try Data("ListenAddress 127.0.0.1\nPort \(port)\nHostKey \(path)/host\nAuthorizedKeysFile \(path)/allowed\nPidFile none\nUsePAM no\nStrictModes no\nPasswordAuthentication no\nKbdInteractiveAuthentication no\n".utf8).write(to: URL(fileURLWithPath: path + "/sshd.conf"))
        let key = try String(contentsOfFile: path + "/host.pub", encoding: .utf8)
        try Data("[127.0.0.1]:\(port) \(key)".utf8).write(to: URL(fileURLWithPath: path + "/known"))
        try write("")
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/sshd")
        process.arguments = ["-D", "-f", path + "/sshd.conf", "-E", path + "/log"]
        try process.run()
        try await Task.sleep(for: .milliseconds(400))
    }

    func write(_ more: String, port: Int? = nil) throws {
        try Data("Host web\n  HostName 127.0.0.1\n  Port \(port ?? self.port)\n  IdentityFile \(folder.path)/pub/login.pub\n  IdentitiesOnly yes\n  UserKnownHostsFile \(folder.path)/known\n  LocalCommand touch \(folder.path)/local\n  PermitLocalCommand yes\n\(more)\nHost inner\n  HostName 10.0.0.9\n  ProxyJump web\n  User deploy\n".utf8).write(to: URL(fileURLWithPath: config))
    }

    deinit { process.terminate() }
}

@Suite struct Remote {
    @Test func whereSSHWouldGo() async throws {
        let server = try await TestServer(makeKey())
        let web = try await RemoteTarget.find("web", configPath: server.config, home: "/h")
        #expect(web.address == "\(NSUserName())@127.0.0.1:\(server.port)" && web.hops.isEmpty && web.programs.isEmpty)
        #expect(web.keyFiles == [server.folder.path + "/pub/login.pub"])
        #expect(try await RemoteTarget.find("web", configPath: server.config, home: "/h") == web)
        let inner = try await RemoteTarget.find("inner", configPath: server.config, home: "/h")
        #expect(inner.address == "deploy@10.0.0.9:22" && inner.hops == ["web"])
        #expect(inner.keyFiles.contains(server.folder.path + "/pub/login.pub"))
        // A change on the way counts too.
        try server.write("  ProxyCommand /usr/bin/nc %h %p")
        let changed = try await RemoteTarget.find("inner", configPath: server.config, home: "/h")
        #expect(changed.digest != inner.digest && changed.programs == ["/usr/bin/nc %h %p"])
    }

    @Test func runningWithAKeyThatOnlyTheVaultHas() async throws {
        let item = try makeKey(), server = try await TestServer(item), host = try TestHost(), service = AgentService(host: host, home: server.folder.path)
        try await host.change { try $0.setSharedHost("web", true) }
        await host.serve(server.config, [item])
        func run(_ command: String, on name: String = "web") async -> AgentService.Answer {
            await service.answer(client: "Test", tool: "run_on_host", arguments: .object([.init("host", .string(name)), .init("command", .string(command))]))
        }
        #expect(await service.answer(client: "Test", tool: "list_hosts", arguments: .object([])).text == (try json(#"{"hosts":["web"]}"#)).pretty)
        #expect(await run("true", on: "inner").text.hasPrefix("No server called “inner” is shared"))
        #expect(await host.asked.isEmpty)
        // The user's own agent and programs, as a terminal has them.
        try Data("export SSH_AUTH_SOCK=/not/there\nexport PATH=\"$PATH:\(server.folder.path)/bin\"\n".utf8).write(to: URL(fileURLWithPath: server.folder.path + "/.zprofile"))
        try FileManager.default.createDirectory(atPath: server.folder.path + "/bin", withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(atPath: server.folder.path + "/bin/my-route", withDestinationPath: "/usr/bin/nc")
        try server.write("  ProxyCommand my-route %h %p")

        await host.set(.allowed(remember: true))
        let answer = await run("echo \"$SSH_CONNECTION\" | cut -c1-9; echo \"it's\"; exit 4")
        #expect(answer == .init(text: "Exit code 4\n\n127.0.0.1\nit's\n", isError: false))
        // What the config wants to run on this Mac stays off.
        #expect(!FileManager.default.fileExists(atPath: server.folder.path + "/local"))
        guard case .runOnHost(let target, _, let keys)? = await host.asked.first?.kind else { Issue.record("not asked"); return }
        #expect(target.address.hasSuffix(":\(server.port)") && keys == ["login"])
        let entry = try #require(await host.entries.last)
        #expect(entry.host == "web" && entry.command?.hasPrefix("echo") == true && entry.detail == "Exit code 4")

        // Remembered, but not once ssh would go elsewhere.
        #expect(await !run("echo \"$SSH_CONNECTION\" | cut -c1-9; echo \"it's\"; exit 4").isError)
        #expect(await host.asked.count == 1)
        try server.write("  ProxyCommand my-route %h %p\n  Compression yes")
        #expect(await run("echo \"$SSH_CONNECTION\" | cut -c1-9; echo \"it's\"; exit 4").isError)
        #expect(await host.asked.count == 2)

        // Changed while the question is open.
        await host.set(.allowed(remember: false))
        await host.set(meanwhile: { _ in try? server.write("", port: 1) })
        #expect(await run("echo other").text.contains("changed while the user was asked"))
        #expect(await host.entries.last?.outcome == .refused)
    }

    @Test func thePrivateAgentLeavesNothing() async throws {
        let item = try makeKey(), agent = try await PrivateAgent(with: [item], lifetime: .seconds(60)), open = KeyAgent(socket: agent.socket)
        #expect(await open.fingerprints() == [item.fingerprint])
        await agent.stop()
        #expect(await open.fingerprints() == nil)
        #expect(!FileManager.default.fileExists(atPath: (agent.socket as NSString).deletingLastPathComponent))
    }

    private func makeKey() throws -> VaultItem {
        var vault = try Vault(newWithPassword: "only for this test", iterations: 600_000)
        return try vault.add(name: "login", .generate(comment: "test"))
    }
}

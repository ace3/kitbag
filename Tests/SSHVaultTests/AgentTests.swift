import Foundation
import SSHRuntime
import Testing
@testable import SSHVault

/// An agent of the test's own. The user's agent is never touched.
final class TestAgent {
    let folder: Folder, agent: KeyAgent
    private let process = Process()
    var socket: String { folder.path("agent") }

    init(_ folder: Folder) throws {
        self.folder = folder
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-agent")
        process.arguments = ["-D", "-a", folder.path("agent")]
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: folder.path("agent")) { usleep(20_000) }
        agent = KeyAgent(socket: folder.path("agent"))
    }

    deinit { process.terminate() }
}

@Suite struct Keys {
    private func keygen(_ arguments: [String]) async throws { #expect(try await CommandRunner.run("/usr/bin/ssh-keygen", ["-q"] + arguments).status == 0) }

    @Test func newKeysAreWhatSSHExpects() async throws {
        let folder = try Folder(), pair = KeyPair.generate(comment: "me@mac"), path = folder.path("key")
        #expect(FileManager.default.createFile(atPath: path, contents: Data(pair.privateKey.utf8), attributes: [.posixPermissions: 0o600]))
        #expect(try await KeyPair.read(path) == pair)
        #expect(Set((0..<20).map { _ in KeyPair.generate(comment: "").privateKey }).count == 20)
    }

    @Test(arguments: [["-t", "ed25519"], ["-t", "rsa", "-b", "2048", "-m", "PEM"], ["-t", "ecdsa", "-m", "PKCS8"], ["-t", "rsa", "-b", "2048"]])
    func everyFormat(_ kind: [String]) async throws {
        let folder = try Folder(), test = try TestAgent(folder)
        var vault = try makeVault()
        for (name, passphrase) in [("open", ""), ("locked", "it's a \"test\" $HOME \\ %s")] {
            try await keygen(kind + ["-N", passphrase, "-C", "note", "-f", folder.path(name)])
            if !passphrase.isEmpty {
                await #expect(throws: KeyError.needsPassphrase) { try await KeyPair.read(folder.path(name)) }
                await #expect(throws: KeyError.wrongPassphrase) { try await KeyPair.read(folder.path(name), passphrase: "wrong") }
            }
            let item = try vault.add(name: name, try await KeyPair.read(folder.path(name), passphrase: passphrase.isEmpty ? nil : passphrase))
            #expect(try String(contentsOfFile: folder.path("\(name).pub"), encoding: .utf8).hasPrefix(item.publicKey.split(separator: " ").prefix(2).joined(separator: " ")))
            try await test.agent.add(item, lifetime: .seconds(60))
            #expect(await test.agent.fingerprints() == [item.fingerprint])
            try await test.agent.remove(item.publicKey)
            #expect(await test.agent.fingerprints() == [])
            // Already gone.
            try await test.agent.remove(item.publicKey)
        }
    }

    @Test func aPassphraseIsAnsweredOnceAndLeavesNothing() async throws {
        let (script, answers) = try await Askpass.answering("caf\u{E9} \\n %s") { environment in
            let script = try #require(environment["SSH_ASKPASS"])
            #expect(!environment.values.contains { $0.contains("caf") })
            var answers: [String] = []
            for _ in 0..<2 { answers.append(try await CommandRunner.run(script, [], timeout: .seconds(3), environment: environment).output) }
            return (script, answers)
        }
        #expect(answers == ["caf\u{E9} \\n %s\n", ""])
        #expect(!FileManager.default.fileExists(atPath: (script as NSString).deletingLastPathComponent))
    }

    @Test func keysExpire() async throws {
        let test = try TestAgent(try Folder()), vault = try makeVault(["one"])
        try await test.agent.add(vault.items[0], lifetime: .seconds(10))
        // Asking can take seconds, or get no answer, while other tests keep the Mac busy.
        var found = await test.agent.fingerprints()
        for _ in 0..<3 where found == nil { found = await test.agent.fingerprints() }
        #expect(found?.count == 1)
        for _ in 0..<60 where found != [] {
            try await Task.sleep(for: .milliseconds(500))
            found = await test.agent.fingerprints()
        }
        #expect(found == [])
    }

    @Test func otherFilesAreRefused() async throws {
        let folder = try Folder()
        for (name, text) in [("a", "hello"), ("b", "-----BEGIN OPENSSH PRIVATE KEY-----\nnope\n-----END OPENSSH PRIVATE KEY-----\n")] {
            #expect(FileManager.default.createFile(atPath: folder.path(name), contents: Data(text.utf8), attributes: [.posixPermissions: 0o600]))
            await #expect(throws: KeyError.notAKey) { try await KeyPair.read(folder.path(name)) }
        }
        #expect(await KeyAgent(socket: folder.path("none")).fingerprints() == nil)
    }

    @Test func publicKeyFiles() throws {
        let folder = try Folder(), target = folder.url.appending(path: "vault")
        var vault = try makeVault()
        try PublicKeyFiles.write(vault.items, to: target)
        #expect(!FileManager.default.fileExists(atPath: target.path))
        try vault.add(name: "one", .generate(comment: "")); try vault.add(name: "two", .generate(comment: ""))
        try PublicKeyFiles.write(vault.items, to: target)
        try Data().write(to: target.appending(path: "mine.txt"))
        try vault.delete(vault.items[0].id)
        try PublicKeyFiles.write(vault.items, to: target)
        #expect(try FileManager.default.contentsOfDirectory(atPath: target.path).sorted() == ["mine.txt", "two.pub"])
        #expect(try FileManager.default.attributesOfItem(atPath: target.appending(path: "two.pub").path)[.posixPermissions] as? Int == 0o600)
    }

    /// The whole way: a server that knows the key, ssh with only the public key file, and the vault's agent.
    @Test func loggingInWithAVaultKey() async throws {
        let folder = try Folder(), test = try TestAgent(folder), vault = try makeVault(["login"]), item = vault.items[0]
        try PublicKeyFiles.write(vault.items, to: folder.url.appending(path: "pub"))
        try await keygen(["-t", "ed25519", "-N", "", "-f", folder.path("host")])
        try Data((item.publicKey + "\n").utf8).write(to: URL(fileURLWithPath: folder.path("allowed")))
        let port = Int.random(in: 30_000..<60_000)
        try Data("ListenAddress 127.0.0.1\nPort \(port)\nHostKey \(folder.path("host"))\nAuthorizedKeysFile \(folder.path("allowed"))\nPidFile none\nUsePAM no\nStrictModes no\nPasswordAuthentication no\nKbdInteractiveAuthentication no\n".utf8)
            .write(to: URL(fileURLWithPath: folder.path("sshd.conf")))
        let server = Process()
        server.executableURL = URL(fileURLWithPath: "/usr/sbin/sshd")
        server.arguments = ["-D", "-f", folder.path("sshd.conf"), "-E", folder.path("log")]
        try server.run()
        defer { server.terminate() }
        try await Task.sleep(for: .milliseconds(400))
        func login() async throws -> CommandResult {
            try await CommandRunner.run("/usr/bin/ssh", ["-F", "/dev/null", "-p", "\(port)", "-i", folder.path("pub/login.pub"), "-o", "IdentitiesOnly=yes", "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=no",
                                                         "-o", "UserKnownHostsFile=/dev/null", "127.0.0.1", "echo logged-in"], environment: ["SSH_AUTH_SOCK": test.socket])
        }
        #expect(try await login().status == 255)
        try await test.agent.add(item, lifetime: .seconds(60))
        #expect(try await login().output == "logged-in\n")
        try await test.agent.remove(item.publicKey)
        #expect(try await login().status == 255)
    }
}

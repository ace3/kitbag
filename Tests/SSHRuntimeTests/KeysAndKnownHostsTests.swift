import Foundation
import SSHConfigKit
import Testing
@testable import SSHRuntime

private let keyA = "AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl"
private let keyB = "AAAAC3NzaC1lZDI1NTE5AAAAIDsgy3OgO3jacwOHGdw0BMbaRrkoEKwSHv1Q3qp1WVAd"

@Suite struct KnownHostsTests {
    private func file(_ text: String) throws -> (Home, KnownHostsFile) {
        let home = try Home("Host a\n")
        try home.write(text, ".ssh/known_hosts")
        return (home, try #require(try KnownHostsFile(path: home.url.appending(path: ".ssh/known_hosts").path)))
    }

    /// Compared with what ssh-keygen finds and prints. ssh lower-cases a name before looking it up; ssh-keygen doesn't.
    @Test func agreesWithSSHKeygen() async throws {
        let text = "# mine\nplain.example.com,192.0.2.1 ssh-ed25519 \(keyA) note\n[port.example.com]:2222 ssh-ed25519 \(keyB)\n*.wild.example.com,!not.wild.example.com ssh-ed25519 \(keyA)\nsecret.example.com ssh-ed25519 \(keyB)\n\n@revoked bad.example.com ssh-ed25519 \(keyA)\n"
        let (home, _) = try file(text), path = home.url.appending(path: ".ssh/known_hosts").path
        // Hashes the plain names, and leaves the patterns.
        let hashed = try await CommandRunner.run("/usr/bin/ssh-keygen", ["-H", "-f", path])
        #expect(hashed.status == 0)
        let known = try #require(try KnownHostsFile(path: path)), hashedCount = known.entries.filter(\.isHashed).count
        #expect(hashedCount > 0)
        for name in ["plain.example.com", "192.0.2.1", "[port.example.com]:2222", "port.example.com", "x.wild.example.com", "not.wild.example.com", "secret.example.com", "SECRET.example.com", "other", "bad.example.com"] {
            let output = try await CommandRunner.run("/usr/bin/ssh-keygen", ["-l", "-F", name.lowercased(), "-f", path]).output
            let prints = output.split(whereSeparator: \.isWhitespace).filter { $0.hasPrefix("SHA256:") }.map(String.init)
            #expect(known.entries.filter { $0.matches(name) }.map(\.fingerprint).sorted() == prints.sorted(), "\(name)")
        }
    }

    @Test func removingKeepsEverythingElseAndABackup() throws {
        let text = "# mine\nbroken line\na ssh-ed25519 \(keyA)\r\nb ssh-ed25519 \(keyB)\n\nc ssh-ed25519 \(keyA)"
        let (home, known) = try file(text)
        let backups = home.url.appending(path: "Backups")
        #expect(known.entries.map(\.names) == [["a"], ["b"], ["c"]])
        try known.remove([known.entries[1]], backupFolder: backups)
        #expect(try String(contentsOfFile: known.path, encoding: .utf8) == text.replacingOccurrences(of: "b ssh-ed25519 \(keyB)\n", with: ""))
        let kept = try #require(FileManager.default.subpaths(atPath: backups.path)?.first { $0.hasSuffix("0-known_hosts") })
        #expect(try String(contentsOf: backups.appending(path: kept), encoding: .utf8) == text)
        #expect(try FileManager.default.attributesOfItem(atPath: known.path)[.posixPermissions] as? Int == 0o600)
        // ssh added a line meanwhile: the old reading may not be used again.
        #expect(throws: ConfigSaveError.changedOnDisk([known.path])) { try known.remove([known.entries[0]], backupFolder: backups) }
    }

    @Test func namesSSHLooksUp() {
        #expect(KnownHostsFile.lookupName(alias: nil, address: "a", port: nil) == "a")
        #expect(KnownHostsFile.lookupName(alias: nil, address: "a", port: "2222") == "[a]:2222")
        #expect(KnownHostsFile.lookupName(alias: "k", address: "a", port: "2222") == "k")
    }
}

@Suite struct Keys {
    @Test func whatIsKnownAboutAKey() async throws {
        let home = try Home("Host a b\n  IdentityFile ~/.ssh/open\nHost c\n  IdentityFile ~/.ssh/locked\n  IdentityFile ~/.ssh/gone\nHost d\n  IdentityFile ~/Downloads/x.pem\n")
        let folder = home.url.appending(path: ".ssh").path
        for (name, passphrase) in [("open", ""), ("locked", "test-only")] {
            #expect(try await CommandRunner.run("/usr/bin/ssh-keygen", ["-q", "-t", "ed25519", "-N", passphrase, "-C", "note here", "-f", "\(folder)/\(name)"]).status == 0)
        }
        #expect(try await CommandRunner.run("/usr/bin/ssh-keygen", ["-q", "-t", "ecdsa", "-N", "", "-f", "\(folder)/loose"]).status == 0)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: "\(folder)/loose")
        let keys = await KeyList.find(HostInventory(try ConfigSet(rootPath: "\(folder)/config", home: home.url.path)))
        #expect(keys.map { ($0.path as NSString).lastPathComponent } == ["gone", "locked", "loose", "open", "x.pem"])
        #expect(keys.map(\.hosts) == [["c"], ["c"], [], ["a"], ["d"]])
        #expect(keys.map(\.type) == [nil, "ED25519", "ECDSA", "ED25519", nil])
        #expect(keys.map(\.hasPassphrase) == [nil, true, nil, false, nil])
        #expect(keys.map(\.problems.count) == [1, 0, 1, 0, 1])
        #expect(keys[3].comment == "note here")
        // Named by no host, outside ~/.ssh, and listed only while it is there.
        let original = home.url.appending(path: "original").path
        try FileManager.default.copyItem(atPath: "\(folder)/open", toPath: original)
        let more = await KeyList.find(HostInventory(try ConfigSet(rootPath: "\(folder)/config", home: home.url.path)), also: [original, original + "-gone"])
        #expect(Set(more.map(\.path)).subtracting(keys.map(\.path)) == [original])
        #expect(await KeyList.publicKey(of: "\(folder)/open")?.hasPrefix("ssh-ed25519 ") == true)
        try FileManager.default.removeItem(atPath: "\(folder)/locked.pub")
        #expect(await KeyList.publicKey(of: "\(folder)/locked") == nil)
    }
}

@Suite struct History {
    @Test func versionsOfAHost() async throws {
        let home = try Home("Host other\n  Port 9\n")
        let path = home.url.appending(path: ".ssh/config").path
        let store = try ConfigStore(rootPath: path, home: home.url.path, backupFolder: home.url.appending(path: "Backups"), reader: SSHSettingsReader())
        for text in ["Host other\n  Port 9\nHost a\n  Port 1\n", "Host other\n  Port 9\nHost a\n  Port 2\n", "Host other\n  Port 8\nHost a\n  Port 2\n", "Host other\n  Port 8\nHost a\n  Port 3\n"] {
            let plan = try await store.plan([path: ConfigDocument(text)])
            try await store.save(plan, confirmedHosts: plan.affectedHosts)
            // Backups carry the time of day; keep them apart.
            try await Task.sleep(for: .milliseconds(5))
        }
        let versions = try await store.history(of: "a", in: path, current: "Host a\n  Port 3\n")
        #expect(versions.map { $0.text?.trimmingCharacters(in: .newlines) } == ["Host a\n  Port 2", "Host a\n  Port 1", nil])
    }
}

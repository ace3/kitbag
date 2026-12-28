import Darwin
import Foundation
import Testing
@testable import SSHRuntime

@Suite struct MovingFromSSHEditor {
    /// A home folder in which SSH Editor was used.
    private final class Home {
        let url = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: "kitbag-move-\(UUID().uuidString)")
        var path: String { url.path }
        init(_ contents: [String: String] = [:]) throws {
            try FileManager.default.createDirectory(at: url.appending(path: "Library/Application Support"), withIntermediateDirectories: true)
            for (name, text) in contents { try write(text, "SSH Editor/\(name)") }
        }
        deinit {
            chmod(self["SSH Editor/Vault/vault.json"].path, 0o600)
            try? FileManager.default.removeItem(at: url)
        }
        subscript(_ name: String) -> URL { url.appending(path: "Library/Application Support/\(name)") }
        func write(_ text: String, _ name: String) throws {
            try FileManager.default.createDirectory(at: self[name].deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try Data(text.utf8).write(to: self[name])
            chmod(self[name].path, 0o600)
        }
        func text(_ name: String) -> String? { try? String(contentsOf: self[name], encoding: .utf8) }
        func mode(_ name: String) throws -> Int? { try FileManager.default.attributesOfItem(atPath: self[name].path)[.posixPermissions] as? Int }
        var folders: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: self[""].path)) ?? []).sorted() }
    }

    @Test func copiesEverythingAndKeepsTheOriginal() throws {
        let home = try Home(["Vault/vault.json": "sealed", "Vault/previous.json": "before", "Backups/one/0-config": "Host a", "Agents/log.jsonl": "{}\n", "Chrome Extension/fill.js": "old"])
        #expect(DataMove.isNeeded(home: home.path))
        #expect(try DataMove.copyFiles(home: home.path))
        #expect(home.text("Kitbag/Vault/vault.json") == "sealed" && home.text("Kitbag/Vault/previous.json") == "before")
        #expect(home.text("Kitbag/Backups/one/0-config") == "Host a" && home.text("Kitbag/Agents/log.jsonl") == "{}\n")
        #expect(home.text("Kitbag/Chrome Extension/fill.js") == nil)
        #expect(try home.mode("Kitbag/Vault") == 0o700 && home.mode("Kitbag/Vault/vault.json") == 0o600)
        #expect(home.text("SSH Editor/Vault/vault.json") == "sealed")
        #expect(home.folders == ["Kitbag", "SSH Editor"])
    }

    @Test func neverReplacesWhatIsThere() throws {
        let home = try Home(["Vault/vault.json": "old"])
        try home.write("new", "Kitbag/Vault/vault.json")
        #expect(try !DataMove.copyFiles(home: home.path))
        #expect(home.text("Kitbag/Vault/vault.json") == "new")
    }

    @Test func aNewUserHasNothingToMove() throws {
        let home = try Home()
        #expect(try !DataMove.copyFiles(home: home.path))
        #expect(home.folders.isEmpty)
    }

    /// Half a copy would look like an app without a vault.
    @Test func anUnreadableFileLeavesNothingBehind() throws {
        let home = try Home(["Vault/vault.json": "sealed", "Backups/one/0-config": "Host a"])
        chmod(home["SSH Editor/Vault/vault.json"].path, 0)
        #expect(throws: (any Error).self) { try DataMove.copyFiles(home: home.path) }
        #expect(home.folders == ["SSH Editor"])
        chmod(home["SSH Editor/Vault/vault.json"].path, 0o600)
        #expect(try DataMove.copyFiles(home: home.path))
        #expect(home.text("Kitbag/Vault/vault.json") == "sealed")
    }

    @Test func startsOverAfterACutOffCopy() throws {
        let home = try Home(["Vault/vault.json": "sealed"])
        try home.write("half", "Kitbag.incomplete/Vault/vault.json")
        #expect(try DataMove.copyFiles(home: home.path))
        #expect(home.text("Kitbag/Vault/vault.json") == "sealed")
        #expect(home.folders == ["Kitbag", "SSH Editor"])
    }

    @Test func leavesSocketsOut() throws {
        let home = try Home(["Agents/log.jsonl": "{}\n"])
        #expect(mkfifo(home["SSH Editor/Agents/app.sock"].path, 0o600) == 0)
        #expect(try DataMove.copyFiles(home: home.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: home["Kitbag/Agents"].path) == ["log.jsonl"])
    }

    @Test func settingsComeOverOnce() throws {
        let old = "kitbag-test-old-\(UUID().uuidString)", new = "kitbag-test-new-\(UUID().uuidString)"
        let before = try #require(UserDefaults(suiteName: old)), defaults = try #require(UserDefaults(suiteName: new))
        defer { before.removePersistentDomain(forName: old); defaults.removePersistentDomain(forName: new) }
        before.set(["~/.ssh/scripts"], forKey: "managedFolders")
        before.set(4, forKey: "vaultHours")
        defaults.set(2, forKey: "vaultHours")
        DataMove.copySettings(from: old, to: defaults, domain: new)
        #expect(defaults.stringArray(forKey: "managedFolders") == ["~/.ssh/scripts"] && defaults.integer(forKey: "vaultHours") == 2)
        // Removed by the user since then.
        defaults.removeObject(forKey: "managedFolders")
        DataMove.copySettings(from: old, to: defaults, domain: new)
        #expect(defaults.stringArray(forKey: "managedFolders") == nil)
    }
}

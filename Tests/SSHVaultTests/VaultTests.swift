import Foundation
import SSHRuntime
import Testing
@testable import SSHVault

let password = "only for this test", other = "another for tests"

final class Folder {
    /// Short, because a socket's path may have only 104 characters.
    let url = URL(fileURLWithPath: "/tmp/ssheditor-\(UUID().uuidString.prefix(8))")
    init() throws { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]) }
    deinit { try? FileManager.default.removeItem(at: url) }
    func path(_ name: String) -> String { url.appending(path: name).path }
}

/// The lowest number of rounds a file may have, to keep the tests quick.
func makeVault(_ names: [String] = [], password: String = password) throws -> Vault {
    var vault = try Vault(newWithPassword: password, iterations: 600_000)
    for name in names { try vault.add(name: name, .generate(comment: name)) }
    return vault
}

@Suite struct VaultFiles {
    @Test func opensOnlyWithThePassword() throws {
        let vault = try makeVault(["one", "two"]), data = try vault.data()
        #expect(try Vault(data: data, password: password).items == vault.items)
        #expect(throws: VaultError.wrongPassword) { try Vault(data: data, password: password + " ") }
        #expect(throws: VaultError.weakPassword) { try Vault(newWithPassword: "elevenchars") }
        // Typed with a combining accent or as one letter.
        let accents = try makeVault(password: "caf\u{E9} au lait")
        #expect(try Vault(data: accents.data(), password: "cafe\u{301} au lait").id == accents.id)
    }

    @Test func nothingReadableIsStored() throws {
        var vault = try makeVault()
        let pair = KeyPair.generate(comment: "secret-comment")
        try vault.add(name: "secret-name", KeyPair(privateKey: pair.privateKey, passphrase: "secret-passphrase", publicKey: pair.publicKey))
        let text = String(decoding: try vault.data(), as: UTF8.self)
        let body = pair.privateKey.split(separator: "\n")[1]
        for secret in ["secret-name", "secret-comment", "secret-passphrase", "PRIVATE", String(body), String(pair.publicKey.split(separator: " ")[1]), password] { #expect(!text.contains(secret)) }
    }

    /// The same contents never look the same twice, so a viewer can't tell that nothing changed.
    @Test func everyFileIsDifferent() throws {
        var vault = try makeVault(["one"])
        let first = vault.file.sealed
        try vault.rename(vault.items[0].id, to: "two")
        try vault.rename(vault.items[0].id, to: "one")
        #expect(vault.file.sealed != first)
        #expect(try makeVault().file.salt != makeVault().file.salt)
    }

    @Test func everyChangedPartIsNoticed() throws {
        let vault = try makeVault(["one"])
        func isRefused(_ change: (inout VaultFile) -> Void) throws -> Bool {
            var file = vault.file
            change(&file)
            do { _ = try Vault(data: file.encoded(), password: password); return false } catch is VaultError { return true }
        }
        #expect(try !isRefused { _ in })
        #expect(try isRefused { $0.sealed[$0.sealed.count / 2] ^= 1 })
        #expect(try isRefused { $0.wrappedKey[20] ^= 1 })
        #expect(try isRefused { $0.salt[0] ^= 1 })
        #expect(try isRefused { $0.iterations += 1 })
        #expect(try isRefused { $0.passwordChanged += 1 })
        #expect(try isRefused { $0.vault = UUID() })
        #expect(try isRefused { $0.iterations = 1000 })
        #expect(try isRefused { $0.iterations = 2_000_000_000 })
        #expect(throws: VaultError.tooNew) { try VaultFile(data: Data(#"{"format":4}"#.utf8)) }
        #expect(throws: VaultError.damaged) { try VaultFile(data: Data(vault.data().prefix(200))) }
    }

    /// Checked against Python's hashlib, so that the file can be opened without this app.
    @Test func passwordStretchingIsStandard() throws {
        let key = try VaultFile.stretch("password", salt: Data("salt".utf8), iterations: 4096)
        #expect(key.withUnsafeBytes { Data($0) }.map { String(format: "%02x", $0) }.joined() == "c5e478d59288c841aa530db6845c4c8d962893a001ce4e11a4963873aa98134a")
    }

    @Test func aNewPasswordShutsOutOldCopies() throws {
        var vault = try makeVault(["one"])
        let old = vault
        try vault.setPassword(other)
        #expect(!vault.isPassword(password))
        #expect(vault.isPassword(other))
        #expect(throws: VaultError.wrongPassword) { try Vault(data: vault.data(), password: password) }
        #expect(try Vault(data: vault.data(), password: other).items.map(\.name) == ["one"])
        // Whoever knew the old password had this key.
        let oldKey = try VaultFile.open(old.file.wrappedKey, VaultFile.stretch(password, salt: old.file.salt, iterations: old.file.iterations), old.file.keyHeader)
        #expect(VaultFile.open(vault.file.sealed, .init(data: try #require(oldKey)), vault.file.itemsHeader) == nil)
    }

    @Test func namesAndDoubles() throws {
        var vault = try makeVault(["one"])
        for name in ["", "a b", "../x", ".hidden", "-x", "a/b", "é", "a\n"] { #expect(throws: VaultError.invalidName(name)) { try vault.add(name: name, .generate(comment: "")) } }
        #expect(throws: VaultError.keyExists("ONE")) { try vault.add(name: "ONE", .generate(comment: "")) }
        let same = KeyPair(privateKey: vault.items[0].privateKey, passphrase: nil, publicKey: vault.items[0].publicKey)
        #expect(throws: VaultError.keyExists("one")) { try vault.add(name: "copy", same) }
        let id = vault.items[0].id
        try vault.delete(id)
        #expect(vault.items.isEmpty)
        try vault.add(name: "one", same)
    }
}

@Suite struct Merging {
    @Test func changesOnTwoMacsComeTogether() throws {
        var a = try makeVault(["one", "two", "three"]), b = a
        try a.add(name: "from-a", .generate(comment: ""))
        try a.rename(a.items.first { $0.name == "one" }!.id, to: "uno")
        try b.add(name: "from-b", .generate(comment: ""))
        try b.delete(b.items.first { $0.name == "two" }!.id)
        let needsA = try a.merge(b.data()), needsB = try b.merge(a.data())
        #expect(needsA && !needsB)
        #expect(a.items == b.items)
        #expect(a.items.map(\.name) == ["from-a", "from-b", "three", "uno"])
        let again = try a.merge(b.data())
        #expect(!again)
    }

    @Test func oneNameForTwoKeys() throws {
        var a = try makeVault(), b = a
        try a.add(name: "server", .generate(comment: "a"))
        usleep(3000)
        try b.add(name: "Server", .generate(comment: "b"))
        var c = b
        _ = try a.merge(b.data())
        _ = try c.merge(a.data())
        _ = try b.merge(a.data())
        #expect(a.items.map(\.name) == ["server", "Server-2"])
        #expect(b.items == a.items && c.items == a.items)
    }

    /// An old copy put back in the cloud can't bring back deleted keys or remove newer ones.
    @Test func anOldCopyUndoesNothing() throws {
        var vault = try makeVault(["one", "two"])
        let old = try vault.data()
        try vault.delete(vault.items[0].id)
        try vault.add(name: "new", .generate(comment: ""))
        let items = vault.items, isNews = try vault.merge(old)
        #expect(isNews && vault.items == items)
    }

    @Test func passwordChangedHereOrThere() throws {
        var a = try makeVault(["one"]), b = a
        try a.setPassword(other)
        try b.add(name: "from-b", .generate(comment: ""))
        // Here: the cloud still has the old password.
        let isNews = try a.merge(b.data())
        #expect(isNews && a.items.map(\.name) == ["from-b", "one"])
        // There: this copy can't open the new file until it gets the password.
        #expect(throws: VaultError.passwordChanged) { _ = try b.merge(a.data()) }
        #expect(throws: VaultError.wrongPassword) { try b.join(a.data(), password: password) }
        try b.join(a.data(), password: other)
        #expect(b.items == a.items)
    }

    @Test func anOldPasswordIsRefusedAfterTheSync() throws {
        var a = try makeVault(["one"])
        var intruder = a
        try a.setPassword(other)
        try a.forgetPreviousKey()
        try intruder.add(name: "planted", .generate(comment: ""))
        #expect(throws: VaultError.damaged) { _ = try a.merge(intruder.data()) }
        #expect(a.items.map(\.name) == ["one"])
    }

    @Test func anotherVault() throws {
        var a = try makeVault(["one"]), b = try makeVault(["two"], password: other)
        #expect(throws: VaultError.otherVault) { _ = try a.merge(b.data()) }
        try a.join(b.data(), password: other)
        #expect(a.id == b.id && a.items.map(\.name) == ["one", "two"])
        let isNews = try b.merge(a.data())
        #expect(!isNews && b.items == a.items)
    }
}

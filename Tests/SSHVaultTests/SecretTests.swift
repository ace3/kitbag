import Foundation
import Testing
@testable import SSHVault

private func json(_ text: String) throws -> JSONValue { try JSONValue(parsing: text) }

/// Version 1.1 refuses any format above 1.
private func opensInVersion1(_ vault: Vault) throws -> Bool {
    struct Format: Decodable { let format: Int }
    return try JSONDecoder().decode(Format.self, from: vault.data()).format == 1
}

@Suite struct JSONValues {
    @Test func nothingIsLost() throws {
        let text = #"{"z":1.10,"a":12345678901234567890,"e":-1E+5,"text":"\"\\/\n\t é 🔑 \u0001","list":[true,false,null,[],{}],"nested":{"b":{"c":"d"}}}"#
        let value = try json(text)
        #expect(value.fields?.map(\.name) == ["z", "a", "e", "text", "list", "nested"])
        #expect(value["a"] == .number("12345678901234567890"))
        #expect(value.compact == text)
        #expect(try json(value.pretty) == value)
        #expect(value.pretty.hasPrefix("{\n  \"z\": 1.10,\n"))
        #expect(try json(#""\ud83d\udd11\u00e9\/""#) == .string("🔑é/"))
    }

    /// Foundation's reader is the second opinion.
    @Test(arguments: ["", "{", "[1,]", "{\"a\":1,}", "{a:1}", "{\"a\" 1}", "01", "1.", ".5", "+1", "tru", "nul", "\"a", "\"\\x\"", "\"\\u12\"", "\"\\ud83d\"", "\"a\nb\"", "{} {}", "[1 2]", "NaN", "'a'"])
    func brokenTextIsRefused(_ text: String) {
        #expect(throws: JSONError.self) { try json(text) }
        // It lets a comma before the end pass; the standard doesn't.
        guard !text.contains(",]"), !text.contains(",}") else { return }
        #expect(throws: (any Error).self) { try JSONSerialization.jsonObject(with: Data(text.utf8), options: .fragmentsAllowed) }
    }

    @Test func problemsNameTheLineButNoValue() {
        #expect(throws: JSONError(line: 3, reason: "Text needs double quotes around it.")) { try json("{\n\"a\": 1,\n\"b\": hunter2\n}") }
        #expect(throws: JSONError(line: 1, reason: "“a” is there twice.")) { try json(#"{"a":1,"a":2}"#) }
        #expect(throws: JSONError(line: 1, reason: "It is nested too deeply.")) { try json(String(repeating: "[", count: 100_000)) }
    }
}

@Suite struct Secrets {
    @Test func addChangeMoveDelete() throws {
        var vault = try makeVault()
        let id = try vault.addSecret(at: "myapp/staging/db", json(#"{"user":"u","password":"first"}"#))
        try vault.setSecret(id, to: json(#"{"user":"u","password":"second"}"#))
        try vault.setSecret(id, to: json(#"{"user":"u","password":"second"}"#))
        try vault.moveSecret(id, to: "myapp/prod/db")
        let opened = try Vault(data: vault.data(), password: password), secret = try #require(opened.secrets.first)
        #expect(opened.secrets == vault.secrets && opened.secrets.count == 1)
        #expect(secret.path == "myapp/prod/db" && secret.folder == "myapp/prod" && secret.name == "db")
        #expect(secret.value["password"] == .string("second"))
        #expect(secret.history.map { $0.value["password"] } == [.string("second"), .string("first")])

        for path in ["", "/a", "a/", "a//b", "../a", "a/./b", "a b", "a#b", "a/*", "é", "a\n", String(repeating: "a", count: 201)] {
            #expect(throws: VaultError.invalidPath) { try vault.addSecret(at: path, .object([])) }
        }
        #expect(throws: VaultError.pathExists("myapp/prod/db")) { try vault.addSecret(at: "myapp/prod/db", .object([])) }
        #expect(throws: VaultError.notAnObject) { try vault.addSecret(at: "list", json("[1]")) }
        #expect(throws: VaultError.tooLarge) { try vault.addSecret(at: "big", .object([.init("a", .string(String(repeating: "a", count: Secret.maximumSize)))])) }
        // A path can be a secret and a folder, as in HashiCorp Vault.
        try vault.addSecret(at: "myapp", .object([]))

        try vault.deleteSecret(id)
        #expect(vault.secrets.map(\.path) == ["myapp"])
        #expect(throws: VaultError.noSecret) { try vault.setSecret(id, to: .object([])) }
        let left = try #require(vault.allSecrets.first { $0.id == id })
        #expect(left.versions.isEmpty && left.path.isEmpty)
    }

    @Test func tenVersionsAreKept() throws {
        var vault = try makeVault()
        let id = try vault.addSecret(at: "a", json(#"{"n":0}"#))
        for n in 1...12 { try vault.setSecret(id, to: json(#"{"n":\#(n)}"#)) }
        #expect(vault.secrets[0].history.map { $0.value["n"] } == (3...12).reversed().map { .number("\($0)") })
    }

    @Test func nothingReadableIsStored() throws {
        var vault = try makeVault()
        try vault.addSecret(at: "secret-path", json(#"{"secret-field":"secret-value"}"#))
        let text = String(decoding: try vault.data(), as: UTF8.self)
        for secret in ["secret-path", "secret-field", "secret-value"] { #expect(!text.contains(secret)) }
    }
}

@Suite struct Upgrading {
    @Test func onlyTheFirstSecretChangesTheFormat() throws {
        var vault = try makeVault(["one"])
        #expect(try opensInVersion1(vault) && !vault.holdsSecrets)
        let id = try vault.addSecret(at: "a", .object([]))
        #expect(try !opensInVersion1(vault) && vault.holdsSecrets)
        // It still opens with the password, still knows it, and can still change it.
        var opened = try Vault(data: vault.data(), password: password)
        #expect(opened.items.map(\.name) == ["one"] && opened.secrets.map(\.path) == ["a"] && opened.isPassword(password))
        try opened.setPassword(other)
        #expect(try Vault(data: opened.data(), password: other).secrets == vault.secrets)
        // Without secrets again, a deleted one still has to be remembered.
        try vault.deleteSecret(id)
        #expect(vault.holdsSecrets)
    }

    /// Nobody can pass a new file off as an old one.
    @Test func theFormatIsProtected() throws {
        var vault = try makeVault()
        try vault.addSecret(at: "a", .object([]))
        var file = vault.file
        file.format = 1
        #expect(throws: VaultError.wrongPassword) { try Vault(data: file.encoded(), password: password) }
    }

    @Test func bothMacsUpgradeOnTheirOwn() throws {
        var a = try makeVault(["one"]), b = a
        try a.addSecret(at: "from-a", .object([]))
        try b.addSecret(at: "from-b", .object([]))
        let needsA = try a.merge(b.data()), needsB = try b.merge(a.data())
        #expect(needsA && !needsB)
        #expect(a.secrets == b.secrets && a.secrets.map(\.path) == ["from-a", "from-b"])
        // Then it is quiet: neither keeps replacing the other's file.
        let again = try (a.merge(b.data()), b.merge(a.data()))
        #expect(!again.0 && !again.1)
        #expect(try Vault(data: a.data(), password: password).secrets == b.secrets)
    }

    @Test func anOldFileIsReplaced() throws {
        var a = try makeVault(["one"]), b = a
        try b.add(name: "from-b", .generate(comment: ""))
        try a.addSecret(at: "a", .object([]))
        let isNews = try a.merge(b.data())
        #expect(isNews && a.holdsSecrets && a.items.count == 2)
        let isNewsToB = try b.merge(a.data())
        #expect(!isNewsToB && b.holdsSecrets && b.secrets == a.secrets)
        #expect(try Vault(data: b.data(), password: password).secrets == a.secrets)
    }

    /// One Mac changes the password while the other adds the first secret.
    @Test func upgradeMeetsNewPassword() throws {
        var a = try makeVault(["one"]), b = a
        try a.setPassword(other)
        try b.addSecret(at: "from-b", .object([]))
        let isNews = try a.merge(b.data())
        #expect(isNews && a.holdsSecrets)
        #expect(try Vault(data: a.data(), password: other).secrets.map(\.path) == ["from-b"])
        // And the other way: into a stored vault that has the old format.
        var c = try makeVault(["two"], password: other)
        try c.join(makeVault(["three"]).data(), password: password)
        var d = try makeVault(password: other)
        try d.addSecret(at: "d", .object([]))
        try d.join(c.data(), password: password)
        #expect(try Vault(data: d.data(), password: password).secrets.map(\.path) == ["d"])
    }
}

@Suite struct MergingSecrets {
    @Test func bothEditsStayInTheHistory() throws {
        var a = try makeVault()
        let id = try a.addSecret(at: "a", json(#"{"n":"start"}"#))
        var b = a
        try a.setSecret(id, to: json(#"{"n":"from-a"}"#))
        usleep(3000)
        try b.setSecret(id, to: json(#"{"n":"from-b"}"#))
        try a.moveSecret(id, to: "moved")
        _ = try a.merge(b.data())
        _ = try b.merge(a.data())
        #expect(a.secrets == b.secrets)
        #expect(a.secrets[0].path == "moved")
        #expect(a.secrets[0].history.map { $0.value["n"] } == [.string("from-b"), .string("from-a"), .string("start")])
    }

    @Test func deletingWinsUnlessItWasEditedLater() throws {
        var a = try makeVault()
        let one = try a.addSecret(at: "one", .object([])), two = try a.addSecret(at: "two", .object([]))
        var b = a
        try b.setSecret(one, to: json(#"{"n":1}"#))
        usleep(3000)
        try a.deleteSecret(one)
        // Renamed, then deleted: the later edit brings it back under the path the editor knew.
        try a.moveSecret(two, to: "zwei")
        try a.deleteSecret(two)
        usleep(3000)
        try b.setSecret(two, to: json(#"{"n":2}"#))
        _ = try a.merge(b.data())
        _ = try b.merge(a.data())
        #expect(a.secrets == b.secrets)
        #expect(a.secrets.map(\.path) == ["two"] && a.secrets[0].value["n"] == .number("2"))
    }

    @Test func onePathForTwoSecrets() throws {
        var a = try makeVault(), b = a
        try a.addSecret(at: "db", json(#"{"n":"a"}"#))
        usleep(3000)
        try b.addSecret(at: "db", json(#"{"n":"b"}"#))
        _ = try a.merge(b.data())
        _ = try b.merge(a.data())
        #expect(a.secrets == b.secrets && a.secrets.map(\.path) == ["db", "db-2"])
        #expect(a.secrets.map { $0.value["n"] } == [.string("a"), .string("b")])
    }

    /// Made once: stretching a password for every seed would slow down the tests that watch the clock.
    private static let start = Result {
        var vault = try makeVault()
        try vault.addSecret(at: "start", .object([]))
        return vault
    }

    /// Three Macs that change things at random and meet in any order end up the same.
    @Test(arguments: 1...12) func threeMacsAgree(_ seed: UInt64) throws {
        var random = Numbers(state: seed), macs = Array(repeating: try Self.start.get(), count: 3)
        for step in 0..<60 {
            let mac = Int.random(in: 0..<3, using: &random), known = macs[mac].secrets.map(\.id)
            switch Int.random(in: 0..<10, using: &random) {
            case 0...1: _ = try? macs[mac].addSecret(at: "p\(Int.random(in: 0..<4, using: &random))", .object([]))
            case 2...4: if let id = known.randomElement(using: &random) { try macs[mac].setSecret(id, to: .object([.init("n", .number("\(step)"))])) }
            case 5: if let id = known.randomElement(using: &random) { try? macs[mac].moveSecret(id, to: "q\(Int.random(in: 0..<4, using: &random))") }
            case 6: if let id = known.randomElement(using: &random) { try macs[mac].deleteSecret(id) }
            default: _ = try macs[mac].merge(macs[Int.random(in: 0..<3, using: &random)].data())
            }
        }
        for _ in 0..<3 { for a in 0..<3 { for b in 0..<3 where a != b { _ = try macs[a].merge(macs[b].data()) } } }
        #expect(macs[0].secrets == macs[1].secrets && macs[1].secrets == macs[2].secrets)
        #expect(Set(macs[0].secrets.map(\.path)).count == macs[0].secrets.count)
        #expect(macs[0].secrets.allSatisfy { Secret.isValidPath($0.path) && !$0.versions.isEmpty })
        let isNews = try macs[0].merge(macs[1].data())
        #expect(!isNews)
    }

    @Test func secretsSync() async throws {
        let folder = try Folder(), store = FolderStore(folder: folder.url)
        var a = try makeVault(["one"]), b = a
        try await a.sync(with: store)
        try a.addSecret(at: "from-a", .object([]))
        try b.addSecret(at: "from-b", .object([]))
        try b.data().write(to: folder.url.appending(path: "SSH Editor Vault (Mac’s conflicted copy 2026-12-27).json"))
        try await a.sync(with: store)
        #expect(a.secrets.map(\.path) == ["from-a", "from-b"])
        let stored = try #require(try await store.read())
        #expect(try Vault(data: stored.data, password: password).secrets == a.secrets)
        try await a.sync(with: store)
        #expect(try await store.read()?.version == stored.version)
    }
}

@Suite struct Sharing {
    @Test func foldersAndReadableSecrets() throws {
        var a = try makeVault()
        #expect(throws: VaultError.invalidPath) { try a.setShared("", true) }
        try a.setShared("never", false)
        #expect(!a.holdsSecrets && a.sharedFolders.isEmpty)
        try a.setShared("myapp/staging", true)
        #expect(a.holdsSecrets)
        let id = try a.addSecret(at: "myapp/staging/db", .object([]))
        #expect(!a.secrets[0].isReadableByAgents)
        var b = a
        try b.setReadableByAgents(id, true)
        try b.setSecret(id, to: json(#"{"n":1}"#))
        try b.setShared("myapp/staging", false)
        try b.setShared("other", true)
        let isNews = try a.merge(b.data())
        #expect(!isNews)
        #expect(a.sharedFolders == ["other"] && b.sharedFolders == ["other"])
        #expect(a.secrets == b.secrets && a.secrets[0].isReadableByAgents)
        let opened = try Vault(data: a.data(), password: password)
        #expect(opened.sharedFolders == ["other"] && opened.secrets[0].isReadableByAgents)
        // Neither shows in the file.
        #expect(!String(decoding: try a.data(), as: UTF8.self).contains("other"))
    }

    @Test func hostsAndGuardedKeys() throws {
        var a = try makeVault(["one"])
        #expect(!a.holdsSecrets)
        try a.setAsksFirst(a.items[0].id, true)
        #expect(a.holdsSecrets && a.items[0].asksFirst)
        var b = a
        try b.setAsksFirst(b.items[0].id, false)
        try a.setSharedHost("web", true)
        #expect(try b.merge(a.data()) && a.merge(b.data()) == false)
        #expect(b.sharedHosts == ["web"] && b.sharedFolders.isEmpty && !b.items[0].asksFirst && !a.items[0].asksFirst)
        try b.setSharedHost("web", false)
        _ = try a.merge(b.data())
        #expect(a.sharedHosts.isEmpty)
    }

    @Test func theStricterOfTwoDecisionsCounts() {
        let open = Share(folder: "a", isShared: true, changed: 5), closed = Share(folder: "a", isShared: false, changed: 5)
        #expect(Share.merged([open], [closed]) == [closed] && Share.merged([closed], [open]) == [closed])
        #expect(Share.merged([closed], [Share(folder: "a", isShared: true, changed: 6)]).first?.isShared == true)
    }
}

private struct Numbers: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

@Suite struct Importing {
    private func fields(_ text: String) throws -> [String: JSONValue] {
        Dictionary(uniqueKeysWithValues: try SecretImport(text).value.fields!.map { ($0.name, $0.value) })
    }

    @Test func envFiles() throws {
        let text = """
        # comment
        PLAIN=value
        export EXPORTED = spaced\u{20}
        HASH=pass#word # a comment
        EMPTY=
        NOTHING= # only a comment
        SINGLE='a\\n$B "c"' # after
        DOUBLE="a\\n\\"b\\" \\$C \\d"
        URL=postgres://u:p=1@h/db?x=y
        KEY="-----BEGIN-----
        abc
        -----END-----"
        PLAIN=last
        """
        let found = try fields(text)
        #expect(found == [
            "PLAIN": .string("last"), "EXPORTED": .string("spaced"), "HASH": .string("pass#word"), "EMPTY": .string(""), "NOTHING": .string(""),
            "SINGLE": .string("a\\n$B \"c\""), "DOUBLE": .string("a\n\"b\" $C \\d"), "URL": .string("postgres://u:p=1@h/db?x=y"), "KEY": .string("-----BEGIN-----\nabc\n-----END-----"),
        ])
        #expect(try SecretImport(text).source == .env)
        #expect(try fields("A=1\r\nB=\"2\"\r\n") == ["A": .string("1"), "B": .string("2")])
        #expect(try fields("\u{FEFF}A=1") == ["A": .string("1")])
    }

    @Test func brokenFilesNameTheLine() {
        #expect(throws: ImportError.line(3)) { try SecretImport("A=\"1\n2\"\nnot a setting") }
        #expect(throws: ImportError.openQuote(2)) { try SecretImport("A=1\nB=\"2\nC=3") }
        #expect(throws: ImportError.line(1)) { try SecretImport("A='it's'") }
        #expect(throws: ImportError.empty) { try SecretImport(" \n") }
        #expect(throws: ImportError.empty) { try SecretImport("# nothing\n") }
        #expect(throws: ImportError.notAnObject) { try SecretImport("[1]") }
        #expect(throws: ImportError.json(JSONError(line: 2, reason: "Text needs double quotes around it."))) { try SecretImport("{\n\"a\": b}") }
    }

    /// Shortened from what `vault kv get -format=json` of version 1.20.4 printed.
    @Test func hashiCorpVault() throws {
        let inner = #"{"big":12345678901234567890,"host":"db.example","replica":{"host":"r.example"},"tags":["a","b"]}"#
        func answer(_ data: String) -> String { #"{"request_id":"3115859f","lease_id":"","lease_duration":0,"renewable":false,"data":\#(data),"warnings":null,"mount_type":"kv"}"# }
        func second(_ data: String) -> String { answer(#"{"data":\#(data),"metadata":{"created_time":"2026-12-27T05:54:54Z","custom_metadata":null,"deletion_time":"","destroyed":false,"version":1}}"#) }
        for text in [answer(inner), second(inner)] {
            let found = try SecretImport(text)
            #expect(found.source == .hashiCorp && found.value.compact == inner)
        }
        #expect(throws: ImportError.deletedInVault) { try SecretImport(second("null")) }
        // The same names in someone's own JSON mean nothing.
        #expect(try SecretImport(#"{"data":{"data":{"a":1}}}"#).source == .json)
    }
}

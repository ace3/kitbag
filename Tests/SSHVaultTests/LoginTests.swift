import Foundation
import Testing
@testable import SSHVault

@Suite struct Logins {
    private func makeVault() throws -> Vault { try Vault(newWithPassword: "only for this test", iterations: 600_000) }
    private let github = Login.Content(title: "GitHub", username: "ann", password: "p1", websites: ["github.com"], codeKey: "JBSWY3DPEHPK3PXP", fields: [.init(name: "PIN", value: "1234", isHidden: true)])

    @Test func savedEncryptedWithOlderVersions() throws {
        var vault = try makeVault()
        #expect(!vault.holdsLogins)
        let id = try vault.addLogin(github)
        for number in 2...12 {
            var content = github
            content.password = "p\(number)"
            try vault.setLogin(id, to: content)
            try vault.setLogin(id, to: content)
        }
        let data = try vault.data()
        #expect(!String(decoding: data, as: UTF8.self).contains("GitHub"))
        let login = try #require(try Vault(data: data, password: "only for this test").logins.first)
        #expect(login.content.password == "p12" && login.history.map(\.content.password) == (3...12).reversed().map { "p\($0)" })
        #expect(vault.holdsLogins && vault.holdsSecrets)
        var large = github
        large.notes = String(repeating: "x", count: Login.maximumSize)
        #expect(throws: VaultError.tooLarge) { try vault.addLogin(large) }
    }

    @Test func twoMacs() throws {
        var a = try makeVault(), empty = a
        let id = try a.addLogin(github)
        #expect(try empty.merge(a.data()) == false && empty.logins == a.logins)
        var b = a, content = github
        content.password = "from a"
        try a.setLogin(id, to: content)
        content.password = "from b"
        try b.setLogin(id, to: content)
        let other = try b.addLogin(.init(title: "Bank"))
        _ = try a.merge(b.data())
        _ = try b.merge(a.data())
        #expect(a.logins == b.logins && a.logins.map(\.content.title) == ["Bank", "GitHub"])
        // Neither edit is lost.
        #expect(Set(a.logins[1].history.map(\.content.password)) == ["p1", "from a", "from b"])
        try a.deleteLogin(other)
        _ = try b.merge(a.data())
        #expect(b.logins.count == 1)
        #expect(throws: VaultError.noSecret) { try b.setLogin(other, to: github) }
    }

    @Test func sharingWithAgents() throws {
        var a = try makeVault()
        let id = try a.addLogin(github)
        try a.setLogin(id, readableByAgents: true)
        #expect(!a.logins[0].isReadableByAgents)
        try a.setLogin(id, sharedWithAgents: true)
        #expect(a.logins[0].isShared && a.logins[0].isReadableByAgents)
        try a.setLogin(id, sharedWithAgents: false)
        try a.setLogin(id, sharedWithAgents: true)
        #expect(!a.logins[0].isReadableByAgents)

        let secret = a.logins[0].asSecret(at: Date(timeIntervalSince1970: 59))
        #expect(secret.path == "login:github-\(id.uuidString.prefix(4).lowercased())" && !Secret.isValidPath(secret.path))
        #expect(secret.value.fields?.map(\.name) == ["username", "password", "code", "PIN"])
        #expect(secret.value["password"] == .string("p1"))

        // Of two decisions at one moment, the stricter one.
        let given = Login.Permission(isGiven: true, since: 5), taken = Login.Permission(isGiven: false, since: 5)
        #expect(given.merged(with: taken) == taken && taken.merged(with: given) == taken)
    }

    // MARK: Websites

    @Test(arguments: [
        ("github.com", "https://github.com/login"), ("github.com", "https://gist.github.com/"), ("https://www.github.com/x", "https://github.com"),
        ("GitHub.com ", "https://www.github.com"), ("nas.local:5001", "https://nas.local:5001/a"), ("http://nas.local:5000", "http://nas.local:5000/a"),
        ("localhost:3000", "http://localhost:3000/"), ("http://old.example", "http://old.example/"), ("münchen.de", "https://xn--mnchen-3ya.de/"), ("192.168.1.1", "https://192.168.1.1/"),
    ])
    func pagesOfTheSite(_ saved: String, _ page: String) throws { #expect(try #require(Website(saved)).covers(page)) }

    @Test(arguments: [
        ("github.com", "https://github.com.evil.example/"), ("github.com", "https://notgithub.com/"), ("github.com", "http://github.com/"), ("gist.github.com", "https://github.com/"),
        ("me.github.io", "https://you.github.io/"), ("com", "https://github.com/"), ("github.com", "https://github.com:8443/"), ("github.com", "https://github.com@evil.example/"),
        ("1.1", "https://10.1.1.1/"), ("github.com", "chrome://github.com/"), ("github.com", "file:///github.com"), ("github.com", "github.com"), ("github.com", "https://xn--gthub-n4a.com/"),
    ])
    func otherPages(_ saved: String, _ page: String) { #expect(Website(saved)?.covers(page) != true) }

    @Test func textForANewLogin() {
        #expect(Website("https://www.github.com/login?x=1")?.text == "github.com")
        #expect(Website("http://nas.local:5000/")?.text == "http://nas.local:5000")
        #expect(Website("") == nil && Website("mailto:a@b.c") == nil)
    }

    // MARK: One-time codes

    /// From RFC 6238, appendix B.
    @Test(arguments: [(59, "94287082", "46119246", "90693936"), (1_111_111_109, "07081804", "68084774", "25091201"), (20_000_000_000, "65353130", "77737706", "47863826")])
    func codesOfTheStandard(_ time: Int, _ sha1: String, _ sha256: String, _ sha512: String) {
        for (algorithm, length, expected) in [(OneTimeCode.Algorithm.sha1, 20, sha1), (.sha256, 32, sha256), (.sha512, 64, sha512)] {
            let key = Data(String(repeating: "1234567890", count: 7).utf8.prefix(length))
            #expect(OneTimeCode(key: key, digits: 8, period: 30, algorithm: algorithm).code(at: Date(timeIntervalSince1970: Double(time))) == expected)
        }
    }

    @Test func keysAsSitesShowThem() throws {
        let moment = Date(timeIntervalSince1970: 59), plain = try #require(OneTimeCode("GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"))
        #expect(plain.code(at: moment) == "287082" && plain.secondsLeft(at: moment) == 1)
        #expect(OneTimeCode("gezd gnbv gy3t qojq gezd gnbv gy3t qojq") == plain)
        #expect(OneTimeCode("otpauth://totp/Example:ann?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&issuer=Example") == plain)
        let other = try #require(OneTimeCode("otpauth://totp/x?secret=GEZDGNBVGY3TQOJQ&digits=8&period=60&algorithm=SHA256"))
        #expect(other.digits == 8 && other.period == 60 && other.algorithm == .sha256)
    }

    @Test(arguments: ["", "abc", "not base32!!", "1890 1890 1890", "otpauth://hotp/x?secret=GEZDGNBVGY3TQOJQ&counter=1", "otpauth://totp/x", "otpauth://totp/x?secret=GEZDGNBVGY3TQOJQ&digits=99", "otpauth://totp/x?secret=GEZDGNBVGY3TQOJQ&period=0"])
    func notAKey(_ text: String) { #expect(OneTimeCode(text) == nil) }

    @Test func madePasswords() {
        var maker = PasswordMaker(), seen: Set<String> = []
        for length in [8, 20, 64] {
            maker.length = length
            for _ in 0..<50 {
                let password = maker.make()
                #expect(password.count == length && password.contains(where: \.isUppercase) && password.contains(where: \.isLowercase) && password.contains(where: \.isNumber))
                #expect(password.contains { !$0.isLetter && !$0.isNumber } && seen.insert(password).inserted)
            }
        }
        maker.hasSymbols = false
        #expect(maker.make().allSatisfy { $0.isLetter || $0.isNumber })
    }

    // MARK: Import

    @Test func fromOtherManagers() throws {
        let one = try LoginImport("\u{FEFF}Title,Url,Username,Password,OTPAuth,Favorite,Archived,Tags,Notes\r\nGitHub,https://github.com/login,ann,\"a,\"\"b\"\"\",otpauth://totp/x?secret=GEZDGNBVGY3TQOJQ,true,false,work,\"two\r\nlines\"\r\n")
        #expect(one.logins == [.init(title: "GitHub", username: "ann", password: "a,\"b\"", websites: ["https://github.com/login"], codeKey: "otpauth://totp/x?secret=GEZDGNBVGY3TQOJQ", notes: "two\r\nlines", fields: [.init(name: "Tags", value: "work", isHidden: false)])])
        let last = try LoginImport("url,username,password,totp,extra,name,grouping,fav\nhttps://a.example,bob,x,,,A,,0\nhttp://sn,,,,my note,Note,,0\n")
        #expect(last.logins == [.init(title: "A", username: "bob", password: "x", websites: ["https://a.example"]), .init(title: "Note", notes: "my note")])
        let chrome = try LoginImport("name,url,username,password,note,PIN\n,https://www.b.example/x,eve,y,,42\n")
        #expect(chrome.logins == [.init(title: "b.example", username: "eve", password: "y", websites: ["https://www.b.example/x"], fields: [.init(name: "PIN", value: "42", isHidden: true)])])
        #expect(chrome.new(besides: chrome.logins).isEmpty && one.new(besides: chrome.logins).count == 1)
    }

    @Test func filesThatArentExports() {
        #expect(throws: LoginImport.Problem.empty) { try LoginImport("") }
        #expect(throws: LoginImport.Problem.empty) { try LoginImport("name,password\n") }
        #expect(throws: LoginImport.Problem.unknownColumns) { try LoginImport("a,b\n1,2") }
        #expect(throws: LoginImport.Problem.openQuote) { try LoginImport("name,password\nx,\"y") }
    }
}

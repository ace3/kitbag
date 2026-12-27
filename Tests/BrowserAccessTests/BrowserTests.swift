import AgentAccess
import Foundation
import Testing
@testable import BrowserAccess
@testable import SSHVault

private actor Host: BrowserHost {
    var stored: Vault
    var isLocked = false, copied: [String] = [], unlocks = 0

    init() throws {
        stored = try Vault(newWithPassword: "only for this test", iterations: 600_000)
        try stored.addLogin(.init(title: "GitHub", username: "ann", password: "secret-1", websites: ["github.com"], codeKey: "GEZDGNBVGY3TQOJQ"))
        try stored.addLogin(.init(title: "Gist", username: "bob", password: "secret-2", websites: ["gist.github.com"]))
        try stored.addLogin(.init(title: "Bank", username: "ann", password: "secret-3", websites: ["bank.example"]))
    }

    func lock() { isLocked = true }
    func logins() -> [Login]? { isLocked ? nil : stored.logins }
    func add(_ content: Login.Content) throws { try stored.addLogin(content) }
    func copy(_ text: String) { copied.append(text) }
    func showUnlock() { unlocks += 1 }
}

@Suite struct Extension {
    private func ask(_ host: Host, _ request: String, _ fields: [String: String]) async throws -> JSONValue {
        let answer = await BrowserService(host: host).answer(request, .object(fields.map { .init($0.key, .string($0.value)) }))
        return answer.isError ? .object([.init("error", .string(answer.text))]) : try JSONValue(parsing: answer.text)
    }

    private func titles(_ value: JSONValue) -> [JSONValue?] { if case .array(let all)? = value["logins"] { all.map { $0["title"] } } else { [] } }

    @Test func aPageSeesOnlyItsOwnLogins() async throws {
        let host = try Host(), found = try await ask(host, "logins", ["url": "https://gist.github.com/ann"])
        #expect(titles(found) == [.string("Gist"), .string("GitHub")])
        #expect(!found.compact.contains("secret-"))
        #expect(titles(try await ask(host, "logins", ["url": "https://github.com/"])) == [.string("GitHub")])
        #expect(titles(try await ask(host, "logins", ["url": "https://github.com.evil.example/"])) == [])
        for page in ["chrome://settings", "about:blank", "github.com", ""] { #expect(try await ask(host, "logins", ["url": page])["error"] != nil) }
    }

    @Test func valuesOnlyForTheRightPage() async throws {
        let host = try Host(), github = try #require(await host.stored.logins.first { $0.content.title == "GitHub" }).id.uuidString
        let filled = try await ask(host, "fill", ["url": "https://github.com/login", "id": github])
        #expect(filled["username"] == .string("ann") && filled["password"] == .string("secret-1"))
        guard case .string(let code)? = filled["code"] else { Issue.record("no code"); return }
        #expect(code.count == 6)
        for request in ["fill", "copy"] {
            let refused = try await ask(host, request, ["url": "https://evil.example/", "id": github, "field": "password"])
            #expect(refused["error"] != nil && !refused.compact.contains("secret-1"))
        }
        // Copied by the app, so the browser never has it.
        #expect(try await ask(host, "copy", ["url": "https://github.com/", "id": github, "field": "password"]) == .object([]))
        #expect(await host.copied == ["secret-1"])
        await host.lock()
        #expect(try await ask(host, "fill", ["url": "https://github.com/login", "id": github]) == .object([.init("state", .string("locked"))]))
        _ = try await ask(host, "unlock", [:])
        #expect(await host.unlocks == 1)
    }

    @Test func aNewLogin() async throws {
        let host = try Host()
        let made = try await ask(host, "add", ["url": "http://nas.local:5000/signup?x", "title": " ", "username": "ann", "password": ""])
        let saved = try #require(await host.stored.logins.first { $0.content.title == "nas.local" }).content
        #expect(saved.websites == ["http://nas.local:5000"] && saved.password.count == 20 && made["password"] == .string(saved.password))
        #expect(try await ask(host, "add", ["url": "http://nas.local:5000/", "title": "", "username": "ANN", "password": "x"])["error"] != nil)
        #expect(await host.stored.logins.count == 4)
    }

    @Test func messagesHaveTheirLengthFirst() throws {
        let value = try JSONValue(parsing: #"{"request":"logins","url":"https://ü.example"}"#)
        var data = BrowserLink.message(value)
        func read(_ count: Int) -> Data? {
            defer { data = data.dropFirst(count) }
            return Data(data.prefix(count))
        }
        #expect(BrowserLink.readMessage(read) == value)
        #expect(BrowserLink.readMessage(read) == nil)
        data = Data([0xFF, 0xFF, 0xFF, 0x7F]) + Data("{}".utf8)
        #expect(BrowserLink.readMessage(read) == nil)
        data = Data([9, 0, 0, 0]) + Data("{}".utf8)
        #expect(BrowserLink.readMessage(read) == nil)
    }

    @Test func theManifestAllowsOnlyOurExtension() throws {
        let manifest = try JSONValue(parsing: BrowserLink.manifestText(helper: "/A \"b\"/helper"))
        #expect(manifest["allowed_origins"] == .array([.string(BrowserLink.origin)]) && manifest["path"] == .string("/A \"b\"/helper"))
    }

    /// This test is no helper of the app, and nothing that Chrome started.
    @Test func otherProgramsAreRefused() async throws {
        let path = "/tmp/sshe-\(UUID().uuidString.prefix(8))/s"
        defer { try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent) }
        let own = try #require(Bundle.main.executablePath)
        for (helper, checksBrowser, isAllowed) in [("/not/this", false, false), (own, true, false), (own, false, true)] {
            let listener = try AgentListener(path: path, accepts: { BrowserLink.isFromChrome($0, helper: helper, checksBrowser: checksBrowser) }) { _, _, _ in .init(text: "{}", isError: false) }
            #expect(await AgentSocket.call(path, client: "Test", tool: "logins", arguments: .object([])).isError == !isAllowed)
            listener.stop()
            try await Task.sleep(for: .milliseconds(100))
        }
    }
}

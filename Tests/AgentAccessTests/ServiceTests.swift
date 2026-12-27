import Foundation
import SSHRuntime
import Testing
@testable import AgentAccess
@testable import SSHVault

func json(_ text: String) throws -> JSONValue { try JSONValue(parsing: text) }

final class TestFolder {
    /// Short, because a socket's path may have only 104 characters.
    let path: String
    init() throws {
        let path = "/private/tmp/ssheditor-\(UUID().uuidString.prefix(8))"
        self.path = path
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    }
    deinit { try? FileManager.default.removeItem(atPath: path) }
}

/// Stands in for the app: a real vault, and answers prepared by the test.
actor TestHost: AgentHost {
    var stored: Vault
    var isLocked = false
    var decisions: [Decision] = []
    private(set) var asked: [Approval] = []
    private(set) var entries: [AgentLog.Entry] = []
    private(set) var unlockWishes = 0
    /// Runs while the question is open.
    var meanwhile: (@Sendable (TestHost) async -> Void)?

    init() throws {
        stored = try Vault(newWithPassword: "only for this test", iterations: 600_000)
        try stored.addSecret(at: "myapp/staging/db", json(#"{"user":"app","password":"hunter2-hunter2","port":5432,"replica":{"host":"r.example"},"hosts":["h0","h1"],"a.b":"dotted","none":null}"#))
        try stored.addSecret(at: "myapp/stagingx/db", json(#"{"password":"other-password"}"#))
        try stored.addSecret(at: "private/bank", json(#"{"password":"bank-password"}"#))
        try stored.setShared("myapp/staging", true)
    }

    func set(_ decisions: Decision...) { self.decisions = decisions }
    func set(meanwhile: (@Sendable (TestHost) async -> Void)?) { self.meanwhile = meanwhile }
    func lock() { isLocked = true }
    func unlock() { isLocked = false }
    func change(_ edit: @Sendable (inout Vault) throws -> Void) throws { try edit(&stored) }

    func vault() -> VaultAccess { isLocked ? .locked : .open(secrets: stored.secrets, sharedFolders: stored.sharedFolders) }
    func ask(_ approval: Approval) async -> Decision {
        asked.append(approval)
        await meanwhile?(self)
        return decisions.isEmpty ? .unanswered : decisions.removeFirst()
    }
    func add(path: String, value: JSONValue) throws { try stored.addSecret(at: path, value) }
    func wantsUnlock(client: String) { unlockWishes += 1 }
    private var config: String?
    private var keys: [VaultItem] = []
    func serve(_ config: String, _ keys: [VaultItem]) { (self.config, self.keys) = (config, keys) }
    func hosts() -> [String] { stored.sharedHosts }
    func target(of host: String) async throws -> (RemoteTarget, keys: [VaultItem]) { (try await RemoteTarget.find(host, configPath: config, home: "/h"), keys) }
    func log(_ entry: AgentLog.Entry) {
        entries.removeAll { $0.id == entry.id }
        entries.append(entry)
    }
}

@Suite struct Service {
    let host: TestHost, service: AgentService, folder: TestFolder
    init() throws {
        host = try TestHost()
        folder = try TestFolder()
        service = AgentService(host: host, home: folder.path)
    }

    private func run(_ command: String, _ secrets: String = #"{"DB_PASSWORD":"myapp/staging/db#password"}"#) async throws -> AgentService.Answer {
        await service.answer(client: "Test", tool: "run_command", arguments: .object([.init("command", .string(command)), .init("directory", .string(folder.path)), .init("secrets", try json(secrets))]))
    }

    @Test func onlySharedNamesAreListed() async throws {
        let answer = await service.answer(client: "Test", tool: "list_secrets", arguments: .object([]))
        #expect(!answer.isError)
        let list = try json(answer.text)
        #expect(list == (try json(#"{"secrets":[{"path":"myapp/staging/db","fields":["user","password","port","replica.host","hosts","a.b","none"],"can_be_read":false}]}"#)))
        #expect(await host.asked.isEmpty)
        try await host.change { try $0.setShared("myapp/staging", false) }
        let none = await service.answer(client: "Test", tool: "list_secrets", arguments: .object([]))
        #expect(none.text.hasPrefix("No secrets are shared"))
    }

    @Test func aCommandGetsTheSecretAndTheAgentDoesNot() async throws {
        await host.set(.allowed(remember: false))
        let answer = try await run(#"echo "got $DB_PASSWORD on $PORT at $REPLICA"; printf %s "$ALL"; [ ${#DB_PASSWORD} = 15 ] && pwd; exit 3"#,
                                   #"{"DB_PASSWORD":"myapp/staging/db#password","PORT":"myapp/staging/db#port","REPLICA":"myapp/staging/db#replica.host","ALL":"myapp/staging/db"}"#)
        #expect(!answer.isError)
        #expect(answer.text.hasPrefix("Exit code 3\n\ngot ‹hidden› on ‹hidden› at ‹hidden›\n"))
        #expect(answer.text.contains(folder.path) && !answer.text.contains("hunter2"))
        let entry = try #require(await host.entries.last)
        #expect(entry.outcome == .approved && entry.detail == "Exit code 3" && entry.client == "Test")
        #expect(entry.secrets.contains("DB_PASSWORD ← myapp/staging/db#password"))
    }

    /// Not there and not shared sound the same, and nobody is asked.
    @Test func otherSecretsStayOutOfReach() async throws {
        for path in ["private/bank", "myapp/stagingx/db", "myapp/staging", "not/there"] {
            let answer = try await run("true", #"{"A":"\#(path)#password"}"#)
            #expect(answer == .init(text: "No secret called “\(path)” is shared with agents. list_secrets shows those that are.", isError: true))
        }
        #expect(try await run("true", #"{"A":"myapp/staging/db#nope"}"#).text == "“myapp/staging/db” has no field “nope”.")
        #expect(try await run("true", #"{"A":"myapp/staging/db#none"}"#).isError)
        #expect(await host.asked.isEmpty)
    }

    @Test func rememberingIsForTheExactRequest() async throws {
        await host.set(.allowed(remember: true))
        #expect(try await !run("echo a").isError)
        #expect(try await !run("echo a").isError)
        #expect(await host.asked.count == 1)
        #expect(await host.entries.map(\.outcome) == [.approved, .remembered])
        #expect(try await run("echo a ").isError)
        #expect(try await run("echo a", #"{"DB_PASSWORD":"myapp/staging/db#user"}"#).isError)
        #expect(await host.asked.count == 3)
        await service.forget()
        #expect(try await run("echo a").isError)
        #expect(await host.asked.count == 4)
        // Remembered or not, a folder that is no longer shared is closed.
        await host.set(.allowed(remember: true))
        _ = try await run("echo b")
        try await host.change { try $0.setShared("myapp/staging", false) }
        #expect(try await run("echo b").isError)
    }

    @Test func lockingWhileAskingEndsTheApproval() async throws {
        await host.set(.allowed(remember: true))
        await host.set(meanwhile: { [service] in await $0.lock(); await service.forget() })
        #expect(try await run("echo a").isError)
        await host.set(meanwhile: nil)
        await host.unlock()
        #expect(try await run("echo a").text.hasPrefix("The user didn’t answer"))
        #expect(await host.asked.count == 2)
    }

    @Test func aDeniedRequestIsNotAskedAgain() async throws {
        await host.set(.denied, .allowed(remember: false))
        #expect(try await run("touch made").text == "The user denied this.")
        #expect(try await run("touch made").text.hasPrefix("The user has just denied this."))
        #expect(await host.asked.count == 1)
        #expect(!FileManager.default.fileExists(atPath: folder.path + "/made"))
        #expect(await host.entries.map(\.outcome) == [.denied, .denied])
    }

    /// What was allowed a moment ago may not be any more when the person clicks.
    @Test func whatChangesWhileAskingCounts() async throws {
        await host.set(.allowed(remember: false), .allowed(remember: false))
        await host.set(meanwhile: { try? await $0.change { try $0.setShared("myapp/staging", false) } })
        #expect(try await run("touch made").isError)
        try await host.change { try $0.setShared("myapp/staging", true) }
        await host.set(meanwhile: { await $0.lock() })
        #expect(try await run("touch made").text.hasPrefix("The vault is locked."))
        #expect(!FileManager.default.fileExists(atPath: folder.path + "/made"))
        #expect(await host.entries.map(\.outcome) == [.refused, .locked])
        #expect(await host.unlockWishes == 1)
    }

    @Test func readingNeedsTheMarkAndAnAnswerEachTime() async throws {
        let ask = { [service] in await service.answer(client: "Test", tool: "read_secret", arguments: .object([.init("secret", .string("myapp/staging/db#password"))])) }
        #expect(await ask().text.hasPrefix("Agents can’t read this secret."))
        #expect(await host.asked.isEmpty)
        try await host.change { try $0.setReadableByAgents($0.secrets.first { $0.path == "myapp/staging/db" }!.id, true) }
        await host.set(.allowed(remember: true), .allowed(remember: true))
        #expect(await ask() == .init(text: "hunter2-hunter2", isError: false))
        #expect(await ask().text == "hunter2-hunter2")
        #expect(await host.asked.count == 2)
    }

    @Test func addingOnlyNewOnes() async throws {
        let add = { [service] (path: String) in
            await service.answer(client: "Test", tool: "add_secret", arguments: .object([.init("path", .string(path)), .init("fields", .object([.init("user", .string("app"))])), .init("random_fields", .array([.string("password")]))]))
        }
        #expect(await add("elsewhere/redis").isError)
        #expect(await add("myapp/staging/db").text.contains("already there"))
        #expect(await host.asked.isEmpty)
        await host.set(.allowed(remember: false))
        let answer = await add("myapp/staging/redis")
        let secret = try #require(await host.stored.secrets.first { $0.path == "myapp/staging/redis" })
        guard case .string(let made)? = secret.value["password"] else { Issue.record("no password"); return }
        #expect(made.wholeMatch(of: /[A-Za-z0-9]{32}/) != nil && !answer.text.contains(made))
        #expect(secret.value["user"] == .string("app") && !secret.isReadableByAgents)
        guard case .add(_, let given, let random)? = await host.asked.first?.kind else { Issue.record("not asked"); return }
        #expect(given == ["user"] && random == ["password"])
    }

    @Test func aLockedVaultFailsAtOnce() async throws {
        await host.lock()
        for (tool, arguments) in [("list_secrets", "{}"), ("read_secret", #"{"secret":"a#b"}"#), ("add_secret", #"{"path":"a/b","fields":{"a":"b"}}"#)] {
            #expect(await service.answer(client: "Test", tool: tool, arguments: try json(arguments)).text.hasPrefix("The vault is locked."))
        }
        #expect(await host.asked.isEmpty)
        #expect(await host.entries.allSatisfy { $0.outcome == .locked })
    }

    @Test func badRequestsNeverReachThePerson() async throws {
        for command in ["", "echo \u{202E}abc", "echo a\u{200B}b", "echo \u{1B}[2J", "echo a\rb", "echo\u{A0}a", String(repeating: "a", count: 9000)] { #expect(try await run(command).isError) }
        for secrets in ["{}", "[]", #"{"A B":"myapp/staging/db#user"}"#, #"{"A":1}"#, #"{"A":"../x#y"}"#, #"{"A":"myapp/staging/db#"}"#] { #expect(try await run("true", secrets).isError) }
        for (tool, arguments) in [("run_command", #"{"command":"a","directory":"relative","secrets":{"A":"a#b"}}"#), ("run_command", #"{"command":"a","directory":"/not/there","secrets":{"A":"a#b"}}"#),
                                  ("list_secrets", #"{"all":true}"#), ("delete_secret", "{}"), ("add_secret", #"{"path":"myapp/staging/x"}"#), ("add_secret", #"{"path":"myapp/staging/x","fields":{"a":"b"},"random_fields":["a"]}"#)] {
            #expect(await service.answer(client: "Test", tool: tool, arguments: try json(arguments)).isError)
        }
        #expect(await host.asked.isEmpty)
    }

    @Test func aLinkIsShownAsWhereItLeads() throws {
        try FileManager.default.createSymbolicLink(atPath: folder.path + "/link", withDestinationPath: "/usr/bin")
        guard case .run(let command) = try AgentRequest(tool: "run_command", arguments: json(#"{"command":"ls","directory":"\#(folder.path)/link","secrets":{"A":"a#b"}}"#)) else { return }
        #expect(command.folder == "/usr/bin")
    }

    @Test func references() throws {
        let value = try json(#"{"a.b":{"c":"1"},"a":{"b":{"c":"2"},"list":[{"x":"3"}]},"é":"4"}"#)
        func find(_ field: String) throws -> JSONValue? { try SecretReference("p#\(field)").value(in: value) }
        #expect(try find("a.b.c") == .string("1"))
        #expect(try find("a.list.0.x") == .string("3"))
        #expect(try find("é") == .string("4"))
        for none in ["a.list.1", "a.list.-1", "a.list.0.x.y", "b", "a."] { #expect(try find(none) == nil) }
        for bad in ["", "#a", "p#", "/p#a", "p q#a", "p#a\u{202E}"] { #expect(throws: AgentError.self) { try SecretReference(bad) } }
    }

    @Test func theLogKeepsNoSecretAndForgets() throws {
        let log = AgentLog(file: URL(fileURLWithPath: folder.path + "/a/log.jsonl")), now = Date()
        #expect(log.entries().isEmpty)
        try log.add(.init(date: now.addingTimeInterval(-91 * 86400), client: "old", tool: "x", outcome: .denied))
        try log.add(.init(client: "Test", tool: "run_command", command: "curl --token abcdef $A\nsecond", outcome: .approved, detail: "Exit code 0"))
        try log.add(.init(client: "Test", tool: "list_secrets", outcome: .answered))
        #expect(log.entries().map(\.tool) == ["list_secrets", "run_command"])
        var twice = AgentLog.Entry(client: "Test", tool: "run_command", outcome: .approved, detail: "Started")
        try log.add(twice)
        twice.detail = "Exit code 1"
        try log.add(twice)
        #expect(log.entries().count == 3 && log.entries()[0].detail == "Exit code 1")
        let text = try String(contentsOfFile: folder.path + "/a/log.jsonl", encoding: .utf8)
        #expect(!text.contains("abcdef") && text.contains("\"old\""))
        try log.prune()
        #expect(try !String(contentsOfFile: folder.path + "/a/log.jsonl", encoding: .utf8).contains("\"old\""))
        #expect(log.entries().count == 3)
        #expect(try FileManager.default.attributesOfItem(atPath: folder.path + "/a/log.jsonl")[.posixPermissions] as? Int == 0o600)
        try log.clear()
        #expect(log.entries().isEmpty)
    }
}

@Suite struct Hiding {
    @Test func commonForms() throws {
        let value = "p@ss/w\"ord+1 é'x", hide = Redactor([.string(value)])
        func isHidden(_ text: String) -> Bool { let shown = hide.hide(in: text); return shown.contains(Redactor.mark) && !shown.contains("ss/w") }
        #expect(hide.hide(in: "a \(value) b \(value)") == "a ‹hidden› b ‹hidden›")
        #expect(isHidden(JSONValue.string(value).compact))
        #expect(isHidden(String(decoding: try JSONSerialization.data(withJSONObject: [value]), as: UTF8.self)))
        #expect(isHidden("https://u:\(value.addingPercentEncoding(withAllowedCharacters: .alphanumerics.intersection(.init(charactersIn: "a"..."z")).union(.init(charactersIn: "0123456789._~-")))!)@h/"))
        let hex = Data(value.utf8).map { String(format: "%02X", $0) }.joined()
        #expect(hide.hide(in: hex) == "‹hidden›")
        #expect(hide.hide(in: "nothing here") == "nothing here")
    }

    /// Wherever the value sits in a longer text, as in a Basic authorization header.
    @Test(arguments: 0..<7) func base64InALongerText(_ offset: Int) {
        let value = "correct-horse-battery?>~", bytes = String(repeating: "u", count: offset) + value + String(repeating: "z", count: offset % 4)
        let encoded = Data(bytes.utf8).base64EncodedString(), hide = Redactor([.string(value)])
        for form in [encoded, encoded.replacing("+", with: "-").replacing("/", with: "_")] {
            let shown = hide.hide(in: "Basic \(form)")
            // What is left at the edges is shared with the neighbors and gives away at most one letter's worth.
            #expect(shown.contains(Redactor.mark) && shown.count <= "Basic ‹hidden›".count + offset * 2 + 12)
            #expect(!shown.contains(form.dropFirst(12).prefix(8)))
        }
    }

    @Test func linesListsAndShortValues() throws {
        let key = "-----BEGIN KEY-----\nabcdefghijklmnop\nqrstuvwxyz012345\n-----END KEY-----\n"
        #expect(!Redactor([.string(key)]).hide(in: "  1: abcdefghijklmnop\n  2: qrstuvwxyz012345").contains("abcdef"))
        let nested = Redactor([try json(#"{"a":{"b":["inner-value"]},"n":123456,"yes":true,"s":"db"}"#)])
        #expect(nested.hide(in: "inner-value 123456 true db") == "‹hidden› ‹hidden› true db")
        // The longer of two values that overlap leaves no rest.
        #expect(Redactor([.string("secret"), .string("secret-longer")]).hide(in: "secret-longer secret") == "‹hidden› ‹hidden›")
        #expect(Redactor([.string("    ")]).hide(in: "a b") == "a b")
    }

    @Test func longOutputKeepsBothEnds() {
        let text = "start" + String(repeating: "x", count: 100_000) + "end", shown = AgentService.shortened(text, isCut: true)
        #expect(shown.hasPrefix("start") && shown.contains("end\n[The output was longer") && shown.contains("[40008 characters left out]"))
        #expect(AgentService.shortened("", isCut: false) == "(no output)")
    }
}

@Suite struct Running {
    private func run(_ line: String, _ timeout: Duration = .seconds(20)) async throws -> ShellRunner.Result {
        try await ShellRunner.run(line, in: "/private/tmp", environment: ShellRunner.baseEnvironment(home: "/private/tmp/ssheditor-none").merging(["A": "a b"]) { $1 }, timeout: timeout)
    }
    private func isAlive(_ pid: String) -> Bool { kill(pid_t(pid.trimmingCharacters(in: .whitespacesAndNewlines))!, 0) == 0 }

    @Test func outputAndEnd() async throws {
        let result = try await run("echo \"$A\"; echo err >&2; pwd; cat; echo $HOME; exit 7")
        #expect(result.end == .exited(7))
        #expect(String(decoding: result.output, as: UTF8.self) == "a b\nerr\n/private/tmp\n/private/tmp/ssheditor-none\n")
        #expect(try await run("kill -9 $$").end == .signal(9))
        let big = try await run("head -c 9000000 /dev/zero")
        #expect(big.isCut && big.output.count == ShellRunner.maximumOutput && big.end == .exited(0))
    }

    /// The app's own environment may hold tokens that are none of the agent's business.
    @Test func nothingElseIsPassedOn() async throws {
        setenv("SSHEDITOR_TEST_LEAK", "leak", 1)
        #expect(!String(decoding: try await run("env").output, as: UTF8.self).contains("LEAK"))
    }

    @Test func slowAndStubbornCommandsEnd() async throws {
        let start = ContinuousClock.now, result = try await run("trap '' TERM; (trap '' TERM; sleep 60) & echo $!; sleep 60", .seconds(1))
        #expect(result.end == .timedOut && ContinuousClock.now - start < .seconds(10))
        try await Task.sleep(for: .milliseconds(100))
        #expect(!isAlive(String(decoding: result.output, as: UTF8.self)))
    }

    @Test func whatItLeavesRunningIsEnded() async throws {
        let start = ContinuousClock.now, result = try await run("sleep 60 & echo $!")
        #expect(result.end == .exited(0) && ContinuousClock.now - start < .seconds(10))
        try await Task.sleep(for: .milliseconds(100))
        #expect(!isAlive(String(decoding: result.output, as: UTF8.self)))
    }

    @Test func cancelling() async throws {
        let task = Task { try await run("sleep 60") }
        try await Task.sleep(for: .milliseconds(300))
        let start = ContinuousClock.now
        task.cancel()
        #expect(try await task.value.end == .cancelled && ContinuousClock.now - start < .seconds(5))
    }
}

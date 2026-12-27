import Foundation
import Testing
@testable import AgentAccess
@testable import SSHVault

private final class Lines: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [JSONValue] = []
    var all: [JSONValue] { lock.withLock { stored } }
    func add(_ line: String) {
        #expect(!line.contains("\n"))
        let value = (try? JSONValue(parsing: line)) ?? .null
        lock.withLock { stored.append(value) }
    }
    /// Waits until there are that many.
    func wait(_ count: Int) async -> [JSONValue] {
        for _ in 0..<500 where all.count < count { try? await Task.sleep(for: .milliseconds(10)) }
        return all
    }
}

private actor Calls {
    private(set) var all: [String] = []
    private(set) var cancelled = 0
    func add(_ call: String) { all.append(call) }
    func cancel() { cancelled += 1 }
    func waitForCancel() async -> Bool {
        for _ in 0..<500 where cancelled == 0 { try? await Task.sleep(for: .milliseconds(10)) }
        return cancelled > 0
    }
}

@Suite struct Protocol {
    private let lines = Lines(), calls = Calls(), server: MCPServer

    init() {
        let lines = lines, calls = calls
        server = MCPServer(version: "1.3", progressInterval: .milliseconds(50), send: { lines.add($0) }) { client, tool, arguments in
            await calls.add("\(client)|\(tool)|\(arguments.compact)")
            if tool == "run_command" {
                do { try await Task.sleep(for: .seconds(20)) } catch { await calls.cancel() }
            }
            return .init(text: "done", isError: tool == "read_secret")
        }
    }

    @Test func withAHandshake() async throws {
        server.receive(#"{"jsonrpc":"2.0","id":0,"method":"server/discover"}"#)
        server.receive(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"claude-code","version":"2"}}}"#)
        server.receive(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        server.receive(#"{"jsonrpc":"2.0","id":"two","method":"tools/list"}"#)
        server.receive(#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"list_secrets"}}"#)
        let answers = await lines.wait(4)
        #expect(answers.count == 4)
        #expect(answers[1]["result"]?["protocolVersion"] == .string("2025-06-18"))
        #expect(answers[1]["result"]?["resultType"] == nil)
        guard case .array(let tools)? = answers[2]["result"]?["tools"] else { Issue.record("no tools"); return }
        #expect(tools.map { $0["name"] } == ["list_secrets", "run_command", "read_secret", "add_secret", "list_hosts", "run_on_host"].map(JSONValue.string))
        #expect(answers[2]["id"] == .string("two"))
        #expect(answers[3].compact == #"{"jsonrpc":"2.0","id":3,"result":{"content":[{"type":"text","text":"done"}],"isError":false}}"#)
        #expect(await calls.all == ["claude-code|list_secrets|{}"])
    }

    @Test func withoutAHandshake() async throws {
        let meta = #""_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientInfo":{"name":"new-agent","version":"1"},"io.modelcontextprotocol/clientCapabilities":{}}"#
        server.receive(#"{"jsonrpc":"2.0","id":1,"method":"server/discover","params":{\#(meta)}}"#)
        server.receive(#"{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{\#(meta)}}"#)
        server.receive(#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"read_secret","arguments":{"secret":"a#b"},\#(meta)}}"#)
        let answers = await lines.wait(3)
        #expect(answers[0]["result"]?["supportedVersions"] == .array([.string("2026-07-28")]))
        for answer in answers {
            #expect(answer["result"]?["resultType"] == .string("complete"))
            #expect(answer["result"]?["_meta"]?["io.modelcontextprotocol/serverInfo"]?["version"] == .string("1.3"))
        }
        #expect(answers[1]["result"]?["ttlMs"] != nil && answers[1]["result"]?["cacheScope"] == .string("private"))
        #expect(answers[2]["result"]?["isError"] == .bool(true))
        #expect(await calls.all == [#"new-agent|read_secret|{"secret":"a#b"}"#])
    }

    @Test func problems() async throws {
        for line in ["nonsense", "[]", #"{"jsonrpc":"2.0","id":1,"method":"nope"}"#, #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"nope"}}"#,
                     #"{"jsonrpc":"2.0","id":3,"method":"tools/list","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"1900-01-01"}}}"#,
                     #"{"jsonrpc":"2.0","id":9,"result":{}}"#, #"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":77}}"#] { server.receive(line) }
        let answers = await lines.wait(5)
        #expect(answers.map { $0["error"]?["code"] } == ["-32700", "-32600", "-32601", "-32602", "-32022"].map(JSONValue.number))
        #expect(answers[4]["error"]?["data"]?["requested"] == .string("1900-01-01"))
    }

    @Test func cancellingAndSignsOfLife() async throws {
        server.receive(#"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"run_command","arguments":{},"_meta":{"progressToken":"t"}}}"#)
        let signs = await lines.wait(2)
        #expect(signs[0]["method"] == .string("notifications/progress") && signs[1]["params"]?["progress"] == .number("2") && signs[0]["params"]?["progressToken"] == .string("t"))
        server.receive(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":5}}"#)
        #expect(await calls.waitForCancel())
        try await Task.sleep(for: .milliseconds(150))
        let count = lines.all.count
        try await Task.sleep(for: .milliseconds(150))
        #expect(lines.all.count == count && lines.all.allSatisfy { $0["id"] == nil })
    }
}

@Suite struct Socket {
    @Test func thereAndBack() async throws {
        let folder = try TestFolder(), path = folder.path + "/a/app.sock"
        #expect(await AgentSocket.call(path, client: "c", tool: "t", arguments: .null).text.hasPrefix("SSH Editor isn’t running"))
        let long = String(repeating: "é\n\"", count: 50_000)
        let listener = try AgentListener(path: path) { client, tool, arguments in .init(text: "\(client) \(tool) \(arguments.compact) \(long)", isError: tool == "bad") }
        #expect(await AgentSocket.call(path, client: "c", tool: "t", arguments: try json(#"{"a":[1]}"#)) == .init(text: "c t {\"a\":[1]} \(long)", isError: false))
        #expect(await AgentSocket.call(path, client: "c", tool: "bad", arguments: .null).isError)
        // Nobody else on this Mac can open it.
        #expect(try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int == 0o600)
        #expect(try FileManager.default.attributesOfItem(atPath: folder.path + "/a")[.posixPermissions] as? Int == 0o700)
        #expect(throws: AgentError.self) { try AgentListener(path: path) { _, _, _ in .init(text: "", isError: false) } }
        listener.stop()
        #expect(await AgentSocket.call(path, client: "c", tool: "t", arguments: .null).isError)
        // A socket left behind by a crash is replaced.
        let left = try AgentSocket.make()
        _ = try AgentSocket.withAddress(path) { bind(left, $0, $1) }
        close(left)
        let next = try AgentListener(path: path) { _, _, _ in .init(text: "new", isError: false) }
        #expect(await AgentSocket.call(path, client: "c", tool: "t", arguments: .null).text == "new")
        next.stop()
    }

    @Test func anAgentThatGivesUpCancels() async throws {
        let folder = try TestFolder(), path = folder.path + "/app.sock", calls = Calls()
        let listener = try AgentListener(path: path) { _, _, _ in
            do { try await Task.sleep(for: .seconds(20)) } catch { await calls.cancel() }
            return .init(text: "", isError: false)
        }
        defer { listener.stop() }
        let call = Task { await AgentSocket.call(path, client: "c", tool: "t", arguments: .null) }
        try await Task.sleep(for: .milliseconds(300))
        call.cancel()
        #expect(await calls.waitForCancel())
        #expect(await call.value.isError)
    }
}

import Foundation
import SSHVault

/// The Model Context Protocol over lines of JSON. Knows the versions with an `initialize` handshake and the one
/// from July 2026, in which every request says its version itself.
public final class MCPServer: @unchecked Sendable {
    static let modernVersions = ["2026-07-28"]
    /// The latest first.
    static let handshakeVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]

    public typealias Call = @Sendable (_ client: String, _ tool: String, _ arguments: JSONValue) async -> AgentService.Answer

    private let version: String
    private let progressInterval: Duration
    private let send: @Sendable (String) -> Void
    private let call: Call
    private let lock = NSLock()
    /// By the request's id. A task that is no longer here must not answer.
    private var tasks: [String: Task<Void, Never>] = [:]
    private var handshakeClient = ""

    public init(version: String, progressInterval: Duration = .seconds(10), send: @escaping @Sendable (String) -> Void, call: @escaping Call) {
        self.version = version
        self.progressInterval = progressInterval
        self.send = send
        self.call = call
    }

    public func receive(_ line: String) {
        guard let message = try? JSONValue(parsing: line) else { return fail(.null, -32700, "This isn’t JSON.") }
        guard message.fields != nil else { return fail(.null, -32600, "Send one message per line.") }
        // Without a method it is an answer, and this server never asks.
        guard case .string(let method)? = message["method"] else { return }
        let parameters = message["params"] ?? .object([])
        guard let id = message["id"], id != .null else {
            if method == "notifications/cancelled", let request = parameters["requestId"] { take(request)?.cancel() }
            return
        }

        let meta = parameters["_meta"]
        var isModern = false
        if case .string(let asked)? = meta?["io.modelcontextprotocol/protocolVersion"] {
            guard Self.modernVersions.contains(asked) else {
                let versions = (Self.modernVersions + Self.handshakeVersions).map(JSONValue.string)
                return fail(id, -32022, "Unsupported protocol version", .object([.init("supported", .array(versions)), .init("requested", .string(asked))]))
            }
            isModern = true
        }

        switch method {
        case "initialize":
            var chosen = Self.handshakeVersions[0]
            if case .string(let asked)? = parameters["protocolVersion"], Self.handshakeVersions.contains(asked) { chosen = asked }
            lock.withLock { handshakeClient = Self.name(parameters["clientInfo"]) }
            answer(id, [.init("protocolVersion", .string(chosen)), .init("capabilities", Self.capabilities), .init("serverInfo", serverInfo), .init("instructions", .string(Self.instructions))], false)
        case "server/discover":
            answer(id, [.init("supportedVersions", .array(Self.modernVersions.map(JSONValue.string))), .init("capabilities", Self.capabilities), .init("instructions", .string(Self.instructions))] + Self.caching, true)
        case "ping": answer(id, [], isModern)
        case "tools/list": answer(id, [.init("tools", Self.tools)] + (isModern ? Self.caching : []), isModern)
        case "tools/call":
            guard case .string(let tool)? = parameters["name"], Self.toolNames.contains(tool) else { return fail(id, -32602, "Unknown tool") }
            let client = isModern ? Self.name(meta?["io.modelcontextprotocol/clientInfo"]) : lock.withLock { handshakeClient }
            start(id, client, tool, parameters["arguments"] ?? .object([]), progress: meta?["progressToken"], isModern)
        default: fail(id, -32601, "Unknown method")
        }
    }

    /// The agent is gone, so nothing it asked for matters any more.
    public func cancelAll() {
        let all = lock.withLock { () -> [Task<Void, Never>] in
            defer { tasks = [:] }
            return Array(tasks.values)
        }
        all.forEach { $0.cancel() }
    }

    private func take(_ id: JSONValue) -> Task<Void, Never>? { lock.withLock { tasks.removeValue(forKey: id.compact) } }

    private func start(_ id: JSONValue, _ client: String, _ tool: String, _ arguments: JSONValue, progress token: JSONValue?, _ isModern: Bool) {
        // The lock keeps the task from finishing before it is in the list.
        lock.withLock {
            guard tasks[id.compact] == nil else { return }
            tasks[id.compact] = Task { [self] in
                let signs = token.map { token in Task { await self.showProgress(token) } }
                let result = await call(client, tool, arguments)
                signs?.cancel()
                await signs?.value
                guard take(id) != nil else { return }
                answer(id, [.init("content", .array([.object([.init("type", .string("text")), .init("text", .string(result.text))])])), .init("isError", .bool(result.isError))], isModern)
            }
        }
    }

    /// Many clients give up on a tool that is silent, and people take their time to answer.
    private func showProgress(_ token: JSONValue) async {
        var count = 0
        while true {
            do { try await Task.sleep(for: progressInterval) } catch { return }
            count += 1
            let parameters = JSONValue.object([.init("progressToken", token), .init("progress", .number("\(count)")), .init("message", .string("Waiting for SSH Editor"))])
            send(JSONValue.object([.init("jsonrpc", .string("2.0")), .init("method", .string("notifications/progress")), .init("params", parameters)]).compact)
        }
    }

    // MARK: Writing

    private var serverInfo: JSONValue { .object([.init("name", .string("ssh-editor")), .init("title", .string("SSH Editor")), .init("version", .string(version))]) }

    private func answer(_ id: JSONValue, _ fields: [JSONValue.Field], _ isModern: Bool) {
        let extra: [JSONValue.Field] = isModern ? [.init("resultType", .string("complete")), .init("_meta", .object([.init("io.modelcontextprotocol/serverInfo", serverInfo)]))] : []
        send(JSONValue.object([.init("jsonrpc", .string("2.0")), .init("id", id), .init("result", .object(fields + extra))]).compact)
    }

    private func fail(_ id: JSONValue, _ code: Int, _ message: String, _ data: JSONValue? = nil) {
        let error = [JSONValue.Field("code", .number("\(code)")), .init("message", .string(message))] + (data.map { [.init("data", $0)] } ?? [])
        send(JSONValue.object([.init("jsonrpc", .string("2.0")), .init("id", id), .init("error", .object(error))]).compact)
    }

    private static func name(_ info: JSONValue?) -> String {
        guard case .string(let name)? = info?["title"] ?? info?["name"] else { return "" }
        return name
    }

    // MARK: What it offers

    private static let capabilities = JSONValue.object([.init("tools", .object([]))])
    private static let caching = [JSONValue.Field("ttlMs", .number("3600000")), .init("cacheScope", .string("private"))]

    static let instructions = """
    Secrets and servers the user keeps in SSH Editor, on this Mac. Use run_command to run a program with secrets in its environment variables; you don't see the values, and they are hidden in the output. Use run_on_host to run a command on one of the user's servers over ssh. \
    The user has to approve each use on screen, so ask only when you need to, and tell them what it is for. Never try to print, encode or save a secret's value.
    """

    /// Written as JSON because that is what they are.
    static let tools = try! JSONValue(parsing: """
    [
      {"name": "list_secrets", "title": "List secrets",
       "description": "Lists the secrets the user shares with agents: their paths and the names of their fields, never the values. A path that starts with login: is a login for a website or an app, and its field code is the one-time code of the moment it is used. Needs no approval.",
       "inputSchema": {"type": "object", "properties": {}, "additionalProperties": false},
       "annotations": {"readOnlyHint": true, "openWorldHint": false}},
      {"name": "run_command", "title": "Run a command with secrets",
       "description": "Runs one shell command (zsh) on the user's Mac with secrets in environment variables, and returns its exit code and output with the values hidden. The user sees the command and approves it first, which can take up to 2 minutes. It runs outside your sandbox, has no input, and is stopped after 10 minutes together with everything it started. Use it only for commands that need a secret.",
       "inputSchema": {"type": "object", "properties": {
         "command": {"type": "string", "description": "The shell command, for example: psql \\"$DATABASE_URL\\" -f migrate.sql. Keep it short enough to be read by the user."},
         "directory": {"type": "string", "description": "Full path of the folder to run it in."},
         "secrets": {"type": "object", "additionalProperties": {"type": "string"}, "description": "Environment variables and the secrets to put in them, for example {\\"DATABASE_URL\\": \\"myapp/staging/db#url\\"}. After # comes the field; dots go into nested values. Without # the whole secret is passed as JSON."}},
         "required": ["command", "directory", "secrets"], "additionalProperties": false},
       "annotations": {"readOnlyHint": false, "destructiveHint": true, "openWorldHint": true}},
      {"name": "read_secret", "title": "Read a secret",
       "description": "Returns a secret's value, so it becomes part of this conversation. Works only for secrets with can_be_read true, and the user has to approve it each time. Prefer run_command.",
       "inputSchema": {"type": "object", "properties": {
         "secret": {"type": "string", "description": "For example myapp/staging/db#user"}},
         "required": ["secret"], "additionalProperties": false},
       "annotations": {"readOnlyHint": true, "openWorldHint": false}},
      {"name": "add_secret", "title": "Add a secret",
       "description": "Adds a new secret in a folder that is shared with agents, after the user approves it. It can't change or replace one. To make a password, name its field in random_fields: it gets 32 random letters and digits that you don't see.",
       "inputSchema": {"type": "object", "properties": {
         "path": {"type": "string", "description": "For example myapp/staging/redis"},
         "fields": {"type": "object", "description": "Names and values you already know, for example {\\"user\\": \\"app\\"}"},
         "random_fields": {"type": "array", "items": {"type": "string"}, "description": "Names of fields to fill with random values, for example [\\"password\\"]"}},
         "required": ["path"], "additionalProperties": false},
       "annotations": {"readOnlyHint": false, "destructiveHint": false, "openWorldHint": false}},
      {"name": "list_hosts", "title": "List servers",
       "description": "Lists the names of the servers the user shares with agents, for run_on_host. Needs no approval.",
       "inputSchema": {"type": "object", "properties": {}, "additionalProperties": false},
       "annotations": {"readOnlyHint": true, "openWorldHint": false}},
      {"name": "run_on_host", "title": "Run a command on a server",
       "description": "Runs one command on a shared server over ssh, and returns its exit code and output. The user sees the command and the server and approves it first, which can take up to 2 minutes. There is no terminal and no input, so don't start interactive programs, and pass options such as -y. After 10 minutes the connection is closed, but the command may go on running on the server. Exit code 255 usually means that ssh couldn't connect.",
       "inputSchema": {"type": "object", "properties": {
         "host": {"type": "string", "description": "A name from list_hosts"},
         "command": {"type": "string", "description": "The command for the server's shell. Keep it short enough to be read by the user."}},
         "required": ["host", "command"], "additionalProperties": false},
       "annotations": {"readOnlyHint": false, "destructiveHint": true, "openWorldHint": true}}
    ]
    """)

    private static let toolNames: Set<String> = {
        guard case .array(let list) = tools else { return [] }
        return Set(list.compactMap { if case .string(let name)? = $0["name"] { name } else { nil } })
    }()
}

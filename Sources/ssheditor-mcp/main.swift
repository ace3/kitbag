import AgentAccess
import Foundation

// Agents start this program and talk to it over standard input and output. It holds no secrets and decides
// nothing: every call goes to the app, which asks the user.

var home = NSHomeDirectory()
#if DEBUG
if let other = ProcessInfo.processInfo.environment["SSHEDITOR_HOME"] { home = other }
#endif
let socket = AgentSocket.path(home: home)
let output = NSLock()
signal(SIGPIPE, SIG_IGN)

let bundle = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
let server = MCPServer(version: bundle ?? "0") { line in
    output.withLock { try? FileHandle.standardOutput.write(contentsOf: Data((line + "\n").utf8)) }
} call: { client, tool, arguments in
    await AgentSocket.call(socket, client: client, tool: tool, arguments: arguments)
}

while let line = readLine() { if !line.isEmpty { server.receive(line) } }

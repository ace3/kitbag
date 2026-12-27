import AgentAccess
import BrowserAccess
import Foundation
import SSHVault

// Chrome starts this program for each message of the extension, and says which extension it is. It holds no logins and
// decides nothing: the app does, after checking who started this.

func reply(_ value: JSONValue) -> Never {
    try? FileHandle.standardOutput.write(contentsOf: BrowserLink.message(value))
    exit(0)
}

func problem(_ text: String) -> Never { reply(.object([.init("error", .string(text))])) }

guard CommandLine.arguments.dropFirst().first == BrowserLink.origin else { exit(1) }
var home = NSHomeDirectory()
#if DEBUG
if let other = ProcessInfo.processInfo.environment["SSHEDITOR_HOME"] { home = other }
#endif
guard let message = BrowserLink.readMessage({ try? FileHandle.standardInput.read(upToCount: $0) }), case .string(let request)? = message["request"] else { exit(1) }

if request == "open" {
    // This program is in SSH Editor.app/Contents/MacOS.
    let app = Bundle.main.bundleURL
    guard app.pathExtension == "app" else { problem("Open SSH Editor yourself.") }
    guard (try? Process.run(URL(fileURLWithPath: "/usr/bin/open"), arguments: [app.path]))?.waitUntilExit() != nil else { problem("Open SSH Editor yourself.") }
    reply(.object([]))
}
let socket = BrowserLink.socket(home: home)
guard AgentSocket.isAnswered(socket) else { reply(.object([.init("state", .string("closed"))])) }
let answer = await AgentSocket.call(socket, client: "Chrome", tool: request, arguments: message)
if answer.text == AgentSocket.noAnswer { problem("SSH Editor couldn’t make sure that Google Chrome is asking. If Chrome has an update waiting, relaunch it. Other browsers don’t work.") }
guard !answer.isError, let value = try? JSONValue(parsing: answer.text) else { problem(answer.text) }
reply(value)

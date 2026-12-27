import Foundation
import SSHConfigKit
import Testing
@testable import SSHRuntime

/// Signs in to hosts of your own and runs `true` there. `SSHEDITOR_REAL_HOSTS` names them with commas; the last
/// one has to be behind a jump host. The config needs a `Match exec` route, given in `SSHEDITOR_REAL_COMMAND`.
/// Run with `SSHEDITOR_REAL_HOSTS=server,vm swift test --filter RealConnections`.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["SSHEDITOR_REAL_HOSTS"] != nil))
struct RealConnections {
    private actor Result {
        var hops: [ConnectionTest.Hop] = []
        func set(_ new: [ConnectionTest.Hop]) { hops = new }
    }

    private func test(_ names: [String], _ configPath: String?, _ label: String) async {
        // One at a time: sshd refuses an address for a while after many quick connections. Wait a minute before running this again.
        for name in names {
            let result = Result()
            await ConnectionTest(configPath: configPath).run(name) { await result.set($0) }
            let hops = await result.hops
            #expect(!hops.isEmpty && !hops.contains(where: \.isFailed))
            print("REAL \(label): " + hops.map { hop in "\(hop.name) [" + hop.steps.map { "\($0.title): \($0.outcome), \($0.detail)" }.joined(separator: "; ") + "] \(hop.duration.map { "\($0)" } ?? "-")" }.joined(separator: " -> "))
        }
    }

    private let names = (ProcessInfo.processInfo.environment["SSHEDITOR_REAL_HOSTS"] ?? "").split(separator: ",").map(String.init)

    @Test func byTheCurrentRoute() async throws {
        await test(names, nil, "now")
    }

    /// The same config, but the check for the home network fails, as it does anywhere else.
    @Test func asIfAwayFromHome() async throws {
        let folder = try Folder(), path = folder.url.appending(path: "config").path
        try #require(!RealConfig.knownCommand.isEmpty)
        let text = try String(contentsOfFile: NSHomeDirectory() + "/.ssh/config", encoding: .utf8)
        let away = text.replacingOccurrences(of: RealConfig.knownCommand, with: "/usr/bin/false")
        try #require(away != text)
        try #require(FileManager.default.createFile(atPath: path, contents: Data(away.utf8), attributes: [.posixPermissions: 0o600]))
        await test(names, path, "away")
    }

    /// Points one host at a port where nothing listens, as if it were off.
    @Test func aStoppedMachineIsTheOneBlamed() async throws {
        let folder = try Folder(), path = folder.url.appending(path: "config").path, vm = try #require(names.last)
        let text = "Host \(vm)\n  Port 1\n\n" + (try String(contentsOfFile: NSHomeDirectory() + "/.ssh/config", encoding: .utf8))
        try #require(FileManager.default.createFile(atPath: path, contents: Data(text.utf8), attributes: [.posixPermissions: 0o600]))
        let result = Result()
        await ConnectionTest(configPath: path).run(vm) { await result.set($0) }
        let hops = await result.hops
        #expect(hops.count == 2 && hops.last?.name == vm)
        #expect(hops.map(\.isFailed) == [false, true])
        print("REAL stopped: \(hops.last?.steps.map(\.detail) ?? [])")
    }

    @Test func tunnels() async {
        for tunnel in await TunnelList.find() {
            print("REAL tunnel \(tunnel.name) running=\(tunnel.processID != nil) service=\(tunnel.service ?? "-") token=\(tunnel.usesToken) routes=\(tunnel.routes.count) connections=\(tunnel.connections.map(String.init) ?? "-")")
        }
    }
}

import Foundation
import SSHConfigKit
import Testing
@testable import SSHRuntime

@Suite struct PortForwards {
    private func parse(_ kind: PortForward.Kind, _ text: String, all: Bool = false) -> PortForward? { PortForward(kind, words: text.split(separator: " ").map(String.init), opensToAll: all) }

    @Test func fromTheConfig() throws {
        let plain = try #require(parse(.local, "8080 localhost:80"))
        #expect(plain.arguments == ["-L", "127.0.0.1:8080:localhost:80"] && !plain.isOpenToOthers && plain.entrance == "localhost:8080" && plain.exit == "localhost:80")
        #expect(plain.configLine == ("LocalForward", "8080 localhost:80"))
        #expect(parse(.local, "localhost:8080 localhost:80") == plain)
        let named = try #require(parse(.local, "127.0.0.2:8080 [fd00::5]:80"))
        #expect(named.arguments == ["-L", "127.0.0.2:8080:[fd00::5]:80"] && !named.isOpenToOthers && named.entrance == "127.0.0.2:8080")
        for open in ["*:8080 db:80", ":8080 db:80", "0.0.0.0:8080 db:80", "192.168.1.5:8080 db:80"] { #expect(parse(.local, open)?.isOpenToOthers == true) }
        #expect(parse(.local, ":8080 db:80")?.arguments == ["-L", "*:8080:db:80"])
        // `GatewayPorts yes` opens those that name no address.
        #expect(parse(.local, "8080 db:80", all: true)?.isOpenToOthers == true)
        #expect(parse(.local, "127.0.0.1:8080 db:80", all: true)?.isOpenToOthers == false)
        #expect(parse(.dynamic, "1080")?.arguments == ["-D", "127.0.0.1:1080"])
        #expect(parse(.remote, "9000 localhost:3000")?.arguments == ["-R", "127.0.0.1:9000:localhost:3000"])
        #expect(parse(.remote, "9000")?.arguments == ["-R", "127.0.0.1:9000"])
    }

    @Test func formsThatAreNotOpened() {
        for text in ["8080", "/tmp/a.sock localhost:80", "8080 /var/run/docker.sock", "0 localhost:80", "70000 localhost:80", "8080 localhost:0", "8080 80", "8080 -oProxyCommand=x:80", "8080 a b", "x:y z:80", "::1:8080 a:80", ""] {
            #expect(parse(.local, text) == nil, "\(text)")
        }
        #expect(parse(.dynamic, "1080 localhost:80") == nil)
        #expect(PortForward(.local, port: 80, host: "a b", hostPort: 80) == nil)
    }

    @Test func onlyTheHostsOwn() throws {
        let text = "Host web\n  LocalForward 5432 db:5432\n  LocalForward /tmp/x db:1\n  DynamicForward 1080\nHost *\n  LocalForward 9999 a:1\n"
        let config = try ConfigSet(rootPath: "/c", home: "/h", read: { _ in Data(text.utf8) }), host = try #require(HostInventory(config).hosts.first)
        #expect(PortForward.own(of: host, in: config).map(\.port) == [5432, 1080])
    }

    @Test func savedOnesAreReadAgain() throws {
        let forward = try #require(parse(.local, "*:8080 [::1]:80"))
        #expect(try JSONDecoder().decode(PortForward.self, from: JSONEncoder().encode(forward)) == forward)
    }

    @Test func tryingAgainTakesLonger() {
        var retries = Retries()
        #expect((0..<7).map { _ in retries.next() } == [2, 5, 10, 20, 40, 60, 60].map { .seconds($0) })
    }

    @Test func reasons() {
        #expect(ServerFailure("web: Permission denied (publickey).\n").isTemporary == false)
        #expect(ServerFailure("ssh: connect to host 10.0.0.1 port 22: No route to host\r\n") == .init(message: "Can’t connect to host 10.0.0.1 port 22: No route to host", isTemporary: true))
        #expect(ServerFailure("No ED25519 host key is known for web and you have requested strict checking.\nHost key verification failed.\n").message.contains("known_hosts yet"))
        #expect(ServerFailure("").isTemporary)
        #expect(ServerConnection.trouble("channel 2: open failed: connect failed: Connection refused") == "The server couldn’t get there: Connection refused")
        #expect(ServerConnection.trouble("channel 2: open failed: administratively prohibited: open failed")?.contains("doesn’t allow") == true)
        #expect(ServerConnection.trouble("Timeout, server web not responding.") == nil)
    }
}

@Suite struct OpenPorts {
    @Test func linux() throws {
        let text = """
        Welcome
        #ss
        State  Recv-Q Send-Q Local Address:Port Peer Address:PortProcess
        LISTEN 0      128          0.0.0.0:22        0.0.0.0:*
        LISTEN 0      128             [::]:22           [::]:*
        LISTEN 0      4096   127.0.0.53%lo:53        0.0.0.0:*
        LISTEN 0      511        127.0.0.1:3000      0.0.0.0:*    users:(("node",pid=812,fd=21))
        LISTEN 0      511                *:9100            *:*    users:(("next server",pid=9,fd=3),("next server",pid=10,fd=3))
        #end
        """
        let ports = try #require(ListeningPorts.parse(text))
        #expect(ports.map(\.port) == [22, 53, 3000, 9100])
        #expect(ports[0].addresses == ["*"] && ports[0].program == nil && !ports[0].isPrivate && ports[0].usualUse == "SSH")
        #expect(ports[1].addresses == ["127.0.0.53"] && ports[1].isPrivate && ports[1].target == "127.0.0.53")
        #expect(ports[2].program == "node" && ports[2].processID == 812 && ports[2].target == "localhost")
        #expect(ports[3].program == "next server" && ports[3].addresses == ["*"])
        #expect(ListeningPorts.parse("#ss\nLISTEN 0 1 *:1 *:*") == nil)
    }

    @Test func linuxWithoutTools() throws {
        let text = """
        #proc
          sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid
           0: 0100007F:1538 00000000:0000 0A 00000000:00000000 00:00000000 00000000   999        0 1 1
           1: 0100007F:1539 0100007F:9999 01 00000000:00000000 00:00000000 00000000   999        0 1 1
          sl  local_address                         remote_address                        st
           0: 00000000000000000000000000000000:0050 00000000000000000000000000000000:0000 0A 0 0 0 0 0
           1: 00000000000000000000000001000000:0277 00000000000000000000000000000000:0000 0A 0 0 0 0 0
           2: 0000000000000000FFFF00000100007F:1F90 00000000000000000000000000000000:0000 0A 0 0 0 0 0
        #end
        """
        let ports = try #require(ListeningPorts.parse(text))
        #expect(ports.map { "\($0.port) \($0.addresses)" } == [#"80 ["*"]"#, #"631 ["::1"]"#, #"5432 ["127.0.0.1"]"#, #"8080 ["127.0.0.1"]"#])
    }

    @Test func mac() throws {
        let text = """
        #netstat
        Active Internet connections (including servers)
        Proto Recv-Q Send-Q  Local Address          Foreign Address        (state)          rxbytes      txbytes  rhiwat  shiwat    pid   epid state
        tcp4       0      0  127.0.0.1.9222         *.*                    LISTEN                 0            0  131072  131072    698      0 00100
        tcp6       0      0  ::1.631                *.*                    LISTEN                 0            0  131072  131072      1      0 00100
        tcp46      0      0  *.5000                 *.*                    LISTEN                 0            0  131072  131072    700      0 00100
        tcp4       0      0  10.0.0.2.50000         1.2.3.4.443            ESTABLISHED            0            0  131072  131072    700      0 00100
        #lsof
        p698
        cGoogle Chrome
        Lme
        f219
        n127.0.0.1:9222
        #ps
          698 /Applications/Google Chrome.app/Contents/MacOS/Google Chrome
          700 /usr/libexec/some thing
            1 /sbin/launchd
        #end
        """
        let ports = try #require(ListeningPorts.parse(text))
        #expect(ports.map { "\($0.port) \($0.addresses[0]) \($0.program ?? "-")" } == ["631 ::1 launchd", "5000 * some thing", "9222 127.0.0.1 Google Chrome"])
        // Without the numbers of netstat, lsof still knows the user's own programs.
        let old = try #require(ListeningPorts.parse(text.replacing("  pid ", with: "  xxx ")))
        #expect(old.map { "\($0.port) \($0.program ?? "-")" } == ["631 -", "5000 -", "9222 Google Chrome"])
    }

    @Test func whatIsInTheWay() throws {
        func port(_ port: Int, _ address: String) -> ListeningPort { ListeningPort(port: port, addresses: [address], program: "x", processID: 1) }
        let forward = try #require(PortForward(.local, port: 8080, host: "a", hostPort: 1)), open = try #require(PortForward(.local, bind: "*", port: 8080, host: "a", hostPort: 1))
        // `localhost` is two addresses, so the other one counts too.
        for address in ["*", "127.0.0.1", "::1"] { #expect([port(8080, address)].blocking(forward) != nil) }
        #expect([port(8080, "192.168.1.5"), port(80, "*")].blocking(forward) == nil)
        #expect([port(8080, "192.168.1.5")].blocking(open) != nil)
        #expect([port(9000, "*")].blocking(PortForward(.remote, port: 9000)!) == nil)
        let ports = [port(8080, "*"), port(8081, "*"), port(65535, "*")]
        #expect(ports.freePort(like: 8080) == 8082 && ports.freePort(like: 80, except: [8082]) == 8083 && ports.freePort(like: 5432) == 5432 && ports.freePort(like: 65535) == 1024)
    }

    @Test func thisMac() async throws {
        let server = try await ForwardServer()
        let found = try #require(try await ListeningPorts.onThisMac().first { $0.port == server.port })
        #expect(found.program == "sshd" && found.isPrivate)
    }
}

/// A server on this Mac, a config that names it, and a key it knows.
final class ForwardServer: @unchecked Sendable {
    let path = NSTemporaryDirectory() + "kitbag-forward-\(UUID().uuidString.prefix(8))", port = Int.random(in: 30_000..<45_000)
    var config: String { path + "/config" }
    private let process = Process()

    /// `programs` are found there before the usual ones.
    init(allows: String = "yes", programs: [String: String] = [:]) async throws {
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        for name in ["host", "key"] { #expect(try await CommandRunner.run("/usr/bin/ssh-keygen", ["-q", "-t", "ed25519", "-N", "", "-f", "\(path)/\(name)"]).status == 0) }
        try write("sshd.conf", "ListenAddress 127.0.0.1\nPort \(port)\nHostKey \(path)/host\nAuthorizedKeysFile \(path)/key.pub\nPidFile none\nUsePAM no\nStrictModes no\nPasswordAuthentication no\nKbdInteractiveAuthentication no\nAllowTcpForwarding \(allows)\nPerSourcePenalties no\nSetEnv PATH=\(path)/bin:/usr/bin:/bin\n")
        try FileManager.default.createDirectory(atPath: path + "/bin", withIntermediateDirectories: false)
        for (name, text) in programs {
            try write("bin/\(name)", text)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: "\(path)/bin/\(name)")
        }
        try write("known", "[127.0.0.1]:\(port) " + String(contentsOfFile: path + "/host.pub", encoding: .utf8))
        try write("config", "Host web\n  HostName 127.0.0.1\n  Port \(port)\n  IdentityFile \(path)/key\n  IdentitiesOnly yes\n  UserKnownHostsFile \(path)/known\n  ProxyCommand /usr/bin/nc %h %p\n  LocalForward \(port + 1) localhost:1\n")
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/sshd")
        process.arguments = ["-D", "-f", path + "/sshd.conf", "-E", path + "/log"]
        try process.run()
        for _ in 0..<50 where await greeting(port) == nil { try await Task.sleep(for: .milliseconds(100)) }
    }

    func write(_ name: String, _ text: String) throws { try Data(text.utf8).write(to: URL(fileURLWithPath: "\(path)/\(name)")) }
    func target() async throws -> RemoteTarget { try await RemoteTarget.find("web", configPath: config, home: path) }

    deinit {
        process.terminate()
        try? FileManager.default.removeItem(atPath: path)
    }
}

/// What a server says first on a port of this Mac; `nil` if nothing answers.
private func greeting(_ port: Int, proxy: Int? = nil, to target: Int? = nil) async -> String? {
    let way = proxy.map { ["-X", "5", "-x", "127.0.0.1:\($0)"] } ?? []
    let text = try? await CommandRunner.run("/usr/bin/nc", way + ["-w", "2", "127.0.0.1", "\(target ?? port)"], timeout: .seconds(5), input: Data("\n".utf8)).output
    return text.flatMap { $0.hasPrefix("SSH-2.0") ? "SSH" : nil }
}

private final class Heard: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []
    var all: [String] { lock.withLock { stored } }
    func add(_ text: String) { lock.withLock { stored.append(text) } }
}

@Suite struct ForwardConnections {
    @Test func openingAndClosingPorts() async throws {
        let server = try await ForwardServer(), heard = Heard(), port = server.port
        let connection = try await ServerConnection.open(try await server.target()) { heard.add($0) }
        // The one from the config isn't opened unasked.
        #expect(await greeting(port + 1) == nil && heard.all.isEmpty)

        let local = PortForward(.local, port: port + 2, host: "127.0.0.1", hostPort: port)!, proxy = PortForward(.dynamic, port: port + 3)!, remote = PortForward(.remote, port: port + 4, host: "127.0.0.1", hostPort: port)!
        for forward in [local, proxy, remote] { try await connection.add(forward) }
        #expect(await greeting(port + 2) == "SSH")
        #expect(await greeting(port + 3, proxy: port + 3, to: port) == "SSH")
        #expect(await greeting(port + 4) == "SSH")
        // Only on this Mac itself.
        let listening = try await ListeningPorts.onThisMac()
        #expect(listening.first { $0.port == port + 2 }?.addresses == ["127.0.0.1"])
        #expect(listening.blocking(local)?.program == "ssh")

        try await connection.remove(local)
        #expect(await greeting(port + 2) == nil)
        #expect(await greeting(port + 4) == "SSH")

        // Nothing waits where this one leads.
        try await connection.add(PortForward(.local, port: port + 5, host: "127.0.0.1", hostPort: 1)!)
        #expect(await greeting(port + 5) == nil)
        for _ in 0..<20 where heard.all.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
        #expect(heard.all.first == "The server couldn’t get there: Connection refused")

        await connection.close()
        #expect(kill(connection.processID, 0) != 0)
        #expect(await greeting(port + 4) == nil)
        #expect(try await ListeningPorts.onThisMac().allSatisfy { !(port + 2...port + 5).contains($0.port) })
    }

    @Test func aPortInUseIsRefused() async throws {
        let server = try await ForwardServer(), connection = try await ServerConnection.open(try await server.target())
        await #expect(throws: ServerFailure.self) { try await connection.add(PortForward(.local, port: server.port, host: "127.0.0.1", hostPort: 1)!) }
        await #expect(throws: ServerFailure(message: "macOS only gives ports below 1024 to administrators.", isTemporary: false)) { try await connection.add(PortForward(.local, port: 81, host: "127.0.0.1", hostPort: 1)!) }
        await #expect(throws: ServerFailure.self) { try await connection.add(PortForward(.remote, port: server.port, host: "127.0.0.1", hostPort: 1)!) }
        await connection.close()
    }

    @Test func aLostConnectionIsNoticed() async throws {
        let server = try await ForwardServer(), connection = try await ServerConnection.open(try await server.target())
        async let end = connection.waitUntilEnded()
        // The way to the server breaks.
        #expect(try await CommandRunner.run("/usr/bin/pkill", ["-P", "\(connection.processID)", "nc"]).status == 0)
        #expect(await end.isTemporary)
        #expect(await connection.waitUntilEnded().isTemporary)
    }

    @Test func whatStopsItFromOpening() async throws {
        let server = try await ForwardServer()
        try server.write("known", "")
        await #expect(throws: ServerFailure(message: "This server’s key isn’t in known_hosts yet. Connect once in the terminal and check it.", isTemporary: false)) { try await ServerConnection.open(try await server.target()) }
        try server.write("config", "Host web\n  HostName 127.0.0.1\n  Port 1\n")
        do {
            _ = try await ServerConnection.open(try await server.target())
            Issue.record("opened")
        } catch let error as ServerFailure { #expect(error.isTemporary && error.message.contains("Connection refused")) }
    }

    @Test func aServerThatForbidsIt() async throws {
        let server = try await ForwardServer(allows: "no"), heard = Heard(), connection = try await ServerConnection.open(try await server.target()) { heard.add($0) }
        try await connection.add(PortForward(.local, port: server.port + 2, host: "127.0.0.1", hostPort: server.port)!)
        #expect(await greeting(server.port + 2) == nil)
        for _ in 0..<20 where heard.all.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
        #expect(heard.all.first == "The server doesn’t allow this tunnel.")
        await connection.close()
    }

    @Test func portsOfAServer() async throws {
        let server = try await ForwardServer(), ports = try await ListeningPorts.on(try await server.target())
        #expect(ports.contains { $0.port == server.port })
        try server.write("known", "")
        await #expect(throws: ServerFailure.self) { try await ListeningPorts.on(try await server.target()) }
    }

    @Test func whereCloudflareAsks() async throws {
        let server = try await ForwardServer()
        try server.write("config", "Host edge\n  HostName edge.example.com\n  ProxyCommand /opt/x/cloudflared access ssh --hostname %h\nHost inner\n  ProxyJump edge\n")
        #expect(try await RemoteTarget.find("inner", configPath: server.config, home: "/h").cloudflare == [.init(program: "/opt/x/cloudflared", hostname: "edge.example.com")])
    }
}

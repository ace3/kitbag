import Foundation
import SSHConfigKit
import Testing
@testable import SSHRuntime

/// Invented, but shaped like the real ones.
private let webToken = "eyJhbGciOiJSUzI1NiJ9.eyJzdWIiOiJub2JvZHkifQ.c2lnbmF0dXJlLXRoYXQtaXMtbm90LXJlYWw"
private let tunnelToken = "eyJhIjoiMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAiLCJ0IjoiMDAwMCIsInMiOiJhYmNkIn0="

@Suite struct SecretRemoval {
    @Test func tokensDisappear() {
        for text in ["token: \(webToken) end", "--token \(tunnelToken) run", "--token=\(tunnelToken)", "got \(webToken)", "secret=short1", "key AbCdEf0123456789AbCdEf0123456789AbCdEf0123456789", "--service-token-secret hush"] {
            let clean = Secrets.removed(from: text)
            #expect(clean.contains("‹hidden›"))
            for secret in [webToken, tunnelToken, "short1", "AbCdEf0123456789", "hush"] { #expect(!clean.contains(secret)) }
        }
    }

    @Test func ordinaryTextStays() {
        for text in ["SHA256:nThbg6kXUpJWGl7E1IGOCspRomTxdCARLviKw6E5SY8", "/Users/me/.ssh/a-very-long-folder-name/with-a-key-that-has-a-long-name-too.pem", "Permission denied (publickey).", "connect to host 192.0.2.1 port 22: Connection refused"] {
            #expect(Secrets.removed(from: text) == text)
        }
    }
}

@Suite struct AccessStatuses {
    @Test(arguments: [
        (1, "failed to find Access application at https://x.example.com", AccessStatus.notProtected),
        (1, "failed to get app info: Head \"https://x.example.com\": dial tcp: lookup x.example.com: no such host", .unreachable("The hostname doesn’t exist.")),
        (1, "failed to get app info: connection refused", .unreachable("failed to get app info: connection refused")),
        (0, "", .signedIn),
        (0, "Unable to find token for provided application. Please run login command to generate token.", .signInNeeded),
        (1, "Unable to find token for provided application. Please run login command to generate token.", .signInNeeded),
        (1, "something new", .unknown("something new")),
        (1, "", .unknown("cloudflared stopped with code 1.")),
    ] as [(Int32, String, AccessStatus)])
    func messages(_ code: Int32, _ text: String, _ expected: AccessStatus) {
        #expect(CloudflareAccess.status(exitCode: code, errorOutput: text) == expected)
    }

    /// A stand-in that prints a token the way cloudflared does.
    @Test func theTokenIsNeverRead() async throws {
        let home = try Home("Host a\n")
        try home.write("#!/bin/sh\necho \(webToken)\necho \"new problem \(webToken)\" >&2\nexit 1\n", "bin/cloudflared", mode: 0o700)
        let access = try #require(CloudflareAccess(program: home.url.appending(path: "bin/cloudflared").path))
        #expect(await access.status(of: "x.example.com") == .unknown("new problem ‹hidden›"))
    }
}

@Suite struct ConnectionTests {
    static let reached = "debug1: Remote protocol version 2.0, remote software version OpenSSH_9.6\n"
    static let known = reached + "debug1: Host '192.0.2.10' is known and matches the ED25519 host key.\n"

    private func outcomes(_ text: String, _ code: Int32 = 255) -> [ConnectionTest.Outcome] {
        ConnectionTest.steps(CommandResult(status: code, output: "", errorOutput: text), through: nil).map(\.outcome)
    }

    @Test func eachStageIsToldApart() {
        #expect(outcomes(Self.known + "Authenticated to a ([192.0.2.10]:22) using \"publickey\".\n", 0) == [.passed, .passed, .passed])
        // The server's shell may not know the command. Signing in worked.
        #expect(outcomes(Self.known + "Authenticated to a (via proxy) using \"publickey\".\n", 127) == [.passed, .passed, .passed])
        #expect(outcomes(Self.known + "me@a: Permission denied (publickey).\n") == [.passed, .passed, .failed])
        #expect(outcomes(Self.reached + "No ED25519 host key is known for a and you have requested strict checking.\nHost key verification failed.\n") == [.passed, .failed])
        #expect(outcomes(Self.reached + "@    WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED!     @\nHost key verification failed.\n") == [.passed, .failed])
        #expect(outcomes("debug1: Connecting to a [192.0.2.10] port 22.\nssh: connect to host a port 22: Connection refused\n") == [.failed])
        #expect(outcomes("") == [.failed])
    }

    @Test func theReasonIsShown() {
        let steps = ConnectionTest.steps(CommandResult(status: 255, output: "", errorOutput: "debug1: x\nssh: connect to host a port 22: Connection refused\n"), through: nil)
        #expect(steps.map(\.detail) == ["ssh: connect to host a port 22: Connection refused"])
    }

    /// Recorded from ssh. Only the first means that the machine behind the jump host is unreachable.
    @Test func aCutConnectionIsNotBlamedOnTheLastHost() {
        func detail(_ text: String, through: String?) -> String {
            ConnectionTest.steps(CommandResult(status: 255, output: "", errorOutput: text), through: through)[0].detail
        }
        let end = "kex_exchange_identification: Connection closed by remote host\nConnection closed by UNKNOWN port 65535\n"
        #expect(detail("channel 0: open failed: connect failed: Connection refused\nstdio forwarding failed\n" + end, through: "gate").hasPrefix("gate can’t reach it (Connection refused)."))
        #expect(detail("Connection closed by 192.0.2.1 port 22\n" + end, through: "gate").contains("this host may be fine"))
        #expect(detail("kex_exchange_identification: read: Connection reset by peer\nConnection reset by 192.0.2.1 port 22\n", through: nil).hasPrefix("It hung up"))
    }

    @Test func jumpHostsComeFirst() async throws {
        let home = try Home("Host vm\n  ProxyJump gate,me@inner:2222\nHost gate\n  ProxyJump outer\nHost outer\n  Port 1\nHost loop\n  ProxyJump pool\nHost pool\n  ProxyJump loop\n")
        let test = ConnectionTest(configPath: home.url.appending(path: ".ssh/config").path)
        let chain = try await test.chain(to: "vm")
        #expect(chain.map(\.name) == ["outer", "gate", "me@inner:2222", "vm"])
        #expect(chain.map(\.through) == [nil, nil, "gate", nil])
        #expect(test.arguments(chain[2]).suffix(5) == ["-J", "gate", "--", "ssh://me@inner:2222", "true"])
        await #expect(throws: ConfigRejected.self) { try await test.chain(to: "loop") }
    }

    /// One host down: only that one is blamed, and hosts behind it aren't tried.
    @Test func theFailingHopIsNamed() async throws {
        let home = try Home("Host vm\n  ProxyJump gate\nHost gate\n  Port 1\n")
        for (broken, expected) in [("gate", ["gate": [ConnectionTest.Outcome.failed], "vm": [.skipped]]), ("vm", ["gate": [.passed, .passed, .passed], "vm": [.failed]])] {
            try home.write("""
            #!/bin/sh
            for last; do host=$previous; previous=$last; done
            if [ "$host" = \(broken) ]; then echo "ssh: connect to host $host port 22: Operation timed out" >&2; exit 255; fi
            printf 'debug1: Remote protocol version 2.0\\ndebug1: Host '"'"'x'"'"' is known and matches the ED25519 host key.\\nAuthenticated to x using "publickey".\\n' >&2
            """, "bin/ssh", mode: 0o700)
            let result = Result()
            await ConnectionTest(configPath: home.url.appending(path: ".ssh/config").path, ssh: home.url.appending(path: "bin/ssh").path).run("vm") { await result.set($0) }
            let hops = await result.hops
            #expect(hops.map(\.name) == ["gate", "vm"])
            #expect(Dictionary(uniqueKeysWithValues: hops.map { ($0.name, $0.steps.map(\.outcome)) }) == expected)
        }
    }

    private actor Result {
        var hops: [ConnectionTest.Hop] = []
        func set(_ new: [ConnectionTest.Hop]) { hops = new }
    }
}

@Suite struct Tunnels {
    @Test func commandLines() {
        func command(_ text: String) -> TunnelList.Command? { TunnelList.Command(text.split(separator: " ").map(String.init)) }
        let withToken = command("/opt/homebrew/bin/cloudflared tunnel --protocol http2 run --token \(tunnelToken)")
        #expect(withToken?.usesToken == true)
        #expect(!"\(String(describing: withToken))".contains(tunnelToken))
        #expect(command("cloudflared tunnel run --token=\(tunnelToken)")?.usesToken == true)
        #expect(command("cloudflared tunnel --no-autoupdate --loglevel info --metrics 127.0.0.1:0 run planner")?.name == "planner")
        #expect(command("cloudflared --config /x/c.yml tunnel run")?.configPath == "/x/c.yml")
        #expect(command("cloudflared tunnel --config /x/c.yml run")?.configPath == "/x/c.yml")
        #expect(command("cloudflared access ssh --hostname x") == nil)
        #expect(command("cloudflared tunnel list") == nil)
        #expect(command("/bin/zsh -c cloudflared tunnel run") == nil)
    }

    @Test func configFiles() {
        let parsed = TunnelList.parse(config: "# mine\ntunnel: planner\ncredentials-file: /x/y.json\n\ningress:\n  - hostname: a.example.com\n    service: http://localhost:7734\n  - hostname: \"b.example.com\"\n    path: /x\n    service: ssh://localhost:22\n  - service: http_status:404\nwarp-routing:\n  enabled: true\n")
        #expect(parsed.tunnel == "planner")
        #expect(parsed.routes == [.init(hostname: "a.example.com", service: "http://localhost:7734"), .init(hostname: "b.example.com", service: "ssh://localhost:22")])
        #expect(TunnelList.parse(config: "ingress:\n- hostname: a\n  service: b\n").routes.count == 1)
    }

    /// Another app's tunnel may run without a name. It must not be taken for the one in the config file.
    @Test func configFilesOnlyDescribeTheirOwnTunnel() throws {
        let config = "tunnel: planner\ncredentials-file: /x/11111111-2222-3333-4444-555555555555.json\n"
        func applies(_ words: String, _ id: String? = nil) throws -> Bool {
            TunnelList.applies(config, to: try #require(TunnelList.Command(words.split(separator: " ").map(String.init))), tunnelID: id)
        }
        #expect(try applies("cloudflared tunnel run planner"))
        #expect(try applies("cloudflared tunnel run", "11111111-2222-3333-4444-555555555555"))
        #expect(try applies("cloudflared tunnel --config /x/c.yml run"))
        #expect(try !applies("cloudflared tunnel run"))
        #expect(try !applies("cloudflared tunnel run", "99999999-2222-3333-4444-555555555555"))
        #expect(try !applies("cloudflared tunnel run other"))
        #expect(try !applies("cloudflared tunnel run --token x"))
    }

    @Test func health() {
        #expect(TunnelList.connections(readyAnswer: #"{"status":200,"readyConnections":4,"connectorId":"x"}"#) == 4)
        #expect(TunnelList.connections(readyAnswer: "404 page not found") == nil)
    }
}

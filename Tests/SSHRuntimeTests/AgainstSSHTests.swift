import Foundation
import SSHConfigKit
import Testing
@testable import SSHRuntime

struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

final class Folder {
    let url = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: "kitbag-ssh-\(UUID().uuidString)")
    init() throws { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: url) }
    func write(_ text: String, _ name: String) throws -> String {
        let path = url.appending(path: name).path
        try Data(text.utf8).write(to: URL(fileURLWithPath: path))
        return path
    }
}

/// The options the random configs set.
let compared = ["port", "user", "hostname", "identityfile", "serveraliveinterval", "connecttimeout", "proxycommand"]

func randomConfig(_ random: inout SeededRandom, include: String?) -> String {
    let ending = Int.random(in: 0..<4, using: &random) == 0 ? "\r\n" : "\n"
    var text = ""
    func option() -> String {
        let (key, value) = [
            ("Port", "\(Int.random(in: 1...9999, using: &random))"), ("User", ["u1", "\"u2\"", "u3 # note", "'u4'"].randomElement(using: &random)!),
            ("HostName", ["h1.example.com", "h2.example.com"].randomElement(using: &random)!),
            ("IdentityFile", ["/k/one", "\"/k/two words\"", "/k/back\\ slash", "\"/k/quo\\\"te\"", "/k/a#b"].randomElement(using: &random)!),
            ("ServerAliveInterval", "\(Int.random(in: 1...99, using: &random))"), ("proxycommand", "nc %h %p # part of it"), ("CONNECTTIMEOUT", "7"),
        ].randomElement(using: &random)!
        return ["", " ", "\t", "    "].randomElement(using: &random)! + key + [" ", "=", " = ", "  "].randomElement(using: &random)! + value + ending
    }
    let includeAt = include == nil ? -1 : Int.random(in: 0...4, using: &random)
    for _ in 0..<Int.random(in: 0...2, using: &random) { text += option() }
    for part in 0..<5 {
        if part == includeAt { text += "Include \"\(include!)\"" + ending }
        if Int.random(in: 0..<3, using: &random) == 0 {
            text += ["Match originalhost a", "Match all", "Match host h1.example.com", "Match !originalhost a,b", "Match user u1", "Match originalhost=c",
                     "Match host \"b*,h2*\" # note", "Match originalhost a exec true", "Match originalhost b !exec true"].randomElement(using: &random)! + ending
        } else {
            text += "Host " + (1...Int.random(in: 1...3, using: &random)).map { _ in ["a", "b", "c", "a*", "*", "!b", "?"].randomElement(using: &random)! }.joined(separator: " ") + ending
        }
        for _ in 0..<Int.random(in: 0...3, using: &random) { text += option() }
    }
    return text
}

@Suite struct AgainstSSH {
    /// Our explanation of where values come from must give the values ssh itself uses.
    @Test(arguments: 0..<4)
    func randomConfigsResolveTheSame(_ seed: Int) async throws {
        var random = SeededRandom(state: UInt64(seed) &* 1_000_003 &+ 5)
        let folder = try Folder(), reader = SSHSettingsReader()
        // What ssh uses when nothing is set.
        let empty = try folder.write("", "empty")
        for round in 0..<40 {
            let included = try folder.write(randomConfig(&random, include: nil), "inc-\(round)")
            let text = randomConfig(&random, include: Bool.random(using: &random) ? included : nil)
            let path = try folder.write(text, "config-\(round)")
            let set = try ConfigSet(rootPath: path)
            for alias in ["a", "b", "c", "zz"] {
                let real = try await reader.settings(for: alias, configPath: path)
                let defaults = try await reader.settings(for: alias, configPath: empty)
                let ours = set.resolve(alias, commandResult: { $0 == "true" })
                #expect(ours.undecided.isEmpty)
                for key in compared {
                    var seen = Set<String>()
                    // ssh lists a repeated key file once.
                    let values = ours.values[key]?.map(\.value).filter { seen.insert($0).inserted } ?? defaults[key]
                    #expect(values == real[key], "\(key) for \(alias) in:\n\(text)\n--- included:\n\((try? String(contentsOfFile: included, encoding: .utf8)) ?? "")")
                }
            }
        }
    }

    @Test func sshReadsOurQuotingBack() async throws {
        let folder = try Folder()
        for value in ["/k/plain", "/k/with space", "#hash", "/k/a#b", "/k/quo\"te", "/k/it's", "/k/back\\slash", "/k/end\\", "/k/two\\\\"] {
            var document = ConfigDocument("Host a\n")
            try document.setOption("IdentityFile", to: .single(value), in: document.host("a")!)
            let settings = try await SSHSettingsReader().settings(for: "a", configPath: folder.write(document.text, "config"))
            #expect(settings["identityfile"] == [value])
        }
    }

    @Test func aRejectedConfigGivesSSHsMessage() async throws {
        let path = try Folder().url.path
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: path) }
        try Data("Host a\n  NotAnOption 1\n".utf8).write(to: URL(fileURLWithPath: path + "/config"))
        do {
            _ = try await SSHSettingsReader().settings(for: "a", configPath: path + "/config")
            Issue.record("ssh accepted it")
        } catch let error as ConfigRejected {
            #expect(error.message.contains("line 2: Bad configuration option: notanoption"))
        }
    }

    @Test func aNameThatLooksLikeAnOptionIsRefused() async {
        await #expect(throws: ConfigRejected.self) { try await SSHSettingsReader().settings(for: "-oProxyCommand=x", configPath: "/dev/null") }
    }

    /// The whole path with the real ssh: includes, `Match exec`, a side effect on another host, saving.
    @Test func planningAndSavingWithSSH() async throws {
        let folder = try Folder()
        let extra = try folder.write("Host vm\n    HostName 127.0.0.1\n    ProxyJump box\n", "extra.conf")
        let text = "Include \"\(extra)\"\n\nMatch originalhost box exec \"true\"\n\tHostName 192.0.2.1\n\nHost box\n\tHostName box.example.com\n\nHost other\n\tPort 2\n"
        let path = try folder.write(text, "config")
        let store = try ConfigStore(rootPath: path, backupFolder: folder.url.appending(path: "Backups"), reader: SSHSettingsReader())
        var document = await store.current.root

        // The Match line wins, so this edit has no effect, and the plan says so.
        try document.setOption("HostName", to: .single("new.example.com"), in: document.host("box")!)
        #expect(try await store.plan([path: document], approvedCommands: ["true"]).effects.isEmpty)

        // Moving the include under a host makes vm lose its settings.
        let broken = ConfigDocument("Host box\n\tPort 1\nInclude \"\(extra)\"\n")
        let lost = try await store.plan([path: broken], approvedCommands: ["true"])
        #expect(lost.effects.first { $0.alias == "vm" }?.changes.map(\.option).contains("proxyjump") == true)

        document = await store.current.root
        try document.addHost(["new"], options: [("HostName", .single("new.example.com")), ("ProxyCommand", .single("cloudflared access ssh --hostname %h"))])
        let plan = try await store.plan([path: document], approvedCommands: ["true"])
        #expect(plan.affectedHosts == ["new"])
        #expect(plan.rejection == nil)
        try await store.save(plan, confirmedHosts: ["new"])
        #expect(try await SSHSettingsReader().settings(for: "new", configPath: path)["proxycommand"] == ["cloudflared access ssh --hostname %h"])
        #expect(try String(contentsOfFile: path, encoding: .utf8).hasPrefix(text))

        document = await store.current.root
        try document.setOption("NotAnOption", to: .single("1"), in: document.host("box")!)
        #expect(try await store.plan([path: document], approvedCommands: ["true"]).rejection?.contains("\(path)") == true)
    }
}

@Suite struct Commands {
    @Test func outputLargerThanAPipe() async throws {
        let result = try await CommandRunner.run("/usr/bin/seq", ["1", "60000"])
        #expect(result.status == 0)
        #expect(result.output.hasSuffix("60000\n"))
    }

    @Test func aStuckProgramIsStopped() async {
        let start = ContinuousClock.now
        await #expect(throws: CommandError.timedOut("/bin/sleep")) { try await CommandRunner.run("/bin/sleep", ["30"], timeout: .milliseconds(300)) }
        // Long before it would end by itself, also while other tests keep the Mac busy.
        #expect(ContinuousClock.now - start < .seconds(10))
    }

    @Test func argumentsAreNotReadByAShell() async throws {
        #expect(try await CommandRunner.run("/bin/echo", ["$(id)", "; ls"]).output == "$(id) ; ls\n")
    }
}

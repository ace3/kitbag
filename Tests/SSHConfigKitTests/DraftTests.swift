import Foundation
import Testing
@testable import SSHConfigKit

private let config = """
Include ~/.ssh/extra.d/*.conf

#SCE_GROUP:A:::work
#SCE_GROUP:B:A::deep
#SCE_GROUP:C:::home

# about web
Host web w1
\tHostName web.example.com
\tUser "deploy"  # keep me
\tIdentityFile ~/.ssh/one
\tIdentityFile ~/.ssh/two
\t#SCEGroup A
\t#SCEUnknown x

Host db
\tHostName 192.0.2.5
\tProxyJump web
\t#SCEGroup B

Host spare
\tPort 2200

Host *
\tUser everyone

"""

/// Edits a draft and gives back the lines that changed, by file.
private struct Bench {
    let sandbox: Sandbox
    var draft: ConfigDraft

    init(_ text: String = config, extra: String? = extraFile, managed: Bool = false) throws {
        sandbox = try Sandbox(config: text, extra: extra)
        draft = ConfigDraft(try ConfigSet(rootPath: sandbox.config, home: sandbox.home.path),
                            managedFolders: managed ? [sandbox.home.appending(path: ".ssh/extra.d").path] : [])
    }

    func host(_ id: String) throws -> HostEntry { try #require(HostInventory(draft.config()).host(id: id)) }
    /// Changes in the main file.
    var diff: [String] { changes(draft.base.root, draft.document(at: sandbox.config)!) }
}

@Suite struct DraftOptions {
    @Test func settingChangingAndClearing() throws {
        var bench = try Bench()
        try bench.draft.setOption("Port", to: "2222", of: bench.host("web"))
        #expect(bench.diff == ["+\tPort 2222"])
        try bench.draft.setOption("port", to: "", of: bench.host("web"))
        #expect(bench.draft.isEmpty)
        try bench.draft.setOption("User", to: "root", of: bench.host("web"))
        #expect(bench.diff == ["-\tUser \"deploy\"  # keep me", "+\tUser root  # keep me"])
        try bench.draft.setOption("User", to: "deploy", of: bench.host("web"))
        #expect(bench.diff == ["-\tUser \"deploy\"  # keep me", "+\tUser deploy  # keep me"])
    }

    @Test func leavingAFieldAloneChangesNothing() throws {
        var bench = try Bench()
        for option in bench.draft.ownOptions(of: try bench.host("web")) {
            try bench.draft.setOption(option.keyword, index: option.index, to: option.text, of: bench.host("web"))
        }
        try bench.draft.setText(bench.draft.text(of: bench.host("web")), of: bench.host("web"))
        try bench.draft.setNames(["web", "w1"], of: bench.host("web"))
        try bench.draft.renameGroup("A", to: "work")
        #expect(bench.draft.isEmpty)
    }

    @Test func repeatedOptions() throws {
        var bench = try Bench()
        try bench.draft.setOption("IdentityFile", index: 1, to: "~/my keys/b", of: bench.host("web"))
        try bench.draft.setOption("IdentityFile", index: 2, to: "~/three", of: bench.host("web"))
        #expect(bench.diff == ["-\tIdentityFile ~/.ssh/two", "+\tIdentityFile \"~/my keys/b\"", "+\tIdentityFile ~/three"])
        try bench.draft.setOption("IdentityFile", index: 0, to: " ", of: bench.host("web"))
        #expect(bench.draft.ownOptions(of: try bench.host("web")).filter { $0.key == "identityfile" }.map(\.text) == ["~/my keys/b", "~/three"])
    }

    @Test func optionsWithSeveralWords() throws {
        var bench = try Bench()
        try bench.draft.setOption("LocalForward", to: "8080 localhost:80", of: bench.host("db"))
        try bench.draft.setOption("SendEnv", to: "LANG LC_*", of: bench.host("db"))
        #expect(bench.diff == ["+\tLocalForward 8080 localhost:80", "+\tSendEnv LANG LC_*"])
        #expect(bench.draft.ownOptions(of: try bench.host("db")).suffix(2).map(\.text) == ["8080 localhost:80", "LANG LC_*"])
    }

    @Test func routes() throws {
        var bench = try Bench()
        try bench.draft.setRoute(.cloudflare(program: "/opt/cloudflared"), of: bench.host("db"))
        #expect(bench.diff == ["-\tProxyJump web", "+\tProxyCommand /opt/cloudflared access ssh --hostname %h"])
        #expect(try bench.host("db").route == .cloudflare("192.0.2.5"))
        try bench.draft.setRoute(.jump("spare"), of: bench.host("db"))
        #expect(bench.diff == ["-\tProxyJump web", "+\tProxyJump spare"])
        try bench.draft.setRoute(.command("nc %h %p"), of: bench.host("db"))
        #expect(try bench.host("db").route == .command("nc %h %p"))
        try bench.draft.setRoute(.direct, of: bench.host("db"))
        #expect(bench.diff == ["-\tProxyJump web"])
    }

    @Test func directAlsoTurnsOffARouteFromElsewhere() throws {
        var bench = try Bench("Host a\n  User x\nHost *\n  ProxyJump gate\n", extra: nil)
        try bench.draft.setRoute(.direct, of: bench.host("a"))
        #expect(bench.diff == ["+  ProxyCommand none"])
        #expect(try bench.host("a").route == .direct)
    }
}

@Suite struct DraftAutoRoute {
    static let text = "Host gate\n  User x\n\n# home server\nHost homelab h2\n  HostName ssh.example.com\n  ProxyCommand /opt/cloudflared access ssh --hostname %h\n  #SCEGroup A\n\nHost last\n  Port 1\n"
    static let match = "Match originalhost homelab,h2 exec \"/usr/bin/nc -z -G 1 192.0.2.120 22 >/dev/null 2>&1\"\n  HostName 192.0.2.120\n  ProxyCommand none\n\n"

    @Test func addingChangingAndRemoving() throws {
        var bench = try Bench(Self.text, extra: nil)
        try bench.draft.setAutoRoute("192.0.2.120", of: bench.host("homelab"))
        let expected = Self.text.replacingOccurrences(of: "# home server", with: Self.match + "# home server").replacingOccurrences(of: "%h\n", with: "%h\n  HostKeyAlias ssh.example.com\n")
        #expect(bench.draft.document(at: bench.sandbox.config)!.text == expected)
        #expect(bench.draft.autoRoute(of: try bench.host("homelab"))?.address == "192.0.2.120")
        #expect(try bench.host("homelab").isConditional)

        // It decides the address and the route only while the check succeeds.
        let config = try bench.draft.config()
        #expect(config.resolve("homelab", commandResult: { _ in true })["hostname"]?.value == "192.0.2.120")
        #expect(HostInventory.route(config.resolve("r2", commandResult: { _ in true }), alias: "r2") == .direct)
        #expect(config.resolve("homelab", commandResult: { _ in false })["hostname"]?.value == "ssh.example.com")

        try bench.draft.setAutoRoute("192.0.2.121", of: bench.host("homelab"))
        #expect(bench.draft.document(at: bench.sandbox.config)!.text == expected.replacingOccurrences(of: "192.0.2.120", with: "192.0.2.121"))
        try bench.draft.setAutoRoute("", of: bench.host("homelab"))
        #expect(bench.diff == ["+  HostKeyAlias ssh.example.com"])
    }

    @Test func followsItsHost() throws {
        var bench = try Bench(Self.text, extra: nil)
        try bench.draft.setAutoRoute("192.0.2.120", of: bench.host("homelab"))
        try bench.draft.setNames(["box"], of: bench.host("homelab"))
        #expect(bench.draft.autoRoute(of: try bench.host("box"))?.address == "192.0.2.120")
        try bench.draft.move(bench.host("box"), toGroup: nil, before: bench.host("gate"))
        let blocks = bench.draft.document(at: bench.sandbox.config)!.blocks.filter { $0.kind != .global }
        #expect(blocks.map(\.kind) == [.match, .host, .host, .host])
        #expect(blocks[1].arguments == ["box"])
        try bench.draft.remove(bench.host("box"))
        #expect(bench.draft.document(at: bench.sandbox.config)!.blocks.filter { $0.kind == .match }.isEmpty)
    }

    @Test(arguments: ["1.2.3.4; rm", "$(x)", "a b", "-x", "a\"b", "a`b"]) func addressesThatCouldRunSomething(_ address: String) throws {
        var bench = try Bench(Self.text, extra: nil)
        #expect(throws: ConfigEditError.self) { try bench.draft.setAutoRoute(address, of: bench.host("homelab")) }
    }
}

@Suite struct DraftHosts {
    @Test func adding() throws {
        var bench = try Bench()
        try bench.draft.addHost("new", options: [("HostName", "new.example.com"), ("User", "")], group: "A")
        // Below its group's last host and above "Host *".
        #expect(bench.diff == ["+", "+Host new", "+\tHostName new.example.com", "+\t#SCEGroup A"] || bench.diff == ["+Host new", "+\tHostName new.example.com", "+\t#SCEGroup A", "+"])
        #expect(HostInventory(try bench.draft.config()).hosts.map(\.alias) == ["web", "new", "db", "spare", "vm"])
        try bench.draft.addHost("loose", options: [], group: nil)
        #expect(HostInventory(try bench.draft.config()).hosts.map(\.alias) == ["web", "new", "db", "spare", "loose", "vm"])
        #expect(bench.draft.document(at: bench.sandbox.config)!.blocks.last?.arguments == ["*"])
        for bad in ["web", "w1", "vm", "a b", "", "*", "-x"] { #expect(throws: ConfigEditError.self) { try bench.draft.addHost(bad, options: [], group: nil) } }
    }

    @Test func addingToAnEmptyFile() throws {
        var bench = try Bench("", extra: nil)
        try bench.draft.addHost("a", options: [("User", "me")], group: nil)
        #expect(bench.draft.document(at: bench.sandbox.config)!.text == "Host a\n    User me\n")
    }

    @Test func renaming() throws {
        var bench = try Bench()
        try bench.draft.setNames(["site", "w1"], of: bench.host("web"))
        #expect(bench.diff == ["-Host web w1", "+Host site w1"])
        #expect(throws: ConfigEditError.nameInUse("db")) { try bench.draft.setNames(["db"], of: bench.host("site")) }
        #expect(throws: ConfigEditError.self) { try bench.draft.setNames(["*"], of: bench.host("site")) }
    }

    @Test func duplicating() throws {
        var bench = try Bench()
        try bench.draft.duplicate(bench.host("db"), as: "db2")
        #expect(bench.diff.filter { $0 != "+" } == ["+Host db2", "+\tHostName 192.0.2.5", "+\tProxyJump web", "+\t#SCEGroup B"])
        #expect(throws: ConfigEditError.nameInUse("web")) { try bench.draft.duplicate(bench.host("db"), as: "web") }
    }

    @Test func removing() throws {
        var bench = try Bench()
        try bench.draft.remove(bench.host("db"))
        #expect(bench.diff.allSatisfy { $0.hasPrefix("-") })
        #expect(bench.diff.filter { $0 != "-" } == ["-Host db", "-\tHostName 192.0.2.5", "-\tProxyJump web", "-\t#SCEGroup B"])
    }

    @Test func turningOffAndOnGivesBackTheSameBytes() throws {
        var bench = try Bench()
        try bench.draft.setDisabled(true, bench.host("web"))
        #expect(bench.diff.filter { $0.hasPrefix("+") }.allSatisfy { $0.hasPrefix("+#off> ") })
        let off = try bench.host("off:web")
        #expect(off.isDisabled)
        #expect(off.groupID == "A")
        #expect(off.user == "deploy")
        #expect(try !bench.draft.config().aliases.contains("web"))
        #expect(bench.draft.text(of: off).hasPrefix("# about web\nHost web w1\n"))
        try bench.draft.setDisabled(false, off)
        #expect(bench.draft.isEmpty)
    }

    @Test func hostsTurnedOffNextToEachOther() throws {
        var bench = try Bench("Host a\n  Port 1\nHost b\n  Port 2\nHost c\n  Port 3", extra: nil)
        for id in ["b", "a"] { try bench.draft.setDisabled(true, bench.host(id)) }
        #expect(HostInventory(try bench.draft.config()).hosts.map(\.id) == ["c", "off:a", "off:b"])
        // The lines above "Host c" are not its comments.
        try bench.draft.remove(bench.host("c"))
        #expect(HostInventory(try bench.draft.config()).hosts.map(\.id) == ["off:a", "off:b"])
        try bench.draft.remove(bench.host("off:a"))
        try bench.draft.setDisabled(false, bench.host("off:b"))
        #expect(bench.draft.document(at: bench.sandbox.config)!.text.trimmingCharacters(in: .newlines) == "Host b\n  Port 2")
    }

    @Test func editingTheText() throws {
        var bench = try Bench()
        let text = bench.draft.text(of: try bench.host("db"))
        try bench.draft.setText(text.replacingOccurrences(of: "192.0.2.5", with: "192.0.2.6"), of: bench.host("db"))
        #expect(bench.diff == ["-\tHostName 192.0.2.5", "+\tHostName 192.0.2.6"])
        #expect(throws: ConfigEditError.self) { try bench.draft.setText("Host a\nHost b\n", of: bench.host("db")) }
        #expect(throws: ConfigEditError.self) { try bench.draft.setText("", of: bench.host("db")) }
    }

    @Test func movingToAGroupAndAPlace() throws {
        var bench = try Bench()
        try bench.draft.move(bench.host("spare"), toGroup: "A")
        #expect(bench.diff == ["+\t#SCEGroup A"])
        try bench.draft.move(bench.host("spare"), toGroup: "A", before: bench.host("web"))
        #expect(HostInventory(try bench.draft.config()).hosts(inGroup: "A").map(\.host.alias) == ["spare", "web"])
        try bench.draft.move(bench.host("web"), toGroup: nil, before: bench.host("db"))
        let document = bench.draft.document(at: bench.sandbox.config)!
        #expect(document.blocks.compactMap(\.aliases.first) == ["spare", "web", "db"])
        #expect(document.text.contains("# about web\nHost web w1\n"))
    }

    /// A host defined twice keeps both sections apart.
    @Test func aNameThatIsUsedTwice() throws {
        var bench = try Bench("Host a\n  Port 1\n\nHost a\n  User x\n\nHost b\n  Port 2\n", extra: nil)
        try bench.draft.setOption("User", to: "y", of: bench.host("a#2"))
        try bench.draft.move(bench.host("a#2"), toGroup: nil, before: bench.host("a"))
        #expect(bench.draft.document(at: bench.sandbox.config)!.text == "Host a\n  User y\n\nHost a\n  Port 1\n\nHost b\n  Port 2\n")
    }

    @Test func aHostInAnotherFileCanJoinAGroup() throws {
        var bench = try Bench()
        try bench.draft.move(bench.host("vm"), toGroup: "C")
        #expect(bench.diff.isEmpty)
        #expect(bench.draft.document(at: bench.sandbox.extra)!.text == extraFile + "    #SCEGroup C\n")
    }

    @Test func filesOfAScriptAreNotEdited() throws {
        var bench = try Bench(managed: true)
        #expect(throws: ConfigSaveError.managed([bench.sandbox.extra])) { try bench.draft.setOption("User", to: "x", of: bench.host("vm")) }
        #expect(throws: ConfigSaveError.managed([bench.sandbox.extra])) { try bench.draft.move(bench.host("vm"), toGroup: "C") }
        #expect(bench.draft.isEmpty)
    }
}

@Suite struct DraftGroups {
    @Test func addingRenamingAndRemoving() throws {
        var bench = try Bench()
        let id = try bench.draft.addGroup("new", parent: "A")
        #expect(bench.diff.filter { $0 != "+" } == ["+#SCE_GROUP:\(id):A::new"])
        try bench.draft.removeGroup(id)
        try bench.draft.renameGroup("B", to: "deeper")
        #expect(bench.diff.filter { $0.count > 1 } == ["-#SCE_GROUP:B:A::deep", "+#SCE_GROUP:B:A::deeper"])
    }

    @Test func removingAGroupKeepsEveryHost() throws {
        var bench = try Bench()
        try bench.draft.move(bench.host("vm"), toGroup: "B")
        try bench.draft.setDisabled(true, bench.host("db"))
        try bench.draft.removeGroup("B")
        #expect(try bench.host("vm").groupID == "A")
        #expect(try bench.host("off:db").groupID == "A")
        try bench.draft.removeGroup("A")
        #expect(try bench.host("web").groupID == nil)
        #expect(try bench.host("off:db").groupID == nil)
        #expect(HostInventory(try bench.draft.config()).groups.map(\.name) == ["home"])
    }
}

@Suite struct DraftBasics {
    @Test func aNewerReadIsAcceptedOnlyWhenEditedFilesAreTheSame() throws {
        var bench = try Bench()
        try bench.draft.setOption("Port", to: "1", of: bench.host("db"))
        try bench.sandbox.write("Host vm\n\nHost vm2\n", bench.sandbox.extra)
        let other = try ConfigSet(rootPath: bench.sandbox.config, home: bench.sandbox.home.path)
        #expect(try bench.draft.rebased(onto: other)?.config().aliases.contains("vm2") == true)
        try bench.sandbox.write(config + "# theirs\n", bench.sandbox.config)
        #expect(bench.draft.rebased(onto: try ConfigSet(rootPath: bench.sandbox.config, home: bench.sandbox.home.path)) == nil)
    }

    @Test func movingAnIncludeToTheTop() throws {
        var bench = try Bench("Host a\n  Port 1\nInclude ~/.ssh/extra.d/*.conf ~/.ssh/other\n")
        try bench.draft.liftInclude(file: bench.sandbox.config, line: 2)
        #expect(bench.draft.document(at: bench.sandbox.config)!.text == "Include ~/.ssh/extra.d/*.conf ~/.ssh/other\n\nHost a\n  Port 1\n")
        #expect(HostInventory(try bench.draft.config()).hosts.map(\.alias) == ["a", "vm"])
    }

    @Test func filesOfAnUnsavedIncludeAreShownButNotEdited() throws {
        var bench = try Bench("#SCE_GROUP:A:::work\nHost a\n  Port 1\n")
        try bench.draft.addInclude("~/.ssh/extra.d/*.conf")
        #expect(throws: ConfigEditError.notLoaded(bench.sandbox.extra)) { try bench.draft.setOption("User", to: "x", of: bench.host("vm")) }
        try bench.draft.move(bench.host("a"), toGroup: "A")
        try bench.draft.addHost("b", options: [], group: "A")
        #expect(HostInventory(try bench.draft.config()).hosts(inGroup: "A").map(\.host.alias) == ["a", "b"])
    }

    @Test func whichHostsWereEdited() throws {
        var bench = try Bench()
        try bench.draft.setOption("Port", to: "1", of: bench.host("db"))
        try bench.draft.setNames(["site", "w1"], of: bench.host("web"))
        try bench.draft.move(bench.host("spare"), toGroup: "A")
        #expect(ConfigSet.editedHosts(from: bench.draft.base, to: try bench.draft.config()) == ["db", "web", "site"])
    }

    /// Hosts that appear or vanish with an Include must be confirmed, not taken as edited.
    @Test func hostsBehindAnIncludeAreSideEffects() throws {
        var bench = try Bench()
        try bench.draft.removeLine(file: bench.sandbox.config, line: 0)
        #expect(ConfigSet.editedHosts(from: bench.draft.base, to: try bench.draft.config()).isEmpty)
        bench = try Bench(config.replacingOccurrences(of: "Include ~/.ssh/extra.d/*.conf\n", with: ""))
        try bench.draft.addInclude("~/.ssh/extra.d/*.conf")
        #expect(ConfigSet.editedHosts(from: bench.draft.base, to: try bench.draft.config()).isEmpty)
    }

    /// Any series of edits: lines of hosts that weren't touched stay as they were, in every kind of file.
    @Test func randomEditsLeaveOtherHostsAlone() throws {
        var random = SeededRandom(state: 21)
        for round in 0..<400 {
            let text = randomConfig(&random, names: ["a", "b", "c", "d", "*", "a*"]).text
            let set = try ConfigSet(rootPath: "/none/config", home: "/none") { _ in Data(text.utf8) }
            var draft = ConfigDraft(set)
            guard let host = HostInventory(set).hosts.randomElement(using: &random) else { continue }
            let others = { (draft: ConfigDraft) throws -> [String] in
                let document = draft.document(at: "/none/config")!
                return document.blocks.filter { $0.kind != .global && $0.arguments != host.arguments(in: set) }.map { document.text(of: $0).trimmingCharacters(in: .newlines) }
            }
            let before = try others(draft)
            switch round % 7 {
            case 0: try draft.setOption("Compression", to: "yes", of: host)
            case 1: try draft.setOption("Port", to: "", of: host)
            case 2: try draft.setRoute(.jump("x"), of: host)
            case 3: try draft.remove(host)
            case 4: try draft.setText("Host \(host.arguments(in: set).joined(separator: " "))\n  Port 1\n", of: host)
            case 5: try draft.setDisabled(true, host)
            default: try draft.setOption("IdentityFile", index: 9, to: "/k/new", of: host)
            }
            #expect(try others(draft) == before, "round \(round):\n\(text)")
            if round % 7 == 5, let off = HostInventory(try draft.config()).hosts.first(where: \.isDisabled) {
                try draft.setDisabled(false, off)
                #expect(draft.isEmpty, "round \(round):\n\(text)")
            }
        }
    }
}

extension HostEntry {
    fileprivate func arguments(in set: ConfigSet) -> [String] { set.document(at: file)!.blocks.first { $0.headerLine == headerLine }!.arguments }
}

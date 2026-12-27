import Foundation
import Testing
@testable import SSHConfigKit

func inventory(_ text: String, extra: String? = nil) throws -> HostInventory {
    let sandbox = try Sandbox(config: text, extra: extra)
    return HostInventory(try ConfigSet(rootPath: sandbox.config, home: sandbox.home.path))
}

@Suite struct Inventory {
    @Test func groupsAndTheirHosts() throws {
        let inventory = try inventory("""
        #SCE_GROUP:A:::work
        #SCE_GROUP:B:A::deep
        #SCE_GROUP:C:B::deeper
        #SCE_GROUP:D:gone::orphan
        Host one
            #SCEGroup A
        Host two
            #SCEGroup C
        Host three
            #SCEGroup nowhere
        Host *
            User me
        """)
        #expect(inventory.topLevelGroups.map(\.name) == ["work", "orphan"])
        #expect(inventory.path(toGroup: "C").map(\.name) == ["work", "deep", "deeper"])
        #expect(inventory.hosts(inGroup: "A").map(\.host.alias) == ["one"])
        #expect(inventory.hosts(inGroup: "C").map(\.host.alias) == ["two"])
        #expect(inventory.hosts(inGroup: nil).map(\.host.alias) == ["three"])
        #expect(inventory.hosts.allSatisfy { $0.user == "me" })
    }

    @Test func groupsThatContainEachOtherDoNotHang() throws {
        let inventory = try inventory("#SCE_GROUP:A:B::a\n#SCE_GROUP:B:A::b\nHost x\n  #SCEGroup A\n")
        #expect(inventory.path(toGroup: "A").count == 2)
    }

    @Test func hostsBehindAJumpHostAreListedUnderIt() throws {
        let inventory = try inventory("""
        Include ~/.ssh/extra.d/*.conf
        #SCE_GROUP:A:::work
        Host box
            #SCEGroup A
        Host elsewhere
            ProxyJump box
            #SCEGroup A
        """, extra: "Host vm\n  ProxyJump me@box:22\nHost inner\n  ProxyJump vm\nHost lost\n  ProxyJump missing\nHost loop1\n  ProxyJump loop2\nHost loop2\n  ProxyJump loop1\n")
        let rows = inventory.hosts(inGroup: "A")
        #expect(rows.map(\.host.alias) == ["box", "vm", "inner", "elsewhere"])
        #expect(rows.map(\.depth) == [0, 1, 2, 0])
        // Every host is listed exactly once, whatever the jumps look like.
        #expect(inventory.hosts(inGroup: nil).map(\.host.alias) == ["lost", "loop1", "loop2"])
    }

    @Test(arguments: [
        ("", HostRoute.direct), ("ProxyJump none\nProxyCommand nc %h", .direct), ("ProxyCommand none\nProxyJump a", .direct),
        ("ProxyJump a,me@b:22,ssh://c:1,[::1]:22", .jump(["a", "b", "c", "::1"])), ("ProxyCommand nc a 1\nProxyJump b", .command("nc a 1")),
        ("ProxyCommand /opt/homebrew/bin/cloudflared access ssh --hostname %h", .cloudflare("real.example.com")),
        ("ProxyCommand cloudflared access tcp --hostname=x.example.com", .cloudflare("x.example.com")),
        ("ProxyCommand cloudflared tunnel run", .command("cloudflared tunnel run")),
    ])
    func routes(_ options: String, _ route: HostRoute) throws {
        #expect(try inventory("Host h\nHostName real.example.com\n\(options)\n").hosts[0].route == route)
    }

    @Test func aMatchLineMakesAHostConditional() throws {
        let inventory = try inventory("Match originalhost a exec \"true\"\n  Port 1\nHost a b\n  Port 2\nHost c*\n")
        #expect(inventory.hosts.map(\.alias) == ["a"])
        #expect(inventory.hosts[0].otherNames == ["b"])
        #expect(inventory.hosts[0].isConditional)
    }

    @Test func searching() throws {
        let inventory = try inventory("#SCE_GROUP:A:::work\nHost staging-web\n  HostName 192.0.2.1\nHost web\n  User deploy\n  #SCEGroup A\nHost db\n  HostName web.example.com\n")
        #expect(inventory.search("web").map(\.alias) == ["web", "staging-web", "db"])
        #expect(inventory.search("WORK dep").map(\.alias) == ["web"])
        #expect(inventory.search("192.0").map(\.alias) == ["staging-web"])
        #expect(inventory.search(" ").count == 3)
        #expect(inventory.search("nothing").isEmpty)
    }
}

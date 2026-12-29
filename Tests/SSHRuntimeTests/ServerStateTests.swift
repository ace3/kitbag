import Foundation
import Testing
@testable import SSHRuntime

private let debian = """
Welcome to web-1
#cpu
cpu  1000 0 500 8000 500 0 0 0 0 0
#programs
1 10 10 3000 systemd
812 100 50 25600 node (main) x
#cpu
cpu  1030 0 520 8040 510 0 0 0 0 0
#programs
1 10 10 3000 systemd
812 125 55 25600 node (main) x
900 5 5 100 new
#name
"Debian GNU/Linux 12 (bookworm)"
Linux 6.1.0-18-amd64
#processors
0
4
#page
4096
#load
0.52 7.10 0.30 1/312 4711
#uptime
90061.52 300000.00
#memory
MemTotal:        8000000 kB
MemFree:          500000 kB
MemAvailable:    6000000 kB
Buffers:          100000 kB
Cached:          3000000 kB
SwapTotal:       1000000 kB
SwapFree:         750000 kB
#failed
nginx.service loaded failed failed A high performance web server
● backup@daily.service loaded failed failed Backup
#restart
#disks
Filesystem     1024-blocks      Used Available Capacity Mounted on
udev               4000000         0   4000000       0% /dev
tmpfs               800000      1000    799000       1% /run
/dev/vda1         50000000  45000000   2500000      95% /
/dev/vda15          126678     11840    114838      10% /boot/efi
/dev/vdb         100000000  50000000  50000000      50% /srv/my data
/dev/vdb         100000000  50000000  50000000      50% /srv/my data/again
overlay           50000000  45000000   2500000      95% /var/lib/docker/overlay2/abc/merged
/dev/loop3           65000     65000         0     100% /snap/core/1
#end
"""

@Suite struct ServerStates {
    @Test func linux() throws {
        let state = try #require(ServerState.parse(debian))
        #expect(state.system == "Debian GNU/Linux 12 (bookworm)" && state.processors == 4 && state.load == [0.52, 7.10, 0.30] && state.uptime == 90061.52)
        // 100 ticks passed, 40 idle and 10 waiting for a disk.
        #expect(state.busy.map { abs($0 - 0.5) < 0.001 } == true)
        #expect(state.memory == .init(used: 2_000_000 * 1024, total: 8_000_000 * 1024) && state.swap?.share == 0.25)
        #expect(state.disks.map(\.path) == ["/", "/boot/efi", "/srv/my data"])
        #expect(state.fullestDisk?.path == "/" && state.fullestDisk?.isNearlyFull == true)
        #expect(state.failed?.map(\.name) == ["nginx.service", "backup@daily.service"] && state.failed?.first?.description == "A high performance web server")
        #expect(state.programs.map(\.name) == ["node (main) x", "systemd", "new"])
        #expect(state.programs.first.map { abs($0.busy - 0.3) < 0.001 && $0.memory == Int64(25600 * 4096) && $0.id == 812 } == true)
        #expect(state.concerns == ["2 services failed", "/ is 95% full", "Too much to do for its processors", "Wants a restart after an update"])
    }

    @Test func anOldLinuxWithoutSystemd() throws {
        let text = debian.replacing("MemAvailable:    6000000 kB\n", with: "").replacing(try Regex("(?s)#failed.*?#disks"), with: "#disks").replacing(try Regex("(?s)#programs.*?#(cpu|name)"), with: { "#\($0.output[1].substring!)" })
        let state = try #require(ServerState.parse(text))
        #expect(state.failed == nil && !state.wantsRestart && state.programs.isEmpty && state.busy != nil)
        #expect(state.memory?.used == Int64(4_400_000 * 1024))
    }

    @Test func aContainerSeesOnlyItsOverlay() throws {
        let state = try #require(ServerState.parse("#name\nLinux 6\n#disks\noverlay 100 50 50 50% /\noverlay 100 50 50 50% /var/x\n#end"))
        #expect(state.disks.map(\.path) == ["/"] && state.memory == nil && state.busy == nil && state.load.isEmpty && state.concerns.isEmpty)
    }

    @Test func mac() throws {
        let text = """
        #name
        macOS 15.6
        #processors
        8
        #load
        { 10.24 4.57 3.37 }
        #boot
        { sec = 1798415672, usec = 608433 } Mon Dec 28 06:54:32 2026
        1798415772
        #vmstat
        17179869184
        Mach Virtual Memory Statistics: (page size of 16384 bytes)
        Pages free:                                4659.
        Pages wired down:                        200000.
        Pages purgeable:                            1000.
        Anonymous pages:                         101000.
        Pages stored in compressor:             1318554.
        Pages occupied by compressor:            100000.
        #swap
        total = 2048.00M  used = 512.00M  free = 1536.00M  (encrypted)
        #top
        CPU usage: 24.83% user, 23.62% sys, 51.54% idle
        CPU usage: 14.33% user, 10.67% sys, 75.0% idle
        #ps
        21342  80.0  30704 Some App
        #disks
        /dev/disk3s1s1   1000   100   300    14%    /
        /dev/disk3s2     1000    50   300    12%    /System/Volumes/Preboot
        /dev/disk3s5     1000   500   300    71%    /System/Volumes/Data
        map auto_home       0     0     0   100%    /System/Volumes/Data/home
        //me@nas/my share 2000 1000 1000  50%    /Volumes/my share
        #end
        """
        let state = try #require(ServerState.parse(text))
        #expect(state.system == "macOS 15.6" && state.uptime == 100 && state.busy == 0.25 && state.load == [10.24, 4.57, 3.37] && state.failed == nil)
        #expect(state.memory?.used == 400_000 * 16384 && state.swap?.share == 0.25)
        #expect(state.disks == [ServerState.Disk(path: "/", used: 700 * 1024, free: 300 * 1024), ServerState.Disk(path: "/Volumes/my share", used: 1000 * 1024, free: 1000 * 1024)])
        #expect(state.programs == [ServerState.Program(id: 21342, name: "Some App", busy: 0.1, memory: Int64(30704 * 1024))])
    }

    @Test func anAnswerThatWasCut() {
        #expect(ServerState.parse(debian.replacing("\n#end", with: "")) == nil)
        #expect(ServerState.parse("This account is not available.\n") == nil)
    }

    @Test func logsOfAService() {
        #expect(ServerState.logCommand(of: "backup@daily.service") == "journalctl -n 200 -f -u backup@daily.service")
        for name in ["-x.service", "a b.service", "a;id", #"dev-disk\x2d1.device"#, ""] { #expect(ServerState.logCommand(of: name) == nil) }
    }

    /// The part for Linux has to be right for a real `sh` and `sed`, even if this isn't a Linux.
    @Test func theLinuxPartRunsInAShell() async throws {
        let sed = try #require(ServerState.script(withPrograms: true).firstMatch(of: /sed -E (".*?\/")/)?.1)
        let line = "812 (node (main) x) S 1 812 812 0 -1 4194560 100 200 3 4 125 55 7 8 20 0 11 0 12345 987654321 25600 18446744073709551615 1 1 0\n"
        #expect(try await CommandRunner.run("/bin/sh", ["-c", "sed -E \(sed)"], input: Data(line.utf8)).output == "812 125 55 25600 node (main) x\n")
        #expect(try await CommandRunner.run("/bin/sh", ["-n"], input: Data(ServerState.script(withPrograms: true).utf8)).status == 0)
    }

    @Test func overAConnection() async throws {
        let server = try await ForwardServer(), connection = try await ServerConnection.open(try await server.target())
        async let plain = ServerState.of(connection), full = ServerState.of(connection, withPrograms: true)
        let (first, second) = try await (plain, full)
        #expect(first.system?.hasPrefix("macOS") == true && first.busy != nil && first.memory != nil && first.uptime ?? 0 > 0 && first.disks.contains { $0.path == "/" } && first.programs.isEmpty)
        #expect(!second.programs.isEmpty && second.processors ?? 0 > 0 && second.load.count == 3)

        // Quotes, errors and more output than is kept.
        let result = try await connection.run("echo 'a  b'; echo oops >&2; exit 3")
        #expect(result.output == "a  b\n" && result.errorOutput == "oops\n" && result.status == 3 && !result.isCut)
        let long = try await connection.run("yes | head -c 300000", limit: 1000)
        #expect(long.output.count == 1000 && long.isCut)

        // Once it is closed, nothing connects anywhere else.
        await connection.close()
        await #expect(throws: ServerFailure(message: "The way to the server was cut.", isTemporary: true)) { try await connection.run("echo hello") }
        await #expect(throws: ServerFailure.self) { try await ServerState.of(connection) }
    }
}

@Suite struct Containers {
    private let failure = ServerFailure(message: "lost", isTemporary: true)
    private func parse(_ text: String) throws -> ContainerList? { try ContainerList.parse(text, orFail: failure) }

    @Test func docker() throws {
        let text = """
        #docker
        WARNING: Error loading config file
        {"ID":"0123456789ab","Names":"shop-web-1,other/web","Image":"nginx:1.27","State":"running","Status":"Up 3 days (healthy)","Ports":"0.0.0.0:8080->80/tcp","Labels":"com.docker.compose.project=shop,a=b=c"}
        {"ID":"1123456789ab","Names":"old","Image":"redis","Status":"Exited (1) 2 hours ago","Ports":"","Labels":""}
        {"ID":"2123456789ab","Names":"sick","Image":"api","State":"running","Status":"Up 1 hour (unhealthy)","Ports":"","Labels":""}
        {"ID":"$(id)","Names":"bad","Image":"x","State":"running"}
        #status 0
        """
        let list = try #require(try parse(text))
        #expect(list.tool == .docker && list.containers.map(\.name) == ["shop-web-1", "old", "sick"])
        #expect(list.containers[0].project == "shop" && list.containers[0].isUp && list.containers[0].ports == "0.0.0.0:8080->80/tcp" && !list.containers[0].isUnhealthy)
        #expect(list.containers[1].phase == .exited && !list.containers[1].isUp && list.containers[2].isUnhealthy)
        #expect(list.logCommand(of: list.containers[0])?.contains("docker logs -f --tail 200 0123456789ab") == true)
    }

    @Test func podman() throws {
        let id = String(repeating: "ab", count: 32)
        let list = try #require(try parse("#podman\n[\n {\"Id\": \"\(id)\", \"Names\": [\"db\"], \"Image\": \"postgres\", \"State\": \"running\", \"Status\": \"Up 2 days\",\n \"Labels\": {\"io.podman.compose.project\": \"shop\"}, \"Ports\": [{\"host_ip\": \"\", \"container_port\": 5432, \"host_port\": 5433, \"range\": 1, \"protocol\": \"tcp\"}]}\n]\n#status 0"))
        #expect(list.tool == .podman && list.containers == [Container(id: id, name: "db", image: "postgres", phase: .running, status: "Up 2 days", ports: "0.0.0.0:5433->5432/tcp", project: "shop")])
        #expect(try parse("#podman\n[]\n#status 0")?.containers == [])
    }

    @Test func whatGoesWrong() throws {
        #expect(try parse("#none\n#status 0") == nil)
        #expect(throws: failure) { try parse("") }
        #expect(throws: ServerFailure(message: "The user you sign in as may not use docker on this server.", isTemporary: false)) { try parse("#docker\npermission denied while trying to connect to the Docker daemon socket at unix:///var/run/docker.sock\n#status 1") }
        #expect(throws: ServerFailure(message: "Docker is installed on this server, but it isn’t running.", isTemporary: false)) { try parse("#docker\nCannot connect to the Docker daemon at unix:///var/run/docker.sock. Is the docker daemon running?\n#status 1") }
    }

    @Test func throughAServer() async throws {
        let script = """
        #!/bin/sh
        echo "$*" >> "${0%/*}/../calls"
        case "$1" in
        ps) echo '{"ID":"0123456789ab","Names":"it'"'"'s","Image":"nginx","State":"running","Status":"Up 1 second","Ports":"","Labels":""}';;
        stop) echo "Error response from daemon: no such thing"; exit 1;;
        exec) shift 3; exec "$@";;
        esac
        """
        let server = try await ForwardServer(programs: ["docker": script]), connection = try await ServerConnection.open(try await server.target())
        let list = try #require(try await ContainerList.on(connection)), container = try #require(list.containers.first)
        #expect(container.name == "it's")
        try await list.change(container, .restart, on: connection)
        await #expect(throws: ServerFailure(message: "Error response from daemon: no such thing", isTemporary: false)) { try await list.change(container, .stop, on: connection) }
        #expect(try await connection.run(try #require(list.shellCommand(in: container)), input: Data("echo in $0\n".utf8)).output == "in bash\n")
        #expect(try String(contentsOfFile: server.path + "/calls", encoding: .utf8).split(separator: "\n").map { $0.prefix(28) } == ["ps -a --format {{json .}}", "restart 0123456789ab", "stop 0123456789ab", "exec -it 0123456789ab sh -c "])
        await connection.close()
    }
}

@Suite struct TailscaleDevices {
    @Test func devices() throws {
        let json = """
        Warning: client version differs
        {"BackendState":"Running","CurrentTailnet":{"MagicDNSEnabled":true},"Peer":{
        "a":{"HostName":"web","DNSName":"web-1.tail1.ts.net.","OS":"linux","TailscaleIPs":["100.64.0.1","fd7a::1"],"Online":true},
        "b":{"HostName":"nas","DNSName":"nas.tail1.ts.net.","OS":"linux","Online":false},
        "c":{"HostName":"phone","DNSName":"phone.tail1.ts.net.","OS":"iOS","Online":true},
        "d":{"DNSName":"se-got.mullvad.ts.net.","OS":"linux","Online":true},
        "e":{"HostName":"bad","DNSName":"a b\\nProxyCommand x","OS":"linux"},
        "f":{}}}
        """
        let devices = try Tailscale.devices(json)
        #expect(devices.map(\.name) == ["web-1", "nas"] && devices[0].address == "web-1.tail1.ts.net" && devices[0].isOnline && !devices[1].isOnline)
        #expect(try Tailscale.devices(json.replacing("\"MagicDNSEnabled\":true", with: "\"MagicDNSEnabled\":false")).map(\.address) == ["100.64.0.1"])
    }

    @Test func turnedOff() {
        #expect(throws: Tailscale.Failure(message: "Tailscale is turned off.")) { try Tailscale.devices(#"{"BackendState":"Stopped"}"#) }
        #expect(throws: Tailscale.Failure(message: "You aren’t signed in to Tailscale.")) { try Tailscale.devices(#"{"BackendState":"NeedsLogin","Peer":null}"#) }
        #expect(throws: Tailscale.Failure.self) { try Tailscale.devices("nonsense") }
    }
}

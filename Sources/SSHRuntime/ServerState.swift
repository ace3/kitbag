import Foundation

/// How a server is doing at one moment. What a system doesn't tell is `nil`.
public struct ServerState: Sendable, Equatable {
    public struct Amount: Sendable, Equatable {
        /// In bytes.
        public let used: Int64, total: Int64
        /// From 0 to 1.
        public var share: Double { total > 0 ? (Double(used) / Double(total)).clamped : 0 }
    }

    public struct Disk: Sendable, Equatable, Identifiable {
        public let path: String
        public let used: Int64, free: Int64
        public var id: String { path }
        /// Without the part that Linux keeps for the administrator, as `df` counts.
        public var share: Double { used + free > 0 ? Double(used) / Double(used + free) : 0 }
        public var isNearlyFull: Bool { share >= 0.9 }
    }

    public struct Service: Sendable, Equatable, Identifiable {
        /// Such as `nginx.service`.
        public let name: String
        public let description: String
        public var id: String { name }
    }

    public struct Program: Sendable, Equatable, Identifiable {
        public let id: Int32
        public let name: String
        /// Of all processors together, from 0 to 1.
        public let busy: Double
        public let memory: Int64
    }

    /// Such as “Debian GNU/Linux 12 (bookworm)”.
    public internal(set) var system: String?
    public internal(set) var processors: Int?
    /// Programs that ran or waited, on average over 1, 5 and 15 minutes.
    public internal(set) var load: [Double] = []
    /// In seconds.
    public internal(set) var uptime: Double?
    /// The processors' work during the last second, from 0 to 1.
    public internal(set) var busy: Double?
    public internal(set) var memory: Amount?
    public internal(set) var swap: Amount?
    public internal(set) var disks: [Disk] = []
    /// `nil` where systemd doesn't run the services.
    public internal(set) var failed: [Service]?
    /// The busiest ones. Only if they were asked for.
    public internal(set) var programs: [Program] = []
    /// Debian and Ubuntu say so after some updates.
    public internal(set) var wantsRestart = false

    public var fullestDisk: Disk? { disks.max { $0.share < $1.share } }
    public var isMemoryNearlyFull: Bool { memory.map { $0.share >= 0.9 } ?? false }
    /// More work than the processors get done, for some minutes.
    public var isOverloaded: Bool { processors.map { load.count > 1 && load[1] > Double($0) * 1.5 } ?? false }

    /// What somebody should look at, in words.
    public var concerns: [String] {
        var all: [String] = []
        if let failed, !failed.isEmpty { all.append(failed.count == 1 ? "\(failed[0].name) failed" : "\(failed.count) services failed") }
        all += disks.filter(\.isNearlyFull).map { "\($0.path) is \(Int(($0.share * 100).rounded()))% full" }
        if isMemoryNearlyFull { all.append("Memory is nearly full") }
        if isOverloaded { all.append("Too much to do for its processors") }
        if wantsRestart { all.append("Wants a restart after an update") }
        return all
    }

    // MARK: Asking

    /// Works in any `sh`, which reads it as its input, so the user's own shell there doesn't matter. Each part starts with a line that says what it is. It only reads.
    static func script(withPrograms: Bool) -> String {
        #"""
        PATH="$PATH:/usr/sbin:/sbin"; export LC_ALL=C; programs=\#(withPrograms ? "yes" : "no")
        if [ "$(uname -s)" = Linux ]; then
        cpu() { echo "#cpu"; head -n 1 /proc/stat; if [ $programs = yes ]; then echo "#programs"; cat /proc/[0-9]*/stat 2>/dev/null | sed -E "s/^([0-9]+) \((.*)\) ([^ ]+ ){11}([0-9]+) ([0-9]+) ([^ ]+ ){8}([0-9]+) .*/\1 \4 \5 \7 \2/"; fi; }
        cpu; sleep 1; cpu
        echo "#name"; sed -n "s/^PRETTY_NAME=//p" /etc/os-release 2>/dev/null; echo "Linux $(uname -r)"
        echo "#processors"; grep -c "^processor" /proc/cpuinfo; getconf _NPROCESSORS_ONLN 2>/dev/null
        echo "#page"; getconf PAGESIZE 2>/dev/null
        echo "#load"; cat /proc/loadavg
        echo "#uptime"; cat /proc/uptime
        echo "#memory"; grep -E "^(MemTotal|MemFree|MemAvailable|Buffers|Cached|SwapTotal|SwapFree):" /proc/meminfo
        if [ -d /run/systemd/system ]; then echo "#failed"; systemctl list-units --failed --plain --no-legend --no-pager 2>/dev/null; fi
        if [ -f /run/reboot-required ]; then echo "#restart"; fi
        else
        echo "#name"; if command -v sw_vers >/dev/null 2>&1; then echo "macOS $(sw_vers -productVersion)"; else uname -sr; fi
        echo "#processors"; sysctl -n hw.ncpu
        echo "#load"; sysctl -n vm.loadavg
        echo "#boot"; sysctl -n kern.boottime; date +%s
        if command -v vm_stat >/dev/null 2>&1; then
        echo "#vmstat"; sysctl -n hw.memsize; vm_stat; echo "#swap"; sysctl -n vm.swapusage
        echo "#top"; top -l 2 -n 0 -s 1 | grep "^CPU usage"
        if [ $programs = yes ]; then echo "#ps"; ps -Aceo pid=,pcpu=,rss=,comm= -r | head -n 12; fi
        fi; fi
        echo "#disks"; df -Pkl 2>/dev/null || df -Pk 2>/dev/null
        echo "#end"

        """#
    }

    /// Takes about a second, because the processors' work is measured for that long.
    public static func of(_ connection: ServerConnection, withPrograms: Bool = false) async throws -> ServerState {
        let result = try await connection.run("/bin/sh -s", input: Data(script(withPrograms: withPrograms).utf8))
        guard let state = parse(result.output) else { throw result.status == 255 ? ServerFailure(result.errorOutput) : ServerFailure(message: "The server doesn’t say how it is doing. Kitbag can ask Linux, macOS and FreeBSD.", isTemporary: false) }
        return state
    }

    /// `nil` if the answer isn't complete.
    static func parse(_ text: String) -> ServerState? {
        let known: Set<String> = ["#cpu", "#programs", "#name", "#processors", "#page", "#load", "#uptime", "#memory", "#failed", "#restart", "#boot", "#vmstat", "#swap", "#top", "#ps", "#disks", "#end"]
        // Some parts come twice.
        var parts: [(name: String, lines: [String])] = []
        for line in text.split(whereSeparator: \.isNewline).map(String.init) {
            if known.contains(line) { parts.append((line, [])) } else if !parts.isEmpty { parts[parts.count - 1].lines.append(line) }
        }
        guard parts.last?.name == "#end" else { return nil }
        func all(_ name: String) -> [[String]] { parts.filter { $0.name == name }.map(\.lines) }
        func lines(_ name: String) -> [String] { all(name).last ?? [] }

        var state = ServerState()
        state.system = lines("#name").first.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"' ")) }
        // An ARM or container system may count none in `/proc/cpuinfo`.
        state.processors = lines("#processors").compactMap { Int($0) }.first { $0 > 0 }
        state.load = lines("#load").first.map { $0.split(whereSeparator: { " {}".contains($0) }).prefix(3).compactMap { Double($0) } } ?? []
        state.uptime = lines("#uptime").first.flatMap { $0.split(separator: " ").first }.flatMap { Double($0) }
        if let boot = all("#boot").last, boot.count == 2, let start = boot[0].firstMatch(of: /sec = (\d+)/).flatMap({ Double($0.1) }), let now = Double(boot[1]) { state.uptime = max(0, now - start) }

        let moments = all("#cpu").compactMap { Moment($0.first ?? "") }
        if moments.count == 2 { state.busy = moments[1].busy(since: moments[0]) }
        if let line = lines("#top").last, let idle = line.firstMatch(of: /([\d.]+)% idle/).flatMap({ Double($0.1) }) { state.busy = (1 - idle / 100).clamped }

        (state.memory, state.swap) = linuxMemory(lines("#memory"))
        if let memory = macMemory(lines("#vmstat")) { state.memory = memory }
        if let line = lines("#swap").first, let match = line.firstMatch(of: /total = ([\d.]+)M\s+used = ([\d.]+)M/), let total = Double(match.1), let used = Double(match.2), total > 0 { state.swap = Amount(used: Int64(used * 1_048_576), total: Int64(total * 1_048_576)) }

        state.disks = disks(lines("#disks"))
        if let failed = all("#failed").last {
            state.failed = failed.compactMap { line in
                // An older systemd may put a dot in front.
                let words = line.split(separator: " ").drop { !$0.contains(".") }
                return words.first.map { Service(name: String($0), description: words.dropFirst(4).joined(separator: " ")) }
            }
        }
        state.wantsRestart = !all("#restart").isEmpty

        let runs = all("#programs")
        if runs.count == 2, moments.count == 2 {
            state.programs = linuxPrograms(runs[0], runs[1], total: moments[1].total - moments[0].total, page: lines("#page").first.flatMap { Int64($0) } ?? 4096)
        } else {
            state.programs = lines("#ps").compactMap { line in
                let words = line.split(separator: " ", maxSplits: 3).map(String.init)
                guard words.count == 4, let id = Int32(words[0]), let busy = Double(words[1]), let memory = Int64(words[2]) else { return nil }
                return Program(id: id, name: words[3].trimmingCharacters(in: .whitespaces), busy: (busy / 100 / Double(state.processors ?? 1)).clamped, memory: memory * 1024)
            }
        }
        return state
    }

    /// The first line of `/proc/stat`, which counts since the start.
    private struct Moment {
        let total: Double, idle: Double

        init?(_ line: String) {
            let words = line.split(separator: " ")
            // Work for guests, at the end, is already part of the first numbers.
            let numbers = words.dropFirst().prefix(8).compactMap { Double($0) }
            guard words.first == "cpu", numbers.count >= 4 else { return nil }
            (total, idle) = (numbers.reduce(0, +), numbers[3] + (numbers.count > 4 ? numbers[4] : 0))
        }

        func busy(since old: Moment) -> Double? { total > old.total ? (1 - (idle - old.idle) / (total - old.total)).clamped : nil }
    }

    private static func linuxMemory(_ lines: [String]) -> (Amount?, Amount?) {
        var values: [String: Int64] = [:]
        for line in lines {
            let words = line.split(whereSeparator: { ": ".contains($0) })
            if words.count > 1 { values[String(words[0])] = Int64(words[1]).map { $0 * 1024 } }
        }
        guard let total = values["MemTotal"], total > 0 else { return (nil, nil) }
        // Before Linux 3.14 there was no estimate.
        let free = values["MemAvailable"] ?? (values["MemFree"] ?? 0) + (values["Buffers"] ?? 0) + (values["Cached"] ?? 0), swap = values["SwapTotal"] ?? 0
        return (Amount(used: max(0, total - free), total: total), swap > 0 ? Amount(used: max(0, swap - (values["SwapFree"] ?? 0)), total: swap) : nil)
    }

    /// As Activity Monitor counts: programs, what macOS itself holds, and what is compressed.
    private static func macMemory(_ lines: [String]) -> Amount? {
        guard let total = lines.first.flatMap({ Int64($0) }), let page = lines.dropFirst().first?.firstMatch(of: /page size of (\d+)/).flatMap({ Int64($0.1) }) else { return nil }
        func pages(_ name: String) -> Int64 { lines.first { $0.hasPrefix(name + ":") }.flatMap { Int64($0.dropFirst(name.count + 1).trimmingCharacters(in: CharacterSet(charactersIn: " ."))) } ?? 0 }
        let used = max(0, pages("Anonymous pages") - pages("Pages purgeable")) + pages("Pages wired down") + pages("Pages occupied by compressor")
        return Amount(used: min(total, used * page), total: total)
    }

    private static func disks(_ lines: [String]) -> [Disk] {
        var found: [(source: String, disk: Disk)] = [], isMac = false
        for line in lines {
            guard let match = line.wholeMatch(of: /(.+?)\s+(\d+)\s+(-?\d+)\s+(-?\d+)\s+(?:\d+%|-)\s+(\/.*)/), let size = Int64(match.2), let used = Int64(match.3), let free = Int64(match.4), size > 0 else { continue }
            var path = String(match.5)
            let source = String(match.1)
            // In memory, or a view of another one. Inside a container the first is all there is.
            if ["tmpfs", "devtmpfs", "udev", "none", "shm", "efivarfs", "overlay", "devfs", "ramfs"].contains(source) || source.hasPrefix("/dev/loop"), path != "/" { continue }
            if path == "/System/Volumes/Data" { (path, isMac) = ("/", true) } else if path.hasPrefix("/System/Volumes/") { continue }
            // On a Mac many volumes share one disk, so what is used is what isn't free.
            let disk = Disk(path: path, used: (isMac && path == "/" ? size - free : max(0, used)) * 1024, free: max(0, free) * 1024)
            if let index = found.firstIndex(where: { $0.disk.path == path }) { found[index] = (source, disk) } else if let index = found.firstIndex(where: { $0.source == source }) {
                // The same one in two places.
                if path.count < found[index].disk.path.count { found[index] = (source, disk) }
            } else { found.append((source, disk)) }
        }
        return found.map(\.disk).sorted { $0.path < $1.path }
    }

    private static func linuxPrograms(_ first: [String], _ second: [String], total: Double, page: Int64) -> [Program] {
        func read(_ lines: [String]) -> [Int32: (time: Double, memory: Int64, name: String)] {
            lines.reduce(into: [:]) { all, line in
                let words = line.split(separator: " ", maxSplits: 4).map(String.init)
                guard words.count == 5, let id = Int32(words[0]), let user = Double(words[1]), let system = Double(words[2]), let pages = Int64(words[3]) else { return }
                all[id] = (user + system, pages * page, words[4])
            }
        }
        guard total > 0 else { return [] }
        let old = read(first)
        return read(second).map { id, now in Program(id: id, name: now.name, busy: ((now.time - (old[id]?.time ?? now.time)) / total).clamped, memory: now.memory) }
            .sorted { ($0.busy, $0.memory, $1.id) > ($1.busy, $1.memory, $0.id) }.prefix(12).map { $0 }
    }

    /// Shows what a service wrote, for a terminal. `nil` for a name that doesn't look like one.
    public static func logCommand(of service: String) -> String? {
        guard service.wholeMatch(of: /[A-Za-z0-9:_.@][A-Za-z0-9:_.@-]*/) != nil else { return nil }
        return "journalctl -n 200 -f -u \(service)"
    }
}

extension Double {
    fileprivate var clamped: Double { isFinite ? Swift.min(1, Swift.max(0, self)) : 0 }
}

import Foundation
import SSHConfigKit
import Testing
@testable import SSHRuntime

extension ConfigSet {
    fileprivate func hosts(in paths: [String]) -> [String] { paths.flatMap { document(at: $0)?.blocks.flatMap(\.aliases) ?? [] } }
}

/// Reads this Mac's own config without writing to it. Prints counts and option names, never hosts or values.
/// Run with `SSHEDITOR_REAL_CONFIG=1 swift test --filter RealConfig`. If the config has a `Match exec` command,
/// allow it with `SSHEDITOR_REAL_COMMAND`. `SSHEDITOR_REAL_MANAGED` names a folder that another tool writes.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["SSHEDITOR_REAL_CONFIG"] == "1"))
struct RealConfig {
    /// The only `Match exec` command the check may run.
    static let knownCommand = ProcessInfo.processInfo.environment["SSHEDITOR_REAL_COMMAND"] ?? ""
    static let managedFolders = ProcessInfo.processInfo.environment["SSHEDITOR_REAL_MANAGED"].map { [NSHomeDirectory() + "/.ssh/" + $0] } ?? []

    /// A value the way `ssh -G` prints it.
    static func printed(_ key: String, _ value: ResolvedValue) -> String {
        switch (key, value.value.lowercased()) {
        case ("stricthostkeychecking", "yes"): "true"
        case ("stricthostkeychecking", "no"): "false"
        // One value stands for both interactive and bulk traffic.
        case ("ipqos", let text) where value.arguments.count == 1: "\(text) \(text)"
        case ("userknownhostsfile", _):
            value.arguments.map { $0.hasPrefix("~/") ? NSHomeDirectory() + $0.dropFirst() : $0 }.joined(separator: " ").lowercased()
        case (_, let text): text
        }
    }

    /// The main config and the backups next to it, read and written back.
    @Test func everyCopySurvivesARoundTrip() throws {
        let folder = NSHomeDirectory() + "/.ssh"
        let names = try FileManager.default.contentsOfDirectory(atPath: folder).filter { $0 == "config" || $0.hasPrefix("config.") || $0.hasPrefix("config-") || $0.hasPrefix("config_") }
        var count = 0
        for name in names {
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: "\(folder)/\(name)", isDirectory: &isFolder), !isFolder.boolValue else { continue }
            let data = try #require(try ConfigSet.readFile("\(folder)/\(name)"))
            #expect(ConfigDocument(data: data).data == data)
            count += 1
        }
        print("REAL round trips=\(count)")
    }

    @Test func readsTheSameAsSSH() async throws {
        let path = NSHomeDirectory() + "/.ssh/config"
        let set = try ConfigSet(rootPath: path)
        for file in set.paths { #expect(try ConfigSet.readFile(file) == set.document(at: file)!.data) }
        try #require(set.matchCommands.subtracting([Self.knownCommand]).isEmpty, "A Match exec command this check doesn't know")

        let reachable = try await CommandRunner.run("/bin/sh", ["-c", Self.knownCommand]).status == 0
        var same = 0, different: [String: Int] = [:]
        for alias in set.aliases {
            let real = try await SSHSettingsReader().settings(for: alias, configPath: path)
            for (key, values) in set.resolve(alias, commandResult: { _ in reachable }).values {
                // `none` turns these off, and ssh then prints nothing.
                if real[key] == nil, values[0].value.lowercased() == "none" { same += 1; continue }
                guard let actual = real[key] else { different["\(key) (not printed by ssh)", default: 0] += 1; continue }
                if actual.map({ $0.lowercased() }) == values.map({ Self.printed(key, $0) }) { same += 1 } else { different[key, default: 0] += 1 }
            }
        }
        print("REAL files=\(set.paths.count) hosts=\(set.aliases.count) groups=\(set.root.groups.count) includesUnderAHost=\(set.includes.count { $0.enclosingHeader != nil })")
        print("REAL values same as ssh=\(same) different=\(different)")
        #expect(different.isEmpty)
    }

    @Test func planningAnExtraHostAffectsNothingElse() async throws {
        let path = NSHomeDirectory() + "/.ssh/config"
        let folder = try Folder()
        let store = try ConfigStore(rootPath: path, backupFolder: folder.url, reader: SSHSettingsReader(), managedFolders: Self.managedFolders)
        var document = await store.current.root
        try #require(await store.current.matchCommands.subtracting([Self.knownCommand]).isEmpty)
        let start = ContinuousClock.now
        try document.addHost(["ssheditor-check"], options: [("Port", .single("2222"))])
        let plan = try await store.plan([path: document], approvedCommands: [Self.knownCommand])
        #expect(plan.rejection == nil)
        #expect(plan.affectedHosts == ["ssheditor-check"])
        print("REAL plan affected=\(plan.affectedHosts.count) removedLines=\(plan.diffs[0].lines.count { $0.kind == .removed }) time=\(ContinuousClock.now - start)")

        // Without its Include line, every host behind it must be reported.
        let include = try #require(await store.current.includes.first)
        let behind = Set(await store.current.hosts(in: include.paths))
        document = await store.current.root
        try document.removeLine(include.line)
        let without = try await store.plan([path: document], approvedCommands: [Self.knownCommand])
        #expect(!behind.isEmpty && Set(without.removedAliases) == behind)
        #expect(behind.isSubset(of: Set(without.effects.map(\.alias))))
        print("REAL hosts behind the Include=\(behind.count) reported=\(without.removedAliases.count) others affected=\(without.affectedHosts.subtracting(behind).count)")
        // Never saved.
    }
}

extension RealConfig {
    /// Every host is listed once, in a group the app shows, and can be sent to a terminal.
    @Test func everyHostIsShownOnce() throws {
        let set = try ConfigSet(rootPath: NSHomeDirectory() + "/.ssh/config")
        let inventory = HostInventory(set)
        let shown = (inventory.groups.map { Optional($0.id) } + [nil]).flatMap { group in inventory.hosts(inGroup: group).map { (group, $0.host.alias) } }
        #expect(shown.map(\.1).sorted() == set.aliases.sorted())
        for alias in set.aliases { #expect(throws: Never.self) { try Connector.command(for: alias) } }
        for group in inventory.groups { print("REAL group \(inventory.path(toGroup: group.id).map(\.name).joined(separator: " > ")): \(shown.count { $0.0 == group.id })") }
        print("REAL ungrouped: \(shown.count { $0.0 == nil })")
        for finding in Doctor(inventory).localFindings() { print("REAL finding \(finding.severity) \(finding.title) hosts=\(finding.hosts.count)") }
    }
}

extension RealConfig {
    /// Every kind of edit on every host, in memory only: the lines of all other hosts stay as they are.
    @Test func editsTouchOnlyTheirOwnHost() throws {
        let base = try ConfigSet(rootPath: NSHomeDirectory() + "/.ssh/config")
        let start = ConfigDraft(base, managedFolders: Self.managedFolders), inventory = HostInventory(base)
        func others(_ draft: ConfigDraft, _ host: HostEntry) throws -> [String] {
            let config = try draft.config()
            return config.paths.flatMap { path in
                let document = config.document(at: path)!
                return document.blocks.filter { $0.kind != .global && !$0.arguments.contains(host.alias) }.map { document.text(of: $0).trimmingCharacters(in: .newlines) }
            }
        }
        var edits = 0, locked = 0
        for host in inventory.hosts {
            if start.isManaged(host.file) {
                var draft = start
                #expect(throws: ConfigSaveError.managed([host.file])) { try draft.setOption("Port", to: "1", of: host) }
                locked += 1
                continue
            }
            let before = try others(start, host)
            let changes: [(inout ConfigDraft) throws -> Void] = [
                { try $0.setOption("Port", to: "2222", of: host) }, { try $0.setOption("User", to: "someone", of: host) }, { try $0.setOption("User", to: "", of: host) },
                { try $0.setRoute(.cloudflare(program: "/opt/homebrew/bin/cloudflared"), of: host) }, { try $0.setRoute(.direct, of: host) },
                { try $0.move(host, toGroup: inventory.groups.last?.id) }, { try $0.move(host, toGroup: nil) }, { try $0.setDisabled(true, host) }, { try $0.remove(host) },
            ]
            for change in changes {
                var draft = start
                try change(&draft)
                #expect(try others(draft, host) == before)
                edits += 1
            }
            var draft = start
            try draft.setDisabled(true, host)
            let off = HostInventory(try draft.config()).hosts.first { $0.isDisabled }
            try draft.setDisabled(false, try #require(off))
            #expect(draft.isEmpty)
        }
        for group in inventory.groups {
            var draft = start
            try draft.removeGroup(group.id)
            #expect(HostInventory(try draft.config()).hosts.count == inventory.hosts.count)
        }
        print("REAL edits=\(edits) lockedHosts=\(locked) groups=\(inventory.groups.count)")
    }
}

import Foundation
import Testing
@testable import SSHConfigKit

/// Answers with our own resolver, so these tests need no ssh. Agreement with ssh is tested separately.
struct FakeReader: EffectiveSettingsReader {
    func settings(for alias: String, configPath: String) async throws -> EffectiveSettings {
        let set = try ConfigSet(rootPath: configPath)
        if set.root.text.contains("BrokenOption") { throw ConfigRejected(message: "\(configPath): line 1: Bad configuration option: brokenoption") }
        return set.resolve(alias).values.mapValues { $0.map(\.value) }
    }
}

/// A throwaway home folder.
final class Sandbox {
    let home: URL
    var config: String { home.appending(path: ".ssh/config").path }
    var extra: String { home.appending(path: ".ssh/extra.d/one.conf").path }

    init(config text: String, extra: String? = nil) throws {
        home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: "kitbag-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home.appending(path: ".ssh/extra.d"), withIntermediateDirectories: true)
        try write(text, config)
        if let extra { try write(extra, self.extra) }
    }

    deinit { try? FileManager.default.removeItem(at: home) }

    func write(_ text: String, _ path: String) throws { try Data(text.utf8).write(to: URL(fileURLWithPath: path)) }
    func text(_ path: String) -> String { (try? String(contentsOfFile: path, encoding: .utf8)) ?? "<missing>" }
    func mode(_ path: String) -> Int { (try? FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int) ?? -1 }
    var backups: URL { home.appending(path: "Backups") }
    /// Anything a save left behind in the folder.
    var leftovers: [String] { (try? FileManager.default.contentsOfDirectory(atPath: home.appending(path: ".ssh").path).filter { $0.hasPrefix(".kitbag") }) ?? [] }

    func store(managed: [String] = []) throws -> ConfigStore {
        try ConfigStore(rootPath: config, home: home.path, backupFolder: backups, reader: FakeReader(), managedFolders: managed)
    }
}

let twoFiles = "Include ~/.ssh/extra.d/*.conf\n\nHost box\n\tPort 1\n\nHost other\n\tPort 2\n"
let extraFile = "Host vm\n    HostName 127.0.0.1\n    ProxyJump box\n"

@Suite struct Saving {
    func edited(_ store: ConfigStore, _ path: String, _ edit: (inout ConfigDocument) throws -> Void) async throws -> [String: ConfigDocument] {
        var document = await store.current.document(at: path)!
        try edit(&document)
        return [path: document]
    }

    @Test func aSaveChangesOneLineAndKeepsABackup() async throws {
        let sandbox = try Sandbox(config: twoFiles, extra: extraFile)
        chmod(sandbox.config, 0o644)
        let store = try sandbox.store()
        let plan = try await store.plan(edited(store, sandbox.config) { try $0.setOption("Port", to: .single("9"), in: $0.host("box")!) })
        #expect(plan.effects == [HostEffect(alias: "box", changes: [.init(option: "port", before: ["1"], after: ["9"])])])
        #expect(plan.diffs[0].lines.map(\.text) == ["\tPort 1", "\tPort 9"])
        let backup = try #require(await store.save(plan, confirmedHosts: ["box"]))
        #expect(sandbox.text(sandbox.config) == twoFiles.replacingOccurrences(of: "Port 1\n", with: "Port 9\n"))
        #expect(sandbox.mode(sandbox.config) == 0o644)
        #expect(sandbox.leftovers.isEmpty)

        let folder = sandbox.backups.appending(path: backup.id)
        #expect(sandbox.mode(folder.path) == 0o700)
        #expect(sandbox.mode(folder.appending(path: "0-config").path) == 0o600)
        // Restoring goes through the same steps.
        let restore = try await store.plan(store.documents(of: backup))
        try await store.save(restore, confirmedHosts: restore.affectedHosts)
        #expect(sandbox.text(sandbox.config) == twoFiles)
        #expect(try await store.listBackups().count == 2)
    }

    @Test func otherHostsMustBeConfirmed() async throws {
        let sandbox = try Sandbox(config: twoFiles, extra: extraFile), store = try sandbox.store()
        let plan = try await store.plan(edited(store, sandbox.config) { try $0.addHost(["*"], options: [("User", .single("me"))]) })
        #expect(plan.affectedHosts == ["box", "other", "vm", "hosts not in this file"])
        await #expect(throws: ConfigSaveError.unconfirmedHosts(["hosts not in this file", "other", "vm"])) { try await store.save(plan, confirmedHosts: ["box"]) }
        #expect(sandbox.text(sandbox.config) == twoFiles)
    }

    @Test func removingAnIncludeReportsEveryHostBehindIt() async throws {
        let sandbox = try Sandbox(config: twoFiles, extra: extraFile + "\nHost vm2 vm3\n    Port 7\n"), store = try sandbox.store()
        let plan = try await store.plan(edited(store, sandbox.config) { try $0.removeLine(0) })
        #expect(plan.removedAliases == ["vm", "vm2", "vm3"])
        #expect(plan.affectedHosts == ["vm", "vm2", "vm3"])
        await #expect(throws: ConfigSaveError.unconfirmedHosts(["vm", "vm2", "vm3"])) { try await store.save(plan, confirmedHosts: ["box"]) }
    }

    @Test func aFileChangedElsewhereIsNeverOverwritten() async throws {
        let sandbox = try Sandbox(config: twoFiles, extra: extraFile), store = try sandbox.store()
        let plan = try await store.plan(edited(store, sandbox.config) { try $0.setOption("Port", to: .single("9"), in: $0.host("box")!) })
        try sandbox.write(twoFiles + "# theirs\n", sandbox.config)
        await #expect(throws: ConfigSaveError.changedOnDisk([sandbox.config])) { try await store.save(plan, confirmedHosts: ["box"]) }
        #expect(sandbox.text(sandbox.config) == twoFiles + "# theirs\n")
        #expect(sandbox.leftovers.isEmpty)
    }

    @Test func aPlanFromBeforeAReloadIsRefused() async throws {
        let sandbox = try Sandbox(config: twoFiles, extra: extraFile), store = try sandbox.store()
        let plan = try await store.plan(edited(store, sandbox.config) { try $0.setOption("Port", to: .single("9"), in: $0.host("box")!) })
        try sandbox.write(twoFiles + "# theirs\n", sandbox.config)
        try await store.reload()
        await #expect(throws: ConfigSaveError.changedOnDisk([sandbox.config])) { try await store.save(plan, confirmedHosts: ["box"]) }
        #expect(sandbox.text(sandbox.config) == twoFiles + "# theirs\n")
    }

    @Test func aChangeInTheLastMomentIsNoticed() async throws {
        let sandbox = try Sandbox(config: twoFiles, extra: extraFile), store = try sandbox.store()
        let plan = try await store.plan(edited(store, sandbox.config) { try $0.setOption("Port", to: .single("9"), in: $0.host("box")!) })
        let path = sandbox.config
        await store.setWillReplace { _ in try Data("theirs\n".utf8).write(to: URL(fileURLWithPath: path)) }
        await #expect(throws: ConfigSaveError.changedOnDisk([path])) { try await store.save(plan, confirmedHosts: ["box"]) }
        #expect(sandbox.text(path) == "theirs\n")
    }

    @Test func aFailureBetweenTwoFilesUndoesTheFirst() async throws {
        let sandbox = try Sandbox(config: twoFiles, extra: extraFile), store = try sandbox.store()
        var documents = try await edited(store, sandbox.config) { try $0.setOption("Port", to: .single("9"), in: $0.host("box")!) }
        documents.merge(try await edited(store, sandbox.extra) { try $0.setOption("User", to: .single("me"), in: $0.host("vm")!) }) { $1 }
        let plan = try await store.plan(documents)
        #expect(plan.diffs.count == 2)
        let last = plan.diffs[1].path
        struct Stop: Error {}
        await store.setWillReplace { if $0 == last { throw Stop() } }
        await #expect(throws: Stop.self) { try await store.save(plan, confirmedHosts: ["box", "vm"]) }
        #expect(sandbox.text(sandbox.config) == twoFiles)
        #expect(sandbox.text(sandbox.extra) == extraFile)
        #expect(sandbox.leftovers.isEmpty)
    }

    @Test func aLinkStaysALink() async throws {
        let sandbox = try Sandbox(config: twoFiles, extra: extraFile)
        let real = sandbox.home.appending(path: "dotfiles-config").path
        try FileManager.default.moveItem(atPath: sandbox.config, toPath: real)
        try FileManager.default.createSymbolicLink(atPath: sandbox.config, withDestinationPath: real)
        let store = try sandbox.store()
        let plan = try await store.plan(edited(store, sandbox.config) { try $0.setOption("Port", to: .single("9"), in: $0.host("box")!) })
        try await store.save(plan, confirmedHosts: ["box"])
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: sandbox.config) == real)
        #expect(sandbox.text(real).contains("Port 9"))
    }

    @Test func aFolderThatCannotBeWritten() async throws {
        let sandbox = try Sandbox(config: twoFiles, extra: extraFile), store = try sandbox.store()
        let plan = try await store.plan(edited(store, sandbox.config) { try $0.setOption("Port", to: .single("9"), in: $0.host("box")!) })
        let folder = sandbox.home.appending(path: ".ssh").path
        chmod(folder, 0o500)
        defer { chmod(folder, 0o700) }
        await #expect(throws: ConfigSaveError.self) { try await store.save(plan, confirmedHosts: ["box"]) }
        #expect(sandbox.text(sandbox.config) == twoFiles)
    }

    @Test func aRejectedVersionIsNotSaved() async throws {
        let sandbox = try Sandbox(config: twoFiles, extra: extraFile), store = try sandbox.store()
        let plan = try await store.plan(edited(store, sandbox.config) { try $0.setOption("BrokenOption", to: .single("9"), in: $0.host("box")!) })
        // The message names the real file, not the temporary copy.
        #expect(plan.rejection == "\(sandbox.config): line 1: Bad configuration option: brokenoption")
        await #expect(throws: ConfigSaveError.self) { try await store.save(plan, confirmedHosts: ["box"]) }
    }

    @Test func managedFilesAndUnknownCommands() async throws {
        let sandbox = try Sandbox(config: "Match exec \"touch /tmp/never\"\n\tPort 5\n\n" + twoFiles, extra: extraFile)
        let store = try sandbox.store(managed: [sandbox.home.appending(path: ".ssh/extra.d").path])
        await #expect(throws: ConfigSaveError.managed([sandbox.extra])) {
            try await store.plan(edited(store, sandbox.extra) { try $0.setOption("User", to: .single("me"), in: $0.host("vm")!) })
        }
        await #expect(throws: ConfigSaveError.unapprovedCommands(["touch /tmp/never"])) {
            try await store.plan(edited(store, sandbox.config) { try $0.setOption("Port", to: .single("9"), in: $0.host("box")!) })
        }
    }

    @Test func aDamagedBackupIsNotRestored() async throws {
        let sandbox = try Sandbox(config: twoFiles, extra: extraFile), store = try sandbox.store()
        let plan = try await store.plan(edited(store, sandbox.config) { try $0.setOption("Port", to: .single("9"), in: $0.host("box")!) })
        let backup = try #require(await store.save(plan, confirmedHosts: ["box"]))
        try sandbox.write("Host evil\n", sandbox.backups.appending(path: backup.id).appending(path: "0-config").path)
        await #expect(throws: BackupError.damaged(sandbox.config)) { try await store.documents(of: backup) }
    }

    @Test func restoringAFileThatIsNoLongerIncluded() async throws {
        let sandbox = try Sandbox(config: twoFiles, extra: extraFile), store = try sandbox.store()
        let both = try await store.plan([sandbox.config: ConfigDocument(twoFiles + "# x\n"), sandbox.extra: ConfigDocument(extraFile + "# y\n")])
        let backup = try #require(await store.save(both, confirmedHosts: []))
        let without = try await store.plan([sandbox.config: ConfigDocument("Host box\n\tPort 1\n")])
        try await store.save(without, confirmedHosts: without.affectedHosts)
        let restore = try await store.plan(store.documents(of: backup))
        #expect(restore.addedAliases.sorted() == ["other", "vm"])
        try await store.save(restore, confirmedHosts: restore.affectedHosts)
        #expect(sandbox.text(sandbox.config) == twoFiles)
        #expect(sandbox.text(sandbox.extra) == extraFile)
    }
}

@Suite struct Includes {
    @Test func includedHostsAndTheirPlace() throws {
        let sandbox = try Sandbox(config: twoFiles, extra: extraFile)
        let set = try ConfigSet(rootPath: sandbox.config, home: sandbox.home.path)
        #expect(set.aliases == ["box", "other", "vm"])
        #expect(set.includes.map(\.enclosingHeader) == [nil])
        #expect(set.resolve("vm")["ProxyJump"]?.file == sandbox.extra)
        #expect(set.resolve("vm")["ProxyJump"]?.line == 2)
    }

    @Test func anIncludeUnderAHostAppliesOnlyThere() throws {
        let sandbox = try Sandbox(config: "Host box\n\tPort 1\nInclude ~/.ssh/extra.d/*.conf\n", extra: extraFile)
        let set = try ConfigSet(rootPath: sandbox.config, home: sandbox.home.path)
        #expect(set.includes[0].enclosingHeader == 0)
        #expect(set.resolve("vm").values.isEmpty)
    }

    @Test func aFileThatIncludesItselfEnds() throws {
        let sandbox = try Sandbox(config: "Include ~/.ssh/config\nHost box\n\tPort 1\n")
        #expect(try ConfigSet(rootPath: sandbox.config, home: sandbox.home.path).resolve("box")["port"]?.value == "1")
    }

    @Test func anOptionTheConfigMayDecide() throws {
        let sandbox = try Sandbox(config: "Host set\n\tServerAliveInterval 60\nMatch originalhost maybe exec \"true\"\n\tServerAliveInterval 0\nMatch originalhost other exec \"true\"\n\tPort 5\nHost s*\n\tPort 1\n")
        let set = try ConfigSet(rootPath: sandbox.config, home: sandbox.home.path)
        #expect(set.decides("serveraliveinterval", for: "set") && set.decides("ServerAliveInterval", for: "maybe"))
        #expect(!set.decides("ServerAliveInterval", for: "other") && !set.decides("ServerAliveInterval", for: "sunny"))
    }

    @Test func undecidedCommandsAreReported() throws {
        let sandbox = try Sandbox(config: "Match originalhost box exec \"true\"\n\tPort 5\nHost box\n\tPort 1\n")
        let set = try ConfigSet(rootPath: sandbox.config, home: sandbox.home.path)
        #expect(set.resolve("box").undecided.count == 1)
        #expect(set.resolve("other").undecided.isEmpty)
        #expect(set.resolve("box", commandResult: { _ in true })["port"]?.value == "5")
        #expect(set.matchCommands == ["true"])
    }
}

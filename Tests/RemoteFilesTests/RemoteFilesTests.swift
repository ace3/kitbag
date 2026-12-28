import Foundation
import Synchronization
import SSHRuntime
import Testing
@testable import RemoteFiles

/// A folder on this Mac, seen both directly and through macOS's own SFTP server.
final class Folder: Sendable {
    let path: String
    init() throws {
        path = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path + "/kitbag-files-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false)
    }
    deinit {
        chmod("\(path)/locked", 0o755)
        try? FileManager.default.removeItem(atPath: path)
    }
    subscript(_ name: String) -> String { "\(path)/\(name)" }
    func write(_ data: Data, _ name: String) throws { try data.write(to: URL(fileURLWithPath: self[name])) }
    func data(_ name: String) -> Data? { try? Data(contentsOf: URL(fileURLWithPath: self[name])) }
    func mode(_ name: String) -> mode_t { var info = stat(); lstat(self[name], &info); return info.st_mode & 0o7777 }
    var names: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).sorted() }
    /// Unfinished copies.
    var parts: [String] { names.filter { $0.contains(".kitbag-") } }
}

private let program = "/usr/libexec/sftp-server"
private func server(_ command: String? = nil) async throws -> SFTPPlace { try await .connect("server", command.map { ["/bin/sh", "-c", $0] } ?? [program]) }
/// Passes on this many bytes and then ends, like a connection that breaks.
private func cut(_ bytes: Int) -> String { "/usr/bin/perl -e '$n=\(bytes); while ($n > 0 && ($r = sysread(STDIN, $b, 65536))) { syswrite(STDOUT, $b); $n -= $r }'" }
func random(_ count: Int) -> Data {
    var data = Data(count: count)
    data.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, count) }
    return data
}
final class Steps: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [UInt64] = []
    func add(_ value: UInt64) { lock.withLock { values.append(value) } }
    var all: [UInt64] { lock.withLock { values } }
}
private let mac = LocalPlace()

@Suite struct Listing {
    @Test func namesSizesAndLinks() async throws {
        let folder = try Folder(), place = try await server()
        try folder.write(Data("hello".utf8), "a\nb 🐈.txt")
        try FileManager.default.createDirectory(atPath: folder["sub"], withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(atPath: folder["to-sub"], withDestinationPath: "sub")
        try FileManager.default.createSymbolicLink(atPath: folder["nowhere"], withDestinationPath: "gone")
        chmod(folder["a\nb 🐈.txt"], 0o640)
        let remote = try await place.list(folder.path).sorted { $0.name < $1.name }, local = try await mac.list(folder.path).sorted { $0.name < $1.name }
        #expect(remote == local)
        #expect(remote.map(\.name) == ["a\nb 🐈.txt", "nowhere", "sub", "to-sub"])
        #expect(remote[0].size == 5 && remote[0].permissions == "rw-r-----" && remote[0].kind == .file)
        #expect(remote[1].kind == .link && !remote[1].leadsToFolder && remote[3].leadsToFolder)
        #expect(try await place.home().hasPrefix("/"))
    }

    @Test func problemsHaveNames() async throws {
        let folder = try Folder(), place = try await server()
        await #expect(throws: FileError.notFound) { try await place.list(folder["none"]) }
        #expect(try await place.entry(folder["none"], follow: true) == nil)
        try FileManager.default.createDirectory(atPath: folder["locked"], withIntermediateDirectories: false, attributes: [.posixPermissions: 0])
        await #expect(throws: FileError.denied) { try await place.list(folder["locked"]) }
        await #expect(throws: FileError.denied) { try await mac.list(folder["locked"]) }
    }

    @Test func movesWithoutReplacing() async throws {
        let folder = try Folder(), remote = try await server()
        for place in [remote, mac] as [any FilePlace] {
            try folder.write(Data("a".utf8), "a"); try folder.write(Data("b".utf8), "b")
            await #expect(throws: FileError.exists) { try await place.move(folder["a"], to: folder["b"], replacing: false) }
            try await place.move(folder["a"], to: folder["c"], replacing: false)
            try await place.move(folder["c"], to: folder["b"], replacing: true)
            #expect(folder.names == ["b"] && folder.data("b") == Data("a".utf8))
        }
    }
}

@Suite struct Copying {
    @Test func thereAndBack() async throws {
        let folder = try Folder(), place = try await server(), data = random(9_000_001)
        try folder.write(data, "one")
        chmod(folder["one"], 0o664)
        try await mac.setModified(folder["one"], Date(timeIntervalSince1970: 1_700_000_000))
        let steps = Steps()
        try await FileCopy(from: folder["one"], in: mac, to: folder["two"], in: place).run(replacing: false) { steps.add($0) }
        try await FileCopy(from: folder["two"], in: place, to: folder["three"], in: mac).run(replacing: false)
        #expect(folder.data("two") == data && folder.data("three") == data)
        #expect(steps.all.first == 0 && steps.all.last == 9_000_001 && steps.all == steps.all.sorted())
        #expect(try await mac.entry(folder["three"], follow: false)?.modified == Date(timeIntervalSince1970: 1_700_000_000))
        #expect(folder.mode("two") == 0o644 && folder.names == ["one", "three", "two"])
    }

    @Test func betweenTwoServers() async throws {
        let folder = try Folder(), a = try await SFTPPlace.connect("a", [program]), b = try await SFTPPlace.connect("b", [program]), data = random(300_000)
        try folder.write(data, "one")
        try await FileCopy(from: folder["one"], in: a, to: folder["two"], in: b).run(replacing: false)
        #expect(folder.data("two") == data)
    }

    @Test(arguments: [0, 1, 32768, 4 * 1024 * 1024]) func sizes(_ size: Int) async throws {
        let folder = try Folder(), place = try await server(), data = random(size)
        try folder.write(data, "one")
        try await FileCopy(from: folder["one"], in: mac, to: folder["two"], in: place).run(replacing: false)
        #expect(folder.data("two") == data)
    }

    /// The connection breaks after about 12 MB, once on the way up and once on the way down.
    @Test(arguments: [true, false]) func goesOnAfterABreak(_ isUpload: Bool) async throws {
        let folder = try Folder(), data = random(20_000_000)
        try folder.write(data, "one")
        let weak = try await server(isUpload ? "\(cut(12_000_000)) | \(program)" : "\(program) | \(cut(12_000_000))"), good = try await server()
        func copy(_ place: SFTPPlace) -> FileCopy { isUpload ? FileCopy(from: folder["one"], in: mac, to: folder["two"], in: place) : FileCopy(from: folder["one"], in: place, to: folder["two"], in: mac) }
        await #expect { try await copy(weak).run(replacing: false) } throws: { if case .disconnected? = $0 as? FileError { true } else { false } }
        #expect(folder.data("two") == nil && folder.parts.count == 1)
        #expect(folder.mode(folder.parts[0]) == 0o600)
        let steps = Steps()
        try await copy(good).run(replacing: false) { steps.add($0) }
        #expect(steps.all[0] > 1_000_000)
        #expect(folder.data("two") == data && folder.parts.isEmpty)
    }

    @Test func aChangedFileStartsOver() async throws {
        let folder = try Folder(), weak = try await server("\(cut(9_000_000)) | \(program)"), good = try await server(), new = random(15_000_000)
        try folder.write(random(15_000_000), "one")
        try await mac.setModified(folder["one"], Date(timeIntervalSince1970: 1_700_000_000))
        await #expect(throws: (any Error).self) { try await FileCopy(from: folder["one"], in: mac, to: folder["two"], in: weak).run(replacing: false) }
        try folder.write(new, "one")
        let steps = Steps()
        try await FileCopy(from: folder["one"], in: mac, to: folder["two"], in: good).run(replacing: false) { steps.add($0) }
        #expect(steps.all[0] == 0 && folder.data("two") == new)
    }

    @Test func stoppingKeepsThePartUntilDiscarded() async throws {
        let folder = try Folder(), place = try await server()
        try folder.write(random(60_000_000), "one")
        let copy = FileCopy(from: folder["one"], in: mac, to: folder["two"], in: place)
        let task = Task { try await copy.run(replacing: false) { if $0 > 8_000_000 { withUnsafeCurrentTask { $0?.cancel() } } } }
        await #expect(throws: (any Error).self) { try await task.value }
        #expect(folder.parts.count == 1 && folder.data("two") == nil)
        await copy.discard()
        #expect(folder.names == ["one"])
    }

    @Test func replacingKeepsModeAndLink() async throws {
        let folder = try Folder(), place = try await server()
        try folder.write(Data("new".utf8), "one"); try folder.write(Data("old".utf8), "real")
        chmod(folder["real"], 0o755)
        try FileManager.default.createSymbolicLink(atPath: folder["link"], withDestinationPath: "real")
        let copy = FileCopy(from: folder["one"], in: mac, to: folder["link"], in: place)
        await #expect(throws: FileError.exists) { try await copy.run(replacing: false) }
        #expect(folder.data("real") == Data("old".utf8))
        try await copy.run(replacing: true)
        #expect(folder.data("real") == Data("new".utf8) && folder.mode("real") == 0o755)
        #expect(try await mac.entry(folder["link"], follow: false)?.kind == .link)
        #expect(folder.parts.isEmpty)
    }

    /// Such as a file in /etc that the user may change, in a folder that they may not.
    @Test func writesInPlaceWhereTheFolderIsLocked() async throws {
        let folder = try Folder(), place = try await server()
        try folder.write(Data("new".utf8), "one")
        try FileManager.default.createDirectory(atPath: folder["locked"], withIntermediateDirectories: false)
        try folder.write(Data("much older".utf8), "locked/file")
        chmod(folder["locked"], 0o555)
        try await FileCopy(from: folder["one"], in: mac, to: folder["locked/file"], in: place).run(replacing: true)
        #expect(folder.data("locked/file") == Data("new".utf8))
        await #expect(throws: FileError.denied) { try await FileCopy(from: folder["one"], in: mac, to: folder["locked/other"], in: place).run(replacing: false) }
    }

    @Test func neverOntoItself() async throws {
        let folder = try Folder()
        try folder.write(Data("a".utf8), "one")
        try FileManager.default.createSymbolicLink(atPath: folder["link"], withDestinationPath: "one")
        await #expect(throws: FileError.self) { try await FileCopy(from: folder["one"], in: mac, to: folder["link"], in: mac).run(replacing: true) }
        #expect(folder.data("one") == Data("a".utf8))
    }
}

@Suite struct Folders {
    @Test func copiesATree() async throws {
        let folder = try Folder(), place = try await server()
        try FileManager.default.createDirectory(atPath: folder["src/a/b"], withIntermediateDirectories: true)
        try folder.write(Data("1".utf8), "src/one"); try folder.write(Data("22".utf8), "src/a/b/two")
        try FileManager.default.createSymbolicLink(atPath: folder["src/a/loop"], withDestinationPath: "..")
        try FileManager.default.createSymbolicLink(atPath: folder["src/a/alias"], withDestinationPath: "b/two")
        let plan = try await FileTree.plan(from: folder["src"], in: mac, to: folder["dst"], in: place)
        #expect(plan.folders == [folder["dst"], folder["dst/a"], folder["dst/a/b"]])
        #expect(plan.files.map(\.to) == [folder["dst/a/alias"], folder["dst/a/b/two"], folder["dst/one"]] && plan.size == 5)
        #expect(plan.skipped.map(\.path) == [folder["src/a/loop"]])
        try await FileTree.makeFolders(plan.folders, in: place)
        try await FileTree.makeFolders(plan.folders, in: place)
        for file in plan.files { try await FileCopy(from: file.from, in: mac, to: file.to, in: place).run(replacing: false) }
        #expect(folder.data("dst/a/b/two") == Data("22".utf8) && folder.data("dst/a/alias") == Data("22".utf8))
        await #expect(throws: FileError.self) { try await FileTree.plan(from: folder["src"], in: mac, to: folder["src/a"], in: mac) }
    }

    @Test func deletingDoesNotFollowLinks() async throws {
        let folder = try Folder(), place = try await server()
        try FileManager.default.createDirectory(atPath: folder["src/a"], withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: folder["keep"], withIntermediateDirectories: true)
        try folder.write(Data("1".utf8), "keep/file"); try folder.write(Data("1".utf8), "src/a/file")
        try FileManager.default.createSymbolicLink(atPath: folder["src/link"], withDestinationPath: "../keep")
        #expect(try await FileTree.count(folder["src"], in: place) == 4)
        let removed = Mutex(0)
        try await FileTree.delete(folder["src"], in: place) { removed.withLock { $0 += 1 } }
        #expect(removed.withLock { $0 } == 4)
        #expect(folder.names == ["keep"] && folder.data("keep/file") != nil)
    }
}

@Suite struct Trees {
    private func tree(_ folder: Folder) throws -> [String: Data] {
        try FileManager.default.createDirectory(atPath: folder["src/sub"], withIntermediateDirectories: true)
        var all: [String: Data] = [:]
        for index in 0..<12 { all[index % 2 == 0 ? "f\(index)" : "sub/f\(index)"] = random(1_000_000 + index) }
        for (name, data) in all { try folder.write(data, "src/\(name)") }
        return all
    }

    @Test func copiesAndCounts() async throws {
        let folder = try Folder(), place = try await server(), all = try tree(folder), copy = TreeCopy(from: folder["src"], to: folder["dst"])
        #expect(try await copy.prepare((mac, place)).isEmpty)
        try await copy.run((mac, place), replacing: false)
        #expect(all.allSatisfy { folder.data("dst/\($0)") == $1 })
        let now = copy.progress.now, size = all.values.reduce(0) { $0 + UInt64($1.count) }
        #expect(now.bytes == size && now.size == size && now.filesDone == 12 && now.files == 12)
        #expect(await copy.problems.isEmpty)
    }

    @Test func aNewConnectionFinishesIt() async throws {
        let folder = try Folder(), all = try tree(folder), copy = TreeCopy(from: folder["src"], to: folder["dst"])
        let weak = try await server("\(cut(6_500_000)) | \(program)"), good = try await server()
        await #expect(throws: (any Error).self) { try await copy.run((mac, weak), replacing: false) }
        let before = copy.progress.now.filesDone
        #expect(before < 12)
        try await copy.run((mac, good), replacing: false)
        #expect(all.allSatisfy { folder.data("dst/\($0)") == $1 } && copy.progress.now.filesDone == 12)
        #expect(await copy.problems.isEmpty)
        #expect(try FileManager.default.subpathsOfDirectory(atPath: folder["dst"]).count == 13)
    }

    @Test(arguments: [true, false]) func whatIsThereAlready(_ replacing: Bool) async throws {
        let folder = try Folder(), place = try await server(), copy = TreeCopy(from: folder["src"], to: folder["dst"])
        for name in ["src", "dst"] { try FileManager.default.createDirectory(atPath: folder["\(name)/sub"], withIntermediateDirectories: true) }
        try folder.write(Data("new".utf8), "src/sub/a"); try folder.write(Data("new".utf8), "src/b"); try folder.write(Data("old".utf8), "dst/sub/a"); try folder.write(Data("mine".utf8), "dst/sub/other")
        #expect(try await copy.prepare((mac, place)) == [folder["dst/sub/a"]])
        try await copy.run((mac, place), replacing: replacing)
        // A second run changes nothing.
        try await copy.run((mac, place), replacing: replacing)
        #expect(await copy.skipped == (replacing ? 0 : 1) && copy.progress.now.filesDone == 2)
        #expect(folder.data("dst/sub/a") == Data((replacing ? "new" : "old").utf8))
        #expect(folder.data("dst/b") == Data("new".utf8) && folder.data("dst/sub/other") == Data("mine".utf8))
    }

    @Test func oneBadFileDoesNotStopTheRest() async throws {
        let folder = try Folder(), place = try await server(), copy = TreeCopy(from: folder["src"], to: folder["dst"])
        try FileManager.default.createDirectory(atPath: folder["src"], withIntermediateDirectories: true)
        for name in ["a", "b", "c"] { try folder.write(Data(name.utf8), "src/\(name)") }
        chmod(folder["src/b"], 0)
        try await copy.run((place, mac), replacing: false)
        #expect(folder.data("dst/a") != nil && folder.data("dst/c") != nil && folder.data("dst/b") == nil)
        #expect(await copy.problems.map(\.path) == [folder["src/b"]])
    }

    @Test func discardingLeavesNoParts() async throws {
        let folder = try Folder(), place = try await server(), copy = TreeCopy(from: folder["big"], to: folder["copy"])
        try folder.write(random(80_000_000), "big")
        let task = Task { try await copy.run((mac, place), replacing: false) }
        while copy.progress.now.bytes < 1_000_000 { try await Task.sleep(for: .milliseconds(1)) }
        task.cancel()
        await #expect(throws: (any Error).self) { try await task.value }
        #expect(folder.parts.count == 1)
        await copy.discard((mac, place))
        #expect(folder.names == ["big"])
    }
}

@Suite struct Connecting {
    /// What a login shell prints would otherwise come before the server's first byte.
    @Test func chattyStartupFiles() async throws {
        let folder = try Folder()
        try folder.write(Data("echo Welcome; echo again >&2\n".utf8), ".zprofile")
        let arguments = CleanOutput.arguments(LoginShell.arguments([program]))
        let place = try await SFTPPlace.connect("server", arguments, environment: ["HOME": folder.path, "ZDOTDIR": folder.path])
        #expect(try await place.list(folder.path).map(\.name) == [".zprofile"])
    }

    @Test func otherAnswersAreRefused() async throws {
        func reason(_ command: String) async -> String { do { _ = try await server(command); return "connected" } catch { if case .disconnected(let text)? = error as? FileError { return text } else { return "\(error)" } } }
        #expect(await reason("echo Welcome to the server; sleep 5").contains("doesn’t offer SFTP"))
        #expect(await reason("echo Permission denied >&2; exit 255") == "Permission denied")
        // A packet of the right length with nonsense in it.
        #expect(await reason("printf '\\000\\000\\000\\002\\377\\377'; sleep 5").contains("isn’t SFTP"))
    }

    @Test func aSilentServerTimesOut() async throws {
        await #expect(throws: FileError.disconnected("The server didn’t answer in time.")) { try await SFTPPlace.connect("server", ["/bin/sleep", "20"], timeout: .milliseconds(300)) }
    }

    @Test func requestsFailOnceTheConnectionIsGone() async throws {
        let place = try await server(), steps = Steps()
        place.whenEnded { _ in steps.add(1) }
        place.disconnect()
        await #expect(throws: FileError.disconnected("Closed.")) { try await place.home() }
        #expect(steps.all == [1])
    }

    @Test func namesFromAServerStayInTheirFolder() {
        #expect(["..", ".", "", "a/b", "/etc/passwd", "a\0b"].allSatisfy { !FilePath.isSafe($0) } && FilePath.isSafe("..a"))
        var body = SFTPReader(Data([0xFF, 0xFF, 0xFF, 0xFF, 1]))
        #expect(throws: SFTPReader.Malformed.self) { try body.bytes() }
    }

    @Test func theCommand() {
        let arguments = CleanOutput.arguments(LoginShell.arguments(["/usr/bin/ssh", "--", "web", "sftp"]))
        #expect(arguments[0] == "/bin/sh" && arguments.contains("exec \"$0\" \"$@\" >&3 3>&-") && arguments.suffix(3) == ["--", "web", "sftp"])
    }
}

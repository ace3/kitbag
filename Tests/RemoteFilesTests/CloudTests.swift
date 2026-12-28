import Foundation
import SSHRuntime
import Testing
@testable import RemoteFiles

/// `KITBAG_RCLONE` names one that isn't installed.
private let rclone = Rclone.program
private let mac = LocalPlace()

/// The real `rclone` with a folder of this Mac in the place of a drive.
private struct FakeDrive {
    let folder: Folder
    private let environment: [String: String]
    private let program: String
    /// `script` runs instead of rclone, which it finds in `$RCLONE`.
    init(_ more: [String: String] = [:], script: String? = nil) throws {
        folder = try Folder()
        try FileManager.default.createDirectory(atPath: folder["drive"], withIntermediateDirectories: false)
        try folder.write(Data("[My Drive]\ntype = alias\nremote = \(folder["drive"])\n[Other]\ntype = drive\nscope = drive\n[box]\ntype = dropbox\n".utf8), "conf")
        // Or it would only tell the Mac to copy the file, and nothing would pass through rclone.
        environment = ["RCLONE_CONFIG": folder["conf"], "RCLONE_DISABLE": "copy", "RCLONE": rclone!].merging(more) { $1 }
        if let script {
            try folder.write(Data("#!/bin/bash\nset -o pipefail\n\(script)\n".utf8), "script")
            chmod(folder["script"], 0o755)
            program = folder["script"]
        } else { program = rclone! }
    }
    var tool: Rclone { Rclone(program: program, environment: environment, waits: [.milliseconds(10), .milliseconds(10)]) }
    func place(_ kind: CloudDrive.Kind = .google) -> CloudPlace { CloudPlace(CloudDrive(name: "My Drive", kind: kind), tool: tool) }
    func write(_ text: String, _ path: String) throws {
        try FileManager.default.createDirectory(atPath: FilePath.parent(folder[path]), withIntermediateDirectories: true)
        try folder.write(Data(text.utf8), path)
    }
    func all(_ path: String) -> [String] { (FileManager.default.enumerator(atPath: folder[path])?.allObjects as? [String] ?? []).sorted() }
}

@Suite(.enabled(if: rclone != nil, "Needs the rclone command")) struct CloudDrives {
    @Test func looking() async throws {
        let fake = try FakeDrive(), place = fake.place()
        try fake.write("hello", "drive/a b/é 🐈.txt")
        try fake.write("1", "drive/a b/c/d")
        try await mac.setModified(fake.folder["drive/a b/c/d"], Date(timeIntervalSince1970: 1_600_000_000))
        let inside = try await place.list("/a b")
        #expect(inside.map(\.name) == ["c", "é 🐈.txt"] && inside[0].kind == .folder && inside[1].size == 5)
        #expect(try await place.entry("/a b/c/d", follow: true)?.modified == Date(timeIntervalSince1970: 1_600_000_000))
        #expect(try await place.entry("/a b", follow: true)?.kind == .folder)
        #expect(try await place.entry("/", follow: true)?.kind == .folder)
        #expect(try await place.entry("/none", follow: true) == nil)
        #expect(try await place.tree("/a b")?.entries.keys.sorted() == ["c", "c/d", "é 🐈.txt"])
        await #expect(throws: FileError.notFound) { try await place.list("/none") }
        // Only those that Kitbag knows.
        #expect(try await fake.tool.drives() == [CloudDrive(name: "box", kind: .dropbox), CloudDrive(name: "Other", kind: .google)])
    }

    @Test func changing() async throws {
        let fake = try FakeDrive(), place = fake.place()
        try fake.write("1", "drive/x/one")
        try fake.write("2", "drive/x/two")
        try await place.makeFolder("/new")
        try await place.move("/x/one", to: "/x/three", replacing: false)
        await #expect(throws: FileError.exists) { try await place.move("/x/three", to: "/x/two", replacing: false) }
        try await place.copyInside(from: "/x/two", to: "/new/two", replacing: false)
        try await place.move("/x", to: "/y", replacing: false)
        #expect(fake.all("drive") == ["new", "new/two", "y", "y/three", "y/two"])
        await #expect(throws: FileError.self) { try await place.deleteFolder("/y") }
        try await place.deleteFile("/y/two")
        #expect(try await place.deleteTree("/new"))
        #expect(fake.all("drive") == ["y", "y/three"])
    }

    /// Nothing may ever reach the top folder itself, or leave it.
    @Test(arguments: ["/", "//", "", "/..", "/a/../..", "a"]) func neverTheWholeDrive(_ path: String) async throws {
        let fake = try FakeDrive(), place = fake.place()
        try fake.write("1", "drive/precious")
        await #expect(throws: FileError.self) { try await place.deleteTree(path) }
        await #expect(throws: FileError.self) { try await place.deleteFile(path) }
        await #expect(throws: FileError.self) { try await place.deleteFolder(path) }
        await #expect(throws: FileError.self) { try await place.move(path, to: "/b", replacing: true) }
        await #expect(throws: FileError.self) { try await place.delete([(path, false)]) }
        _ = try await place.delete([])
        #expect(fake.all("drive") == ["precious"])
    }

    /// Names that mean something to rclone's filters stand for themselves.
    @Test func deletesOnlyWhatIsNamed() async throws {
        let fake = try FakeDrive(), place = fake.place(), names = ["*", "[ab]", "# no", "; no", "- x", "+ y", " space ", "line\nbreak", "{a,b}", "\\"]
        for name in names + ["a", "b", "keep"] { try fake.write("1", "drive/f/\(name)") }
        try fake.write("1", "drive/f/empty/x")
        let problems = try await place.delete(names.map { ("/f/\($0)", false) } + [("/f/empty", true)])
        #expect(problems.keys.sorted() == ["/f/empty"])
        #expect(fake.all("drive/f") == ["a", "b", "empty", "empty/x", "keep"])
    }

    /// 40 MB is three pieces.
    @Test(arguments: [0, 5, 40_000_000]) func thereAndBack(_ size: Int) async throws {
        let fake = try FakeDrive(), folder = fake.folder, place = fake.place(), data = random(size), steps = Steps(), date = Date(timeIntervalSince1970: 1_600_000_000)
        try folder.write(data, "one")
        try await mac.setModified(folder["one"], date)
        try await FileCopy(from: folder["one"], in: mac, to: "/two", in: place).run(replacing: false) { steps.add($0) }
        #expect(folder.data("drive/two") == data && steps.all.last == UInt64(size))
        #expect(try await place.entry("/two", follow: true)?.modified == date)
        try await FileCopy(from: "/two", in: place, to: folder["back"], in: mac).run(replacing: false)
        #expect(folder.data("back") == data && folder.parts.isEmpty)
        #expect(try await mac.entry(folder["back"], follow: false)?.modified == date)
        await #expect(throws: FileError.exists) { try await FileCopy(from: folder["one"], in: mac, to: "/two", in: place).run(replacing: false) }
        try folder.write(Data("new".utf8), "one")
        try await FileCopy(from: folder["one"], in: mac, to: "/two", in: place).run(replacing: true)
        #expect(folder.data("drive/two") == Data("new".utf8))
    }

    @Test func fromAndToAServer() async throws {
        let fake = try FakeDrive(), folder = fake.folder, place = fake.place(), server = try await SFTPPlace.connect("server", ["/usr/libexec/sftp-server"]), data = random(9_000_000), steps = Steps()
        try folder.write(data, "one")
        try await FileCopy(from: folder["one"], in: server, to: "/two", in: place).run(replacing: false) { steps.add($0) }
        try await FileCopy(from: "/two", in: place, to: folder["three"], in: server).run(replacing: false)
        #expect(folder.data("drive/two") == data && folder.data("three") == data)
        #expect(steps.all == steps.all.sorted() && steps.all.last == 9_000_000)
        server.disconnect()
    }

    @Test func aFolderThereAndBack() async throws {
        let fake = try FakeDrive(), folder = fake.folder, place = fake.place()
        for number in 0..<40 { try fake.write("\(number)", "a/n\(number % 7)/f \(number)") }
        try fake.write("x", "a/line\nbreak")
        try fake.write("x", "a/␁")
        try fake.write("x", "a/n1／2/é")
        try FileManager.default.createDirectory(atPath: folder["a/empty/inside"], withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: folder["a/link"], withDestinationPath: "n0/f 0")
        let up = TreeCopy(from: folder["a"], to: "/x/a")
        try await place.makeFolder("/x")
        #expect(try await up.prepare((mac, place)).isEmpty)
        try await up.run((mac, place), replacing: false)
        #expect(await up.problems.map { "\($0)" } == [])
        #expect(up.progress.now.filesDone == 44 && up.progress.now.bytes == up.progress.now.size)
        #expect(fake.all("drive/x/a").count == fake.all("a").count && folder.data("drive/x/a/link") == Data("0".utf8) && folder.data("drive/x/a/n1/f 8") == Data("8".utf8))

        let down = TreeCopy(from: "/x/a", to: folder["b"])
        try await down.run((place, mac), replacing: false)
        #expect(await down.problems.isEmpty)
        // rclone's own way to show a line break.
        #expect(fake.all("b").sorted() == fake.all("a").map { $0.replacing("\n", with: "␊") }.sorted())
        #expect(folder.data("b/n3/f 10") == Data("10".utf8) && folder.data("b/␁") == Data("x".utf8))
    }

    @Test func whatIsThereAlready() async throws {
        let fake = try FakeDrive(), folder = fake.folder, place = fake.place()
        for name in ["one", "two", "sub/three", "sub/four"] { try fake.write("new", "a/\(name)") }
        for name in ["one", "sub/three"] { try fake.write("old", "drive/a/\(name)") }
        let skipping = TreeCopy(from: folder["a"], to: "/a")
        #expect(try await skipping.prepare((mac, place)) == ["/a/one", "/a/sub/three"])
        try await skipping.run((mac, place), replacing: false)
        #expect(await skipping.skipped == 2)
        #expect(folder.data("drive/a/one") == Data("old".utf8) && folder.data("drive/a/two") == Data("new".utf8) && folder.data("drive/a/sub/four") == Data("new".utf8))
        let replacing = TreeCopy(from: folder["a"], to: "/a")
        #expect(try await replacing.prepare((mac, place)).count == 4)
        try await replacing.run((mac, place), replacing: true)
        #expect(folder.data("drive/a/one") == Data("new".utf8) && folder.data("drive/a/sub/three") == Data("new".utf8))
        #expect(await replacing.problems.isEmpty)
    }

    /// rclone would make both, side by side.
    @Test func aFileWhereAFolderShouldGo() async throws {
        let fake = try FakeDrive(), folder = fake.folder, place = fake.place()
        try fake.write("1", "a/css/x"); try fake.write("1", "a/y")
        try fake.write("1", "drive/a/css")
        await #expect(throws: FileError.self) { try await TreeCopy(from: folder["a"], to: "/a").prepare((mac, place)) }
        try fake.write("1", "b/css"); try fake.write("1", "drive/b/css/x")
        await #expect(throws: FileError.self) { try await TreeCopy(from: folder["b"], to: "/b").prepare((mac, place)) }
    }

    /// Somebody else's file that came after the question isn't lost.
    @Test func aFileThatAppearsMeanwhile() async throws {
        let fake = try FakeDrive(), folder = fake.folder, place = fake.place()
        for name in ["one", "two", "three"] { try fake.write("mine", "a/\(name)") }
        let copy = TreeCopy(from: folder["a"], to: "/a")
        #expect(try await copy.prepare((mac, place)).isEmpty)
        try fake.write("theirs", "drive/a/two")
        try await copy.run((mac, place), replacing: false)
        #expect(folder.data("drive/a/two") == Data("theirs".utf8) && folder.data("drive/a/three") == Data("mine".utf8))
        #expect(await copy.problems.map(\.reason) == [FileError.explain(FileError.exists)])
    }

    @Test func aFileThatCantBeRead() async throws {
        let fake = try FakeDrive(), folder = fake.folder, place = fake.place()
        for name in ["one", "locked", "three"] { try fake.write("1", "a/\(name)") }
        chmod(folder["a/locked"], 0)
        let copy = TreeCopy(from: folder["a"], to: "/a")
        try await copy.run((mac, place), replacing: false)
        #expect(await copy.problems.map(\.path) == [folder["a/locked"]])
        #expect(fake.all("drive/a") == ["one", "three"])
    }

    @Test func pausedAndResumed() async throws {
        let fake = try FakeDrive(["RCLONE_BWLIMIT": "6M"]), folder = fake.folder, place = fake.place(), data = random(9_000_000)
        try fake.write("1", "a/small")
        for name in ["b1", "b2"] { try folder.write(data, "a/\(name)") }
        let copy = TreeCopy(from: folder["a"], to: "/a")
        let run = Task { try await copy.run((mac, place), replacing: false) }
        while copy.progress.now.bytes < 3_000_000 { try await Task.sleep(for: .milliseconds(50)) }
        run.cancel()
        await #expect(throws: CancellationError.self) { try await run.value }
        // The program is gone, and so is what it had begun.
        #expect(!fake.all("drive/a").contains { $0.contains("partial") })
        try await copy.run((mac, FakeDrive.same(fake)), replacing: false)
        #expect(await copy.problems.isEmpty)
        #expect(folder.data("drive/a/b1") == data && folder.data("drive/a/b2") == data && copy.progress.now.filesDone == 3)
    }

    @Test func syncing() async throws {
        let fake = try FakeDrive(), folder = fake.folder, place = fake.place(), old = Date(timeIntervalSince1970: 1_600_000_000)
        for name in ["same", "new", "changed", "sub/new"] { try fake.write("12", "a/\(name)") }
        for name in ["same", "gone/x", "gone/y", "extra"] { try fake.write("12", "drive/a/\(name)") }
        try fake.write("old", "drive/a/changed")
        for name in ["drive/a/changed", "drive/a/same", "a/same"] { try await mac.setModified(folder[name], old) }
        let preview = try await FileSync.compare(folder["a"], in: mac, with: "/a", in: place, deleting: true, leavingOut: [])
        #expect(preview.items.map { "\($0.action) \($0.path)" } == ["change changed", "add new", "add sub/new", "delete extra", "delete gone", "delete gone/x", "delete gone/y"] && preview.same == 1)
        // Changed since the preview, so it stays.
        try fake.write("somebody's work", "drive/a/extra")
        let copy = FileSync.copy(preview, preview.items, from: folder["a"], to: "/a")
        try await copy.run((mac, place), replacing: true)
        #expect(await copy.problems.map(\.path) == ["extra"])
        #expect(await copy.removed == 3)
        #expect(fake.all("drive/a") == ["changed", "extra", "new", "same", "sub", "sub/new"] && folder.data("drive/a/changed") == Data("12".utf8))
        #expect(try await FileSync.compare(folder["a"], in: mac, with: "/a", in: place, deleting: false, leavingOut: []).items.isEmpty)
    }

    /// Google says no size for them.
    @Test func googleDocuments() async throws {
        let fake = try FakeDrive(script: #"if [ "$1" = lsjson ]; then "$RCLONE" "$@" | perl -0pe 's/("Name": ?"[^"]*docx?",\s*"Size": ?)\d+/$1-1/g'; else "$RCLONE" "$@"; fi"#), folder = fake.folder, place = fake.place()
        try fake.write("an Office file", "drive/a/Plan.docx")
        try fake.write("1", "drive/a/x")
        let entry = try await place.entry("/a/Plan.docx", follow: true)
        #expect(entry?.isExport == true && entry?.size == 0)
        try await FileCopy(from: "/a/Plan.docx", in: place, to: folder["one.docx"], in: mac).run(replacing: false)
        #expect(folder.data("one.docx") == Data("an Office file".utf8))
        let copy = TreeCopy(from: "/a", to: folder["b"])
        try await copy.run((place, mac), replacing: false)
        #expect(folder.data("b/Plan.docx") == Data("an Office file".utf8))
        // Its unknown size alone is no reason to copy it again.
        #expect(try await FileSync.compare("/a", in: place, with: folder["b"], in: mac, deleting: false, leavingOut: []).items.isEmpty)
        await #expect(throws: FileError.self) { try await FileCopy(from: folder["one.docx"], in: mac, to: "/a/Plan.docx", in: place).run(replacing: true) }
    }

    @Test func dropboxIgnoresCase() async throws {
        let fake = try FakeDrive(), folder = fake.folder, place = fake.place(.dropbox), source = try await SFTPPlace.connect("server", ["/usr/libexec/sftp-server"])
        try fake.write("1", "drive/readme")
        try await place.move("/readme", to: "/README", replacing: false)
        #expect(fake.all("drive") == ["README"])
        try fake.write("2", "a/ReadMe")
        try fake.write("1", "drive/a/README")
        #expect(try await TreeCopy(from: folder["a"], to: "/a").prepare((source, place)) == ["/a/ReadMe"])
        source.disconnect()
    }

    /// rclone would write over a drive with the same name, and leave half of one behind when nobody signs in.
    @Test func adding() async throws {
        let fake = try FakeDrive(script: #"if [ "$1 $2" = "config create" ]; then echo "$@" >> "$RCLONE_CONFIG.log"; printf "[$3]\ntype = $4\n" >> "$RCLONE_CONFIG"; [ "$3" != Fails ] || { echo '2026/12/28 10:00:00 CRITICAL: access denied by you' >&2; exit 1; }; [ "$3" != Waits ] || exec sleep 20; else exec "$RCLONE" "$@"; fi"#)
        let before = fake.folder.data("conf")
        await #expect(throws: FileError.self) { try await fake.tool.add(CloudDrive(name: "My Drive", kind: .dropbox)) }
        await #expect(throws: FileError.self) { try await fake.tool.add(CloudDrive(name: "--config", kind: .dropbox)) }
        #expect(fake.folder.data("conf") == before && fake.folder.data("conf.log") == nil)
        await #expect(throws: FileError.failed("access denied by you")) { try await fake.tool.add(CloudDrive(name: "Fails", kind: .dropbox)) }
        let waiting = Task { try await fake.tool.add(CloudDrive(name: "Waits", kind: .dropbox)) }
        try await Task.sleep(for: .seconds(1))
        waiting.cancel()
        await #expect(throws: CancellationError.self) { try await waiting.value }
        #expect(try await fake.tool.drives().map(\.name) == ["box", "Other"])
        try await fake.tool.add(CloudDrive(name: "Work", kind: .google), clientID: "id", clientSecret: "hush")
        #expect(try await fake.tool.drives().map(\.name) == ["box", "Other", "Work"])
        #expect(String(decoding: fake.folder.data("conf.log")!, as: UTF8.self).split(separator: "\n").last == "config create Work drive scope=drive client_id=id client_secret=hush --no-output")
    }

    /// What Google says to the client ID that everybody uses.
    @Test func tooManyRequests() async throws {
        let refuse = #"echo x >> "$RCLONE_CONFIG.count"; if [ "$(wc -l < "$RCLONE_CONFIG.count")" -le TIMES ]; then echo "2026/12/28 19:35:00 NOTICE: Failed to lsjson with 2 errors: last error was: error in ListJSON: couldn't list directory: googleapi: Error 403: Quota exceeded for quota metric 'Queries' and limit 'Queries per minute' of service 'drive.googleapis.com' for consumer 'project_number:1'., rateLimitExceeded" >&2; exit 1; fi; exec "$RCLONE" "$@""#
        let twice = try FakeDrive(script: refuse.replacing("TIMES", with: "2"))
        try twice.write("1", "drive/sub/one")
        #expect(try await twice.place().list("/sub").map(\.name) == ["one"])
        #expect(twice.folder.data("conf.count")?.count == 6)
        let always = try FakeDrive(script: refuse.replacing("TIMES", with: "99"))
        do {
            _ = try await always.place().list("/sub")
            Issue.record("listed")
        } catch FileError.disconnected(let reason) { #expect(reason.contains("Connections page")) }
        #expect(always.folder.data("conf.count")?.count == 6)
        // Others aren't asked for again.
        await #expect(throws: FileError.notFound) { try await twice.place().list("/none") }
        #expect(twice.folder.data("conf.count")?.count == 8)
    }

    private static let settings = """
        [a drive]
        type = drive
        scope = drive
        team_drive = T1
        token = {"access_token":"x","expiry":"2020-01-01T00:00:00Z"}

        [taken]
        type = alias
        remote = /tmp

        """

    @Test func renaming() async throws {
        let fake = try FakeDrive(), drive = CloudDrive(name: "a drive", kind: .google)
        try fake.folder.write(Data(Self.settings.utf8), "conf")
        for bad in ["taken", "", "-x", "a:b", "a\nq"] { await #expect(throws: FileError.self) { try await fake.tool.rename(drive, to: bad) } }
        #expect(String(decoding: fake.folder.data("conf")!, as: UTF8.self) == Self.settings)
        try await fake.tool.rename(drive, to: "Büro + 1")
        let now = String(decoding: fake.folder.data("conf")!, as: UTF8.self)
        #expect(now.contains("[Büro + 1]") && !now.contains("[a drive]") && now.contains("[taken]") && now.contains("team_drive = T1") && now.contains(#""access_token":"x""#))
        // The menu would take a number for a position.
        try await fake.tool.rename(CloudDrive(name: "Büro + 1", kind: .google), to: "2")
        await #expect(throws: FileError.self) { try await fake.tool.rename(CloudDrive(name: "2", kind: .google), to: "three") }
        #expect(try await fake.tool.drives().map(\.name) == ["2"])
        try await fake.tool.remove(CloudDrive(name: "2", kind: .google))
        #expect(try await fake.tool.drives().isEmpty && String(decoding: fake.folder.data("conf")!, as: UTF8.self).contains("[taken]"))
    }

    /// The sign-in is left out: `config_refresh_token=false` keeps the old one.
    @Test func ownClientID() async throws {
        let script = #"if [ "$1 $2" = "config update" ]; then [ ! -e "$RCLONE_CONFIG.refuse" ] || { "$RCLONE" "$@" config_refresh_token=false; echo 'Error: Auth Error Description: access_denied' >&2; exit 2; }; exec "$RCLONE" "$@" config_refresh_token=false; fi; exec "$RCLONE" "$@""#
        let fake = try FakeDrive(script: script), drive = CloudDrive(name: "a drive", kind: .google)
        try fake.folder.write(Data(Self.settings.utf8), "conf")
        try fake.folder.write(Data(), "conf.refuse")
        #expect(try await !fake.tool.hasOwnID(drive))
        await #expect(throws: FileError.failed("The access wasn’t allowed in the browser.")) { try await fake.tool.use(clientID: "id", clientSecret: "hush", for: drive) }
        #expect(try await fake.tool.drives() == [drive])
        #expect(try await !fake.tool.hasOwnID(drive))
        unlink(fake.folder["conf.refuse"])
        try await fake.tool.use(clientID: "id", clientSecret: "hush", for: drive)
        #expect(try await fake.tool.drives() == [drive])
        #expect(try await fake.tool.hasOwnID(drive))
        let now = String(decoding: fake.folder.data("conf")!, as: UTF8.self)
        #expect(now.contains("client_id = id\n") && now.contains("client_secret = hush\n") && now.contains("team_drive = T1") && now.contains("[taken]"))
    }

    @Test func withoutSettings() async throws {
        let folder = try Folder()
        #expect(try await Rclone(program: rclone!, environment: ["RCLONE_CONFIG": folder["none"]]).drives().isEmpty)
    }

    /// rclone's own words, from version 1.76.1.
    @Test func problems() async throws {
        func problem(_ text: String, _ status: Int32 = 1) -> FileError { Rclone.problem(text, status) }
        #expect(problem("2026/12/28 19:03:40 NOTICE: Failed to purge with 4 errors: last error was: no luck\n") == .failed("no luck"))
        #expect(problem("2026/12/28 19:03:43 CRITICAL: Failed to create file system for \"b:\": failed to configure dropbox: empty token found - please run \"rclone config reconnect b:\"") == .failed("The sign-in has ended. Sign in again."))
        #expect(problem("x", 3) == .notFound && problem("", 1) == .failed("rclone stopped with code 1."))
        let refused = "2026/12/28 19:18:22 NOTICE: Fatal error: config failed to refresh token: Error: Auth Error\nCode: \"\"\nDescription: No code returned by remote server: access_denied\nHelp: \n"
        #expect(problem(refused, 2) == .failed("The access wasn’t allowed in the browser."))
        #expect(problem(refused.replacing("access_denied", with: "server_error"), 2) == .failed("No code returned by remote server: server_error"))
        guard case .disconnected = problem("couldn't fetch token: Post \"https://oauth2.googleapis.com/token\": dial tcp: lookup oauth2.googleapis.com: no such host") else { Issue.record("not seen as offline"); return }
        // From the real program.
        let fake = try FakeDrive()
        await #expect(throws: FileError.failed("The sign-in has ended. Sign in again.")) { try await CloudPlace(CloudDrive(name: "box", kind: .dropbox), tool: fake.tool).list("/") }
        await #expect(throws: FileError.failed("rclone no longer has this drive in its settings.")) { try await CloudPlace(CloudDrive(name: "Gone", kind: .dropbox), tool: fake.tool).list("/") }
    }
}

extension FakeDrive {
    /// Without the limit on its speed.
    static func same(_ other: FakeDrive) throws -> CloudPlace { CloudPlace(CloudDrive(name: "My Drive", kind: .google), tool: Rclone(program: rclone!, environment: ["RCLONE_CONFIG": other.folder["conf"], "RCLONE_DISABLE": "copy"])) }
}

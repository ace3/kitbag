import Foundation
import SSHRuntime
import Testing
@testable import RemoteFiles

private let aws = ["/opt/homebrew/bin/aws", "/usr/local/bin/aws"].first(where: FileManager.default.isExecutableFile)
private let mac = LocalPlace()

/// The user's `aws` command against a stand-in for S3 on this Mac.
private final class FakeS3: Sendable {
    let port: Int
    private let process = Process(), input = Pipe()

    init(partsBeforeItBreaks: Int? = nil) throws {
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-I", Bundle.module.url(forResource: "fake-s3", withExtension: "py")!.path] + (partsBeforeItBreaks.map { ["\($0)"] } ?? [])
        (process.standardInput, process.standardOutput) = (input, output)
        try process.run()
        port = Int(String(decoding: output.fileHandleForReading.availableData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))!
    }
    deinit { process.terminate() }

    func place(_ bucket: String = "photos", ledger: String, key: String = "test", port: Int? = nil) -> S3Place {
        S3Place(S3Account(bucket: bucket, region: "us-east-1", endpoint: "http://127.0.0.1:\(port ?? self.port)"), keys: S3Keys(id: key, secret: "only for this test"), program: aws!, ledger: ledger)
    }
    func requests() async throws -> [String] { try await String(decoding: URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/-/log")!).0, as: UTF8.self).split(separator: "\n").map(String.init) }
}

@Suite(.enabled(if: aws != nil, "Needs the aws command")) struct Buckets {
    private func put(_ folder: Folder, _ place: S3Place, _ paths: [String]) async throws {
        try folder.write(Data("hello".utf8), "seed")
        try await withThrowingTaskGroup(of: Void.self) { group in
            for path in paths { group.addTask { try await FileCopy(from: folder["seed"], in: mac, to: path, in: place).run(replacing: true) } }
            try await group.waitForAll()
        }
    }

    @Test func foldersAndNames() async throws {
        let folder = try Folder(), s3 = try FakeS3(), place = s3.place(ledger: folder["uploads"])
        try await put(folder, place, ["/a b/é 🐈.txt", "/a b/c/d", "/a b/c/e", "/one", "/two", "/three", "/four"])
        #expect(try await place.list("/").map(\.name).sorted() == ["a b", "four", "one", "three", "two"])
        let inside = try await place.list("/a b").sorted { $0.name < $1.name }
        #expect(inside.map(\.name) == ["c", "é 🐈.txt"] && inside[0].kind == .folder && inside[1].size == 5 && inside[1].modified != nil)
        #expect(try await place.entry("/a b", follow: true)?.kind == .folder)
        #expect(try await place.entry("/one", follow: true)?.size == 5)
        #expect(try await place.entry("/none", follow: true) == nil)
        #expect(try await place.tree("/a b")?.entries.keys.sorted() == ["c", "c/d", "c/e", "é 🐈.txt"])
        let all = s3.place("", ledger: folder["uploads"])
        #expect(try await all.list("/").map(\.name).sorted() == ["other", "photos"])
        #expect(try await all.list("/photos/a b/c").map(\.name).sorted() == ["d", "e"])
        await #expect(throws: FileError.self) { try await all.deleteFile("/photos") }
        await #expect(throws: FileError.self) { try await all.makeFolder("/new") }
        // An empty folder, which is an object of its own.
        try await all.makeFolder("/other/fresh")
        #expect(try await all.list("/other").contains { $0.name == "fresh" && $0.kind == .folder })
        #expect(try await all.list("/other/fresh").isEmpty)
        try await FileTree.delete("/other/fresh", in: all)
        #expect(try await !all.list("/other").contains { $0.name == "fresh" })
    }

    /// 20 MB is three pieces, 5 bytes and none are one.
    @Test(arguments: [0, 5, 20_000_000]) func thereAndBack(_ size: Int) async throws {
        let folder = try Folder(), s3 = try FakeS3(), place = s3.place(ledger: folder["uploads"]), data = random(size), steps = Steps()
        try folder.write(data, "one.html")
        try await FileCopy(from: folder["one.html"], in: mac, to: "/x/one.html", in: place).run(replacing: false) { steps.add($0) }
        #expect(steps.all.last == UInt64(size))
        try await FileCopy(from: "/x/one.html", in: place, to: folder["back"], in: mac).run(replacing: false)
        #expect(folder.data("back") == data && folder.parts.isEmpty)
        await #expect(throws: FileError.exists) { try await FileCopy(from: folder["one.html"], in: mac, to: "/x/one.html", in: place).run(replacing: false) }
        // Small files need one request each way, because each is a program to start.
        if size == 5 { #expect(try await s3.requests().prefix(2) == ["PUT /photos/x/one.html", "GET /photos/x/one.html"]) }
    }

    @Test func goesOnWithTheRestOfTheUpload() async throws {
        let folder = try Folder(), s3 = try FakeS3(partsBeforeItBreaks: 3), place = s3.place(ledger: folder["uploads"]), data = random(40_000_000)
        try folder.write(data, "one")
        let task = Task { try await FileCopy(from: folder["one"], in: mac, to: "/one", in: place).run(replacing: false) }
        for _ in 0..<200 where try await s3.requests().filter({ $0.contains("partNumber") }).count < 4 { try await Task.sleep(for: .milliseconds(100)) }
        // aws tries again for a while; the user pauses instead.
        try await Task.sleep(for: .milliseconds(300))
        task.cancel()
        await #expect(throws: (any Error).self) { try await task.value }
        let ledger = try JSONDecoder().decode([String: UploadLedger.Upload].self, from: #require(folder.data("uploads")))
        #expect(ledger.count == 1)
        let listed = try await place.list("/")
        #expect(listed.isEmpty)
        // Discarding it tells the service, so nobody pays for the parts.
        await FileCopy(from: folder["one"], in: mac, to: "/one", in: place).discard()
        #expect(try await s3.requests().contains { $0.hasPrefix("DELETE /photos/one") })
        #expect(folder.data("uploads") == Data("{}".utf8))
    }

    @Test func aSecondTrySendsOnlyWhatIsMissing() async throws {
        let folder = try Folder(), s3 = try FakeS3(), place = s3.place(ledger: folder["uploads"]), data = random(40_000_000), steps = Steps()
        try folder.write(data, "one")
        let copy = FileCopy(from: folder["one"], in: mac, to: "/one", in: place)
        let task = Task { try await copy.run(replacing: false) { if $0 > 0 { withUnsafeCurrentTask { $0?.cancel() } } } }
        await #expect(throws: (any Error).self) { try await task.value }
        try await copy.run(replacing: false) { steps.add($0) }
        #expect(steps.all[0] >= 8 * 1024 * 1024)
        // Another one that nobody goes on with.
        let left = Task { try await FileCopy(from: folder["one"], in: mac, to: "/left", in: place).run(replacing: false) { if $0 > 0 { withUnsafeCurrentTask { $0?.cancel() } } } }
        await #expect(throws: (any Error).self) { try await left.value }
        await place.cancelOldUploads()
        #expect(folder.data("uploads") != Data("{}".utf8))
        await place.cancelOldUploads(before: .now)
        #expect(folder.data("uploads") == Data("{}".utf8))
        #expect(try await s3.requests().filter { $0.hasPrefix("POST /photos/one uploads") }.count == 1)
        try await FileCopy(from: "/one", in: place, to: folder["back"], in: mac).run(replacing: false)
        #expect(folder.data("back") == data)
    }

    @Test func aFileThatChangesIsNotMixed() async throws {
        let folder = try Folder(), s3 = try FakeS3(), place = s3.place(ledger: folder["uploads"])
        try folder.write(random(20_000_000), "one"); try folder.write(random(20_000_000), "two")
        try await FileCopy(from: folder["one"], in: mac, to: "/one", in: place).run(replacing: false)
        let reader = try await place.reader("/one")
        try await FileCopy(from: folder["two"], in: mac, to: "/one", in: place).run(replacing: true)
        await #expect(throws: FileError.changedMeanwhile) { try await reader.read(at: 10_000_000, count: 100) }
    }

    @Test func foldersCopyMoveAndGo() async throws {
        let folder = try Folder(), s3 = try FakeS3(), place = s3.place(ledger: folder["uploads"]), server = try await SFTPPlace.connect("server", ["/usr/libexec/sftp-server"])
        try FileManager.default.createDirectory(atPath: folder["src/sub"], withIntermediateDirectories: true)
        for name in ["a", "b", "c", "d", "e", "sub/f"] { try folder.write(Data(name.utf8), "src/\(name)") }
        let up = TreeCopy(from: folder["src"], to: "/dst")
        #expect(try await up.prepare((server, place)).isEmpty)
        try await up.run((server, place), replacing: false)
        #expect(try await TreeCopy(from: folder["src"], to: "/dst").prepare((mac, place)).count == 6)
        try await place.move("/dst", to: "/new", replacing: false)
        #expect(try await place.entry("/dst", follow: true) == nil)
        let down = TreeCopy(from: "/new", to: folder["back"])
        try await down.run((place, server), replacing: false)
        #expect(folder.data("back/sub/f") == Data("sub/f".utf8) && folder.data("back/e") == Data("e".utf8))
        try await FileCopy(from: "/new/a", in: place, to: "/copy", in: place).run(replacing: false)
        try await FileTree.delete("/new", in: place)
        #expect(try await place.list("/").map(\.name) == ["copy"])
        #expect(await up.problems.isEmpty)
        #expect(await down.problems.isEmpty)
    }

    @Test func syncsBothWays() async throws {
        let folder = try Folder(), s3 = try FakeS3(), place = s3.place(ledger: folder["uploads"])
        try FileManager.default.createDirectory(atPath: folder["a/sub"], withIntermediateDirectories: true)
        try folder.write(Data("1".utf8), "a/one"); try folder.write(Data("2".utf8), "a/sub/two")
        try await put(folder, place, ["/site/one", "/site/old", "/site/logs/keep.log"])
        func sync(_ from: String, _ source: any FilePlace, _ to: String, _ target: any FilePlace) async throws -> [String] {
            let preview = try await FileSync.compare(from, in: source, with: to, in: target, deleting: true, leavingOut: ["*.log"])
            let copy = FileSync.copy(preview, preview.items, from: from, to: to)
            try await copy.run((source, target), replacing: true)
            #expect(await copy.problems.isEmpty)
            return preview.items.map { "\($0.action) \($0.path)" }
        }
        #expect(try await sync(folder["a"], mac, "/site", place) == ["change one", "add sub/two", "delete old"])
        #expect(try await sync(folder["a"], mac, "/site", place).isEmpty)
        #expect(try await place.tree("/site")?.entries.keys.sorted() == ["logs", "logs/keep.log", "one", "sub", "sub/two"])
        #expect(try await sync("/site", place, folder["b"], mac) == ["add one", "add sub/two"])
        #expect(try await sync("/site", place, folder["b"], mac).isEmpty)
        #expect(folder.data("b/sub/two") == Data("2".utf8))
        // What changed after the preview stays.
        try await put(folder, place, ["/site/extra", "/site/more"])
        let preview = try await FileSync.compare(folder["a"], in: mac, with: "/site", in: place, deleting: true, leavingOut: ["*.log"])
        try await FileCopy(from: folder["a/one"], in: mac, to: "/site/extra", in: place).run(replacing: true)
        let copy = FileSync.copy(preview, preview.items, from: folder["a"], to: "/site")
        try await copy.run((mac, place), replacing: true)
        #expect(await copy.removed == 1)
        #expect(await copy.problems.map(\.path) == ["extra"])
        #expect(try await place.entry("/site/extra", follow: true) != nil)
        #expect(try await place.entry("/site/more", follow: true) == nil)
        // A mistyped folder of a bucket isn't an empty one.
        await #expect(throws: FileError.self) { try await sync("/siet", place, folder["b"], mac) }
    }

    @Test func problemsHaveNames() async throws {
        let folder = try Folder(), s3 = try FakeS3(), ledger = folder["uploads"]
        await #expect(throws: FileError.self) { try await s3.place("missing", ledger: ledger).check() }
        await #expect(throws: FileError.notFound) { try await s3.place(ledger: ledger).reader("/none") }
        await #expect { try await s3.place(ledger: ledger, key: "wrong").check() } throws: { if case .failed(let text)? = $0 as? FileError { text.contains("InvalidAccessKeyId") } else { false } }
        #expect(S3Tool.problem("\nCould not connect to the endpoint URL: \"https://x\"\n", 255) == .disconnected("Could not connect to the endpoint URL: \"https://x\""))
        #expect(S3Tool.problem("aws: [ERROR]: An error occurred (InvalidAccessKeyId) when calling the ListBuckets operation: The key does not exist", 254) == .failed("The key does not exist (InvalidAccessKeyId)"))
        #expect(S3Tool.problem("aws: [ERROR]: The config profile (x) could not be found", 255) == .failed("The config profile (x) could not be found"))
        #expect(S3Tool.problem("An error occurred (AccessDenied) when calling", 254) == .denied)
        await #expect(throws: FileError.self) { try await S3Place(S3Account(bucket: "b", endpoint: "http://example.com"), keys: nil, program: aws!, ledger: ledger).check() }
    }

    /// The aws command replaces a value such as `file:///etc/hosts` with that file's contents.
    @Test func namesNeverReadFiles() async throws {
        let folder = try Folder(), s3 = try FakeS3(), place = s3.place(ledger: folder["uploads"])
        for path in ["/file:///etc/hosts", "/fileb://x", "/a//b", "/../x", "x"] { await #expect(throws: FileError.self) { try await place.entry(path, follow: true) } }
        #expect(try await s3.requests().isEmpty)
    }

    @Test func linksWorkWithoutAKey() async throws {
        let folder = try Folder(), s3 = try FakeS3(), place = s3.place(ledger: folder["uploads"])
        try await put(folder, place, ["/a b/é.txt"])
        let link = try #require(URL(string: try await place.link("/a b/é.txt", for: .seconds(3600))))
        #expect(link.query()?.contains("X-Amz-Expires=3600") == true && !link.absoluteString.contains("only for this test"))
        #expect(try await String(decoding: URLSession.shared.data(from: link).0, as: UTF8.self) == "hello")
    }

    @Test func dates() {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        for text in ["2023-11-14T22:13:20+00:00", "2023-11-14T22:13:20.123000+00:00", "2023-11-14T22:13:20.000Z", "Tue, 14 Nov 2023 22:13:20 GMT"] { #expect(S3Tool.date(text) == date) }
        #expect(S3Tool.date("soon") == nil)
    }
}

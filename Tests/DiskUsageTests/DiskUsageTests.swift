import Foundation
import Testing
@testable import DiskUsage

/// A folder that is gone after the test.
private final class Place {
    let path: String
    init() throws {
        path = NSTemporaryDirectory() + "disk-usage-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    }
    deinit {
        chmod(path + "/locked", 0o700)
        try? FileManager.default.removeItem(atPath: path)
    }
    func file(_ name: String, _ size: Int) throws {
        let full = "\(path)/\(name)"
        try FileManager.default.createDirectory(atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        // Random, so no file system can store it in less.
        try Data((0..<size / 8).flatMap { _ in withUnsafeBytes(of: UInt64.random(in: 0...UInt64.max), Array.init) }).write(to: URL(fileURLWithPath: full))
    }
    func scan(used: Int64? = nil) async throws -> Folder { try #require(try await Scan(path, used: used).run(name: "top")) }
}

/// What `du` says, in bytes.
private func du(_ path: String) throws -> Int64 {
    let process = Process(), pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/du")
    process.arguments = ["-skx", path]
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    try process.run()
    let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    return try #require(Int64(text.prefix { $0.isNumber })) * 1024
}

@Suite struct Scanning {
    @Test func addsUp() async throws {
        let place = try Place()
        try place.file("big.bin", 400_000)
        try place.file("a/b/c/deep.bin", 200_000)
        for number in 0..<30 { try place.file("a/small \(number) 🐈.txt", 5000) }
        try FileManager.default.createDirectory(atPath: place.path + "/empty", withIntermediateDirectories: true)
        let top = try await place.scan()
        let same = try du(place.path)
        #expect(top.total.size == same)
        // 32 files and 5 folders.
        #expect(top.total.items == 36)
        let a = try #require(top.folders.first { $0.name == "a" })
        #expect(a.small.items == 30 && a.files.isEmpty && a.folders.map(\.name) == ["b"])
        #expect(a.folders[0].folders[0].path == "a/b/c" && a.folders[0].folders[0].files.map(\.name) == ["deep.bin"])
        #expect(top.items.map(\.id) == ["d/a", "f/big.bin", "d/empty"])
        #expect(top.unreadable == 0 && top.hidden == 0)
    }

    @Test func countsWhatIsReallyTaken() async throws {
        let place = try Place()
        // A file with three names, one with a hole, and links.
        try place.file("one.bin", 800_000)
        try FileManager.default.createDirectory(atPath: place.path + "/more", withIntermediateDirectories: true)
        #expect(link(place.path + "/one.bin", place.path + "/two.bin") == 0 && link(place.path + "/one.bin", place.path + "/more/three.bin") == 0)
        let hole = open(place.path + "/sparse.img", O_CREAT | O_WRONLY, 0o600)
        ftruncate(hole, 500_000_000)
        close(hole)
        try FileManager.default.createSymbolicLink(atPath: place.path + "/link", withDestinationPath: "/usr")
        try FileManager.default.createSymbolicLink(atPath: place.path + "/more/up", withDestinationPath: "..")
        let top = try await place.scan()
        let same = try du(place.path)
        #expect(top.total.size == same && top.total.size < 2_000_000)
        #expect(top.total.items == 7)
    }

    @Test func saysWhatItCannotRead() async throws {
        let place = try Place()
        try place.file("locked/secret.bin", 100_000)
        try place.file("open.bin", 100_000)
        chmod(place.path + "/locked", 0)
        let top = try await place.scan()
        #expect(top.unreadable == 1 && top.folders[0].isUnreadable && top.files.count == 1)
        await #expect(throws: Scan.Failure.notAllowed) { try await Scan(place.path + "/locked").run(name: "x") }
        await #expect(throws: Scan.Failure.notAFolder) { try await Scan(place.path + "/open.bin").run(name: "x") }
        await #expect(throws: Scan.Failure.notAFolder) { try await Scan(place.path + "/nothing").run(name: "x") }
    }

    @Test func aWholeDiskShowsWhatNoFileExplains() async throws {
        let place = try Place()
        try place.file("a.bin", 100_000)
        let plain = try await place.scan(), disk = try await place.scan(used: 10_000_000)
        #expect(disk.total.size == 10_000_000 && disk.hidden == 10_000_000 - plain.total.size)
        #expect(disk.items.map(\.id) == ["hidden", "f/a.bin"])
        // Copies that share their space can add up to more than the disk uses.
        let small = try await place.scan(used: 10)
        #expect(small.hidden == 0)
    }

    /// Many folders on several threads, compared with `du`.
    @Test func manyFolders() async throws {
        let path = "/usr/share"
        let top = try #require(try await Scan(path).run(name: "share"))
        let other = try du(path)
        #expect(top.unreadable > 0 || top.total.size == other, "\(top.total.size) and \(other)")
        #expect(top.total.items > 5000)
    }

    @Test func canBeStopped() async throws {
        let scan = Scan("/System/Library"), start = ContinuousClock.now
        let task = Task { try await scan.run(name: "x") }
        while scan.progress.items == 0 { try await Task.sleep(for: .milliseconds(2)) }
        task.cancel()
        let stopped = try await task.value
        #expect(stopped == nil && start.duration(to: .now) < .seconds(5))
        let other = Scan("/usr")
        other.cancel()
        let never = try await other.run(name: "x")
        #expect(never == nil)
    }

    @Test func removing() async throws {
        let place = try Place()
        try place.file("a/b/one.bin", 300_000)
        try place.file("a/b/two.bin", 200_000)
        try place.file("a/three.bin", 100_000)
        let top = try await place.scan(), a = top.folders[0], b = a.folders[0]
        b.remove(b.items[0])
        try FileManager.default.removeItem(atPath: place.path + "/a/b/one.bin")
        let same = try du(place.path)
        #expect(b.files.map(\.name) == ["two.bin"] && top.total.size == same && top.total.items == 4)
        a.remove(a.items.first { $0.folder === b }!)
        #expect(top.total.items == 2 && a.folders.isEmpty && b.parent == nil && top.total.size == a.files[0].size)
    }
}

@Suite struct Showing {
    @Test func rings() async throws {
        let place = try Place()
        try place.file("a/big.bin", 6_000_000)
        try place.file("a/c/inner.bin", 2_000_000)
        try place.file("b.bin", 2_000_000)
        for number in 0..<20 { try place.file("tiny \(number).bin", 70_000 / 10) }
        let top = try await place.scan(), rings = Rings(top)
        let inner = rings.segments.filter { $0.level == 0 }
        #expect(inner.first?.start == 0 && abs((inner.last?.end ?? 0) - 1) < 1e-9)
        #expect(zip(inner, inner.dropFirst()).allSatisfy { abs($0.end - $1.start) < 1e-9 })
        #expect(inner[0].item?.name == "a" && abs(inner[0].end - 0.79) < 0.02)
        // What is inside a folder stays within it and keeps its color.
        let c = try #require(rings.segments.first { $0.item?.name == "c" }), a = inner[0]
        #expect(c.level == 1 && c.start >= a.start && c.end <= a.end + 1e-9 && c.branch == 0)
        #expect(rings.segments.first { $0.item?.name == "inner.bin" }?.level == 2)
        #expect(rings.segment(at: 0.01, level: 0)?.item?.name == "a" && rings.segment(at: 0.5, level: 4) == nil)
        let alone = try #require(try await Scan(place.path + "/a/c").run(name: "c"))
        #expect(Rings(alone).segments.count == 1)
    }

    @Test func manyThinOnesAreOneSegment() async throws {
        let place = try Place()
        try place.file("huge.bin", 24_000_000)
        for number in 0..<20 { try place.file("f\(number).bin", 80_000) }
        let segments = Rings(try await place.scan()).segments
        #expect(segments.count == 2 && segments[1].item == nil && segments[1].size > 1_500_000)
    }

    @Test(arguments: ["/", "/System/Volumes/Data", "/System/Library/x", "/Users", "/Users/me", "/Users/other", "/Applications", "/Library/Fonts", "/usr/lib", "/private/var/vm", "/Volumes/Backup", "/Volumes/Backup/.Trashes/501/x", "/Users/me/Library", "/Users/me/Documents", "/Users/me/.ssh", "/Users/me/.Trash", "/Users/me/.Trash/old", "/Users/me/Library/Keychains/x", "/Users/me/Library/Containers"])
    func neverOffered(_ path: String) { #expect(Protected.reason(path, home: "/Users/me") != nil) }

    @Test(arguments: ["/Users/me/Documents/old.zip", "/Users/me/Library/Caches", "/Users/me/Library/Containers/x", "/Applications/Old.app", "/Volumes/Backup/a", "/Users/me/projects", "/opt/homebrew/x", "/usr/local/bin/x"])
    func offered(_ path: String) { #expect(Protected.reason(path, home: "/Users/me") == nil) }

    @Test func aHomeSomewhereElse() {
        #expect(Protected.reason("/private/me/old.zip", home: "/private/me") == nil && Protected.reason("/private/me/Library", home: "/private/me") != nil && Protected.reason("/private", home: "/private/me") != nil)
    }

    @Test func disks() {
        let disks = Disk.all()
        #expect(disks.first?.isStartup == true && disks.allSatisfy { $0.capacity > 0 && $0.used >= 0 })
        #expect(Disk.familiar("/System/Volumes/Data/Users") == "/Users" && Disk.familiar("/System/Volumes/Data") == "/" && Disk.familiar("/usr") == "/usr")
    }
}

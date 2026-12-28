import Foundation
import Testing
@testable import RemoteFiles

@Suite struct Syncing {
    private let mac = LocalPlace()
    private let old = Date(timeIntervalSince1970: 1_600_000_000), new = Date(timeIntervalSince1970: 1_700_000_000)

    private func make(_ folder: Folder, _ files: [(String, String, Date)]) async throws {
        for (name, text, date) in files {
            try FileManager.default.createDirectory(atPath: FilePath.parent(folder[name]), withIntermediateDirectories: true)
            try folder.write(Data(text.utf8), name)
            try await mac.setModified(folder[name], date)
        }
    }
    private func names(_ preview: FileSync.Preview) -> [String] { preview.items.map { "\($0.action) \($0.path)" } }
    private func server() async throws -> SFTPPlace { try await .connect("server", ["/usr/libexec/sftp-server"]) }

    @Test func previewThenSync() async throws {
        let folder = try Folder(), place = try await server()
        try await make(folder, [("a/new", "1", new), ("a/sub/deep", "2", new), ("a/same", "x", old), ("a/newer", "22", new), ("a/size", "333", old), ("a/older", "1", old),
                                ("b/same", "x", old), ("b/newer", "11", old), ("b/size", "4444", new), ("b/older", "2", new), ("b/extra", "e", old), ("b/gone/one", "e", old)])
        let preview = try await FileSync.compare(folder["a"], in: mac, with: folder["b"], in: place, deleting: true, leavingOut: [])
        #expect(names(preview) == ["add new", "change newer", "change size", "add sub/deep", "delete extra", "delete gone", "delete gone/one"])
        // Same size and a newer target count as the same, as `aws s3 sync` does.
        #expect(preview.same == 2 && preview.items.filter(\.isTargetNewer).map(\.path) == ["size"])
        // Looking changes nothing.
        #expect(folder.data("b/extra") != nil && folder.data("b/new") == nil)
        let copy = FileSync.copy(preview, preview.items.filter { $0.path != "size" }, from: folder["a"], to: folder["b"], isMac: false)
        try await copy.run((mac, place), replacing: true)
        #expect(folder.data("b/sub/deep") == Data("2".utf8) && folder.data("b/newer") == Data("22".utf8) && folder.data("b/size") == Data("4444".utf8))
        #expect(!FileManager.default.fileExists(atPath: folder["b/gone"]) && folder.data("b/extra") == nil)
        #expect(await copy.removed == 3)
        #expect(await copy.problems.isEmpty)
        let again = try await FileSync.compare(folder["a"], in: mac, with: folder["b"], in: place, deleting: true, leavingOut: [])
        #expect(names(again) == ["change size"])
    }

    @Test func withoutDeletingExtrasStay() async throws {
        let folder = try Folder()
        try await make(folder, [("a/x", "1", new), ("b/extra", "1", new)])
        #expect(try await names(FileSync.compare(folder["a"], in: mac, with: folder["b"], in: mac, deleting: false, leavingOut: [])) == ["add x"])
        #expect(try await names(FileSync.compare(folder["a"], in: mac, with: folder["none"], in: mac, deleting: true, leavingOut: [])) == ["add x"])
    }

    @Test func anEmptySourceDeletesNothing() async throws {
        let folder = try Folder()
        try await make(folder, [("b/precious", "1", new)])
        try FileManager.default.createDirectory(atPath: folder["a"], withIntermediateDirectories: true)
        for source in ["a", "missing"] { await #expect(throws: FileError.self) { try await FileSync.compare(folder[source], in: mac, with: folder["b"], in: mac, deleting: true, leavingOut: []) } }
        await #expect(throws: FileError.self) { try await FileSync.compare(folder["b"], in: mac, with: folder["b/inside"], in: mac, deleting: true, leavingOut: []) }
    }

    /// What is left out or can't be read stays on both sides, and so do the folders around it.
    @Test func whatIsLeftOutStays() async throws {
        let folder = try Folder(), place = try await server()
        try await make(folder, [("a/keep", "1", new), ("a/debug.log", "1", new), ("a/locked/inside", "1", new), ("a/build/cache/x", "1", new), ("a/build/y", "1", new),
                                ("b/keep", "1", new), ("b/old/app.log", "1", new), ("b/old/text", "1", new), ("b/locked/inside", "1", new), ("b/locked/more", "1", new), ("b/build/cache/z", "1", new), ("b/build/y", "1", new)])
        chmod(folder["a/locked"], 0)
        defer { chmod(folder["a/locked"], 0o755) }
        let preview = try await FileSync.compare(folder["a"], in: mac, with: folder["b"], in: place, deleting: true, leavingOut: ["*.log", "build/cache/"])
        #expect(names(preview) == ["delete old/text"])
        #expect(preview.skipped.map(\.path) == ["locked"])
    }

    @Test func linksAreNotFollowedOrDeletedThrough() async throws {
        let folder = try Folder()
        try await make(folder, [("a/x", "1", new), ("b/x", "1", new), ("outside/precious", "1", new)])
        try FileManager.default.createSymbolicLink(atPath: folder["b/link"], withDestinationPath: "../outside")
        let preview = try await FileSync.compare(folder["a"], in: mac, with: folder["b"], in: mac, deleting: true, leavingOut: [])
        #expect(preview.items.isEmpty && preview.skipped.map(\.path) == ["link"])
    }

    /// Otherwise `Readme` would be copied over `README`, and then deleted.
    @Test func caseOnAMac() async throws {
        let folder = try Folder(), place = try await server()
        try await make(folder, [("a/Docs/Readme", "new text", new), ("b/docs/README", "old", old)])
        let preview = try await FileSync.compare(folder["a"], in: place, with: folder["b"], in: mac, deleting: true, leavingOut: [])
        #expect(names(preview) == ["change Docs/Readme"] && preview.items[0].target == folder["b/docs/README"])
    }

    @Test func aFileAgainstAFolderIsLeftAlone() async throws {
        let folder = try Folder()
        try await make(folder, [("a/x", "1", new), ("a/y/z", "1", new), ("b/x/inside", "1", new), ("b/y", "1", new)])
        let preview = try await FileSync.compare(folder["a"], in: mac, with: folder["b"], in: mac, deleting: true, leavingOut: [])
        #expect(preview.items.isEmpty && preview.skipped.map(\.path) == ["x", "y"])
    }

    @Test func aFailedCopyDeletesNothing() async throws {
        let folder = try Folder(), place = try await server()
        try await make(folder, [("a/x", "1", new), ("b/extra", "1", new), ("b/changed", "1", new)])
        let preview = try await FileSync.compare(folder["a"], in: mac, with: folder["b"], in: place, deleting: true, leavingOut: [])
        chmod(folder["a/x"], 0)
        let copy = FileSync.copy(preview, preview.items, from: folder["a"], to: folder["b"], isMac: false)
        try await copy.run((mac, place), replacing: true)
        #expect(folder.data("b/extra") != nil && folder.data("b/changed") != nil)
        #expect(await copy.problems.count == 2)
    }

    @Test func aFileChangedAfterThePreviewStays() async throws {
        let folder = try Folder(), place = try await server()
        try await make(folder, [("a/x", "1", new), ("b/extra", "1", new)])
        let preview = try await FileSync.compare(folder["a"], in: mac, with: folder["b"], in: place, deleting: true, leavingOut: [])
        try folder.write(Data("important".utf8), "b/extra")
        let copy = FileSync.copy(preview, preview.items, from: folder["a"], to: folder["b"], isMac: false)
        try await copy.run((mac, place), replacing: true)
        #expect(folder.data("b/extra") == Data("important".utf8) && folder.data("b/x") != nil)
    }

    @Test func unfinishedCopiesAreIgnored() {
        #expect(FileCopy.isPart(".a.txt.kitbag-0123456789abcdef") && !FileCopy.isPart("a.kitbag-0123456789abcdef") && !FileCopy.isPart(".kitbag-notes"))
    }
}

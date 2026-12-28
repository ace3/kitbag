import Foundation

/// The files of a Google Drive or Dropbox, through the user's `rclone`.
public final class CloudPlace: CopyingPlace, SweepingPlace {
    public let id: String
    public let drive: CloudDrive
    private let tool: Rclone
    /// Each piece is a program to start.
    static let chunk = 16 * 1024 * 1024

    public init(_ drive: CloudDrive, tool: Rclone) { (self.drive, self.tool, id) = (drive, tool, "rclone \(drive.name)") }

    public var ignoresCase: Bool { drive.kind == .dropbox }

    /// The path below the top of the drive, without a slash at the start.
    private func below(_ path: String) throws -> String {
        let parts = path.split(separator: "/").map(String.init)
        guard path.hasPrefix("/"), parts.allSatisfy(FilePath.isSafe) else { throw FileError.badName(path) }
        return parts.joined(separator: "/")
    }
    private func remote(_ path: String) throws -> String { "\(drive.name):\(try below(path))" }
    /// For what must never be done to the whole drive.
    private func item(_ path: String) throws -> String {
        guard try !below(path).isEmpty else { throw FileError.badName(path) }
        return try remote(path)
    }

    // MARK: Looking

    private struct Item: Decodable {
        let Path: String, Name: String, Size: Int64, ModTime: String, IsDir: Bool
        func entry(_ name: String) -> FileEntry {
            var entry = FileEntry(name: name, kind: IsDir ? .folder : .file, size: IsDir ? 0 : UInt64(max(0, Size)), modified: S3Tool.date(ModTime))
            entry.isExport = !IsDir && Size < 0
            return entry
        }
    }

    public func home() async throws -> String { "/" }
    public func resolved(_ path: String) async throws -> String { path }

    private func items(_ folder: String, isDeep: Bool) async throws -> [Item] {
        try await JSONDecoder().decode([Item].self, from: tool.run(["lsjson", "--no-mimetype", remote(folder)] + (isDeep ? ["--recursive"] : []), timeout: .seconds(isDeep ? 1800 : 300)))
    }

    /// Google Drive can have several files with one name in a folder. Only the first can be reached by its name.
    public func list(_ folder: String) async throws -> [FileEntry] {
        var names: Set<String> = []
        return try await items(folder, isDeep: false).sorted { $0.IsDir && !$1.IsDir }.filter { FilePath.isSafe($0.Name) && names.insert($0.Name).inserted }.map { $0.entry($0.Name) }
    }

    public func tree(_ folder: String) async throws -> FileListing? {
        var result = FileListing()
        for item in try await items(folder, isDeep: true) {
            guard item.Path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({ FilePath.isSafe(String($0)) }) else { result.skipped.append((FilePath.join(folder, item.Path), "Its name can’t be used for a file.")); continue }
            if let old = result.entries[item.Path] {
                if !(old.kind == .folder && item.IsDir) { result.skipped.append((FilePath.join(folder, item.Path), "Something else in the folder has the same name.")) }
            } else { result.entries[item.Path] = item.entry(item.Name) }
        }
        return result
    }

    public func entry(_ path: String, follow: Bool) async throws -> FileEntry? {
        let remote = try remote(path)
        if path == "/" { return FileEntry(name: "", kind: .folder) }
        do { return try await JSONDecoder().decode(Item.self, from: tool.run(["lsjson", "--stat", "--no-mimetype", remote])).entry(FilePath.name(path)) } catch FileError.notFound { return nil }
    }

    // MARK: Changing

    public func makeFolder(_ path: String) async throws { try await tool.run(["mkdir", item(path)]) }

    /// All at once. Two programs that need the same folder would each make one: Google Drive allows that.
    func makeFolders(_ folders: [String]) async throws {
        let model = FileManager.default.temporaryDirectory.path + "/kitbag-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: model) }
        try FileManager.default.createDirectory(atPath: model, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var names: Set<String> = [], twins: [String] = []
        for folder in folders where folder != "/" {
            _ = try item(folder)
            // This Mac's disk can't hold both `css` and `CSS`.
            if names.insert(FileTree.macName(folder)).inserted { try FileManager.default.createDirectory(atPath: model + folder, withIntermediateDirectories: true) } else { twins.append(folder) }
        }
        if !names.isEmpty { try await tool.run(["copy", model, remote("/"), "--create-empty-src-dirs", "--no-update-dir-modtime"], timeout: .seconds(1800), tries: 10) }
        for folder in twins { try await makeFolder(folder) }
    }

    /// Google Drive and Dropbox both keep what is deleted for a while.
    public func deleteFile(_ path: String) async throws { try await tool.run(["deletefile", item(path)]) }
    public func deleteFolder(_ path: String) async throws { try await tool.run(["rmdir", item(path)]) }
    public func deleteTree(_ folder: String) async throws -> Bool {
        try await tool.run(["purge", item(folder)], timeout: .seconds(1800))
        return true
    }

    func delete(_ items: [(path: String, isFolder: Bool)]) async throws -> [String: String] {
        var problems: [String: String] = [:]
        for item in items { _ = try self.item(item.path) }
        func isListed(_ item: (path: String, isFolder: Bool)) -> Bool { !item.isFolder && !item.path.contains(where: \.isNewline) }
        let listed = try items.filter(isListed).map { try below($0.path) }
        // An empty list must never mean everything.
        if !listed.isEmpty {
            let list = try TemporaryFile(Data(listed.joined(separator: "\n").utf8))
            try await tool.run(["delete", remote("/"), "--files-from-raw", list.path], timeout: .seconds(3600), tries: 10)
        }
        for item in items where !isListed(item) {
            do { if item.isFolder { try await deleteFolder(item.path) } else { try await deleteFile(item.path) } } catch FileError.notFound {} catch {
                if FileCopy.canGoOn(after: error) { throw error }
                problems[item.path] = FileError.explain(error)
            }
        }
        return problems
    }

    public func copyInside(from path: String, to new: String, replacing: Bool) async throws {
        try await checkTarget(new, replacing)
        try await tool.run(["copyto", item(path), item(new), "--ignore-times"], timeout: .seconds(3600), tries: 10)
    }

    public func move(_ path: String, to new: String, replacing: Bool) async throws {
        // On Dropbox, changing only the case finds the file itself.
        if !(ignoresCase && path.lowercased() == new.lowercased()) { try await checkTarget(new, replacing) }
        try await tool.run(["moveto", item(path), item(new)], timeout: .seconds(3600), tries: 10)
    }

    private func checkTarget(_ path: String, _ replacing: Bool) async throws {
        guard let there = try await entry(path, follow: true) else { return }
        guard replacing, there.kind == .file else { throw FileError.exists }
        guard !there.isExport else { throw FileError.failed("A Google document has this name, and a file can’t replace it.") }
    }

    public func setMode(_ path: String, _ mode: UInt16) async throws { throw FileError.failed("Files in a cloud drive have no permissions.") }
    public func setOwner(_ path: String, owner: UInt32, group: UInt32) async throws { throw FileError.failed("The owner of a file in a cloud drive can’t be changed here.") }
    /// It comes with the file.
    public func setModified(_ path: String, _ date: Date) async throws {}

    // MARK: Data

    public func reader(_ path: String) async throws -> any FileReader {
        guard let info = try await entry(path, follow: true) else { throw FileError.notFound }
        guard info.kind == .file else { throw FileError.failed("It isn’t a normal file.") }
        guard info.isExport else { return Reader(place: self, path: path, info: info) }
        // Google makes the Office file only now, so nobody knows its size before.
        let file = try TemporaryFile()
        try await tool.run(["copyto", item(path), file.path, "--ignore-times"], timeout: .seconds(1800), tries: 10)
        return Export(file: file, reader: try await LocalPlace().reader(file.path), modified: info.modified)
    }

    private struct Export: FileReader {
        let file: TemporaryFile, reader: any FileReader, modified: Date?
        var chunk: Int { reader.chunk }
        func read(at offset: UInt64, count: Int) async throws -> Data { try await reader.read(at: offset, count: count) }
        func entry() async throws -> FileEntry {
            var entry = try await reader.entry()
            (entry.modified, entry.mode) = (modified, nil)
            return entry
        }
        func close() async { await reader.close() }
    }

    private actor Reader: FileReader {
        let place: CloudPlace, path: String, info: FileEntry
        nonisolated let chunk = CloudPlace.chunk
        private var isKnown = false
        init(place: CloudPlace, path: String, info: FileEntry) { (self.place, self.path, self.info) = (place, path, info) }

        nonisolated func read(at offset: UInt64, count: Int) async throws -> Data {
            guard offset < info.size else { return Data() }
            return try await place.tool.run(["cat", place.item(path), "--offset", "\(offset)", "--count", "\(count)"], timeout: .seconds(1800), tries: 10)
        }
        /// Looks again when a file that came in several pieces is complete.
        func entry() async throws -> FileEntry {
            defer { isKnown = true }
            guard isKnown, info.size > UInt64(chunk) else { return info }
            guard let now = try await place.entry(path, follow: true) else { throw FileError.changedMeanwhile }
            return now
        }
        nonisolated func close() async {}
    }

    public func writer(_ path: String, _ start: FileStart) async throws -> any FileWriter { throw FileError.failed("A file in a cloud drive can only be replaced as a whole.") }

    /// Sends a file of this Mac. It appears once it is complete.
    func send(_ file: String, to path: String, replacing: Bool, progress: @escaping @Sendable (UInt64) -> Void) async throws {
        try await checkTarget(path, replacing)
        var file = file
        let plain = try Self.isPlain(file) ? nil : TemporaryFile()
        if let plain {
            // A clone, which takes no time and no space.
            unlink(plain.path)
            try FileManager.default.copyItem(atPath: file, toPath: plain.path)
            file = plain.path
        }
        defer { withExtendedLifetime(plain) {} }
        try await tool.copy(["copyto", file, item(path), "--ignore-times"]) { if case .bytes(_, let count) = $0 { progress(count) } }
    }

    // MARK: Many files

    /// rclone writes characters that a place doesn't take as others, such as `／` for a slash. Where a name of this Mac has
    /// one of those itself, rclone calls the file something else. A list can't have line breaks either.
    static func isPlain(_ path: String) -> Bool { !path.unicodeScalars.contains { CharacterSet.newlines.contains($0) || (0x2400...0x2421).contains($0.value) || ["\u{201B}", "\u{FF0E}", "\u{FF0F}"].contains($0) } }

    /// Copies files between a folder of this Mac and one of the drive with one program, which is far quicker for small ones.
    /// Without `replacing`, files that are there already stay, and no event names them.
    func copyMany(_ files: [String], from: String, to: String, isUpload: Bool, replacing: Bool, event: @escaping @Sendable (Rclone.Event) -> Void) async throws {
        let list = try TemporaryFile(Data(files.joined(separator: "\n").utf8))
        try await tool.copy(["copy", isUpload ? from : remote(from), isUpload ? remote(to) : to, "--files-from-raw", list.path, "--transfers", "4", replacing ? "--ignore-times" : "--ignore-existing"], event: event)
    }
}

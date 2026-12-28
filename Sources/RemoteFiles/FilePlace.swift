import Foundation

public struct FileEntry: Hashable, Sendable, Identifiable {
    public enum Kind: Hashable, Sendable { case file, folder, link, other }

    public var name: String
    public var kind: Kind
    public var size: UInt64
    /// Whole seconds, which is all SFTP knows.
    public var modified: Date?
    /// The nine permission bits and the three before them.
    public var mode: UInt16?
    public var owner: UInt32?
    public var group: UInt32?
    /// For a link: whether it leads to a folder. Links are never followed when folders are copied or deleted.
    public var leadsToFolder = false
    /// The server sent a name that isn't valid UTF-8. It can be shown, but not named in a request.
    public var isUnreadable = false
    /// A Google document. It has no size, can only be copied as an Office file, and not be replaced by one.
    public var isExport = false

    public var id: String { name }
    public var opensAsFolder: Bool { kind == .folder || leadsToFolder }

    public init(name: String, kind: Kind, size: UInt64 = 0, modified: Date? = nil, mode: UInt16? = nil, owner: UInt32? = nil, group: UInt32? = nil) {
        (self.name, self.kind, self.size, self.modified, self.mode, self.owner, self.group) = (name, kind, size, modified, mode, owner, group)
    }

    /// Such as `rwxr-xr-x`.
    public var permissions: String? {
        mode.map { mode in String((0..<9).map { mode & (0o400 >> $0) != 0 ? Array("rwxrwxrwx")[$0] : "-" }) }
    }
}

public enum FileError: Error, Equatable {
    case notFound
    case denied
    case exists
    /// What the server or the Mac said.
    case failed(String)
    /// The connection is gone; the reason is ssh's own.
    case disconnected(String)
    /// The file was changed while it was being copied.
    case changedMeanwhile
    /// The name can't be used here.
    case badName(String)
}

/// Somewhere files are: this Mac, a server, a bucket or a cloud drive. Paths are absolute and use `/`.
public protocol FilePlace: Sendable {
    /// The same for the same files.
    var id: String { get }
    /// Whether `Readme` and `README` are the same file.
    var ignoresCase: Bool { get }
    /// The folder to start in.
    func home() async throws -> String
    /// Without `.` and `..`.
    func list(_ folder: String) async throws -> [FileEntry]
    /// `nil` if nothing is there. With `follow`, a link's target.
    func entry(_ path: String, follow: Bool) async throws -> FileEntry?
    /// The path without links in it.
    func resolved(_ path: String) async throws -> String
    func makeFolder(_ path: String) async throws
    func deleteFile(_ path: String) async throws
    /// Only an empty one.
    func deleteFolder(_ path: String) async throws
    /// Fails if something is at the new path already, unless `replacing`.
    func move(_ path: String, to new: String, replacing: Bool) async throws
    func setMode(_ path: String, _ mode: UInt16) async throws
    func setModified(_ path: String, _ date: Date) async throws
    func setOwner(_ path: String, owner: UInt32, group: UInt32) async throws
    func reader(_ path: String) async throws -> any FileReader
    func writer(_ path: String, _ start: FileStart) async throws -> any FileWriter
    /// Everything below a folder at once, where that is quicker than one folder after the other. `nil` where it isn't.
    func tree(_ folder: String) async throws -> FileListing?
    /// Deletes a folder with everything in it at once. `false` where that isn't possible.
    func deleteTree(_ folder: String) async throws -> Bool
}

extension FilePlace {
    public var ignoresCase: Bool { false }
    public func tree(_ folder: String) async throws -> FileListing? { nil }
    public func deleteTree(_ folder: String) async throws -> Bool { false }
}

public struct FileListing: Sendable {
    /// By their path below the folder, such as `css/main.css`.
    public var entries: [String: FileEntry] = [:]
    /// What can't be copied, with the reason.
    public var skipped: [(path: String, reason: String)] = []
    public init() {}
}

public enum FileStart: Sendable {
    /// Fails if something is there, even a link that leads nowhere.
    case new
    /// Goes on with what is there.
    case existing
    /// Drops what is there.
    case emptied
}

public protocol FileReader: Sendable {
    /// The most that one `read` should ask for.
    var chunk: Int { get }
    /// Fewer bytes than asked for only at the end of the file.
    func read(at offset: UInt64, count: Int) async throws -> Data
    /// The open file as it is now.
    func entry() async throws -> FileEntry
    func close() async
}

public protocol FileWriter: Sendable {
    var chunk: Int { get }
    func write(_ data: Data, at offset: UInt64) async throws
    /// Returns once the data is safe, as far as the place can tell.
    func finish() async throws
    func close() async
}

public enum FilePath {
    public static func join(_ folder: String, _ name: String) -> String { folder.hasSuffix("/") ? folder + name : "\(folder)/\(name)" }
    public static func parent(_ path: String) -> String { path == "/" ? "/" : (path as NSString).deletingLastPathComponent }
    public static func name(_ path: String) -> String { (path as NSString).lastPathComponent }

    /// A name from a server ends up in paths on this Mac, so it must not lead anywhere else.
    public static func isSafe(_ name: String) -> Bool { !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0") }
}
